import Foundation

/// 海外及港澳台官方云端 MAI-Transcribe-2.5 托管转写结果
struct HostedMAITranscriptionResult: Equatable, Sendable {
    let sentences: [CloudDiarizedSentence]
    let chargedSeconds: Int
    let remainingSeconds: Int
    let accountScope: String
}

/// 供 `OfficialCloudTranscriptionService` 注入的 MAI 托管转写传输协议（便于单元测试 Mock）
protocol HostedMAITranscriptionTransport: Sendable {
    func transcribeSamples(
        samples: [Float],
        sampleRate: Int,
        languageCode: String?,
        hotwords: String,
        contextSpeakers: [String],
        clean: Bool
    ) async throws -> HostedMAITranscriptionResult
}

extension HostedMAITranscriptionTransport {
    func transcribeSamples(
        samples: [Float],
        sampleRate: Int = 16_000,
        languageCode: String? = nil,
        hotwords: String = "",
        contextSpeakers: [String] = [],
        clean: Bool = false
    ) async throws -> HostedMAITranscriptionResult {
        try await transcribeSamples(
            samples: samples,
            sampleRate: sampleRate,
            languageCode: languageCode,
            hotwords: hotwords,
            contextSpeakers: contextSpeakers,
            clean: clean
        )
    }
}

/// AuraNote 海外及港澳台官方云端 MAI-Transcribe-2.5 转写客户端
/// - 默认直连模式：向 `padap.cn/api/auranote/account/ephemeral/lease` 换取 OpenRouter 限时限额用完即焚子 Key，直连 `openrouter.ai` 转写（0 音频过网关），完成后调用 `/ephemeral/settle` 结算并销毁子 Key；失败自动上报 0 秒全额退回。
/// - 兼容回退模式（`useEphemeralDirect == false`）：保留旧 `/api/auranote/account/transcribe` 幂等中转协议以供单测兼容。
final class HostedMAITranscriptionClient: HostedMAITranscriptionTransport, @unchecked Sendable {
    static let shared = HostedMAITranscriptionClient()
    static let defaultModelName = "microsoft/mai-transcribe-2.5"
    static let transcribePath = "/api/auranote/account/transcribe"
    static let maxContextualPhrases = 200
    static let maxPhraseUTF16Length = 96

    private let gatewayClient: CloudQuotaGatewayClient
    private let retryDelays: [Duration]
    private let useEphemeralDirect: Bool

    init(
        gatewayClient: CloudQuotaGatewayClient = .shared,
        retryDelays: [Duration] = [.seconds(2), .seconds(4), .seconds(8)],
        useEphemeralDirect: Bool = true
    ) {
        self.gatewayClient = gatewayClient
        self.retryDelays = retryDelays
        self.useEphemeralDirect = useEphemeralDirect
    }

    // MARK: - 公开转写接口

    func transcribeSamples(
        samples: [Float],
        sampleRate: Int = 16_000,
        languageCode: String? = nil,
        hotwords: String = "",
        contextSpeakers: [String] = [],
        clean: Bool = false
    ) async throws -> HostedMAITranscriptionResult {
        guard sampleRate > 0, !samples.isEmpty else {
            throw CloudTranscriptionError.emptyResponse
        }
        if useEphemeralDirect {
            return try await transcribeViaEphemeralDirect(
                samples: samples,
                sampleRate: sampleRate,
                languageCode: languageCode,
                hotwords: hotwords,
                contextSpeakers: contextSpeakers,
                clean: clean
            )
        }
        return try await transcribeViaLegacyRelay(
            samples: samples,
            sampleRate: sampleRate,
            languageCode: languageCode,
            hotwords: hotwords,
            contextSpeakers: contextSpeakers,
            clean: clean
        )
    }

