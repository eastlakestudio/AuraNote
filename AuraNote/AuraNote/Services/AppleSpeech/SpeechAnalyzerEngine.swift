import AVFoundation
import CoreMedia
import Foundation
import Speech

/// Apple 原生语音识别底层双栈引擎（参考 VoxNotes SpeechAnalyzerEngine 移植）
/// - 在 macOS 26+ / iOS 26+ 优先启用 WWDC25 远场会议级 `SpeechAnalyzer` + `SpeechTranscriber`
/// - 在 macOS 14 / 15 自动回退至端侧 `SFSpeechRecognizer`（`requiresOnDeviceRecognition` + 自动标点 + 热词注入）
final class SpeechAnalyzerEngine: @unchecked Sendable {
    static let shared = SpeechAnalyzerEngine()

    enum RecognitionError: LocalizedError, Equatable, Sendable {
        case unavailableLocale
        case onDeviceRecognitionUnavailable
        case unavailableAsset
        case invalidBuffer
        case permissionDenied

        var errorDescription: String? {
            switch self {
            case .unavailableLocale:
                return "当前系统不支持所选识别语言"
            case .onDeviceRecognitionUnavailable:
                return "所选语言无法在本机识别，请安装 Apple 语音资源或选择其他语言"
            case .unavailableAsset:
                return "Apple 原生离线语音模型尚未就绪"
            case .invalidBuffer:
                return "无法读取音频缓冲区"
            case .permissionDenied:
                return "未授予 macOS 语音识别权限，请在系统设置 → 隐私与安全性中开启"
            }
        }
    }

    private init() {}

    /// 对单段 16kHz 单声道音频执行端侧高精度识别
    func transcribeDetailed(
        samples: [Float],
        sampleRate: Int = 16000,
        localeIdentifier: String = "zh-Hans",
        contextualStrings: [String] = []
    ) async throws -> SpeechTranscriptionOutput {
        try Task.checkCancellation()
        let duration = Double(samples.count) / Double(max(1, sampleRate))
        guard duration >= 0.25, !samples.isEmpty else { return .empty }

        if #available(macOS 26.0, iOS 26.0, *), SpeechTranscriber.isAvailable {
            do {
                return try await transcribeWithModernAnalyzer(
                    samples: samples,
                    sampleRate: sampleRate,
                    localeIdentifier: localeIdentifier,
                    contextualStrings: contextualStrings
                )
            } catch {
                try Task.checkCancellation()
                AppLog.warn("[AppleSpeech] SpeechAnalyzer 回退至 SFSpeechRecognizer: \(error.localizedDescription)")
            }
        }

