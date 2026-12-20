import AVFoundation
import Foundation
import Speech

/// Apple 原生端侧语音识别统一门面（参考 VoxNotes AppleSpeechService 移植）
/// - 使用 Apple 系统语音资源进行实时流式转写与离线切片精转，语言资源可由系统按需安装
/// - 在 macOS 26+ 自动走 `SpeechAnalyzer + SpeechTranscriber` 远场会议引擎；在 macOS 14/15 自动回退端侧 `SFSpeechRecognizer`
final class AppleSpeechService: @unchecked Sendable {
    static let shared = AppleSpeechService()

    static let supportedLocales: [(id: String, name: String, englishName: String)] = [
        ("zh-Hans", "简体中文（支持中英混说）", "Simplified Chinese (with English)"),
        ("zh-Hant", "繁體中文", "Traditional Chinese"),
        ("en-US", "English (US)", "English (US)"),
        ("ja-JP", "日本語", "Japanese"),
        ("ko-KR", "한국어", "Korean"),
        ("de-DE", "Deutsch", "German"),
        ("fr-FR", "Français", "French"),
        ("es-ES", "Español", "Spanish"),
    ]

    private let lock = NSLock()
    private var streamBox: AnyObject?
    private var legacySamplesBuffer: [Float] = []
    private var legacyConsumedSampleCursor: Int = 0
    private var useLegacyStreaming: Bool = false
    private var streamInitializing: Bool = false
    private var pendingSamples: [[Float]] = []
    private var streamGeneration: UInt64 = 0
    private var currentLocaleId: String = "zh-Hans"
    private var currentHotwords: [String] = []

    private init() {}

    // MARK: - 权限与热词解析

    func canTranscribeOnDevice(localeIdentifier: String) async -> Bool {
        let authorization = SFSpeechRecognizer.authorizationStatus()
        guard authorization == .authorized || authorization == .notDetermined else { return false }
        if #available(macOS 26.0, iOS 26.0, *),
           await SpeechAnalyzerEngine.shared.resolveModernLocale(for: Locale(identifier: localeIdentifier)) != nil {
            return true
        }
        return SpeechAnalyzerEngine.onDeviceLegacyRecognizer(localeIdentifier: localeIdentifier) != nil
    }

    /// 请求 macOS 语音识别系统授权
    func requestAuthorizationIfNeeded() async -> Bool {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current == .authorized { return true }
        if current == .denied || current == .restricted { return false }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    /// 将多行/空格分隔的热词字符串解析为去重上下文词表
    static func parseContextualStrings(from rawHotwords: String) -> [String] {
        let separators = CharacterSet.newlines.union(CharacterSet(charactersIn: ",，;；"))
        var seen = Set<String>()
        var result: [String] = []
        for piece in rawHotwords.components(separatedBy: separators) {
            // 剥离可能的权重后缀（如 "AuraNote 5" 或 "Qwen:3"）
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let clean = trimmed.replacingOccurrences(
                of: #"(\s+[:：]?|[:：])\d+(\.\d+)?$"#,
                with: "",
                options: .regularExpression
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, seen.insert(clean).inserted else { continue }
            result.append(clean)
            if result.count >= 100 { break }
        }
        return result
    }

    // MARK: - 实时流式识别

    func startStreaming(
        localeIdentifier: String = "zh-Hans",
        hotwords: String = "",
        onDraftChanged: (@Sendable (String) -> Void)? = nil
    ) async throws {
        guard await requestAuthorizationIfNeeded() else {
            throw SpeechAnalyzerEngine.RecognitionError.permissionDenied
        }
        let contextual = Self.parseContextualStrings(from: hotwords)

        let expectedGen: UInt64 = lock.withLock {
            cancelExistingLocked()
            streamGeneration &+= 1
            currentLocaleId = localeIdentifier
            currentHotwords = contextual
            streamInitializing = true
            pendingSamples = []
            legacySamplesBuffer = []
            legacyConsumedSampleCursor = 0
            useLegacyStreaming = false
            return streamGeneration
        }

        if #available(macOS 26.0, iOS 26.0, *), SpeechTranscriber.isAvailable {
            if let resolvedLocale = await SpeechAnalyzerEngine.shared.resolveModernLocale(for: Locale(identifier: localeIdentifier)) {
                let session = ModernSpeechStreamingSession(locale: resolvedLocale, contextualStrings: contextual)
                session.onDraftChanged = onDraftChanged
                do {
                    try await session.start(sampleRate: 16000)
                    drainPendingIntoModernSession(session, expectedGen: expectedGen)
                    AppLog.info("[AppleSpeech] 已启动 macOS 26+ SpeechAnalyzer 实时流式引擎 (\(resolvedLocale.identifier), 热词=\(contextual.count))")
                    return
                } catch {
                    AppLog.warn("[AppleSpeech] SpeechAnalyzer 流式启动失败，回退分段端侧识别: \(error.localizedDescription)")
                }
            }
        }

        guard SpeechAnalyzerEngine.onDeviceLegacyRecognizer(localeIdentifier: localeIdentifier) != nil else {
            lock.withLock {
                if streamGeneration == expectedGen { cancelExistingLocked() }
            }
            throw SpeechAnalyzerEngine.RecognitionError.onDeviceRecognitionUnavailable
        }
        // 使用端侧 SFSpeechRecognizer 增量缓冲解码
        lock.withLock {
            guard streamGeneration == expectedGen else { return }
            useLegacyStreaming = true
            streamInitializing = false
            for chunk in pendingSamples {
                legacySamplesBuffer.append(contentsOf: chunk)
            }
            pendingSamples.removeAll()
        }
        AppLog.info("[AppleSpeech] 已启用端侧 SFSpeechRecognizer 增量流式引擎 (\(localeIdentifier))")
    }

    @available(macOS 26.0, iOS 26.0, *)
    private func drainPendingIntoModernSession(_ session: ModernSpeechStreamingSession, expectedGen: UInt64) {
        while true {
            let batch: [[Float]]? = lock.withLock {
                guard streamGeneration == expectedGen, streamInitializing else { return nil }
                if pendingSamples.isEmpty {
                    streamBox = session
                    streamInitializing = false
                    return []
                }
                let chunks = pendingSamples
                pendingSamples.removeAll()
                return chunks
            }
            guard let batch else {
                session.cancelNow()
                return
            }
            if batch.isEmpty { break }
            for chunk in batch {
                let enhanced = FarFieldAudioEnhancer.prepareForASR(chunk, isFarField: true, boostQuietSpeech: false)
                session.append(enhanced, sampleRate: 16000)
            }
        }
    }

    /// 实时喂入 16kHz 单声道 PCM 浮点帧
    func appendWaveform(samples: [Float], sampleRate: Int = 16000) {
        guard !samples.isEmpty else { return }
        lock.lock()
        if streamInitializing {
            pendingSamples.append(samples)
            lock.unlock()
            return
        }
        if useLegacyStreaming {
            legacySamplesBuffer.append(contentsOf: samples)
            lock.unlock()
            return
        }
        let box = streamBox
        lock.unlock()

        if #available(macOS 26.0, iOS 26.0, *), let session = box as? ModernSpeechStreamingSession {
            let enhanced = FarFieldAudioEnhancer.prepareForASR(samples, isFarField: true, boostQuietSpeech: false)
            session.append(enhanced, sampleRate: sampleRate)
        }
    }

