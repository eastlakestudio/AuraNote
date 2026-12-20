import Foundation

/// 短期临时凭证客户端直连执行器（国内直连 `dashscope.aliyuncs.com`，海外直连 `openrouter.ai`，0 音频/文本过网关）
enum DirectEphemeralProviderClient {
    private static let dashScopeHost = "dashscope.aliyuncs.com"
    private static let openRouterHost = "openrouter.ai"

    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            // 严禁任何跨站重定向，防止短期临时凭证泄漏到非白名单主机
            completionHandler(nil)
        }
    }

    /// 校验租约下发的直连地址必须严格匹配对应云厂商的 HTTPS 官方域名
    static func validatedDirectURL(for ticket: EphemeralLeaseTicket) throws -> URL {
        guard let url = URL(string: ticket.endpoint),
              url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              let host = url.host?.lowercased() else {
            throw CloudTranscriptionError.invalidURL(ticket.endpoint)
        }
        let expectedHost = ticket.provider == .qwen ? dashScopeHost : openRouterHost
        guard host == expectedHost else {
            throw CloudTranscriptionError.invalidURL(ticket.endpoint)
        }
        return url
    }

    // MARK: - 1. 海外 OpenRouter MAI-Transcribe-2.5 直连音频转写

    static func transcribeOpenRouterMAI(
        wavData: Data,
        ticket: EphemeralLeaseTicket,
        languageCode: String?,
        contextualPhrases: [String],
        clean: Bool,
        fallbackDuration: Double,
        session: URLSession
    ) async throws -> [CloudDiarizedSentence] {
        try Task.checkCancellation()
        guard ticket.provider == .openrouter else {
            throw CloudTranscriptionError.invalidURL(ticket.endpoint)
        }
        let endpointURL = try validatedDirectURL(for: ticket)
        let token = ticket.ephemeralToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw CloudTranscriptionError.missingAPIKey }

        var request = URLRequest(url: endpointURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://padap.cn/auranote/", forHTTPHeaderField: "HTTP-Referer")
        request.setValue("AuraNote", forHTTPHeaderField: "X-Title")
        request.httpBody = try buildOpenRouterMAIBody(
            wavData: wavData,
            model: ticket.model,
            languageCode: languageCode,
            contextualPhrases: contextualPhrases,
            clean: clean
        )

        let (data, response) = try await session.data(for: request, delegate: NoRedirectDelegate())
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw CloudTranscriptionError.networkError("OpenRouter 语音接口无 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let detail = redactedErrorSnippet(from: data)
            throw CloudTranscriptionError.httpError(statusCode: http.statusCode, message: detail)
        }
        return try parseOpenRouterMAIResponse(data: data, fallbackDuration: fallbackDuration)
    }

    static func buildOpenRouterMAIBody(
        wavData: Data,
        model: String,
        languageCode: String?,
        contextualPhrases: [String],
        clean: Bool
    ) throws -> Data {
        var azure: [String: Any] = [
            "diarization": ["enabled": true],
            "enhancedMode": [
                "modelOptions": ["transcribeStyle": clean ? "clean" : "verbatim"],
            ],
        ]
        if !contextualPhrases.isEmpty {
            azure["phraseList"] = ["phrases": contextualPhrases]
        }
        var payload: [String: Any] = [
            "model": model.isEmpty ? HostedMAITranscriptionClient.defaultModelName : model,
            "input_audio": [
                "data": wavData.base64EncodedString(),
                "format": "wav",
            ],
            "response_format": "verbose_json",
            "timestamp_granularities": ["word"],
            "provider": ["options": ["azure": azure]],
        ]
        if let languageCode, !languageCode.isEmpty {
            payload["language"] = languageCode
        }
        return try JSONSerialization.data(withJSONObject: payload)
    }

    static func parseOpenRouterMAIResponse(
        data: Data,
        fallbackDuration: Double
    ) throws -> [CloudDiarizedSentence] {
        try HostedMAITranscriptionClient.parseSentences(fromJSONData: data, fallbackDuration: fallbackDuration)
    }

    // MARK: - 2. 会议 AI 纪要直连生成（国内百炼千问 / 海外 OpenRouter）

    static func generateSummary(
        ticket: EphemeralLeaseTicket,
        systemPrompt: String,
        userPrompt: String,
        maxTokens: Int = 4096,
        session: URLSession
    ) async throws -> String {
        try Task.checkCancellation()
        let endpointURL = try validatedDirectURL(for: ticket)
        let token = ticket.ephemeralToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw CloudLLMError.emptyAPIKey }

        var request = URLRequest(url: endpointURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if ticket.provider == .openrouter {
            request.setValue("https://padap.cn/auranote/", forHTTPHeaderField: "HTTP-Referer")
            request.setValue("AuraNote", forHTTPHeaderField: "X-Title")
        }

        request.httpBody = try buildSummaryRequestBody(
            provider: ticket.provider,
            model: ticket.model,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            maxTokens: maxTokens
        )

        let (data, response) = try await session.data(for: request, delegate: NoRedirectDelegate())
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw CloudLLMError.networkError("云端纪要接口无 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let detail = redactedErrorSnippet(from: data)
            if http.statusCode == 401 {
                throw CloudLLMError.unauthorized(detail)
            } else if http.statusCode == 429 {
                throw CloudLLMError.rateLimited(detail)
            }
            throw CloudLLMError.serverError(http.statusCode, detail)
        }

        return try parseSummaryResponse(data: data)
    }

    static func buildSummaryRequestBody(
        provider: EphemeralLeaseProvider,
        model: String,
        systemPrompt: String,
        userPrompt: String,
        maxTokens: Int = 4096
    ) throws -> Data {
        var payload: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPrompt],
            ],
            "max_tokens": maxTokens,
            "temperature": 0.3,
            "stream": false,
        ]
        let lowerModel = model.lowercased()
        if provider == .qwen {
            if lowerModel.hasPrefix("qwen") || lowerModel.hasPrefix("deepseek") {
                payload["enable_thinking"] = false
            }
        } else if provider == .openrouter {
            if lowerModel.hasPrefix("deepseek/") || lowerModel.hasPrefix("qwen/") {
                payload["reasoning"] = ["enabled": false]
            }
        }
        return try JSONSerialization.data(withJSONObject: payload)
    }

    static func parseSummaryResponse(data: Data) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else {
            throw CloudLLMError.parseError("无法解析云端纪要响应")
        }
        if let text = message["content"] as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let parts = message["content"] as? [[String: Any]] {
            let combined = parts.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            if !combined.isEmpty { return combined }
        }
        throw CloudLLMError.emptyResponse
    }

    /// 脱敏提取上游错误摘要，严禁泄露 Bearer / sk- / st-lt- 等临时凭据
    static func redactedErrorSnippet(from data: Data, maxLength: Int = 240) -> String {
        var extracted = ""
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = root["error"] as? [String: Any] {
                let code = err["code"].map { "\($0)" } ?? ""
                let msg = (err["message"] as? String) ?? ""
                let meta = (err["metadata"] as? [String: Any])?["raw"] as? String ?? ""
                extracted = [code, msg, meta].filter { !$0.isEmpty }.joined(separator: " | ")
            } else if let errStr = root["error"] as? String {
                extracted = errStr
            } else if let msg = root["message"] as? String {
                extracted = msg
            }
        }
        if extracted.isEmpty {
            extracted = String(data: data.prefix(maxLength * 2), encoding: .utf8) ?? ""
        }
        let compact = extracted
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !compact.isEmpty else { return "<empty>" }
        let sanitized = compact
            .replacingOccurrences(of: #"Bearer\s+[A-Za-z0-9._\-]+"#, with: "Bearer [REDACTED]", options: .regularExpression)
            .replacingOccurrences(of: #"(sk-[A-Za-z0-9_\-]{8,}|st-lt-[A-Za-z0-9_\-]{8,})"#, with: "[REDACTED]", options: .regularExpression)
        if sanitized.count > maxLength {
            return String(sanitized.prefix(maxLength)) + "…"
        }
        return sanitized
    }
}