        return try await transcribeWithLegacyRecognizer(
            samples: samples,
            sampleRate: sampleRate,
            localeIdentifier: localeIdentifier,
            contextualStrings: contextualStrings
        )
    }

    // MARK: - macOS 26+ SpeechAnalyzer + SpeechTranscriber

    @available(macOS 26.0, iOS 26.0, *)
    static func matchingLocales(for requested: Locale, supported: [Locale], equivalent: Locale?) -> [Locale] {
        let language = requested.language
        guard language.languageCode != nil else { return [] }
        let matching = supported.filter { locale in
            let cand = locale.language
            return cand.languageCode == language.languageCode
                && (language.script == nil || cand.script == nil || cand.script == language.script)
        }
        func priority(_ locale: Locale) -> Int {
            if locale.language.maximalIdentifier == language.maximalIdentifier { return 0 }
            if locale == equivalent { return 1 }
            return 2
        }
        return matching.sorted { (priority($0), $0.identifier) < (priority($1), $1.identifier) }
    }

    @available(macOS 26.0, iOS 26.0, *)
    func resolveModernLocale(for requested: Locale) async -> Locale? {
        guard SpeechTranscriber.isAvailable else { return nil }
        let equivalent = await SpeechTranscriber.supportedLocale(equivalentTo: requested)
        if let equivalent, equivalent.language.languageCode == requested.language.languageCode {
            return equivalent
        }
        let supported = await SpeechTranscriber.supportedLocales
        return Self.matchingLocales(for: requested, supported: supported, equivalent: equivalent).first
    }

    @available(macOS 26.0, iOS 26.0, *)
    private func transcribeWithModernAnalyzer(
        samples: [Float],
        sampleRate: Int,
        localeIdentifier: String,
        contextualStrings: [String]
    ) async throws -> SpeechTranscriptionOutput {
        let requested = Locale(identifier: localeIdentifier)
        guard let resolvedLocale = await resolveModernLocale(for: requested) else {
            throw RecognitionError.unavailableLocale
        }

        let module = SpeechTranscriber(
            locale: resolvedLocale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.transcriptionConfidence, .audioTimeRange]
        )

        if await AssetInventory.status(forModules: [module]) != .installed {
            if let installReq = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                try await Self.runWithDeadline(.seconds(35)) {
                    try await installReq.downloadAndInstall()
                }
            }
            guard await AssetInventory.status(forModules: [module]) == .installed else {
                throw RecognitionError.unavailableAsset
            }
        }

        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]),
              let pcmBuffer = FarFieldAudioEnhancer.convertToFormat(samples, from: sampleRate, to: format) else {
            throw RecognitionError.invalidBuffer
        }

        let analyzer = SpeechAnalyzer(modules: [module])
        let cancelClosure: @Sendable () async -> Void = { await analyzer.cancelAndFinishNow() }
        let sliceSeconds = Double(samples.count) / Double(max(1, sampleRate))
        let deadline = Duration.seconds(max(20.0, min(90.0, sliceSeconds * 3.0 + 15.0)))

        let accumulator = try await Self.runWithDeadline(
            deadline,
            onTimeout: cancelClosure,
            onCancellation: cancelClosure
        ) {
            if !contextualStrings.isEmpty {
                let context = AnalysisContext()
                context.contextualStrings[.general] = Array(contextualStrings.prefix(100))
                try? await analyzer.setContext(context)
            }
            try Task.checkCancellation()
            try await analyzer.prepareToAnalyze(in: pcmBuffer.format)

            let inputStream = AsyncStream<AnalyzerInput> { continuation in
                continuation.yield(AnalyzerInput(buffer: pcmBuffer, bufferStartTime: CMTime(value: 0, timescale: 60000)))
                continuation.finish()
            }
            let driveTask = Task {
                _ = try await analyzer.analyzeSequence(inputStream)
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            }
            let consumeTask = Task { () throws -> SpeechResultAccumulator in
                var acc = SpeechResultAccumulator()
                for try await result in module.results {
                    try Task.checkCancellation()
                    acc.ingest(range: result.range, isFinal: result.isFinal, attributed: result.text)
                }
                return acc
            }
            defer {
                driveTask.cancel()
                consumeTask.cancel()
            }
            try await driveTask.value
            return try await consumeTask.value
        }

        return accumulator.mergedOfflineOutput()
    }

    // MARK: - macOS 14 / 15 SFSpeechRecognizer 端侧回退

    static func onDeviceLegacyRecognizer(localeIdentifier: String) -> SFSpeechRecognizer? {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)),
              recognizer.supportsOnDeviceRecognition,
              recognizer.isAvailable else {
            return nil
        }
        return recognizer
    }

    private func transcribeWithLegacyRecognizer(
        samples: [Float],
        sampleRate: Int,
        localeIdentifier: String,
        contextualStrings: [String]
    ) async throws -> SpeechTranscriptionOutput {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw RecognitionError.permissionDenied
        }
        guard let recognizer = Self.onDeviceLegacyRecognizer(localeIdentifier: localeIdentifier) else {
            throw RecognitionError.onDeviceRecognitionUnavailable
        }
        guard let pcmBuffer = FarFieldAudioEnhancer.makePCMBuffer(from: samples, sampleRate: Double(sampleRate)) else {
            throw RecognitionError.invalidBuffer
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        if !contextualStrings.isEmpty {
            request.contextualStrings = Array(contextualStrings.prefix(100))
        }
        request.append(pcmBuffer)
        request.endAudio()

        let sliceSeconds = Double(samples.count) / Double(max(1, sampleRate))
        let deadline = Duration.seconds(max(15.0, min(75.0, sliceSeconds * 2.5 + 12.0)))

        return try await Self.runWithDeadline(deadline) {
            try await withCheckedThrowingContinuation { continuation in
                var finished = false
                let lock = NSLock()
                let task = recognizer.recognitionTask(with: request) { result, error in
                    lock.lock()
                    defer { lock.unlock() }
                    guard !finished else { return }
                    if let result, result.isFinal {
                        finished = true
                        let transcript = result.bestTranscription
                        let source = transcript.formattedString
                        var output = SpeechResultAccumulator.applyConfidenceGuard(AttributedString(source))
                        let spans = transcript.segments.map { segment in
                            TranscriptWordTiming.Span(range: segment.substringRange, start: segment.timestamp,
                                                      end: segment.timestamp + segment.duration)
                        }
                        output.wordTiming = TranscriptWordTiming(source: source, text: output.text, spans: spans)
                        continuation.resume(returning: output)
                    } else if let error {
                        finished = true
                        let nsErr = error as NSError
                        // No speech detected (1110 / 203) -> treat as silence rather than hard error
                        if nsErr.code == 1110 || nsErr.code == 203 {
                            continuation.resume(returning: .empty)
                        } else {
                            continuation.resume(throwing: error)
                        }
                    }
                }
                if Task.isCancelled {
                    task.cancel()
                }
            }
        }

    }

    // MARK: - 超时执行辅助

    static func runWithDeadline<T: Sendable>(
        _ timeout: Duration,
        onTimeout: (@Sendable () async -> Void)? = nil,
        onCancellation: (@Sendable () async -> Void)? = nil,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let (stream, continuation) = AsyncStream<Result<T, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let workTask = Task {
            do {
                continuation.yield(.success(try await operation()))
            } catch {
                continuation.yield(.failure(error))
            }
            continuation.finish()
        }
        let timerTask = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            continuation.yield(.failure(RecognitionError.unavailableAsset))
            continuation.finish()
        }
        defer {
            workTask.cancel()
            timerTask.cancel()
        }
        let outcome = await withTaskCancellationHandler { () -> Result<T, Error>? in
            var iterator = stream.makeAsyncIterator()
            return await iterator.next()
        } onCancel: {
            workTask.cancel()
            timerTask.cancel()
            continuation.finish()
        }
        if Task.isCancelled {
            if let onCancellation { await onCancellation() }
            throw CancellationError()
        }
        guard let outcome else { throw CancellationError() }
        if case .failure(let err) = outcome, (err as? RecognitionError) == .unavailableAsset {
            if let onTimeout { Task { await onTimeout() } }
        }
        return try outcome.get()
    }
}