    private func transcribeViaEphemeralDirect(
        samples: [Float],
        sampleRate: Int,
        languageCode: String?,
        hotwords: String,
        contextSpeakers: [String],
        clean: Bool
    ) async throws -> HostedMAITranscriptionResult {
        let wavData = Self.encodeMono16kPCM16WAV(samples: samples, sampleRate: sampleRate)
        let phrases = Self.buildContextualPhrases(hotwords: hotwords, contextSpeakers: contextSpeakers)
        let normalizedLanguage = Self.normalizeLanguageCode(languageCode)
        let audioDuration = Double(samples.count) / Double(sampleRate)
        let expectedSeconds = max(1, (samples.count + sampleRate - 1) / sampleRate)

        let ticket = try await gatewayClient.leaseEphemeralToken(
            provider: .openrouter,
            purpose: .transcribe,
            durationSeconds: expectedSeconds
        )

        let session = gatewayClient.makeRequestSession(requestTimeout: 120, resourceTimeout: 180)
        do {
            let sentences = try await DirectEphemeralProviderClient.transcribeOpenRouterMAI(
                wavData: wavData,
                ticket: ticket,
                languageCode: normalizedLanguage,
                contextualPhrases: phrases,
                clean: clean,
                fallbackDuration: audioDuration,
                session: session
            )
            let settled = try? await gatewayClient.settleEphemeralLease(
                leaseId: ticket.leaseId,
                actualUsedSeconds: expectedSeconds,
                clipCount: 1,
                expectedAccountScope: ticket.accountScope
            )
            return HostedMAITranscriptionResult(
                sentences: sentences,
                chargedSeconds: settled?.chargedSeconds ?? expectedSeconds,
                remainingSeconds: settled?.remainingSeconds ?? ticket.remainingSeconds,
                accountScope: ticket.accountScope
            )
        } catch {
            let refundTask = Task {
                try? await gatewayClient.settleEphemeralLease(
                    leaseId: ticket.leaseId,
                    actualUsedSeconds: 0,
                    clipCount: 0,
                    expectedAccountScope: ticket.accountScope
                )
            }
            _ = await refundTask.value
            throw error
        }
    }

    private func transcribeViaLegacyRelay(
        samples: [Float],
        sampleRate: Int,
        languageCode: String?,
        hotwords: String,
        contextSpeakers: [String],
        clean: Bool
    ) async throws -> HostedMAITranscriptionResult {
        let proof = try await gatewayClient.currentProof()
        #if DEBUG
        guard proof.environment != .xcode else {
            throw CloudQuotaError.serviceUnconfigured("Xcode 本地模拟购买仅供测试收银台。真实云端转写可使用自带密钥 BYOK。")
        }
        #endif

        let wavData = Self.encodeMono16kPCM16WAV(samples: samples, sampleRate: sampleRate)
        let phrases = Self.buildContextualPhrases(hotwords: hotwords, contextSpeakers: contextSpeakers)
        let normalizedLanguage = Self.normalizeLanguageCode(languageCode)
        let requestID = UUID().uuidString.lowercased()
        let audioDuration = Double(samples.count) / Double(sampleRate)

        let request = try buildRequest(
            wavData: wavData,
            language: normalizedLanguage,
            contextualPhrases: phrases,
            clean: clean,
            proof: proof,
            requestID: requestID
        )

        let payload = try await sendWithIdempotentReplay(request)
        let sentences = Self.parseSentences(from: payload, fallbackDuration: audioDuration)
        return HostedMAITranscriptionResult(
            sentences: sentences,
            chargedSeconds: payload.chargedSeconds,
            remainingSeconds: payload.remainingSeconds,
            accountScope: proof.scope
        )
    }

    // MARK: - 请求构造与幂等重试

    private func buildRequest(
        wavData: Data,
        language: String?,
        contextualPhrases: [String],
        clean: Bool,
        proof: AuraNoteAccountProof,
        requestID: String
    ) throws -> URLRequest {
        guard let url = URL(string: gatewayClient.baseURLString + Self.transcribePath) else {
            throw CloudQuotaError.networkError("无效的网关地址")
        }
        let body = TranscriptionRequestBody(
            audio: .init(data: wavData.base64EncodedString(), format: "wav"),
            language: language,
            contextualPhrases: contextualPhrases,
            clean: clean
        )
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(gatewayClient.appId, forHTTPHeaderField: "X-App-Id")
        req.setValue(gatewayClient.appVersionHeader, forHTTPHeaderField: "X-App-Version")
        req.setValue(proof.signedTransaction, forHTTPHeaderField: "X-App-Transaction-JWS")
        req.setValue(requestID, forHTTPHeaderField: "X-Idempotency-Key")
        if let optionalKey = Bundle.main.object(forInfoDictionaryKey: "AuraNoteGatewayAPIKey") as? String,
           !optionalKey.isEmpty {
            req.setValue(optionalKey, forHTTPHeaderField: "X-Api-Key")
        }
        req.httpBody = try JSONEncoder().encode(body)
        return req
    }

    private func sendWithIdempotentReplay(_ request: URLRequest) async throws -> TranscriptionResponseBody {
        for delay in retryDelays {
            try Task.checkCancellation()
            do {
                return try await performOnce(request)
            } catch where Self.canReplay(error) && !Task.isCancelled {
                if delay > .zero {
                    try await Task.sleep(for: delay)
                }
            }
        }
        try Task.checkCancellation()
        return try await performOnce(request)
    }