    /// 轮询/提取最新尚未消费的增量识别文本（完美适配 AudioRecorder 1.5s 增量轮询与 VAD 切段）
    func decodeStreamIncremental() async -> String? {
        let (box, isLegacy, localeId, hotwords, legacyChunk): (AnyObject?, Bool, String, [String], [Float]?) = lock.withLock {
            if useLegacyStreaming {
                let available = legacySamplesBuffer.count - legacyConsumedSampleCursor
                guard available >= 24_000 else {
                    return (nil, true, currentLocaleId, currentHotwords, nil)
                }
                let ctxStart = max(0, legacyConsumedSampleCursor - 3_200)
                let slice = Array(legacySamplesBuffer[ctxStart..<legacySamplesBuffer.count])
                legacyConsumedSampleCursor = legacySamplesBuffer.count
                return (nil, true, currentLocaleId, currentHotwords, slice)
            }
            return (streamBox, false, currentLocaleId, currentHotwords, nil)
        }

        if isLegacy {
            guard let slice = legacyChunk else { return nil }
            let text = await transcribeSlice(
                samples: slice,
                sampleRate: 16000,
                localeIdentifier: localeId,
                contextualStrings: hotwords
            )
            return text.isEmpty ? nil : text
        }

        if #available(macOS 26.0, iOS 26.0, *), let session = box as? ModernSpeechStreamingSession {
            let inc = session.takeIncrementalText().trimmingCharacters(in: .whitespacesAndNewlines)
            return inc.isEmpty ? nil : inc
        }
        return nil
    }

    /// 停止实时流式会话并排空尾部剩余字句（防尾句丢失）
    func stopStreamingAsync(timeoutSeconds: Double = 2.0) async -> String {
        let (box, isLegacy, localeId, hotwords, tailSamples): (AnyObject?, Bool, String, [String], [Float]?) = lock.withLock {
            streamGeneration &+= 1
            streamInitializing = false
            pendingSamples.removeAll()
            let currentBox = streamBox
            streamBox = nil
            if useLegacyStreaming {
                useLegacyStreaming = false
                let rem = legacySamplesBuffer.count - legacyConsumedSampleCursor
                let tail = rem >= 4_000 ? Array(legacySamplesBuffer[legacyConsumedSampleCursor..<legacySamplesBuffer.count]) : nil
                legacySamplesBuffer.removeAll()
                legacyConsumedSampleCursor = 0
                return (nil, true, currentLocaleId, currentHotwords, tail)
            }
            return (currentBox, false, currentLocaleId, currentHotwords, nil)
        }

        if isLegacy, let tailSamples {
            return await transcribeSlice(
                samples: tailSamples,
                sampleRate: 16000,
                localeIdentifier: localeId,
                contextualStrings: hotwords
            )
        }

        if #available(macOS 26.0, iOS 26.0, *), let session = box as? ModernSpeechStreamingSession {
            return await session.finishAndDrain(timeoutSeconds: timeoutSeconds)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    func resetOnlineStream() {
        lock.withLock {
            cancelExistingLocked()
        }
    }

    private func cancelExistingLocked() {
        if #available(macOS 26.0, iOS 26.0, *), let session = streamBox as? ModernSpeechStreamingSession {
            session.cancelNow()
        }
        streamBox = nil
        streamInitializing = false
        pendingSamples.removeAll()
        legacySamplesBuffer.removeAll()
        legacyConsumedSampleCursor = 0
        useLegacyStreaming = false
    }

    // MARK: - 离线切片与多说话人批量精转

    /// 对单段 16kHz 浮点音频切片执行端侧原生识别（自带远场预加重 + 前后 100ms 静音防吞字衬垫）
    func transcribeSlice(
        samples: [Float],
        sampleRate: Int = 16000,
        localeIdentifier: String = "zh-Hans",
        contextualStrings: [String] = []
    ) async -> String {
        await transcribeSliceOutput(samples: samples, sampleRate: sampleRate, localeIdentifier: localeIdentifier,
                                    contextualStrings: contextualStrings, sliceStart: 0).text
    }

    private func transcribeSliceOutput(
        samples: [Float], sampleRate: Int, localeIdentifier: String,
        contextualStrings: [String], sliceStart: Double
    ) async -> SpeechTranscriptionOutput {
        let duration = Double(samples.count) / Double(max(1, sampleRate))
        guard sampleRate > 0, duration >= 0.25 else { return .empty }

        let enhanced = FarFieldAudioEnhancer.prepareForASR(samples, isFarField: true, boostQuietSpeech: true)
        let padCount = max(1, sampleRate / 10)
        let padding = [Float](repeating: 0, count: padCount)
        let padded = padding + enhanced + padding

        do {
            var output = try await SpeechAnalyzerEngine.shared.transcribeDetailed(
                samples: padded,
                sampleRate: sampleRate,
                localeIdentifier: localeIdentifier,
                contextualStrings: contextualStrings
            )
            output.wordTiming = output.wordTiming?.placed(in: sliceStart...(sliceStart + duration),
                                                         leadingPadding: Double(padCount) / Double(sampleRate))
            return output
        } catch {
            AppLog.warn("[AppleSpeech] 离线切片识别异常 (\(String(format: "%.2f", duration))s): \(error.localizedDescription)")
            return .empty
        }
    }

    /// 对已完成声纹分割的片段数组逐段执行 Apple 原生离线识别，实时回传单段结果与进度
    func transcribeDiarizedSegments(
        allSamples: [Float],
        sampleRate: Int = 16000,
        segments: [(speakerId: String, startTime: Double, endTime: Double)],
        localeIdentifier: String = "zh-Hans",
        hotwords: String = "",
        onSegmentComplete: (@Sendable (_ speakerId: String, _ startTime: Double, _ endTime: Double, _ output: SpeechTranscriptionOutput, _ completed: Int, _ total: Int) async -> Void)? = nil
    ) async -> [(speakerId: String, startTime: Double, endTime: Double, text: String)] {
        guard !allSamples.isEmpty, !segments.isEmpty, sampleRate > 0 else { return [] }
        guard await requestAuthorizationIfNeeded() else { return [] }

        let contextual = Self.parseContextualStrings(from: hotwords)
        let totalSamples = allSamples.count
        let totalCount = segments.count
        var results: [(speakerId: String, startTime: Double, endTime: Double, text: String)] = []
        results.reserveCapacity(totalCount)

        for (index, seg) in segments.enumerated() {
            if Task.isCancelled { break }
            let sIdx = max(0, min(totalSamples, Int(seg.startTime * Double(sampleRate))))
            let eIdx = max(sIdx, min(totalSamples, Int(seg.endTime * Double(sampleRate))))
            guard eIdx - sIdx >= sampleRate / 4 else {
                await onSegmentComplete?(seg.speakerId, seg.startTime, seg.endTime, .empty, index + 1, totalCount)
                continue
            }

            let slice = Array(allSamples[sIdx..<eIdx])
            let output = await transcribeSliceOutput(
                samples: slice,
                sampleRate: sampleRate,
                localeIdentifier: localeIdentifier,
                contextualStrings: contextual,
                sliceStart: Double(sIdx) / Double(sampleRate)
            )
            if !output.text.isEmpty {
                results.append((seg.speakerId, seg.startTime, seg.endTime, output.text))
            }
            await onSegmentComplete?(seg.speakerId, seg.startTime, seg.endTime, output, index + 1, totalCount)
        }
        return results
    }
}
