import Foundation

/// Google Gemini 3.5 Transcribe 专属交互服务
/// 对接 Google 官方 Interactions API (/v1beta/interactions) 与 Files API
/// 具备原生 8 说话人区分（Diarization）、字词级时间戳（Word Timestamps）与自动文件生命周期清理
final class GeminiInteractionsService: @unchecked Sendable {
    static let shared = GeminiInteractionsService()

    private let filesBaseURL = "https://generativelanguage.googleapis.com/upload/v1beta/files"
    private let interactionsBaseURL = "https://generativelanguage.googleapis.com/v1beta/interactions"
    private let filesResourceBaseURL = "https://generativelanguage.googleapis.com/v1beta"

    private init() {}

    // MARK: - 核心转写方法

    /// 对 Float 采样点数据执行 Gemini 3.5 Transcribe 转写与声纹分离
    func transcribeSamples(
        samples: [Float],
        sampleRate: Int = 16000,
        contextSpeakers: [String] = [],

        apiKey: String,
        session: URLSession
    ) async throws -> [CloudDiarizedSentence] {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloudTranscriptionError.missingAPIKey
        }

        let wavData = WAVDataEncoder.encodeToWAVData(samples: samples, sampleRate: sampleRate)
        return try await transcribeAudioData(
            data: wavData,
            mimeType: "audio/wav",
            displayName: "auranote_segment_\(UUID().uuidString).wav",
            contextSpeakers: contextSpeakers,

            apiKey: apiKey,
            session: session
        )
    }

    /// 对二进制音频数据执行转写与声纹分离
    func transcribeAudioData(
        data: Data,
        mimeType: String = "audio/wav",
        displayName: String = "auranote_audio.wav",
        contextSpeakers: [String] = [],

        apiKey: String,
        session: URLSession
    ) async throws -> [CloudDiarizedSentence] {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CloudTranscriptionError.missingAPIKey
        }
        guard !data.isEmpty else { return [] }

        // 1. 上传音频至 Google Files API
        let (fileUri, fileName) = try await uploadFile(
            data: data,
            mimeType: mimeType,
            displayName: displayName,
            apiKey: apiKey,
            session: session
        )

        // 2. 保证完成后异步删除远端临时文件，避免堆积
        defer {
            if let name = fileName {
                Task {
                    await self.deleteFile(fileName: name, apiKey: apiKey, session: session)
                }
            }
        }

        // 3. 调用 Interactions API 执行转写与声纹分离
        return try await createInteraction(
            fileUri: fileUri,
            mimeType: mimeType,
            contextSpeakers: contextSpeakers,

            apiKey: apiKey,
            session: session
        )
    }

    /// 测试 Gemini 3.5 Transcribe 接口连通性
    func testConnection(
        apiKey: String,
        session: URLSession
    ) async -> (success: Bool, message: String) {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (false, "请先输入 API-KEY")
        }

        do {
            let testSamples = [Float](repeating: 0.0, count: 16000)
            _ = try await transcribeSamples(
                samples: testSamples,
                sampleRate: 16000,
                contextSpeakers: [],
                apiKey: apiKey,
                session: session
            )
            return (true, "Gemini 3.5 Transcribe 专属接口连通成功！")
        } catch {
            return (false, "Gemini 3.5 连通失败: \(error.localizedDescription)")
        }
    }

    // MARK: - Google Files API (Resumable Upload)

    /// 上传音频文件到 Google Files API，返回 (fileUri, fileName)
    func uploadFile(
        data: Data,
        mimeType: String,
        displayName: String,
        apiKey: String,
        session: URLSession
    ) async throws -> (uri: String, name: String?) {
        guard var initURLComponents = URLComponents(string: filesBaseURL) else {
            throw CloudTranscriptionError.invalidURL(filesBaseURL)
        }
        initURLComponents.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        guard let initURL = initURLComponents.url else {
            throw CloudTranscriptionError.invalidURL(filesBaseURL)
        }

        // Step 1: 发起 Resumable 上传会话
        var initRequest = URLRequest(url: initURL)
        initRequest.httpMethod = "POST"
        initRequest.setValue("resumable", forHTTPHeaderField: "X-Goog-Upload-Protocol")
        initRequest.setValue("start", forHTTPHeaderField: "X-Goog-Upload-Command")
        initRequest.setValue("\(data.count)", forHTTPHeaderField: "X-Goog-Upload-Header-Content-Length")
        initRequest.setValue(mimeType, forHTTPHeaderField: "X-Goog-Upload-Header-Content-Type")
        initRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let metaPayload: [String: Any] = [
            "file": [
                "display_name": displayName
            ]
        ]
        initRequest.httpBody = try JSONSerialization.data(withJSONObject: metaPayload)

        let (_, initResponse) = try await session.data(for: initRequest)
        guard let httpInitResponse = initResponse as? HTTPURLResponse else {
            throw CloudTranscriptionError.networkError("Files API 上传初始化无响应")
        }

        guard httpInitResponse.statusCode == 200,
              let uploadURLString = httpInitResponse.value(forHTTPHeaderField: "X-Goog-Upload-URL") ??
                                    httpInitResponse.value(forHTTPHeaderField: "x-goog-upload-url"),
              let uploadURL = URL(string: uploadURLString) else {
            throw CloudTranscriptionError.networkError("Files API 未返回有效的上传会话 URL (HTTP \(httpInitResponse.statusCode))")
        }

        // Step 2: 上传真实数据流并 Finalize
        var uploadRequest = URLRequest(url: uploadURL)
        uploadRequest.httpMethod = "POST"
        uploadRequest.setValue("\(data.count)", forHTTPHeaderField: "Content-Length")
        uploadRequest.setValue("0", forHTTPHeaderField: "X-Goog-Upload-Offset")
        uploadRequest.setValue("upload, finalize", forHTTPHeaderField: "X-Goog-Upload-Command")
        uploadRequest.httpBody = data

        let (uploadData, uploadResponse) = try await session.data(for: uploadRequest)
        guard let httpUploadResponse = uploadResponse as? HTTPURLResponse else {
            throw CloudTranscriptionError.networkError("Files API 数据上传无响应")
        }

        guard httpUploadResponse.statusCode == 200 else {
            let errorText = String(data: uploadData, encoding: .utf8) ?? ""
            throw CloudTranscriptionError.httpError(statusCode: httpUploadResponse.statusCode, message: "Files API 上传失败: \(errorText)")
        }

        let json = try JSONSerialization.jsonObject(with: uploadData) as? [String: Any]
        guard let fileInfo = json?["file"] as? [String: Any],
              let fileUri = fileInfo["uri"] as? String else {
            throw CloudTranscriptionError.decodingError("Files API 响应中未找到 file.uri")
        }

        let fileName = fileInfo["name"] as? String
        return (fileUri, fileName)
    }

    /// 清理已完成转写的临时文件
    func deleteFile(
        fileName: String,
        apiKey: String,
        session: URLSession
    ) async {
        let cleanName = fileName.hasPrefix("files/") ? String(fileName.dropFirst(6)) : fileName
        let deleteEndpoint = "\(filesResourceBaseURL)/files/\(cleanName)?key=\(apiKey)"
        guard let url = URL(string: deleteEndpoint) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        _ = try? await session.data(for: request)
    }

    // MARK: - Google Interactions API

    /// 调用 Interactions API 执行语音转写与说话人区分
    func createInteraction(
        fileUri: String,
        mimeType: String,
        contextSpeakers: [String],

        apiKey: String,
        session: URLSession
    ) async throws -> [CloudDiarizedSentence] {
        guard var urlComponents = URLComponents(string: interactionsBaseURL) else {
            throw CloudTranscriptionError.invalidURL(interactionsBaseURL)
        }
        urlComponents.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        guard let url = urlComponents.url else {
            throw CloudTranscriptionError.invalidURL(interactionsBaseURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.timeoutInterval = 180

        // gemini-3.5-transcribe rejects custom_vocabulary with diarization and word timestamps.
        // Context names are still available for local speaker relabeling.
        let transcriptionConfig: [String: Any] = [
            "mode": [
                "type": "verbatim",
                "diarization_mode": "speaker",
                "timestamp_granularities": ["word"]
            ]
        ]

        let payload: [String: Any] = [
            "model": "gemini-3.5-transcribe",
            "store": false,
            "input": [
                [
                    "type": "audio",
                    "uri": fileUri,
                    "mime_type": mimeType
                ]
            ],
            "generation_config": [
                "transcription_config": transcriptionConfig
            ]
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw CloudTranscriptionError.networkError("Interactions API 请求无响应")
        }

        guard httpResponse.statusCode == 200 else {
            let errorText = String(data: data, encoding: .utf8) ?? ""
            throw CloudTranscriptionError.httpError(statusCode: httpResponse.statusCode, message: "Interactions API 报错: \(errorText)")
        }

        return parseInteractionsResponse(
            data: data,
            contextSpeakers: contextSpeakers
        )
    }

    // MARK: - 响应数据解析与说话人聚合

    /// 解析 Interactions API 返回的 JSON，聚合为带角色与时间戳的句子
    func parseInteractionsResponse(
        data: Data,
        contextSpeakers: [String] = []
    ) -> [CloudDiarizedSentence] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }

        // 提取 steps 中的 annotations
        guard let steps = json["steps"] as? [[String: Any]] else {
            return []
        }

        var sentences: [CloudDiarizedSentence] = []
        for step in steps {
            guard let contents = step["content"] as? [[String: Any]] else { continue }
            for content in contents {
                let annotations = content["annotations"] as? [[String: Any]] ?? []
                let words = annotations.compactMap { annotation -> GeminiWordAnnotation? in
                    guard annotation["type"] as? String == "word_info",
                          let text = annotation["text"] as? String, !text.isEmpty else { return nil }
                    let speaker = (annotation["speaker"] as? String) ?? (annotation["speaker"] as? Int).map { "spk_\($0)" }
                    return GeminiWordAnnotation(text: text, speaker: speaker,
                                               startSec: parseOffsetToSeconds(annotation["start_offset"] as? String),
                                               endSec: parseOffsetToSeconds(annotation["end_offset"] as? String))
                }
                if !words.isEmpty {
                    sentences += aggregateWordsIntoSentences(words: words, contextSpeakers: contextSpeakers)
                } else if let text = (content["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    sentences.append(CloudDiarizedSentence(text: text))
                }
            }
        }
        return sentences
    }

    /// 将连续相同说话人的词语合并为自然的句子段落
    private func aggregateWordsIntoSentences(
        words: [GeminiWordAnnotation],
        contextSpeakers: [String]
    ) -> [CloudDiarizedSentence] {
        var sentences: [CloudDiarizedSentence] = []
        var currentSpeaker: String? = nil
        var currentWords: [CloudDiarizedSentence.Word] = []
        var currentStart: Double? = nil
        var currentEnd: Double? = nil

        func flushCurrent() {
            guard !currentWords.isEmpty, let spk = currentSpeaker else { return }
            let text = currentWords.map(\.text).joined(separator: " ")
                .replacingOccurrences(of: " ,", with: ",")
                .replacingOccurrences(of: " .", with: ".")
                .replacingOccurrences(of: " ?", with: "?")
                .replacingOccurrences(of: " !", with: "!")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                let mappedSpeaker = normalizeSpeakerLabel(spk, contextSpeakers: contextSpeakers)
                sentences.append(CloudDiarizedSentence(
                    speaker: mappedSpeaker,
                    text: text,
                    startTime: currentStart,
                    endTime: currentEnd,
                    words: currentWords
                ))
            }
            currentWords = []
            currentStart = nil
            currentEnd = nil
        }

        for word in words {
            let spk = word.speaker ?? "?"
            if currentSpeaker == nil {
                currentSpeaker = spk
                currentStart = word.startSec
            } else if currentSpeaker != spk {
                flushCurrent()
                currentSpeaker = spk
                currentStart = word.startSec
            }

            currentWords.append(.init(text: word.text, start: word.startSec, end: word.endSec))
            if let end = word.endSec {
                currentEnd = end
            }
        }

        flushCurrent()
        return sentences
    }

    /// 将 Google 的 "0.100s" 格式转换为 Double 秒数
    private func parseOffsetToSeconds(_ offsetStr: String?) -> Double? {
        guard let str = offsetStr?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty else {
            return nil
        }
        let clean = str.hasSuffix("s") ? String(str.dropLast()) : str
        return Double(clean)
    }

    /// 将 Google 的 "spk_1", "spk_2" 规范化为 "Speaker_1", "Speaker_2" 或匹配已知联系人
    private func normalizeSpeakerLabel(_ rawSpeaker: String, contextSpeakers: [String]) -> String {
        let trimmed = rawSpeaker.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "?" }

        // 如果直接吻合已知联系人姓名
        if contextSpeakers.contains(trimmed) {
            return trimmed
        }

        // Speaker IDs encode order within the recording, not the identity of a stored contact.
        if trimmed.lowercased().hasPrefix("spk:") || trimmed.lowercased().hasPrefix("spk_"),
           let number = Int(trimmed.dropFirst(4)), number >= 0 {
            return "Speaker_\(number + 1)"
        }

        return trimmed
    }
}

/// 内部字词注释辅助数据结构
struct GeminiWordAnnotation {
    let text: String
    let speaker: String?
    let startSec: Double?
    let endSec: Double?
}
