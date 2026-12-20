import Foundation

/// 云端语音转写服务异常类型
enum CloudTranscriptionError: LocalizedError, Equatable {
    case missingAPIKey
    case invalidURL(String)
    case unsupportedAudioProtocol(String)
    case httpError(statusCode: Int, message: String)
    case decodingError(String)
    case networkError(String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "未配置该模型的 API-KEY，请在「系统配置」中输入"
        case .invalidURL(let url):
            return "无效的 API 端点地址: \(url)"
        case .unsupportedAudioProtocol(let p):
            return "暂不支持的音频转写协议: \(p)"
        case .httpError(let code, let msg):
            switch code {
            case 401:
                return "API-KEY 鉴权失败 (401)，请检查 Key 是否有效"
            case 403:
                return "访问被拒绝 (403)，请检查账号权限或配额"
            case 429:
                let detail = msg.trimmingCharacters(in: .whitespacesAndNewlines)
                return "请求频次超限 (429)\(detail.isEmpty ? "" : ": \(detail)")"
            default:
                return "云端接口错误 (状态码 \(code)): \(msg)"
            }
        case .decodingError(let detail):
            return "解析云端转写响应失败: \(detail)"
        case .networkError(let detail):
            return "网络请求异常: \(detail)"
        case .emptyResponse:
            return "云端模型未返回有效的转写文本"
        }
    }
}

/// 云端多模态大模型返回的带说话人角色的转写句子（支持重叠抢话多行化与时间戳）
struct CloudDiarizedSentence: Codable, Equatable {
    struct Word: Equatable {
        let text: String
        let start: Double?
        let end: Double?
    }

    private enum CodingKeys: String, CodingKey { case speaker, text, startTime, endTime }
    var speaker: String
    let text: String
    var startTime: Double?
    var endTime: Double?
    // Measured offsets in the audio request. Only provider-specific decoders populate these.
    var words: [Word]

    init(speaker: String = "?", text: String, startTime: Double? = nil, endTime: Double? = nil, words: [Word] = []) {
        let trimmed = speaker.trimmingCharacters(in: .whitespacesAndNewlines)
        self.speaker = trimmed.isEmpty ? "?" : trimmed
        self.text = text
        self.startTime = startTime
        self.endTime = endTime
        self.words = words
    }

    func wordTiming(for displayedText: String) -> TranscriptWordTiming? {
        guard !words.isEmpty else { return nil }
        var cursor = displayedText.startIndex
        var spans: [TranscriptWordTiming.Span] = []
        let formatting = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        for word in words {
            let spelling = word.text.trimmingCharacters(in: formatting)
            guard !spelling.isEmpty else { continue }
            guard let start = word.start, let end = word.end,
                  let match = displayedText.range(of: spelling, options: .caseInsensitive,
                                                   range: cursor..<displayedText.endIndex) else { return nil }
            spans.append(.init(range: NSRange(match, in: displayedText), start: start, end: end))
            cursor = match.upperBound
        }
        return TranscriptWordTiming(source: displayedText, text: displayedText, spans: spans)
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let speaker = (try? fields.decode(String.self, forKey: .speaker))
            ?? (try? fields.decode(Int.self, forKey: .speaker)).map { "Speaker_\($0)" }
        self.init(speaker: speaker ?? "?", text: try fields.decode(String.self, forKey: .text),
                  startTime: try fields.decodeIfPresent(Double.self, forKey: .startTime),
                  endTime: try fields.decodeIfPresent(Double.self, forKey: .endTime))
    }

    static func isAnonymousProviderID(_ label: String) -> Bool {
        label.range(of: #"^(?:[A-Z]|[0-9]+|(?i:speaker|spk|说话人|发言人)[ _:#-]*(?:[A-Za-z]|[Ss]?[0-9]+))$"#,
                    options: .regularExpression) != nil
    }

    /// Provider diarization IDs are valid only within one audio request.
    static func scopeAnonymousSpeakers(_ sentences: [Self]) -> [Self] {
        var groups: [String: String] = [:]
        return sentences.map { sentence in
            guard isAnonymousProviderID(sentence.speaker) else { return sentence }
            var scoped = sentence
            if let key = groups[sentence.speaker] {
                scoped.speaker = key
            } else {
                let token = withUnsafeBytes(of: UUID().uuid) { $0.map { String(format: "%03d", $0) }.joined() }
                scoped.speaker = "Speaker_" + token
                groups[sentence.speaker] = scoped.speaker
            }
            return scoped
        }
    }
}

