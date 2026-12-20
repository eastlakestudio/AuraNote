import Foundation

/// 阿里云百炼 `qwen-audio-3.1-asr-flash` 原生多模态语音识别服务
/// - 端点：`POST https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation`
/// - 核心特性：
///   1. 支持 `parameters.vocabulary` 热词权重字典（如 `{"傅里叶": 4}`），显著提升人名与行业专有名词识别率；
///   2. 原生解析 `output.output.sentence[].words[]` 毫秒级字词时间戳，按自然句末标点或停顿切分为精准起止时间的段落；
///   3. 凭证同构：既可使用 `padap.cn` 签发的 `st-lt-v1...` 短期临时凭证（官方消耗包模式），也可直接使用用户自备 `sk-...` Key（BYOK 免费模式）。
final class DashScopeQwenASRService: @unchecked Sendable {
    static let shared = DashScopeQwenASRService()

    static let defaultEndpoint = "https://dashscope.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation"
    static let defaultModelName = "qwen-audio-3.1-asr-flash"

    /// 单块最大时长建议 <= 240 秒（百炼单次内联上限为 300 秒）
    static let recommendedWindowSeconds: Double = 90.0

    init() {}

    // MARK: - 公开转写接口

    /// 对 16kHz Float32 采样点执行阿里云百炼 Qwen-Audio 3.1 转写并输出带毫秒级时间戳的句子
    func transcribeSamples(
        samples: [Float],
        sampleRate: Int = 16000,
        hotwords: String = "",
        contextSpeakers: [String] = [],
        hotwordWeight: Int = 4,
        endpoint: String = DashScopeQwenASRService.defaultEndpoint,
        modelName: String = DashScopeQwenASRService.defaultModelName,
        bearerToken: String,
        session: URLSession
    ) async throws -> [CloudDiarizedSentence] {
        let trimmedToken = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw CloudTranscriptionError.missingAPIKey
        }

        let duration = sampleRate > 0 ? Double(samples.count) / Double(sampleRate) : 0.0
        guard duration >= 0.2 else { return [] }