    private func performOnce(_ request: URLRequest) async throws -> TranscriptionResponseBody {
        let session = gatewayClient.makeRequestSession(requestTimeout: 120, resourceTimeout: 180)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let err as URLError {
            throw err
        } catch let err as CloudQuotaError {
            throw err
        } catch {
            throw CloudQuotaError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw CloudQuotaError.networkError("未获得 HTTP 响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw parseHTTPError(data: data, statusCode: http.statusCode)
        }
        do {
            return try JSONDecoder().decode(TranscriptionResponseBody.self, from: data)
        } catch {
            throw CloudQuotaError.networkError("MAI 云端转写响应解析失败")
        }
    }

    static func canReplay(_ error: Error) -> Bool {
        switch error {
        case CloudQuotaError.gatewayHTTP(let status, let code, _):
            return code == "TRANSCRIPTION_IN_PROGRESS"
                || code == "TRANSCRIPTION_SETTLEMENT_PENDING"
                || code == "ACCOUNT_UNAVAILABLE"
                || (code == "HTTP_\(status)" && (500...599).contains(status))
        case let err as URLError:
            return err.code == .timedOut || err.code == .networkConnectionLost
        default:
            return false
        }
    }

    private func parseHTTPError(data: Data, statusCode: Int) -> CloudQuotaError {
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let code = (json["code"] as? String) ?? "HTTP_\(statusCode)"
        let rawMessage = (json["error"] as? String) ?? "云端转写请求失败"

        if statusCode == 401
            || code == "APPLE_ACCOUNT_REQUIRED"
            || code == "APPLE_ACCOUNT_INVALID"
            || code == "APPLE_ACCOUNT_UNAVAILABLE"
            || code.hasPrefix("APP_JWS_") {
            return .invalidAccount
        }
        if statusCode == 402 || code == "QUOTA_EXCEEDED" {
            let rem = (json["remainingSeconds"] as? Int) ?? 0
            let req = (json["requiredSeconds"] as? Int) ?? 1
            return .quotaExceeded(remainingSeconds: rem, requiredSeconds: req)
        }
        if code == "MAI_UNCONFIGURED" || code == "MAI_PROVIDER_CREDITS" {
            return .serviceUnconfigured(rawMessage)
        }
        return .gatewayHTTP(statusCode: statusCode, code: code, message: rawMessage)
    }

    // MARK: - 音频编码与参数标准化

    /// 编码为 16kHz 单声道 16-bit PCM WAV（严格匹配网关 44 字节标准头校验）
    static func encodeMono16kPCM16WAV(samples: [Float], sampleRate: Int) -> Data {
        let mono16k = resampleTo16k(samples: samples, sampleRate: sampleRate)
        let dataBytes = mono16k.count * 2
        var wav = Data(capacity: 44 + dataBytes)
        wav.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendLE(UInt32(36 + dataBytes), to: &wav)
        wav.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        wav.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendLE(UInt32(16), to: &wav)                   // PCM fmt chunk size
        appendLE(UInt16(1), to: &wav)                    // PCM format
        appendLE(UInt16(1), to: &wav)                    // mono
        appendLE(UInt32(16_000), to: &wav)               // sample rate
        appendLE(UInt32(32_000), to: &wav)               // byte rate = 16000 * 1 * 2
        appendLE(UInt16(2), to: &wav)                    // block align
        appendLE(UInt16(16), to: &wav)                   // bits per sample
        wav.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendLE(UInt32(dataBytes), to: &wav)

        for sample in mono16k {
            let clamped = max(-1.0, min(1.0, sample))
            let scaled = clamped >= 1.0 ? Int16.max : Int16(clamped * 32767.0)
            var le = scaled.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        return wav
    }

    private static func resampleTo16k(samples: [Float], sampleRate: Int) -> [Float] {
        guard sampleRate != 16_000, sampleRate > 0, !samples.isEmpty else { return samples }
        let ratio = Double(sampleRate) / 16_000.0
        let targetCount = max(1, Int((Double(samples.count) / ratio).rounded()))
        var output = [Float](repeating: 0, count: targetCount)
        let lastIndex = samples.count - 1
        for idx in 0..<targetCount {
            let srcPos = Double(idx) * ratio
            let lo = min(lastIndex, Int(srcPos))
            let hi = min(lastIndex, lo + 1)
            let frac = Float(srcPos - Double(lo))
            output[idx] = samples[lo] * (1 - frac) + samples[hi] * frac
        }
        return output
    }

    private static func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    /// 清洗热词与参会人名单（去重、上限 200 条、UTF-16 长度 <= 96，匹配网关限制）
    static func buildContextualPhrases(hotwords: String, contextSpeakers: [String]) -> [String] {
        let separators = CharacterSet(charactersIn: ",，、;\n\t|")
        var rawCandidates: [String] = contextSpeakers
        rawCandidates.append(contentsOf: hotwords.components(separatedBy: separators))

        var seen = Set<String>()
        var result: [String] = []
        for raw in rawCandidates {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.utf16.count <= maxPhraseUTF16Length else { continue }
            if seen.insert(trimmed).inserted {
                result.append(trimmed)
                if result.count >= maxContextualPhrases { break }
            }
        }
        return result
    }

    /// 提取两位小写 ISO 639-1 语言码（如 "en-US" -> "en", "zh-Hans" -> "zh"）
    static func normalizeLanguageCode(_ localeIdentifier: String?) -> String? {
        guard let raw = localeIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let prefix = raw.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)?.lowercased() ?? ""
        guard prefix.count == 2, prefix.utf8.allSatisfy({ (97...122).contains($0) }) else {
            return nil
        }
        return prefix
    }

    // MARK: - 响应解析

    private static func parseSentences(
        from response: TranscriptionResponseBody,
        fallbackDuration: Double
    ) -> [CloudDiarizedSentence] {
        let topWords = response.words.map {
            CloudDiarizedSentence.Word(text: $0.text, start: $0.start, end: $0.end)
        }

        if !response.segments.isEmpty {
            let parsed: [CloudDiarizedSentence] = response.segments.compactMap { seg in
                let trimmed = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                let segWords: [CloudDiarizedSentence.Word]
                if !seg.words.isEmpty {
                    segWords = seg.words.map { .init(text: $0.text, start: $0.start, end: $0.end) }
                } else {
                    segWords = topWords.filter { word in
                        guard let start = word.start, let end = word.end else { return false }
                        return start >= seg.start - 0.05 && end <= seg.end + 0.05
                    }
                }
                return CloudDiarizedSentence(
                    speaker: seg.speaker ?? "?",
                    text: trimmed,
                    startTime: seg.start,
                    endTime: max(seg.start, seg.end),
                    words: segWords
                )
            }
            if !parsed.isEmpty {
                return CloudDiarizedSentence.scopeAnonymousSpeakers(parsed)
            }
        }

        let trimmedText = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else { return [] }
        let start = topWords.compactMap(\.start).min() ?? 0.0
        let end = max(start, topWords.compactMap(\.end).max() ?? fallbackDuration)
        return [
            CloudDiarizedSentence(
                speaker: "?",
                text: trimmedText,
                startTime: start,
                endTime: end,
                words: topWords
            ),
        ]
    }

    // MARK: - Wire Models

    static func parseSentences(fromJSONData data: Data, fallbackDuration: Double) throws -> [CloudDiarizedSentence] {
        guard let payload = try? JSONDecoder().decode(TranscriptionResponseBody.self, from: data) else {
            throw CloudTranscriptionError.emptyResponse
        }
        return parseSentences(from: payload, fallbackDuration: fallbackDuration)
    }

    private struct TranscriptionRequestBody: Encodable {
        struct AudioPayload: Encodable {
            let data: String
            let format: String
        }

        let audio: AudioPayload
        let language: String?
        let contextualPhrases: [String]
        let clean: Bool
    }

    private struct TranscriptionResponseBody: Decodable {
        struct TimedItem: Decodable {
            let start: Double
            let end: Double
            let text: String
            let speaker: String?
            let words: [TimedItem]

            private enum CodingKeys: String, CodingKey {
                case start, end, text, word, speaker, words
                case speakerLabel = "speaker_label"
            }

            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                start = try values.decode(Double.self, forKey: .start)
                end = try values.decode(Double.self, forKey: .end)
                text = try values.decodeIfPresent(String.self, forKey: .text)
                    ?? values.decode(String.self, forKey: .word)
                words = (try? values.decodeIfPresent([TimedItem].self, forKey: .words)) ?? []
                let label = (try? values.decodeIfPresent(String.self, forKey: .speakerLabel))?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let label, !label.isEmpty {
                    speaker = label
                } else if let number = try? values.decode(Int.self, forKey: .speaker), number >= 0 {
                    speaker = "Speaker_\(number)"
                } else if let rawSpeaker = (try? values.decode(String.self, forKey: .speaker))?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !rawSpeaker.isEmpty {
                    speaker = rawSpeaker
                } else {
                    speaker = nil
                }
            }
        }

        let text: String
        let segments: [TimedItem]
        let words: [TimedItem]
        let chargedSeconds: Int
        let remainingSeconds: Int

        private enum CodingKeys: String, CodingKey {
            case text, segments, words, chargedSeconds, remainingSeconds
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            text = (try? values.decodeIfPresent(String.self, forKey: .text)) ?? ""
            segments = (try? values.decodeIfPresent([TimedItem].self, forKey: .segments)) ?? []
            words = (try? values.decodeIfPresent([TimedItem].self, forKey: .words)) ?? []
            chargedSeconds = (try? values.decodeIfPresent(Int.self, forKey: .chargedSeconds)) ?? 0
            remainingSeconds = (try? values.decodeIfPresent(Int.self, forKey: .remainingSeconds)) ?? 0
        }
    }
}