/// 云端语音大模型转写服务
/// 支持多模态 Chat Completions（input_audio）与标准 OpenAI Audio Transcriptions 接口
/// 具备端到端多角色分离（Diarization）与抢话多文字流还原能力
actor CloudTranscriptionService {
    static let shared = CloudTranscriptionService()

    private var session: URLSession
    private let isCustomSession: Bool
    /// 429 初始重试延迟（秒），测试环境可设为小值以加速执行
    var retryDelay: Double = 2.0

    init(session: URLSession? = nil) {
        if let s = session {
            self.session = s
            self.isCustomSession = true
        } else {
            self.isCustomSession = false
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 180
            config.timeoutIntervalForResource = 300
            NetworkProxyManager.shared.applyProxy(
                to: config,
                proxyString: SettingsManager.shared.customProxyURL,
                isEnabled: SettingsManager.shared.isCustomProxyEnabled
            )
            self.session = URLSession(configuration: config)
        }
    }

    /// 热重载 URLSession 配置（如应用自定义代理变动）
    func reloadSession() {
        guard !isCustomSession else { return }
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 180
        config.timeoutIntervalForResource = 300
        NetworkProxyManager.shared.applyProxy(
            to: config,
            proxyString: SettingsManager.shared.customProxyURL,
            isEnabled: SettingsManager.shared.isCustomProxyEnabled
        )
        self.session = URLSession(configuration: config)
    }

    /// 设置重试延迟（主要供单元测试使用）
    func setRetryDelay(_ delay: Double) {
        self.retryDelay = delay
    }

    // MARK: - 公开转写方法

    /// 对 Float32 采样点切片进行云端语音识别
    /// - Parameters:
    ///   - samples: 16kHz Float32 PCM 采样点
    ///   - sampleRate: 采样率（默认 16000）
    ///   - hotwords: 热词或上下文提示
    ///   - model: 目标云端模型
    ///   - apiKey: API-KEY 凭证
    /// - Returns: 转写出的纯文本（包含标点）
    func transcribeSamples(
        samples: [Float],
        sampleRate: Int = 16000,
        hotwords: String = "",
        model: CloudModel,
        apiKey: String
    ) async throws -> String {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloudTranscriptionError.missingAPIKey
        }

        // 短于 0.2s 的微小片段直接忽略，避免向云端发送空包
        let duration = Double(samples.count) / Double(sampleRate)
        guard duration >= 0.2 else {
            return ""
        }

        let endpointType = model.audioEndpointType ?? .chatAudio
        switch endpointType {
        case .chatAudio:
            let base64Audio = WAVDataEncoder.encodeToBase64WAV(samples: samples, sampleRate: sampleRate)
            return try await sendChatAudioRequest(
                base64Audio: base64Audio,
                hotwords: hotwords,
                model: model,
                apiKey: apiKey
            )
        case .audioTranscriptions:
            let wavData = WAVDataEncoder.encodeToWAVData(samples: samples, sampleRate: sampleRate)
            return try await sendMultipartTranscriptionRequest(
                wavData: wavData,
                hotwords: hotwords,
                model: model,
                apiKey: apiKey
            ).text
        case .azureSpeech:
            let wav = WAVDataEncoder.encodeToWAVData(samples: samples, sampleRate: sampleRate)
            let result = try await sendAzureSpeech(
                audio: wav, model: model, apiKey: apiKey, hotwords: hotwords
            )
            return result.map(\.text).joined(separator: " ")
        case .geminiInteractions:
            let sentences = try await GeminiInteractionsService.shared.transcribeSamples(
                samples: samples,
                sampleRate: sampleRate,
                contextSpeakers: hotwords.isEmpty ? [] : [hotwords],
                apiKey: apiKey,
                session: session
            )
            return sentences.map(\.text).joined(separator: " ")
        case .dashscopeQwenASR:
            let weight = Int(round(SettingsManager.shared.hotwordsScore))
            let sentences = try await DashScopeQwenASRService.shared.transcribeSamples(
                samples: samples,
                sampleRate: sampleRate,
                hotwords: hotwords,
                hotwordWeight: max(1, min(5, weight)),
                endpoint: model.apiURL,
                modelName: model.modelName,
                bearerToken: apiKey,
                session: session
            )
            return sentences.map(\.text).joined(separator: "")
        }
    }

    /// 对本地音频文件进行云端转写
    func transcribeAudioFile(
        fileURL: URL,
        hotwords: String = "",
        model: CloudModel,
        apiKey: String
    ) async throws -> String {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloudTranscriptionError.missingAPIKey
        }

        let endpointType = model.audioEndpointType ?? .chatAudio
        if endpointType == .azureSpeech,
           !["wav", "mp3", "flac", "ogg", "opus"].contains(fileURL.pathExtension.lowercased()) {
            let samples = try await DiarizationService.shared.loadAudioSamples(fileURL)
            return try await transcribeSamples(samples: samples, hotwords: hotwords, model: model, apiKey: apiKey)
        }
        let audioData = try Data(contentsOf: fileURL, options: .mappedIfSafe)

        switch endpointType {
        case .azureSpeech:
            let result = try await sendAzureSpeech(
                audio: audioData, fileExtension: fileURL.pathExtension.lowercased(),
                model: model, apiKey: apiKey, hotwords: hotwords
            )
            return result.map(\.text).joined(separator: " ")
        case .chatAudio:
            let base64Audio = audioData.base64EncodedString()
            return try await sendChatAudioRequest(
                base64Audio: base64Audio,
                hotwords: hotwords,
                model: model,
                apiKey: apiKey
            )
        case .audioTranscriptions:
            return try await sendMultipartTranscriptionRequest(
                wavData: audioData,
                hotwords: hotwords,
                model: model,
                apiKey: apiKey
            ).text
        case .geminiInteractions:
            let sentences = try await GeminiInteractionsService.shared.transcribeAudioData(
                data: audioData,
                mimeType: fileURL.pathExtension.lowercased() == "mp3" ? "audio/mp3" : "audio/wav",
                displayName: fileURL.lastPathComponent,
                contextSpeakers: hotwords.isEmpty ? [] : [hotwords],
                apiKey: apiKey,
                session: session
            )
            return sentences.map(\.text).joined(separator: " ")
        case .dashscopeQwenASR:
            let ext = fileURL.pathExtension.lowercased()
            let format: String
            let mimeType: String
            switch ext {
            case "m4a", "mp4":
                format = "m4a"; mimeType = "audio/mp4"
            case "mp3":
                format = "mp3"; mimeType = "audio/mpeg"
            case "aac":
                format = "aac"; mimeType = "audio/aac"
            default:
                format = "wav"; mimeType = "audio/wav"
            }
            let payload = M4AAudioEncoder.EncodedAudioPayload(
                data: audioData,
                format: format,
                mimeType: mimeType,
                durationSeconds: 0
            )
            let sentences = try await DashScopeQwenASRService.shared.transcribeEncodedPayload(
                encoded: payload,
                hotwords: hotwords,
                endpoint: model.apiURL,
                modelName: model.modelName,
                bearerToken: apiKey,
                session: session
            )
            return sentences.map(\.text).joined(separator: "")
        }
    }

    /// 测试云端语音转写连通性（使用 1 秒静音包）
    func testAudioConnection(
        model: CloudModel,
        apiKey: String
    ) async -> (success: Bool, message: String) {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (false, "请先输入 API-KEY")
        }

        do {
            let testSamples = [Float](repeating: 0.0, count: 16000)
            _ = try await transcribeSamples(
                samples: testSamples,
                sampleRate: 16000,
                hotwords: "测试",
                model: model,
                apiKey: apiKey
            )
            return (true, "语音转写接口连通成功！")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    // MARK: - 离线长音频宏观分块转写与角色分离

    /// 离线长音频宏观分块转写与说话人分离管线
    /// - Parameters:
    ///   - samples: 16kHz 单声道 Float 采样数据
    ///   - sampleRate: 采样率 (通常为 16000)
    ///   - meetingId: 会议 ID
    ///   - contextSpeakers: 已知参会人/说话人名单
    ///   - model: 云端大模型配置
    ///   - apiKey: API Key
    ///   - windowDurationSeconds: 单个窗口最长时长（默认 45 秒）。窗口只在静音处切分，不会把一句话劈成两半
    ///   - pacingDelaySeconds: 请求间安全节流延迟（默认 1.0 秒，控制在 10 RPM 以内，防止突破 15 RPM 限制）
    ///   - onProgress: 进度回调 (progress, processedSeconds, totalSeconds)
    ///   - onSegmentsChunk: 批次生成段时的回调（用于实时推送到 UI）
    /// - Returns: 生成的所有 TranscriptSegment
    func transcribeOfflineAudio(
        samples: [Float],
        sampleRate: Int = 16000,
        meetingId: String,
        contextSpeakers: [String] = [],
        model: CloudModel,
        apiKey: String,
        speakerBoundaries: [SpeakerTurnBoundary] = [],
        windowDurationSeconds: Double = 45.0,
        pacingDelaySeconds: Double = 1.0,
        onProgress: (@Sendable (Double, Double, Double) async -> Void)? = nil,
        onSegmentsChunk: (@Sendable ([TranscriptSegment]) async -> Void)? = nil
    ) async throws -> [TranscriptSegment] {
        guard !samples.isEmpty && sampleRate > 0 else {
            return []
        }

        let totalDuration = Double(samples.count) / Double(sampleRate)

        var windows: [Range<Int>]
        if totalDuration <= 60 {
            windows = [samples.indices]
        } else {
            var cutOptions = SpeechSliceCutter.Options.cloudWindow
            cutOptions.maxDuration = max(5, windowDurationSeconds)
            windows = SpeechSliceCutter.slices(samples: samples, sampleRate: sampleRate, options: cutOptions)
        }
        if Self.requiresSpeakerPartition(for: model) {
            windows = SpeakerTurnBoundary.partition(windows, at: speakerBoundaries, sampleRate: sampleRate)
        }
        let totalWindows = windows.count
        AppLog.info("[CloudASR] Transcribing \(String(format: "%.1f", totalDuration))s in \(totalWindows) windows")

        var allSegments: [TranscriptSegment] = []

        for (windowIdx, window) in windows.enumerated() {
            try Task.checkCancellation()

            let windowSlice = AudioLevelNormalizer.normalizedForASRUsingSettings(Array(samples[window]))
            let windowStartSec = Double(window.lowerBound) / Double(sampleRate)
            let windowEndSec = Double(window.upperBound) / Double(sampleRate)

            AppLog.info("[CloudASR] Processing macro-window \(windowIdx + 1)/\(totalWindows) [\(String(format: "%.1f", windowStartSec))s - \(String(format: "%.1f", windowEndSec))s]...")

            var sentences = try await transcribeAndDiarizeSamples(
                samples: windowSlice,
                sampleRate: sampleRate,
                contextSpeakers: contextSpeakers,
                model: model,
                apiKey: apiKey
            )

            if sentences.isEmpty {
                if let fallbackText = try? await transcribeSamples(
                    samples: windowSlice,
                    sampleRate: sampleRate,
                    hotwords: "",
                    model: model,
                    apiKey: apiKey
                ), !fallbackText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    sentences = [CloudDiarizedSentence(text: fallbackText.trimmingCharacters(in: .whitespacesAndNewlines))]
                }
            }

            let windowSegments = buildSegmentsFromSentences(
                sentences: CloudDiarizedSentence.scopeAnonymousSpeakers(sentences),
                windowStartSec: windowStartSec,
                windowEndSec: windowEndSec,
                meetingId: meetingId
            )

            if !windowSegments.isEmpty {
                allSegments.append(contentsOf: windowSegments)
                await onSegmentsChunk?(windowSegments)
            }

            let progress = windowIdx == totalWindows - 1 ? 1.0 : min(1.0, windowEndSec / totalDuration)
            await onProgress?(progress, windowEndSec, totalDuration)

            // 安全节流：窗口之间等待 pacingDelaySeconds，控制请求速率
            if windowIdx < totalWindows - 1 && pacingDelaySeconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(pacingDelaySeconds * 1_000_000_000))
            }
        }

        return allSegments
    }

    /// These request formats generally return text or phrase times, so partition the upload first.
    static func requiresSpeakerPartition(for model: CloudModel) -> Bool {
        switch model.audioEndpointType ?? .chatAudio {
        case .chatAudio, .audioTranscriptions, .azureSpeech: return true
        case .dashscopeQwenASR, .geminiInteractions: return false
        }
    }

    /// 将大模型结构化解析出的句子数组映射为带有起止时间的 TranscriptSegment（优先保留原生毫秒级 startTime / endTime）
    func buildSegmentsFromSentences(
        sentences: [CloudDiarizedSentence],
        windowStartSec: Double,
        windowEndSec: Double,
        meetingId: String
    ) -> [TranscriptSegment] {
        let validSentences = sentences.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !validSentences.isEmpty else { return [] }

        // Keep each native interval, even when another sentence in this window has text only.
        func interval(_ item: CloudDiarizedSentence) -> ClosedRange<Double>? {
            guard let start = item.startTime, let end = item.endTime, start.isFinite, end.isFinite,
                  start >= 0, end > start else { return nil }
            let lower = windowStartSec + start
            let upper = min(windowEndSec, windowStartSec + end)
            return upper > lower ? lower...upper : nil
        }
        let bounds = validSentences.map(interval)
        var result: [TranscriptSegment] = []
        func append(_ i: Int, start: Double, end: Double) {
            let item = validSentences[i]
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            var segment = TranscriptSegment(
                id: "\(meetingId)_cloud_\(UUID().uuidString)_\(i)",
                startTime: start, endTime: end, text: text, speakerLabel: item.speaker, isFinal: true
            )
            if let timing = item.wordTiming(for: text), let first = timing.starts.first,
               let last = timing.starts.last, windowStartSec + first >= start - 0.001,
               windowStartSec + last + timing.lastDuration <= end + 0.001 {
                segment.tokenTimestamps = timing.starts.map { windowStartSec + $0 }
                segment.lastTokenDuration = timing.lastDuration
            }
            result.append(segment)
        }
        var i = 0
        while i < validSentences.count {
            if let range = bounds[i] {
                append(i, start: range.lowerBound, end: range.upperBound)
                i += 1
                continue
            }
            // Estimate row intervals only within the gap between timestamped rows.
            // These estimates carry no word timing evidence.
            let first = i
            while i < bounds.count, bounds[i] == nil { i += 1 }
            let nextRange = i < bounds.count ? bounds[i] : nil
            var lower = result.last?.endTime ?? windowStartSec
            var upper = nextRange?.lowerBound ?? windowEndSec
            if upper <= lower {
                // Overlapping diarized rows leave no gap. Keep the untimed words playable
                // inside the neighboring phrases without changing either measured interval.
                lower = result.last?.startTime ?? windowStartSec
                upper = max(result.last?.endTime ?? lower, nextRange?.upperBound ?? windowEndSec)
            }
            let totalChars = validSentences[first..<i].reduce(0) { $0 + $1.text.count }
            var cursor = lower
            var chars = 0
            for index in first..<i {
                chars += validSentences[index].text.count
                let next = lower + (upper - lower) * Double(chars) / Double(totalChars)
                append(index, start: cursor, end: next)
                cursor = next
            }
        }
        return result
    }

    // MARK: - 协议一：多模态 Chat Completions (input_audio)

    /// 带指数退避的通用 HTTP 执行方法（针对 HTTP 429 限流与网络超时等瞬态错误自动等待并重试最多 3 次）
    private func executeWithRetry(
        request: URLRequest,
        maxRetries: Int = 3,
        initialDelay: Double? = nil,
        redirectDelegate: URLSessionTaskDelegate? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        var currentDelay = initialDelay ?? retryDelay

        for attempt in 0...maxRetries {
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request, delegate: redirectDelegate)
            } catch {
                if Task.isCancelled { throw CancellationError() }

                // 判断是否为可重试的瞬态网络错误（如请求超时、连接中断、无法连接等）
                let isRetryable: Bool
                if let urlError = error as? URLError {
                    switch urlError.code {
                    case .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost, .dnsLookupFailed:
                        isRetryable = true
                    default:
                        isRetryable = false
                    }
                } else {
                    isRetryable = false
                }

                if isRetryable && attempt < maxRetries {
                    AppLog.warn("[CloudTranscription] Network transient error '\(error.localizedDescription)' (attempt \(attempt + 1)/\(maxRetries)). Waiting \(String(format: "%.1f", currentDelay))s before retrying...")
                    try? await Task.sleep(nanoseconds: UInt64(currentDelay * 1_000_000_000))
                    currentDelay *= 2.0
                    continue
                }

                throw CloudTranscriptionError.networkError(error.localizedDescription)
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                throw CloudTranscriptionError.networkError("未能获取有效的 HTTP 响应")
            }

            if (200...299).contains(httpResponse.statusCode) {
                return (data, httpResponse)
            }

            let errorMsg = String(data: data, encoding: .utf8) ?? "未知错误"

            // 如果是 429 且尚未达到最大重试次数，执行退避重试
            if httpResponse.statusCode == 429 && attempt < maxRetries {
                AppLog.warn("[CloudTranscription] HTTP 429 Rate Limit (attempt \(attempt + 1)/\(maxRetries)). Waiting \(String(format: "%.1f", currentDelay))s before retrying...")
                try? await Task.sleep(nanoseconds: UInt64(currentDelay * 1_000_000_000))
                currentDelay *= 2.0
                continue
            }

            throw CloudTranscriptionError.httpError(statusCode: httpResponse.statusCode, message: errorMsg)
        }

        throw CloudTranscriptionError.httpError(statusCode: 429, message: "请求频次超限，多次重试后仍然超限")
    }

    private func sendChatAudioRequest(
        base64Audio: String,
        hotwords: String,
        model: CloudModel,
        apiKey: String
    ) async throws -> String {
        guard let url = URL(string: model.apiURL) else {
            throw CloudTranscriptionError.invalidURL(model.apiURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 180

        if model.provider.lowercased().contains("openrouter") || model.apiURL.contains("openrouter.ai") {
            request.setValue("https://github.com/EastlakeStudio/AuraNote", forHTTPHeaderField: "HTTP-Referer")
            request.setValue("AuraNote", forHTTPHeaderField: "X-Title")
        }

        var systemPrompt = "你是一个高精度的语音识别引擎。请将用户输入的音频准确转写为文本，并补充合适的标点符号。请直接输出转写的文本内容，不要输出任何多余的解释、寒暄或代码块格式。"
        if !hotwords.isEmpty {
            systemPrompt += "\n可能出现的专业术语/专有名词：\(hotwords)"
        }

        let userPrompt = "请识别并转写这段音频的对话内容："

        let payload: [String: Any] = [
            "model": model.modelName,
            "messages": [
                [
                    "role": "system",
                    "content": systemPrompt
                ],
                [
                    "role": "user",
                    "content": [
                        [
                            "type": "text",
                            "text": userPrompt
                        ],
                        [
                            "type": "input_audio",
                            "input_audio": [
                                "data": base64Audio,
                                "format": "wav"
                            ]
                        ]
                    ]
                ]
            ],
            "temperature": 0.1
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

        let (data, _) = try await executeWithRetry(request: request)

        // 解析 Chat Completions 响应结构
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any],
              let content = message["content"] as? String else {
            // 有些模型音频无说话人时 content 可能为空字符串或 null，视为合法空转写
            return ""
        }

        return cleanTranscribedText(content)
    }

    // MARK: - 协议二：标准 OpenAI Audio Transcriptions (multipart/form-data)

    private func sendMultipartTranscriptionRequest(
        wavData: Data,
        hotwords: String,
        model: CloudModel,
        apiKey: String
    ) async throws -> (text: String, sentences: [CloudDiarizedSentence]) {
        guard let url = URL(string: model.apiURL) else {
            throw CloudTranscriptionError.invalidURL(model.apiURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 180

        let boundary = "Boundary-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()

        // 1. model 字段
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"model\"\r\n\r\n".data(using: .utf8)!)
        body.append("\(model.modelName)\r\n".data(using: .utf8)!)

        // 2. 热词字段：OpenAI gpt-transcribe 支持原生 keywords[]，其余模型使用 prompt
        if !hotwords.isEmpty {
            if model.modelName.lowercased().contains("gpt-transcribe") {
                let separators = CharacterSet(charactersIn: " ,，、;\n\t|")
                let kwList = hotwords.components(separatedBy: separators)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .prefix(100)
                for kw in kwList {
                    body.append("--\(boundary)\r\n".data(using: .utf8)!)
                    body.append("Content-Disposition: form-data; name=\"keywords[]\"\r\n\r\n".data(using: .utf8)!)
                    body.append("\(kw)\r\n".data(using: .utf8)!)
                }
            } else {
                body.append("--\(boundary)\r\n".data(using: .utf8)!)
                body.append("Content-Disposition: form-data; name=\"prompt\"\r\n\r\n".data(using: .utf8)!)
                body.append("\(hotwords)\r\n".data(using: .utf8)!)
            }
        }

        // 3. file 音频文件
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wavData)
        body.append("\r\n".data(using: .utf8)!)

        // 结束 boundary
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        request.httpBody = body

        let (data, _) = try await executeWithRetry(request: request)

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CloudTranscriptionError.decodingError("无法解析转写响应")
        }
        func words(in object: [String: Any]) -> [CloudDiarizedSentence.Word] {
            (object["words"] as? [[String: Any]] ?? []).compactMap { row in
                guard let word = row["word"] as? String else { return nil }
                return .init(text: word, start: row["start"] as? Double, end: row["end"] as? Double)
            }
        }
        let allWords = words(in: json)
        let segments = (json["segments"] as? [[String: Any]] ?? []).compactMap { row -> CloudDiarizedSentence? in
            guard let text = (row["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            let speaker = row["speaker"] as? String ?? (row["speaker"] as? Int).map { "Speaker_\($0)" }
            let start = row["start"] as? Double
            let end = row["end"] as? Double
            var segmentWords = words(in: row)
            if segmentWords.isEmpty, let start, let end {
                segmentWords = allWords.filter { word in
                    guard let from = word.start, let until = word.end else { return false }
                    return from >= start - 0.001 && until <= end + 0.001
                }
            }
            return CloudDiarizedSentence(speaker: speaker ?? "?", text: text,
                                         startTime: start, endTime: end, words: segmentWords)
        }
        guard json["text"] is String || !segments.isEmpty else {
            throw CloudTranscriptionError.decodingError("返回数据中未包含转写文本")
        }
        let text = cleanTranscribedText(json["text"] as? String ?? segments.map(\.text).joined(separator: " "))
        return (text, segments.isEmpty && !text.isEmpty
                ? [CloudDiarizedSentence(text: text, startTime: allWords.first?.start, endTime: allWords.last?.end, words: allWords)]
                : segments)
    }

    /// 清理大模型可能夹带的冗余标头或代码块包装
    private func cleanTranscribedText(_ text: String) -> String {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") && cleaned.hasSuffix("```") {
            let lines = cleaned.components(separatedBy: "\n")
            if lines.count >= 2 {
                cleaned = lines.dropFirst().dropLast().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return cleaned
    }

    // MARK: - 协议三：端到端多模态声纹分离与转写（支持多人抢话多轨还原）

    /// 对 Float32 采样点切片进行端到端多模态语音转写与说话人角色分离
    /// - Parameters:
    ///   - samples: 16kHz Float32 PCM 采样点
    ///   - sampleRate: 采样率（默认 16000）
    ///   - contextSpeakers: 已知参会人/说话人名单（用于引导大模型人名归纳）
    ///   - model: 目标云端模型（如 Gemini 3.5 Transcribe）
    ///   - apiKey: API-KEY 凭证
    /// - Returns: 结构化对话句子数组（若出现抢话或多人轮替，返回多条带各自角色的记录）
    func transcribeAndDiarizeSamples(
        samples: [Float],
        sampleRate: Int = 16000,
        contextSpeakers: [String] = [],
        model: CloudModel,
        apiKey: String
    ) async throws -> [CloudDiarizedSentence] {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloudTranscriptionError.missingAPIKey
        }

        let duration = Double(samples.count) / Double(sampleRate)
        guard duration >= 0.2 else {
            return []
        }

        switch model.audioEndpointType ?? .chatAudio {
        case .azureSpeech:
            let wav = WAVDataEncoder.encodeToWAVData(samples: samples, sampleRate: sampleRate)
            return try await sendAzureSpeech(
                audio: wav, model: model, apiKey: apiKey, hotwords: SettingsManager.shared.hotwords,
                contextSpeakers: contextSpeakers, diarize: true
            )
        case .dashscopeQwenASR:
            let weight = Int(round(SettingsManager.shared.hotwordsScore))
            return try await DashScopeQwenASRService.shared.transcribeSamples(
                samples: samples,
                sampleRate: sampleRate,
                hotwords: SettingsManager.shared.hotwords,
                contextSpeakers: contextSpeakers,
                hotwordWeight: max(1, min(5, weight)),
                endpoint: model.apiURL,
                modelName: model.modelName,
                bearerToken: apiKey,
                session: session
            )
        case .geminiInteractions:
            return try await GeminiInteractionsService.shared.transcribeSamples(
                samples: samples,
                sampleRate: sampleRate,
                contextSpeakers: contextSpeakers,
                apiKey: apiKey,
                session: session
            )
        case .audioTranscriptions:
            let wav = WAVDataEncoder.encodeToWAVData(samples: samples, sampleRate: sampleRate)
            return try await sendMultipartTranscriptionRequest(wavData: wav, hotwords: contextSpeakers.joined(separator: " "),
                                                               model: model, apiKey: apiKey).sentences
        case .chatAudio:
            let base64Audio = WAVDataEncoder.encodeToBase64WAV(samples: samples, sampleRate: sampleRate)
            return try await sendDiarizedChatAudioRequest(
                base64Audio: base64Audio,
                contextSpeakers: contextSpeakers,
                model: model,
                apiKey: apiKey
            )
        }
    }

    private func sendDiarizedChatAudioRequest(
        base64Audio: String,
        contextSpeakers: [String],
        model: CloudModel,
        apiKey: String
    ) async throws -> [CloudDiarizedSentence] {
        guard let url = URL(string: model.apiURL) else {
            throw CloudTranscriptionError.invalidURL(model.apiURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 180

        if model.provider.lowercased().contains("openrouter") || model.apiURL.contains("openrouter.ai") {
            request.setValue("https://github.com/EastlakeStudio/AuraNote", forHTTPHeaderField: "HTTP-Referer")
            request.setValue("AuraNote", forHTTPHeaderField: "X-Title")
        }

        var systemPrompt = """
        你是一个支持重叠抢话分离的高精度端到端多模态语音识别与说话人分离大模型。
        请仔细辨听输入音频中的每一位说话人。如果出现单人发言、多人快速轮流发言或重叠抢话，请准确区分说话人并分别转写其发言内容。

        必须严格以标准的 JSON 数组格式输出，不要输出任何 markdown 格式代码块（如 ```json），不要输出任何解释或前缀：
        [
          {"speaker": "说话人姓名或编号", "text": "说话人所说的完整内容，包含正确标点"}
        ]
        无法判断说话人时，speaker 填 ?。
        如果音频中完全没有有效人声（仅为杂音或静音），输出空数组 []。
        """

        if !contextSpeakers.isEmpty {
            systemPrompt += "\n已知参会人/说话人名单：[\(contextSpeakers.joined(separator: ", "))]，仅在音频明确给出身份时使用姓名；无法确认姓名时使用本段内的匿名编号，无法区分时使用 ?。"
        }


        let payload: [String: Any] = [
            "model": model.modelName,
            "messages": [
                [
                    "role": "system",
                    "content": systemPrompt
                ],
                [
                    "role": "user",
                    "content": [
                        [
                            "type": "text",
                            "text": "请以 JSON 格式输出当前音频中所有说话人的对话内容："
                        ],
                        [
                            "type": "input_audio",
                            "input_audio": [
                                "data": base64Audio,
                                "format": "wav"
                            ]
                        ]
                    ]
                ]
            ],
            "temperature": 0.1
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

        let (data, _) = try await executeWithRetry(request: request)

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any],
              let content = message["content"] as? String else {
            return []
        }

        return parseDiarizedSentences(content: content, contextSpeakers: contextSpeakers)
    }

    /// 解析大模型返回的内容为结构化对话句子（支持 JSON 数组与纯文本降级容错）
    func parseDiarizedSentences(content: String, contextSpeakers: [String] = []) -> [CloudDiarizedSentence] {
        var raw = content.trimmingCharacters(in: .whitespacesAndNewlines)
        // 剥离可能存在的 markdown 包裹
        if raw.hasPrefix("```") {
            let lines = raw.components(separatedBy: "\n")
            if lines.count >= 2 {
                let inner = lines.dropFirst().dropLast().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                raw = inner
            }
        }

        // 尝试从字符串中截取 [ 到 ] 的 JSON 部分
        if let startRange = raw.range(of: "["),
           let endRange = raw.range(of: "]", options: .backwards),
           startRange.lowerBound <= endRange.upperBound {
            let jsonSubstring = String(raw[startRange.lowerBound..<endRange.upperBound])
            if let jsonData = jsonSubstring.data(using: .utf8),
               let decoded = try? JSONDecoder().decode([CloudDiarizedSentence].self, from: jsonData) {
                return decoded.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }
        }

        // 容错降级：如果模型没有返回 JSON 而是返回了纯文本（如 "张三: 大家好"）
        if raw.isEmpty || raw == "[]" {
            return []
        }

        // 检查是否有按行区分说话人的模式（如 "张三: xxx\n李四: yyy"）
        let lines = raw.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return lines.map { line in
            if let colon = line.firstIndex(where: { $0 == "：" || $0 == ":" }) {
                let speaker = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                let text = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty, contextSpeakers.contains(speaker) ||
                    (!speaker.allSatisfy(\.isNumber) && CloudDiarizedSentence.isAnonymousProviderID(speaker)) {
                    return CloudDiarizedSentence(speaker: speaker, text: text)
                }
            }
            return CloudDiarizedSentence(text: line)
        }
    }
}

extension CloudTranscriptionService {
    // Azure Speech: https://learn.microsoft.com/azure/ai-services/speech-service/mai-transcribe
    nonisolated static func azureSpeechEndpoint(_ rawValue: String) -> URL? {
        let path = "/speechtotext/transcriptions:transcribe"
        let query = "api-version=2025-10-15"
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: value),
              parts.scheme?.lowercased() == "https", let host = parts.host?.lowercased(),
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.port == nil || parts.port == 443,
              parts.percentEncodedPath == "" || parts.percentEncodedPath == "/" || parts.percentEncodedPath == path,
              parts.percentEncodedQuery == nil || parts.percentEncodedQuery == query else { return nil }

        // Only the resource name or regional name may vary. Rebuild the URL from the validated host.
        let pattern = #"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.(?:cognitiveservices\.azure\.com|api\.cognitive\.microsoft\.com)$"#
        guard host.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return URL(string: "https://\(host)\(path)?\(query)")
    }

    private final class AzureSpeechRedirectDelegate: NSObject, URLSessionTaskDelegate {
        static let shared = AzureSpeechRedirectDelegate()

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            // A redirected upload would disclose the recording and Azure subscription key.
            completionHandler(nil)
        }
    }

    private struct AzureTranscript: Decodable {
        struct Phrase: Decodable {
            struct Word: Decodable {
                let text: String?
                let offsetMilliseconds: Double?
                let durationMilliseconds: Double?
            }
            let text: String
            let speaker: Int?
            let offsetMilliseconds: Double?
            let durationMilliseconds: Double?
            let words: [Word]?
        }
        let phrases: [Phrase]?
        let combinedPhrases: [Phrase]?
    }

    private func sendAzureSpeech(
        audio: Data, fileExtension: String = "wav", model: CloudModel, apiKey: String, hotwords: String,
        contextSpeakers: [String] = [], diarize: Bool = false
    ) async throws -> [CloudDiarizedSentence] {
        guard let url = Self.azureSpeechEndpoint(model.apiURL) else {
            throw CloudTranscriptionError.invalidURL(model.apiURL)
        }
        var definition: [String: Any] = [
            "enhancedMode": ["enabled": true, "model": model.modelName, "modelOptions": ["timestamps": "segment"]]
        ]
        if diarize { definition["diarization"] = ["enabled": true] }
        let terms = hotwords.components(separatedBy: CharacterSet(charactersIn: " ,，、;；\n\t|"))
        let phrases = (contextSpeakers + terms).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("Speaker_") }
        if !phrases.isEmpty { definition["phraseList"] = ["phrases": Array(phrases.prefix(10_000))] }

        let boundary = "Boundary-\(UUID().uuidString)"
        let mimeTypes = ["wav": "audio/wav", "mp3": "audio/mpeg", "flac": "audio/flac", "ogg": "audio/ogg", "opus": "audio/ogg"]
        guard let mimeType = mimeTypes[fileExtension] else {
            throw CloudTranscriptionError.unsupportedAudioProtocol(fileExtension)
        }
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"definition\"\r\nContent-Type: application/json\r\n\r\n".utf8)
        body.append(try JSONSerialization.data(withJSONObject: definition))
        body.append(Data("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"audio.\(fileExtension)\"\r\nContent-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(audio)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, _) = try await executeWithRetry(request: request, redirectDelegate: AzureSpeechRedirectDelegate.shared)

        let result = try JSONDecoder().decode(AzureTranscript.self, from: data)
        guard result.phrases != nil || result.combinedPhrases != nil else {
            throw CloudTranscriptionError.decodingError("Azure Speech 响应缺少转写结果")
        }
        // Silence produces empty arrays. For text-only calls prefer the service's combined transcript.
        let candidates = diarize ? (result.phrases ?? []) : (result.combinedPhrases ?? [])
        let fallback = diarize ? result.combinedPhrases : result.phrases
        let chosen = candidates.isEmpty ? (fallback ?? []) : candidates
        return chosen.compactMap { phrase in
            let text = phrase.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let start = phrase.offsetMilliseconds.map { $0 / 1000 }
            let end = start.flatMap { t in phrase.durationMilliseconds.map { t + $0 / 1000 } }
            let words = (phrase.words ?? []).compactMap { word -> CloudDiarizedSentence.Word? in
                guard let text = word.text else { return nil }
                let from = word.offsetMilliseconds.map { $0 / 1000 }
                let until = from.flatMap { t in word.durationMilliseconds.map { t + $0 / 1000 } }
                return .init(text: text, start: from, end: until)
            }
            return CloudDiarizedSentence(speaker: phrase.speaker.map { "Speaker_\($0)" } ?? "?",
                                         text: text, startTime: start, endTime: end, words: words)
        }
    }
}