// MARK: - macOS 26+ 实时流式会话 (无 60s 硬限)

@available(macOS 26.0, iOS 26.0, *)
final class ModernSpeechStreamingSession: @unchecked Sendable {
    private let analyzer: SpeechAnalyzer
    private let transcriber: SpeechTranscriber
    private let contextualStrings: [String]
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var driveTask: Task<CMTime?, Never>?
    private var consumeTask: Task<Void, Never>?
    private let lock = NSLock()
    private var sampleCursor: Int64 = 0
    private var accumulator = SpeechResultAccumulator()
    private var finished = false
    private var analyzerFormat: AVAudioFormat?

    var onDraftChanged: (@Sendable (String) -> Void)?

    init(locale: Locale, contextualStrings: [String]) {
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults],
            attributeOptions: [.transcriptionConfidence, .audioTimeRange]
        )
        self.transcriber = transcriber
        self.contextualStrings = contextualStrings
        self.analyzer = SpeechAnalyzer(modules: [transcriber])
    }

    func start(sampleRate: Int = 16000) async throws {
        if await AssetInventory.status(forModules: [transcriber]) != .installed {
            if let req = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await SpeechAnalyzerEngine.runWithDeadline(.seconds(30)) {
                    try await req.downloadAndInstall()
                }
            }
            guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
                throw SpeechAnalyzerEngine.RecognitionError.unavailableAsset
            }
        }
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
            ?? AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1)!
        if !contextualStrings.isEmpty {
            let ctx = AnalysisContext()
            ctx.contextualStrings[.general] = Array(contextualStrings.prefix(100))
            try? await analyzer.setContext(ctx)
        }
        try await analyzer.prepareToAnalyze(in: format)
        lock.withLock { analyzerFormat = format }

        let stream = AsyncStream<AnalyzerInput> { self.continuation = $0 }
        driveTask = Task { [analyzer] in
            try? await analyzer.analyzeSequence(stream)
        }
        consumeTask = Task { [transcriber, weak self] in
            do {
                for try await result in transcriber.results {
                    guard !Task.isCancelled else { return }
                    self?.handleResult(result)
                }
            } catch {
                AppLog.warn("[AppleSpeech] 流式结果结束: \(error.localizedDescription)")
            }
        }
    }

    private func handleResult(_ result: SpeechTranscriber.Result) {
        let (draft, cb) = lock.withLock {
            accumulator.ingest(range: result.range, isFinal: result.isFinal, attributed: result.text)
            return (accumulator.unconsumedDraftText, onDraftChanged)
        }
        cb?(draft)
    }

    func append(_ samples: [Float], sampleRate: Int = 16000) {
        guard !samples.isEmpty else { return }
        let targetFormat: AVAudioFormat? = lock.withLock { finished ? nil : analyzerFormat }
        guard let targetFormat,
              let buffer = FarFieldAudioEnhancer.convertToFormat(samples, from: sampleRate, to: targetFormat) else {
            return
        }
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        let startTime = CMTime(value: sampleCursor, timescale: CMTimeScale(max(1, Int(buffer.format.sampleRate))))
        sampleCursor += Int64(buffer.frameLength)
        let cont = continuation
        lock.unlock()
        cont?.yield(AnalyzerInput(buffer: buffer, bufferStartTime: startTime))
    }

    func takeIncrementalText() -> String {
        lock.withLock { accumulator.takeUnconsumedText() }
    }

    func finishAndDrain(timeoutSeconds: Double = 2.0) async -> String {
        let closing: (AsyncStream<AnalyzerInput>.Continuation?, Task<CMTime?, Never>?, Task<Void, Never>?)? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            let c = (continuation, driveTask, consumeTask)
            continuation = nil
            driveTask = nil
            consumeTask = nil
            return c
        }
        guard let (input, drive, consume) = closing else { return "" }
        input?.finish()
        if let lastTime = await drive?.value {
            try? await analyzer.finalizeAndFinish(through: lastTime)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        _ = await Task {
            try? await SpeechAnalyzerEngine.runWithDeadline(.seconds(max(0.3, timeoutSeconds))) {
                await consume?.value
            }
        }.value
        return takeIncrementalText()
    }

    func cancelNow() {
        let closing: (AsyncStream<AnalyzerInput>.Continuation?, Task<CMTime?, Never>?, Task<Void, Never>?)? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            let c = (continuation, driveTask, consumeTask)
            continuation = nil
            driveTask = nil
            consumeTask = nil
            return c
        }
        guard let (input, drive, consume) = closing else { return }
        input?.finish()
        drive?.cancel()
        consume?.cancel()
        Task { [analyzer] in await analyzer.cancelAndFinishNow() }
    }
}