        let encoded = M4AAudioEncoder.encode(samples: samples, sampleRate: sampleRate)
        return try await transcribeEncodedPayload(
            encoded: encoded,
            sampleRate: sampleRate,
            hotwords: hotwords,
            contextSpeakers: contextSpeakers,
            hotwordWeight: hotwordWeight,
            endpoint: endpoint,
            modelName: modelName,
            bearerToken: trimmedToken,
            session: session
        )
    }

    /// 对已编码的音频二进制执行百炼转写
    func transcribeEncodedPayload(
        encoded: M4AAudioEncoder.EncodedAudioPayload,
        sampleRate: Int = 16000,
        hotwords: String = "",
        contextSpeakers: [String] = [],
        hotwordWeight: Int = 4,
        endpoint: String = DashScopeQwenASRService.defaultEndpoint,
        modelName: String = DashScopeQwenASRService.defaultModelName,
        bearerToken: String,
        session: URLSession
    ) async throws -> [CloudDiarizedSentence] {
        guard let url = URL(string: endpoint) else {
            throw CloudTranscriptionError.invalidURL(endpoint)
        }

        let vocabulary = Self.buildVocabulary(
            hotwords: hotwords,
            contextSpeakers: contextSpeakers,
            weight: hotwordWeight
        )
        let bodyData = try Self.buildRequestBody(
            dataURI: encoded.dataURI,
            format: encoded.format,
            sampleRate: sampleRate,
            modelName: modelName.isEmpty ? Self.defaultModelName : modelName,
            vocabulary: vocabulary
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        request.setValue("disable", forHTTPHeaderField: "X-DashScope-SSE")
        request.timeoutInterval = 180
        request.httpBody = bodyData

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CloudTranscriptionError.networkError("百炼语音接口无 HTTP 响应")
        }

        guard (200...299).contains(http.statusCode) else {
            let errText = Self.extractDashScopeErrorMessage(from: data)
            throw CloudTranscriptionError.httpError(statusCode: http.statusCode, message: errText)
        }

        return Self.parseResponse(data: data)
    }

    // MARK: - 请求载荷与热词字典构建

    /// 将空格/逗号分隔的热词与参会人姓名组装为百炼 `vocabulary` 权重字典（上限 100 词，权重 1~5）
    static func buildVocabulary(
        hotwords: String,
        contextSpeakers: [String] = [],
        weight: Int = 4,
        maxEntries: Int = 100
    ) -> [String: Int] {
        let clampedWeight = max(1, min(5, weight))
        let separators = CharacterSet(charactersIn: " ,，、;\n\t|")
        var candidates: [String] = []
        candidates.append(contentsOf: contextSpeakers)
        candidates.append(contentsOf: hotwords.components(separatedBy: separators))

        var vocab: [String: Int] = [:]
        for raw in candidates {
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            // 过滤单字标点与超长异常词条（百炼热词要求非空且简洁）
            guard cleaned.count >= 2 && cleaned.count <= 24 else { continue }
            guard !cleaned.hasPrefix("Speaker_") else { continue }
            if vocab[cleaned] == nil {
                vocab[cleaned] = clampedWeight
                if vocab.count >= maxEntries { break }
            }
        }
        return vocab
    }

    static func buildRequestBody(
        dataURI: String,
        format: String,
        sampleRate: Int = 16000,
        modelName: String = DashScopeQwenASRService.defaultModelName,
        vocabulary: [String: Int] = [:]
    ) throws -> Data {
        var parameters: [String: Any] = [
            "format": format,
            "sample_rate": sampleRate,
        ]
        if !vocabulary.isEmpty {
            parameters["vocabulary"] = vocabulary
        }

        let payload: [String: Any] = [
            "model": modelName,
            "input": [
                "messages": [
                    [
                        "role": "user",
                        "content": [
                            [
                                "type": "input_audio",
                                "input_audio": [
                                    "data": dataURI,
                                ],
                            ],
                        ],
                    ],
                ],
            ],
            "parameters": parameters,
        ]

        return try JSONSerialization.data(withJSONObject: payload, options: [])
    }

    // MARK: - 毫秒级响应解析与自然切句

    struct QwenWordToken: Equatable {
        let text: String
        let punctuation: String
        let beginMs: Double?
        let endMs: Double?
        let speaker: String
    }

    /// 解析百炼响应 JSON，利用 `words[]` 毫秒级时间戳切分为自然语句
    static func parseResponse(data: Data) -> [CloudDiarizedSentence] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let output = root["output"] as? [String: Any] else {
            return []
        }

        // 1. 优先解析 qwen-audio-3.1-asr-flash 的毫秒级 sentence / words 结构
        let sentenceHolder = (output["output"] as? [String: Any]) ?? output
        var rawSentenceObjects: [[String: Any]] = []
        if let single = sentenceHolder["sentence"] as? [String: Any] {
            rawSentenceObjects = [single]
        } else if let list = sentenceHolder["sentence"] as? [[String: Any]] {
            rawSentenceObjects = list
        } else if let list = sentenceHolder["sentences"] as? [[String: Any]] {
            rawSentenceObjects = list
        }

        if !rawSentenceObjects.isEmpty {
            var results: [CloudDiarizedSentence] = []
            for sentObj in rawSentenceObjects {
                let sentenceSpeaker = annotatedSpeaker(in: sentObj) ?? "?"
                if let wordsArr = sentObj["words"] as? [[String: Any]], !wordsArr.isEmpty {
                    let tokens = wordsArr.compactMap { w -> QwenWordToken? in
                        let txt = (w["text"] as? String) ?? ""
                        let punct = (w["punctuation"] as? String) ?? ""
                        guard !(txt.isEmpty && punct.isEmpty) else { return nil }
                        return QwenWordToken(text: txt, punctuation: punct,
                                             beginMs: w["begin_time"] as? Double, endMs: w["end_time"] as? Double,
                                             speaker: annotatedSpeaker(in: w) ?? sentenceSpeaker)
                    }
                    let splitSentences = splitWordTokensIntoSentences(tokens: tokens)
                    if !splitSentences.isEmpty {
                        results.append(contentsOf: splitSentences)
                        continue
                    }
                }

                // 无 words 明细时回退整句时间戳
                if let text = (sentObj["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !text.isEmpty {
                    let beginSec = ((sentObj["begin_time"] as? Double) ?? Double((sentObj["begin_time"] as? Int) ?? 0)) / 1000.0
                    let endSec = ((sentObj["end_time"] as? Double) ?? Double((sentObj["end_time"] as? Int) ?? 0)) / 1000.0
                    results.append(
                        CloudDiarizedSentence(
                            speaker: sentenceSpeaker,
                            text: text,
                            startTime: endSec > 0 ? beginSec : nil,
                            endTime: endSec > 0 ? max(beginSec + 0.05, endSec) : nil
                        )
                    )
                }
            }
            if !results.isEmpty {
                return results
            }
        }

        // 2. 兼容兜底：output.choices[0].message.content (字符串或 [{text: ...}])
        if let choices = output["choices"] as? [[String: Any]],
           let first = choices.first,
           let msg = first["message"] as? [String: Any] {
            if let str = (msg["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
                return [CloudDiarizedSentence(text: str)]
            }
            if let parts = msg["content"] as? [[String: Any]] {
                let joined = parts.compactMap { $0["text"] as? String }
                    .joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !joined.isEmpty {
                    return [CloudDiarizedSentence(text: joined)]
                }
            }
        }

        return []
    }

    private static func annotatedSpeaker(in object: [String: Any]) -> String? {
        for key in ["speaker_id", "speaker"] {
            if let number = object[key] as? Int, number >= 0 { return "Speaker_\(number)" }
            if let label = object[key] as? String {
                let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    /// 标点只给转写文本分行；保留原词时间供后续按换人和停顿归属发言。
    static func splitWordTokensIntoSentences(
        tokens: [QwenWordToken],
        pauseSplitMs: Int = 800,
        maxCharsPerSentence: Int = 90
    ) -> [CloudDiarizedSentence] {
        guard !tokens.isEmpty else { return [] }

        let terminalPuncts: Set<Character> = ["。", "！", "？", "!", "?", "；", ";"]
        let clausePuncts: Set<Character> = ["，", ",", "、", "："]

        var out: [CloudDiarizedSentence] = []
        var buffer = ""
        var words: [CloudDiarizedSentence.Word] = []
        var speaker = "?"

        func flush() {
            let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                out.append(
                    CloudDiarizedSentence(
                        speaker: speaker,
                        text: trimmed,
                        startTime: words.first?.start,
                        endTime: words.last?.end,
                        words: words
                    )
                )
            }
            buffer = ""
            words.removeAll(keepingCapacity: true)
        }

        for tok in tokens {
            // 若距上一词间隔 >= pauseSplitMs 且当前已有内容，先在静默间隙处断句
            let pause = tok.beginMs.flatMap { start in words.last?.end.map { start - $0 * 1000 } }
            if tok.speaker != speaker || (pause ?? 0) >= Double(pauseSplitMs) {
                flush()
            }

            if words.isEmpty {
                speaker = tok.speaker
            }

            // 英文单词间补空格（当前词与缓冲末尾均为 ASCII 字母数字时）
            if let lastChar = buffer.last,
               let firstChar = tok.text.first,
               lastChar.isASCII && (lastChar.isLetter || lastChar.isNumber),
               firstChar.isASCII && (firstChar.isLetter || firstChar.isNumber) {
                buffer.append(" ")
            }

            buffer.append(tok.text)
            buffer.append(tok.punctuation)
            words.append(.init(text: tok.text, start: tok.beginMs.map { $0 / 1000 }, end: tok.endMs.map { $0 / 1000 }))

            let lastPunct = tok.punctuation.last
            let hitTerminal = lastPunct.map { terminalPuncts.contains($0) } ?? false
            let hitLongClause = buffer.count >= maxCharsPerSentence && (lastPunct.map { clausePuncts.contains($0) } ?? false)
            let hitHardCap = buffer.count >= maxCharsPerSentence + 35

            if hitTerminal || hitLongClause || hitHardCap {
                flush()
            }
        }

        flush()
        return out
    }

    private static func extractDashScopeErrorMessage(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let code = (json["code"] as? String) ?? ""
            let msg = (json["message"] as? String) ?? ""
            if !code.isEmpty || !msg.isEmpty {
                return [code, msg].filter { !$0.isEmpty }.joined(separator: ": ")
            }
        }
        return String(data: data, encoding: .utf8) ?? "百炼服务返回未知错误"
    }
}
