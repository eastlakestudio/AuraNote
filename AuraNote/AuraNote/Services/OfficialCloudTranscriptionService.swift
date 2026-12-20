import Foundation

/// 官方云端高精转写编排服务
/// - 国内（`.aliyunQwen`）：向网关申请百炼短期临时凭证，多切片复用并直发 `dashscope.aliyuncs.com`（0 字节音频过网关）。
/// - 海外及港澳台（`.microsoftMAI`）：与 VoxNotes 一致，经 `padap.cn/api/auranote/account/transcribe` → OpenRouter → `microsoft/mai-transcribe-2.5` 原子预扣结算。
actor OfficialCloudTranscriptionService {
    static let shared = OfficialCloudTranscriptionService()

    private let gatewayClient: CloudQuotaGatewayClient
    private let leaseManager: SpeechLeaseSessionManager
    private let qwenService: DashScopeQwenASRService
    private let hostedMAITransport: HostedMAITranscriptionTransport
    private let regionRouter: AuraNoteRegionRouter
    private let consentChecker: @Sendable (OfficialCloudProvider) async -> Bool
    private let liveOperations = SpeechOperationGate()
    private var directSession: URLSession

    init(
        gatewayClient: CloudQuotaGatewayClient = .shared,
        leaseManager: SpeechLeaseSessionManager? = nil,
        qwenService: DashScopeQwenASRService = .shared,
        hostedMAITransport: HostedMAITranscriptionTransport? = nil,
        regionRouter: AuraNoteRegionRouter = .shared,
        session: URLSession? = nil,
        consentChecker: (@Sendable (OfficialCloudProvider) async -> Bool)? = nil
    ) {
        self.gatewayClient = gatewayClient
        self.leaseManager = leaseManager ?? SpeechLeaseSessionManager(gatewayClient: gatewayClient)
        self.qwenService = qwenService
        self.hostedMAITransport = hostedMAITransport ?? HostedMAITranscriptionClient(gatewayClient: gatewayClient)
        self.regionRouter = regionRouter
        if let consentChecker {
            self.consentChecker = consentChecker
        } else if session != nil || leaseManager != nil || hostedMAITransport != nil {
            // 注入了模拟传输/租约的独立单测默认放行，生产单例严格读取 SettingsManager 授权状态
            self.consentChecker = { _ in true }
        } else {
            self.consentChecker = { provider in
                await MainActor.run {
                    SettingsManager.shared.hasOfficialCloudPrivacyConsent(for: provider)
                }
            }
        }
        if let session {
            self.directSession = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 180
            config.timeoutIntervalForResource = 300
            NetworkProxyManager.shared.applyProxy(
                to: config,
                proxyString: SettingsManager.shared.customProxyURL,
                isEnabled: SettingsManager.shared.isCustomProxyEnabled
            )
            self.directSession = URLSession(configuration: config)
        }
    }

    // MARK: - 启动崩溃恢复与停止录音冲正

    /// 应用启动时自动补刷上次未结清的残留租约水表
    func recoverPendingLeases() async {
        // 恢复队列可跨多个账户，完成后由调用方刷新当前账户余额。
        _ = await leaseManager.recoverUnsettledLeases()
    }

    /// 停止实时录音时调用：关闭活跃直连长连接并向网关结清当前 300s 预租块，退回未用余量
    func flushLiveSession() async {
        await liveOperations.run {
            await self.settleLiveSession()
        }
    }

    private func settleLiveSession() async {
        guard let ticket = await leaseManager.activeLiveTicket() else { return }
        if let settledRemaining = await leaseManager.flushActiveLiveLease(), let accountScope = ticket.accountScope {
            await MainActor.run {
                StoreKitQuotaManager.shared.updateRemainingSeconds(settledRemaining, accountScope: accountScope)
            }
        }
    }

    // MARK: - 1. 实时录音单段转写（多切片自动复用同一张 300s 预租块临时 Token）

    struct LiveChunkResult: Sendable {
        let sentences: [CloudDiarizedSentence]
        let untranscribedSpeech: [Range<Int>]
    }

    func transcribeLiveChunk(
        samples: [Float],
        sampleRate: Int = 16000,
        hotwords: String = "",
        contextSpeakers: [String] = [],
        preferredLiveBlockSeconds: Int = SpeechLeaseSessionManager.defaultLiveBlockSeconds
    ) async throws -> LiveChunkResult {
        try await liveOperations.run {
            try await self.transcribeAndMeterLiveChunk(
                samples: samples,
                sampleRate: sampleRate,
                hotwords: hotwords,
                contextSpeakers: contextSpeakers,
                preferredLiveBlockSeconds: preferredLiveBlockSeconds
            )
        }
    }

    private func transcribeAndMeterLiveChunk(
        samples: [Float],
        sampleRate: Int,
        hotwords: String,
        contextSpeakers: [String],
        preferredLiveBlockSeconds: Int
    ) async throws -> LiveChunkResult {
        try Task.checkCancellation()
        guard sampleRate > 0, !samples.isEmpty else {
            return LiveChunkResult(sentences: [], untranscribedSpeech: [])
        }
        let slices = Self.speechSlices(in: samples, sampleRate: sampleRate, maximumDuration: 45)
        guard !slices.isEmpty else {
            return LiveChunkResult(sentences: [], untranscribedSpeech: [])
        }

        let provider = await regionRouter.resolveOfficialProvider()
        guard await consentChecker(provider) else {
            throw CloudQuotaError.privacyConsentRequired(provider)
        }

        if provider == .microsoftMAI {
            return try await transcribeLiveChunkWithHostedMAI(
                samples: samples,
                slices: slices,
                sampleRate: sampleRate,
                hotwords: hotwords,
                contextSpeakers: contextSpeakers
            )
        }

        let speechSampleCount = slices.reduce(0) { $0 + $1.count }
        let sliceSeconds = Self.roundUpSeconds(samples: speechSampleCount, sampleRate: sampleRate)
        let balanceHint = await MainActor.run { StoreKitQuotaManager.shared.snapshot.remainingSeconds }

        let ticket = try await leaseManager.acquireLiveTicket(
            provider: provider,
            neededSeconds: sliceSeconds,
            preferredBlockSeconds: preferredLiveBlockSeconds,
            knownBalanceHint: balanceHint > 0 ? balanceHint : nil
        )

        var sentences: [CloudDiarizedSentence] = []
        var untranscribedSpeech: [Range<Int>] = []
        var firstError: Error?
        var successfulSamples = 0
        for range in slices {
            let transcript: [CloudDiarizedSentence]
            do {
                transcript = try await dispatchSliceDirectlyToQwen(
                    ticket: ticket,
                    samples: Array(samples[range]),
                    sampleRate: sampleRate,
                    hotwords: hotwords,
                    contextSpeakers: contextSpeakers
                ).filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            } catch {
                try Task.checkCancellation()
                if firstError == nil { firstError = error }
                untranscribedSpeech.append(range)
                continue
            }
            guard !transcript.isEmpty else {
                untranscribedSpeech.append(range)
                continue
            }
            successfulSamples += range.count
            sentences.append(contentsOf: Self.offsetSentences(transcript, range: range, sampleRate: sampleRate))
        }

        guard successfulSamples > 0 else { throw firstError ?? CloudTranscriptionError.emptyResponse }
        if let estimatedRemaining = await leaseManager.recordSliceUsage(
                leaseId: ticket.leaseId,
                succeededSeconds: Self.roundUpSeconds(samples: successfulSamples, sampleRate: sampleRate)
        ), let accountScope = ticket.accountScope {
            await MainActor.run {
                StoreKitQuotaManager.shared.updateRemainingSeconds(estimatedRemaining, accountScope: accountScope)
            }
        }
        return LiveChunkResult(sentences: sentences, untranscribedSpeech: untranscribedSpeech)
    }

    private func transcribeLiveChunkWithHostedMAI(
        samples: [Float],
        slices: [Range<Int>],
        sampleRate: Int,
        hotwords: String,
        contextSpeakers: [String]
    ) async throws -> LiveChunkResult {
        var sentences: [CloudDiarizedSentence] = []
        var untranscribedSpeech: [Range<Int>] = []
        var firstError: Error?
        var successfulSamples = 0

        for range in slices {
            try Task.checkCancellation()
            guard await consentChecker(.microsoftMAI) else {
                throw CloudQuotaError.privacyConsentRequired(.microsoftMAI)
            }
            let normalized = AudioLevelNormalizer.normalizedForASRUsingSettings(Array(samples[range]))
            let result: HostedMAITranscriptionResult
            do {
                result = try await hostedMAITransport.transcribeSamples(
                    samples: normalized,
                    sampleRate: sampleRate,
                    languageCode: nil,
                    hotwords: hotwords,
                    contextSpeakers: contextSpeakers,
                    clean: false
                )
            } catch {
                try Task.checkCancellation()
                if let quotaErr = error as? CloudQuotaError,
                   quotaErr.isQuotaExceeded || quotaErr == .invalidAccount {
                    throw quotaErr
                }
                if firstError == nil { firstError = error }
                untranscribedSpeech.append(range)
                continue
            }
            await MainActor.run {
                StoreKitQuotaManager.shared.updateRemainingSeconds(result.remainingSeconds, accountScope: result.accountScope)
            }
            let nonEmpty = result.sentences.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard !nonEmpty.isEmpty else {
                untranscribedSpeech.append(range)
                continue
            }
            successfulSamples += range.count
            sentences.append(contentsOf: Self.offsetSentences(nonEmpty, range: range, sampleRate: sampleRate))
        }

        guard successfulSamples > 0 else { throw firstError ?? CloudTranscriptionError.emptyResponse }
        return LiveChunkResult(sentences: sentences, untranscribedSpeech: untranscribedSpeech)
    }

    private static func offsetSentences(
        _ sentences: [CloudDiarizedSentence],
        range: Range<Int>,
        sampleRate: Int
    ) -> [CloudDiarizedSentence] {
        let offset = Double(range.lowerBound) / Double(sampleRate)
        let duration = Double(range.count) / Double(sampleRate)
        return sentences.map { sentence in
            let start = min(duration, max(0, sentence.startTime ?? 0))
            let end = min(duration, max(start, sentence.endTime ?? duration))
            return CloudDiarizedSentence(
                speaker: sentence.speaker,
                text: sentence.text,
                startTime: offset + start,
                endTime: offset + end,
                words: sentence.words.map { word in
                    .init(text: word.text, start: word.start.map { offset + $0 }, end: word.end.map { offset + $0 })
                }
            )
        }
    }

    // MARK: - 2. 离线整场会议分块直连转写（按大块单张 Token 复用多切片，结束统一 settle）

    struct OfflinePlan {
        let batches: [ArraySlice<Range<Int>>]
        let sampleRate: Int

        static func options(for provider: OfficialCloudProvider) -> SpeechSliceCutter.Options {
            .official(maxDuration: 90)
        }

        init(slices: [Range<Int>], sampleRate: Int, provider: OfficialCloudProvider) {
            // 国内 Qwen 按 8 切片打包预租；海外 MAI 每切片原子计费，batch size = 1 使预估时长与实际扣费完全一致
            let size = provider == .aliyunQwen ? 8 : 1
            self.sampleRate = sampleRate
            batches = stride(from: 0, to: slices.count, by: size).map { start in
                slices[start..<min(start + size, slices.count)]
            }
        }

        func seconds(for batch: ArraySlice<Range<Int>>) -> Int {
            OfficialCloudTranscriptionService.roundUpSeconds(samples: batch.reduce(0) { $0 + $1.count }, sampleRate: sampleRate)
        }

        var requiredSeconds: Int { batches.reduce(0) { $0 + seconds(for: $1) } }
    }

    static func estimatedSeconds(for audioURL: URL, provider: OfficialCloudProvider) async throws -> Int {
        let rate = 16_000
        var frames = SpeechSliceCutter.FrameEnergies(sampleRate: rate)
        try await RecordingAudioReader.read(audioURL) { frames.append($0) }
        try Task.checkCancellation()
        let slices = frames.slices(options: OfflinePlan.options(for: provider))
        return OfflinePlan(slices: slices, sampleRate: rate, provider: provider).requiredSeconds
    }

    func transcribeOfflineAudio(
        samples: [Float],
        sampleRate: Int = 16000,
        meetingId: String,
        hotwords: String = "",
        contextSpeakers: [String] = [],
        speakerBoundaries: [SpeakerTurnBoundary] = [],
        onProgress: (@Sendable (Double, Double, Double) async -> Void)? = nil,
        onSegmentsChunk: (@Sendable ([TranscriptSegment]) async -> Void)? = nil
    ) async throws -> [TranscriptSegment] {
        guard !samples.isEmpty, sampleRate > 0 else { return [] }
        let totalDuration = Double(samples.count) / Double(sampleRate)
        let provider = await regionRouter.resolveOfficialProvider()
        guard await consentChecker(provider) else {
            throw CloudQuotaError.privacyConsentRequired(provider)
        }

        let slices = SpeechSliceCutter.slices(samples: samples, sampleRate: sampleRate, options: OfflinePlan.options(for: provider))
        let plan = OfflinePlan(slices: slices, sampleRate: sampleRate, provider: provider)
        try Task.checkCancellation()

        var allSegments: [TranscriptSegment] = []
        if provider == .microsoftMAI {
            for range in slices {
                try Task.checkCancellation()
                guard await consentChecker(.microsoftMAI) else {
                    throw CloudQuotaError.privacyConsentRequired(.microsoftMAI)
                }
                let wStart = Double(range.lowerBound) / Double(sampleRate)
                let wEnd = Double(range.upperBound) / Double(sampleRate)
                let normalized = AudioLevelNormalizer.normalizedForASRUsingSettings(Array(samples[range]))
                let result = try await hostedMAITransport.transcribeSamples(
                    samples: normalized,
                    sampleRate: sampleRate,
                    languageCode: nil,
                    hotwords: hotwords,
                    contextSpeakers: contextSpeakers,
                    clean: false
                )
                await MainActor.run {
                    StoreKitQuotaManager.shared.updateRemainingSeconds(result.remainingSeconds, accountScope: result.accountScope)
                }
                let windowSegs = await CloudTranscriptionService.shared.buildSegmentsFromSentences(
                    sentences: result.sentences,
                    windowStartSec: wStart,
                    windowEndSec: wEnd,
                    meetingId: meetingId
                )
                if !windowSegs.isEmpty {
                    allSegments.append(contentsOf: windowSegs)
                    await onSegmentsChunk?(windowSegs)
                }
                await onProgress?(min(1.0, wEnd / totalDuration), wEnd, totalDuration)
            }
            await onProgress?(1, totalDuration, totalDuration)
            return allSegments
        }

        for batch in plan.batches {
            try Task.checkCancellation()
            let batchSeconds = plan.seconds(for: batch)
            let ticket = try await leaseManager.beginBatchLease(
                provider: provider,
                durationSeconds: batchSeconds
            )

            do {
                var successfulSamples = 0
                for range in batch {
                    try Task.checkCancellation()
                    let wStart = Double(range.lowerBound) / Double(sampleRate)
                    let wEnd = Double(range.upperBound) / Double(sampleRate)

                    let sentences = try await dispatchSliceDirectlyToQwen(
                        ticket: ticket,
                        samples: Array(samples[range]),
                        sampleRate: sampleRate,
                        hotwords: hotwords,
                        contextSpeakers: contextSpeakers
                    )

                    let windowSegs = await CloudTranscriptionService.shared.buildSegmentsFromSentences(
                        sentences: sentences,
                        windowStartSec: wStart,
                        windowEndSec: wEnd,
                        meetingId: meetingId
                    )
                    if !windowSegs.isEmpty {
                        let previousSeconds = Self.roundUpSeconds(samples: successfulSamples, sampleRate: sampleRate)
                        successfulSamples += range.count
                        let seconds = Self.roundUpSeconds(samples: successfulSamples, sampleRate: sampleRate)
                        if let estRemaining = await leaseManager.recordSliceUsage(
                            leaseId: ticket.leaseId,
                            succeededSeconds: seconds - previousSeconds
                        ), let accountScope = ticket.accountScope {
                            await MainActor.run {
                                StoreKitQuotaManager.shared.updateRemainingSeconds(estRemaining, accountScope: accountScope)
                            }
                        }
                        allSegments.append(contentsOf: windowSegs)
                        await onSegmentsChunk?(windowSegs)
                    }
                    await onProgress?(min(1.0, wEnd / totalDuration), wEnd, totalDuration)
                }

                await settleBatch(ticket)
            } catch {
                await settleBatch(ticket)
                throw error
            }

        }

        await onProgress?(1, totalDuration, totalDuration)
        return allSegments
    }

    private func settleBatch(_ ticket: CloudLeaseTicket) async {
        // Even when the caller has been canceled, settle any successfully transcribed clips.
        let settlement = Task { await leaseManager.settleBatchLease(leaseId: ticket.leaseId) }
        if let remaining = await settlement.value, let accountScope = ticket.accountScope {
            await MainActor.run { StoreKitQuotaManager.shared.updateRemainingSeconds(remaining, accountScope: accountScope) }
        }
    }

    /// 只把有声片段送往云端（计费口径不变：无静音衬垫、不合并）；超长段在能量谷底切开，避免在词中硬切
    private static func speechSlices(
        in samples: [Float],
        sampleRate: Int,
        maximumDuration: Int
    ) -> [Range<Int>] {
        SpeechSliceCutter.slices(
            samples: samples,
            sampleRate: sampleRate,
            options: .official(maxDuration: Double(maximumDuration))
        )
    }

    private static func roundUpSeconds(samples: Int, sampleRate: Int) -> Int {
        (samples + sampleRate - 1) / sampleRate
    }

    // MARK: - 国内阿里云百炼直连（0 字节音频过 padap.cn）

    private func dispatchSliceDirectlyToQwen(
        ticket: CloudLeaseTicket,
        samples: [Float],
        sampleRate: Int,
        hotwords: String,
        contextSpeakers: [String]
    ) async throws -> [CloudDiarizedSentence] {
        try Task.checkCancellation()
        guard await consentChecker(.aliyunQwen) else {
            throw CloudQuotaError.privacyConsentRequired(.aliyunQwen)
        }
        try Task.checkCancellation()
        // 录音与声纹使用原声，送识别前整段统一放大（单一倍数，不逐帧变化）
        let samples = AudioLevelNormalizer.normalizedForASRUsingSettings(samples)
        let weight = max(1, min(5, Int(round(SettingsManager.shared.hotwordsScore))))
        let sentences = try await qwenService.transcribeSamples(
            samples: samples,
            sampleRate: sampleRate,
            hotwords: hotwords,
            contextSpeakers: contextSpeakers,
            hotwordWeight: weight,
            endpoint: ticket.endpoint,
            modelName: ticket.model,
            bearerToken: ticket.ephemeralToken,
            session: directSession
        )
        return CloudDiarizedSentence.scopeAnonymousSpeakers(sentences)
    }
}
