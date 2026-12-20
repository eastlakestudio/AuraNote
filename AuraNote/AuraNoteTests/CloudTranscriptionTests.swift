import XCTest
@testable import AuraNote

final class CloudTranscriptionTests: XCTestCase {

    // MARK: - WAV 编码器测试

    func testWAVDataEncoderHeader() {
        let samples: [Float] = [0.0, 0.5, -0.5, 0.2, -0.2]
        let sampleRate = 16000
        let data = WAVDataEncoder.encodeToWAVData(samples: samples, sampleRate: sampleRate)

        // 验证最小字节数: 44 字节头 + 5 采样 * 2 字节 = 54 字节
        XCTAssertEqual(data.count, 44 + samples.count * 2)

        // 验证 RIFF 标头
        let riff = String(data: data.subdata(in: 0..<4), encoding: .ascii)
        XCTAssertEqual(riff, "RIFF")

        // 验证 WAVE
        let wave = String(data: data.subdata(in: 8..<12), encoding: .ascii)
        XCTAssertEqual(wave, "WAVE")

        // 验证 fmt
        let fmt = String(data: data.subdata(in: 12..<16), encoding: .ascii)
        XCTAssertEqual(fmt, "fmt ")

        // 验证 data
        let subdataTag = String(data: data.subdata(in: 36..<40), encoding: .ascii)
        XCTAssertEqual(subdataTag, "data")
    }

    func testWAVBase64Encoding() {
        let samples: [Float] = [Float](repeating: 0.1, count: 160)
        let base64 = WAVDataEncoder.encodeToBase64WAV(samples: samples, sampleRate: 16000)

        XCTAssertFalse(base64.isEmpty)
        guard let decoded = Data(base64Encoded: base64) else {
            XCTFail("Base64 解码失败")
            return
        }
        XCTAssertEqual(decoded.count, 44 + samples.count * 2)
    }

    func testSilentTestAudioGeneration() {
        let duration: Double = 1.0
        let sampleRate = 16000
        let silentData = WAVDataEncoder.createTestSilentWAVData(durationSeconds: duration, sampleRate: sampleRate)
        let expectedBytes = 44 + Int(duration * Double(sampleRate)) * 2
        XCTAssertEqual(silentData.count, expectedBytes)

        let silentBase64 = WAVDataEncoder.createTestSilentBase64WAV(durationSeconds: duration, sampleRate: sampleRate)
        XCTAssertFalse(silentBase64.isEmpty)
    }

    // MARK: - 模型能力识别测试

    func testCloudModelAudioCapability() throws {
        let manager = CloudModelManager.shared
        manager.load()
        // 新安装只提供自定义语音入口。纯纪要模型不应成为首次转写的候选项。
        let audioModels = manager.models.filter(\.isAudioTranscribeCapable)
        XCTAssertEqual(audioModels.map(\.id), ["custom"])
        let audio = try XCTUnwrap(audioModels.first)
        XCTAssertTrue(audio.isCustomConfigurable)
        XCTAssertEqual(audio.audioEndpointType, .chatAudio)
        let summary = try XCTUnwrap(manager.models.first { $0.id == "custom-summary" })
        XCTAssertTrue(summary.isTextSummaryCapable)
        XCTAssertFalse(summary.isAudioTranscribeCapable)
    }

    func testAzureSpeechNormalizesOnlyResourceEndpoints() {
        let root = "https://meeting-01.cognitiveservices.azure.com"
        let path = "/speechtotext/transcriptions:transcribe"
        let expected = root + path + "?api-version=2025-10-15"
        for value in [root, root + "/", root + path, expected] {
            XCTAssertEqual(CloudTranscriptionService.azureSpeechEndpoint(value)?.absoluteString, expected)
        }
        XCTAssertNotNil(CloudTranscriptionService.azureSpeechEndpoint("https://eastus.api.cognitive.microsoft.com"))
        for value in ["", "http://meeting.cognitiveservices.azure.com", root + ":8443", root + "/other",
                      root + ".example.org", "https://user@meeting.cognitiveservices.azure.com", root + "/?key=x"] {
            XCTAssertNil(CloudTranscriptionService.azureSpeechEndpoint(value))
        }
    }

    func testAzureSpeechUploadsAudioAndParsesTextSpeakersAndTimestamps() async throws {
        let service = CloudTranscriptionService(session: URLSession(configuration: mockSessionConfig(MockTranscriptionURLProtocol.self)))
        let model = CloudModel(id: "mai-transcribe-2", name: "Microsoft MAI", provider: "Microsoft",
                               apiURL: "https://example.cognitiveservices.azure.com", modelName: "MAI-Transcribe-2.5",
                               supportsAudio: true, audioEndpointType: .azureSpeech)
        let samples = [Float](repeating: 0.1, count: 8_000)
        let wav = WAVDataEncoder.encodeToWAVData(samples: samples, sampleRate: 16_000)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        try wav.write(to: file)
        defer {
            MockTranscriptionURLProtocol.azureResponse = nil
            try? FileManager.default.removeItem(at: file)
        }

        // Only the injected URLProtocol handles this request. Never transmit a subscription key in this test.
        MockTranscriptionURLProtocol.azureResponse = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://example.cognitiveservices.azure.com/speechtotext/transcriptions:transcribe?api-version=2025-10-15")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Ocp-Apim-Subscription-Key"), "test-subscription-key")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                while true {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    guard count > 0 else { break }
                    data.append(buffer, count: count)
                }
            }
            XCTAssertNotNil(data.range(of: wav))
            let body = String(decoding: data, as: UTF8.self)
            XCTAssertTrue(body.contains("name=\"audio\"; filename=\"audio.wav\""))
            XCTAssertTrue(body.contains("name=\"definition\""))
            XCTAssertTrue(body.contains("MAI-Transcribe-2.5"))
            XCTAssertTrue(body.contains("样例"))
            if body.contains("\"diarization\"") { XCTAssertTrue(body.contains("\"timestamps\":\"segment\"")) }
            return Data(#"{"combinedPhrases":[{"text":"合并文本"}],"phrases":[{"speaker":2,"text":"第一句","offsetMilliseconds":100,"durationMilliseconds":300}]}"#.utf8)
        }
        let text = try await service.transcribeSamples(samples: samples, hotwords: "样例", model: model, apiKey: "test-subscription-key")
        XCTAssertEqual(text, "合并文本")
        let fileText = try await service.transcribeAudioFile(fileURL: file, hotwords: "样例", model: model, apiKey: "test-subscription-key")
        XCTAssertEqual(fileText, "合并文本")
        let segments = try await service.transcribeAndDiarizeSamples(samples: samples, contextSpeakers: ["样例"], model: model, apiKey: "test-subscription-key")
        XCTAssertEqual(segments, [CloudDiarizedSentence(speaker: "Speaker_2", text: "第一句", startTime: 0.1, endTime: 0.4)])

        MockTranscriptionURLProtocol.azureResponse = { _ in Data(#"{"combinedPhrases":[{"text":"纯文字"}]}"#.utf8) }
        let plain = try await service.transcribeAndDiarizeSamples(samples: samples, contextSpeakers: ["样例"], model: model, apiKey: "test-subscription-key")
        XCTAssertEqual(plain, [CloudDiarizedSentence(text: "纯文字")])

        MockTranscriptionURLProtocol.azureResponse = { _ in Data(#"{"combinedPhrases":[],"phrases":[]}"#.utf8) }
        let connection = await service.testAudioConnection(model: model, apiKey: "test-subscription-key")
        XCTAssertTrue(connection.success, connection.message)
    }

    // MARK: - 云端服务与异常处理测试

    func testCloudTranscriptionMissingAPIKey() async {
        let service = CloudTranscriptionService()
        let model = CloudModel(
            id: "test-model",
            name: "Test Audio Model",
            provider: "Test",
            apiURL: "https://api.test.com/v1/chat/completions",
            modelName: "test-model",
            supportsAudio: true,
            audioEndpointType: .chatAudio
        )

        do {
            _ = try await service.transcribeSamples(
                samples: [0.1, 0.2, -0.1],
                sampleRate: 16000,
                hotwords: "",
                model: model,
                apiKey: ""
            )
            XCTFail("未配置 API-KEY 应该抛出 missingAPIKey 异常")
        } catch let error as CloudTranscriptionError {
            XCTAssertEqual(error, .missingAPIKey)
        } catch {
            XCTFail("抛出了非预期的错误: \(error)")
        }
    }

    // MARK: - Mock 网络转写响应测试

    func testMockCloudTranscriptionResponse() async throws {
        // 配置自定义 URLProtocol Mock
        MockTranscriptionURLProtocol.mockContent = "大家好，今天我们进行季度项目复盘评审。"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockTranscriptionURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        let service = CloudTranscriptionService(session: mockSession)
        let model = CloudModel(
            id: "gemini-transcribe",
            name: "Google Gemini 3.5 Transcribe",
            provider: "Google",
            apiURL: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions",
            modelName: "gemini-2.5-flash",
            supportsAudio: true,
            audioEndpointType: .chatAudio
        )

        let samples = [Float](repeating: 0.05, count: 4800) // 0.3s
        let result = try await service.transcribeSamples(
            samples: samples,
            sampleRate: 16000,
            hotwords: "项目评审",
            model: model,
            apiKey: "mock-key-12345"
        )

        XCTAssertEqual(result, "大家好，今天我们进行季度项目复盘评审。")
    }

    // MARK: - Gemini 3.5 端到端多说话人 / 抢话转写测试

    func testGeminiMultiSpeakerCrosstalkDiarization() async throws {
        let jsonResponse = """
        [
          {"speaker": "李总", "text": "下季度的预算方案准备好了吗？"},
          {"speaker": "王经理", "text": "已经做好了，马上同步给各位。"}
        ]
        """
        MockTranscriptionURLProtocol.mockContent = jsonResponse
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockTranscriptionURLProtocol.self]
        let mockSession = URLSession(configuration: mockSessionConfig(MockTranscriptionURLProtocol.self))

        let service = CloudTranscriptionService(session: mockSession)
        let model = CloudModel(
            id: "gemini-transcribe",
            name: "Google Gemini 3.5 Transcribe",
            provider: "Google",
            apiURL: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions",
            modelName: "gemini-2.5-flash",
            supportsAudio: true,
            audioEndpointType: .chatAudio
        )

        let samples = [Float](repeating: 0.05, count: 8000) // 0.5s
        let results = try await service.transcribeAndDiarizeSamples(
            samples: samples,
            sampleRate: 16000,
            contextSpeakers: ["李总", "王经理"],
            model: model,
            apiKey: "mock-gemini-key"
        )

        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0].speaker, "李总")
        XCTAssertEqual(results[0].text, "下季度的预算方案准备好了吗？")
        XCTAssertEqual(results[1].speaker, "王经理")
        XCTAssertEqual(results[1].text, "已经做好了，马上同步给各位。")
    }

    func testGeminiSingleSpeakerResponse() async throws {
        let jsonResponse = """
        [
          {"speaker": "张三", "text": "收到，我正在处理。"}
        ]
        """
        MockTranscriptionURLProtocol.mockContent = jsonResponse
        let mockSession = URLSession(configuration: mockSessionConfig(MockTranscriptionURLProtocol.self))

        let service = CloudTranscriptionService(session: mockSession)
        let model = CloudModel(
            id: "gemini-transcribe",
            name: "Google Gemini 3.5 Transcribe",
            provider: "Google",
            apiURL: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions",
            modelName: "gemini-2.5-flash",
            supportsAudio: true,
            audioEndpointType: .chatAudio
        )

        let samples = [Float](repeating: 0.05, count: 6400) // 0.4s
        let results = try await service.transcribeAndDiarizeSamples(
            samples: samples,
            sampleRate: 16000,
            contextSpeakers: ["张三"],
            model: model,
            apiKey: "mock-gemini-key"
        )

        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].speaker, "张三")
        XCTAssertEqual(results[0].text, "收到，我正在处理。")
    }

    func testGeminiMarkdownFencedJSONParsing() async throws {
        let rawContent = """
        ```json
        [
          {"speaker": "陈工", "text": "网络链路已全部打通。"}
        ]
        ```
        """
        MockTranscriptionURLProtocol.mockContent = rawContent
        let mockSession = URLSession(configuration: mockSessionConfig(MockTranscriptionURLProtocol.self))

        let service = CloudTranscriptionService(session: mockSession)
        let model = CloudModel(
            id: "gemini-transcribe",
            name: "Google Gemini 3.5 Transcribe",
            provider: "Google",
            apiURL: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions",
            modelName: "gemini-2.5-flash",
            supportsAudio: true,
            audioEndpointType: .chatAudio
        )

        let samples = [Float](repeating: 0.05, count: 6400)
        let results = try await service.transcribeAndDiarizeSamples(
            samples: samples,
            sampleRate: 16000,
            model: model,
            apiKey: "mock-gemini-key"
        )

        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].speaker, "陈工")
        XCTAssertEqual(results[0].text, "网络链路已全部打通。")
    }

    func testGeminiColonTextFallbackParsing() async throws {
        let rawContent = """
        Speaker 1: 请确认这个计划。
        Speaker 2: 没问题，赞同。
        """
        MockTranscriptionURLProtocol.mockContent = rawContent
        let mockSession = URLSession(configuration: mockSessionConfig(MockTranscriptionURLProtocol.self))

        let service = CloudTranscriptionService(session: mockSession)
        let model = CloudModel(
            id: "gemini-transcribe",
            name: "Google Gemini 3.5 Transcribe",
            provider: "Google",
            apiURL: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions",
            modelName: "gemini-2.5-flash",
            supportsAudio: true,
            audioEndpointType: .chatAudio
        )

        let samples = [Float](repeating: 0.05, count: 6400)
        let results = try await service.transcribeAndDiarizeSamples(
            samples: samples,
            sampleRate: 16000,
            model: model,
            apiKey: "mock-gemini-key"
        )

        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0].speaker, "Speaker 1")
        XCTAssertEqual(results[0].text, "请确认这个计划。")
        XCTAssertEqual(results[1].speaker, "Speaker 2")
        XCTAssertEqual(results[1].text, "没问题，赞同。")
    }

    @MainActor
    func testOfficialLiveCaptionsKeepOnlyTheirOverlappingVoiceprintInEitherArrivalOrder() {
        let turns = [
            AudioRecorder.VoiceprintTurn(start: 10, end: 11, label: "Speaker_A", contactID: nil, embedding: [1, 0]),
            AudioRecorder.VoiceprintTurn(start: 12, end: 13, label: "Speaker_B", contactID: nil, embedding: [0, 1])
        ]
        let sentences = [
            CloudDiarizedSentence(text: "first", startTime: 0, endTime: 1),
            CloudDiarizedSentence(text: "between", startTime: 1, endTime: 2),
            CloudDiarizedSentence(text: "last", startTime: 2, endTime: 3)
        ]
        for voiceprintFirst in [true, false] {
            let recorder = AudioRecorder()
            recorder.transcriptionEngine = .officialCloud
            let id = "meeting_chunk_1"
            recorder.audioChunks = [AudioChunk(id: id, meetingId: "meeting", startTime: 10, endTime: 13, audioSamples: [],
                                               isTranscribing: true, speakerLabel: nil)]
            if voiceprintFirst { recorder.applyVoiceprintTurns([id: turns]) }
            recorder.applyCloudSentences(sentences, toChunkId: id, contacts: [], fallbackRawText: "")
            if !voiceprintFirst { recorder.applyVoiceprintTurns([id: turns]) }
            XCTAssertEqual(recorder.audioChunks.compactMap(\.speakerLabel), ["Speaker_A", "?", "Speaker_B"])
            XCTAssertNil(recorder.audioChunks[1].embedding)
        }
    }

    func testUnlabeledChatResponsePreservesTextAndUnknownSpeakers() async {
        let service = CloudTranscriptionService()
        let fields = await service.parseDiarizedSentences(content: #"[{"speaker":"张三","text":"一"},{"text":"二"},{"speaker":null,"text":"三"},{"speaker":" ","text":"四"}]"#)
        XCTAssertEqual(fields.map(\.speaker), ["张三", "?", "?", "?"])
        XCTAssertEqual(fields.map(\.text), ["一", "二", "三", "四"])
        let lines = await service.parseDiarizedSentences(content: "10:30 开会\n议程：预算\nSpeaker 1: Hello\n没有标注")
        XCTAssertEqual(lines.map(\.speaker), ["?", "?", "Speaker 1", "?"])
        XCTAssertEqual(lines.map(\.text), ["10:30 开会", "议程：预算", "Hello", "没有标注"])
    }

    func testLabelsAreIndependentAcrossAudioRequests() {
        let input = ["Speaker_1", "Speaker_2", "Speaker_1", "?", "Alex"].map { CloudDiarizedSentence(speaker: $0, text: "x") }
        let first = CloudDiarizedSentence.scopeAnonymousSpeakers(input).map(\.speaker)
        let second = CloudDiarizedSentence.scopeAnonymousSpeakers(input).map(\.speaker)
        XCTAssertEqual(first[0], first[2])
        XCTAssertNotEqual(first[0], first[1])
        XCTAssertNotEqual(first[0], second[0])
        XCTAssertTrue(MeetingSpeakerNames.isGeneratedLabel(first[0]))
        XCTAssertEqual(Array(first.suffix(2)), ["?", "Alex"])
    }

    func testUnlabeledAudioTranscriptionsRemainUnknown() async throws {
        let service = CloudTranscriptionService(session: URLSession(configuration: mockSessionConfig(MockTranscriptionURLProtocol.self)))
        let model = CloudModel(id: "test", name: "Audio", provider: "custom", apiURL: "https://example.test/transcriptions",
                               modelName: "audio", supportsAudio: true, audioEndpointType: .audioTranscriptions)
        MockTranscriptionURLProtocol.azureResponse = { _ in Data(#"{"text":"Hello"}"#.utf8) }
        defer { MockTranscriptionURLProtocol.azureResponse = nil }
        let result = try await service.transcribeOfflineAudio(samples: Array(repeating: 0.1, count: 8000),
            sampleRate: 16000, meetingId: "test", contextSpeakers: ["Alex"], model: model, apiKey: "test")
        XCTAssertEqual(result.map(\.speakerLabel), ["?"])
        XCTAssertEqual(result.map(\.text), ["Hello"])
        XCTAssertNil(result[0].tokenTimestamps)
        MockTranscriptionURLProtocol.azureResponse = { _ in
            Data(#"{"text":"Hello there","segments":[{"text":"Hello","speaker":"A","start":0.1,"end":0.2},{"text":"there","start":0.2,"end":0.5}]}"#.utf8)
        }
        let tagged = try await service.transcribeAndDiarizeSamples(samples: Array(repeating: 0.1, count: 8000),
            model: model, apiKey: "test")
        XCTAssertEqual(tagged.map(\.speaker), ["A", "?"])
        XCTAssertEqual(tagged.map(\.endTime), [0.2, 0.5])
        MockTranscriptionURLProtocol.azureResponse = { _ in
            Data(#"{"text":"Hi, friend!","segments":[{"text":"Hi, friend!","start":0.1,"end":0.5}],"words":[{"word":"hi","start":0.1,"end":0.2},{"word":"friend","start":0.3,"end":0.5}]}"#.utf8)
        }
        let timed = try await service.transcribeOfflineAudio(samples: Array(repeating: 0.1, count: 8000),
            sampleRate: 16000, meetingId: "test", model: model, apiKey: "test")
        XCTAssertEqual(timed.first?.tokenTimestamps, [0.1, 0.1, 0.1, 0.1, 0.3, 0.3, 0.3, 0.3, 0.3, 0.3, 0.3])
    }

    // MARK: - 离线宏观分块转写与 429 退避重试测试

    func testTextOnlyUploadSeparatesConfirmedTurnBeforeTranscribingOncePerSide() async throws {
        let service = CloudTranscriptionService(session: URLSession(configuration: mockSessionConfig(MockTranscriptionURLProtocol.self)))
        let model = CloudModel(id: "test", name: "Audio", provider: "custom", apiURL: "https://example.test/transcriptions",
                               modelName: "audio", supportsAudio: true, audioEndpointType: .audioTranscriptions)
        let turn = SpeakerTurnBoundary(left: .init(speakerId: "A", startTime: 0, endTime: 1),
                                       right: .init(speakerId: "B", startTime: 1, endTime: 3), pause: 0.9..<1.1)
        MockTranscriptionURLProtocol.requestCount = 0
        MockTranscriptionURLProtocol.azureResponse = { _ in
            MockTranscriptionURLProtocol.requestCount == 1
                ? Data(#"{"text":"应急通信标准"}"#.utf8) : Data(#"{"text":"其实不管是"}"#.utf8)
        }
        defer { MockTranscriptionURLProtocol.azureResponse = nil }
        let rows = try await service.transcribeOfflineAudio(
            samples: Array(repeating: 0.1, count: 48000), sampleRate: 16000, meetingId: "import",
            model: model, apiKey: "test", speakerBoundaries: [turn], pacingDelaySeconds: 0
        )
        XCTAssertEqual(MockTranscriptionURLProtocol.requestCount, 2)
        XCTAssertEqual(rows.map(\.text), ["应急通信标准", "其实不管是"])
        XCTAssertEqual(rows.map(\.startTime), [0, 1])
        XCTAssertEqual(rows.map(\.endTime), [1, 3])
        XCTAssertTrue(rows.allSatisfy { $0.tokenTimestamps == nil })
    }

    func testSingleShotShortAudioOfflineTranscription() async throws {
        let jsonResponse = """
        [
          {"speaker": "李总", "text": "下季度的预算方案准备好了吗？"},
          {"speaker": "王经理", "text": "已经做好了，马上同步给各位。"}
        ]
        """
        MockTranscriptionURLProtocol.mockContent = jsonResponse
        MockTranscriptionURLProtocol.responseStatusCodes = []
        MockTranscriptionURLProtocol.requestCount = 0

        let mockSession = URLSession(configuration: mockSessionConfig(MockTranscriptionURLProtocol.self))
        let service = CloudTranscriptionService(session: mockSession)

        let model = CloudModel(
            id: "gemini-transcribe",
            name: "Google Gemini 3.5 Transcribe",
            provider: "Google",
            apiURL: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions",
            modelName: "gemini-2.5-flash",
            supportsAudio: true,
            audioEndpointType: .chatAudio
        )

        // 30 秒短音频（<= 60 秒）
        let samples = [Float](repeating: 0.05, count: 30 * 16000)
        var progressValues: [Double] = []
        var emittedChunks: [[TranscriptSegment]] = []

        let segments = try await service.transcribeOfflineAudio(
            samples: samples,
            sampleRate: 16000,
            meetingId: "test_meeting_short",
            contextSpeakers: ["李总", "王经理"],
            model: model,
            apiKey: "mock-key",
            windowDurationSeconds: 50.0,
            pacingDelaySeconds: 0.01,
            onProgress: { p, _, _ in
                progressValues.append(p)
            },
            onSegmentsChunk: { chunk in
                emittedChunks.append(chunk)
            }
        )

        // 验证只发起了 1 次网络请求（单次整段直出，杜绝微切片并发）
        XCTAssertEqual(MockTranscriptionURLProtocol.requestCount, 1)
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments[0].speakerLabel, "李总")
        XCTAssertEqual(segments[0].text, "下季度的预算方案准备好了吗？")
        XCTAssertEqual(segments[0].startTime, 0.0)
        XCTAssertEqual(segments[1].speakerLabel, "王经理")
        XCTAssertEqual(segments[1].endTime, 30.0)
        XCTAssertEqual(progressValues.last, 1.0)
        XCTAssertEqual(emittedChunks.count, 1)
    }

    func testMacroWindowLongAudioOfflineTranscription() async throws {
        let jsonResponse = """
        [
          {"speaker": "Speaker_1", "text": "这是宏观大窗口转写的文本片段。"}
        ]
        """
        MockTranscriptionURLProtocol.mockContent = jsonResponse
        MockTranscriptionURLProtocol.responseStatusCodes = []
        MockTranscriptionURLProtocol.mockErrors = []
        MockTranscriptionURLProtocol.requestCount = 0

        let mockSession = URLSession(configuration: mockSessionConfig(MockTranscriptionURLProtocol.self))
        let service = CloudTranscriptionService(session: mockSession)

        let model = CloudModel(
            id: "gemini-transcribe",
            name: "Google Gemini 3.5 Transcribe",
            provider: "Google",
            apiURL: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions",
            modelName: "gemini-2.5-flash",
            supportsAudio: true,
            audioEndpointType: .chatAudio
        )

        // 90 秒持续语音（> 60 秒）：没有可切的静音，按 30 秒上限切成 3 个窗口
        let samples = [Float](repeating: 0.05, count: 90 * 16000)
        var progressUpdates = 0

        let segments = try await service.transcribeOfflineAudio(
            samples: samples,
            sampleRate: 16000,
            meetingId: "test_meeting_long",
            model: model,
            apiKey: "mock-key",
            windowDurationSeconds: 30.0,
            pacingDelaySeconds: 0.01,
            onProgress: { p, _, _ in
                progressUpdates += 1
            }
        )

        // 90 秒切分为 3 个 30 秒宏观窗口，共 3 次请求
        XCTAssertEqual(MockTranscriptionURLProtocol.requestCount, 3)
        XCTAssertEqual(segments.count, 3)
        XCTAssertEqual(Set(segments.map(\.speakerLabel)).count, 3)
        XCTAssertEqual(segments[0].startTime, 0.0)
        XCTAssertEqual(segments[0].endTime, 30.0)
        XCTAssertEqual(segments[1].startTime, 30.0)
        XCTAssertEqual(segments[1].endTime, 60.0)
        XCTAssertEqual(segments[2].startTime, 60.0)
        XCTAssertEqual(segments[2].endTime, 90.0)
        XCTAssertGreaterThanOrEqual(progressUpdates, 3)
    }

    func testNetworkTimeoutRetryAndRecovery() async throws {
        MockTranscriptionURLProtocol.mockContent = "超时重试后成功输出的文本。"
        MockTranscriptionURLProtocol.responseStatusCodes = []
        // 第 1 次抛出 timedOut 瞬态网络异常，第 2 次成功响应
        MockTranscriptionURLProtocol.mockErrors = [URLError(.timedOut)]
        MockTranscriptionURLProtocol.requestCount = 0

        let mockSession = URLSession(configuration: mockSessionConfig(MockTranscriptionURLProtocol.self))
        let service = CloudTranscriptionService(session: mockSession)
        await service.setRetryDelay(0.01)

        let model = CloudModel(
            id: "gemini-transcribe",
            name: "Google Gemini 3.5 Transcribe",
            provider: "Google",
            apiURL: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions",
            modelName: "gemini-2.5-flash",
            supportsAudio: true,
            audioEndpointType: .chatAudio
        )

        let result = try await service.transcribeSamples(
            samples: [Float](repeating: 0.05, count: 3200),
            sampleRate: 16000,
            hotwords: "",
            model: model,
            apiKey: "mock-key"
        )

        XCTAssertEqual(result, "超时重试后成功输出的文本。")
        XCTAssertEqual(MockTranscriptionURLProtocol.requestCount, 2)
    }

    func testHttp429ExponentialBackoffRetry() async throws {
        MockTranscriptionURLProtocol.mockContent = "429 退避重试成功输出文本。"
        // 前两次 429 报错，第三次 200 成功
        MockTranscriptionURLProtocol.responseStatusCodes = [429, 429, 200]
        MockTranscriptionURLProtocol.requestCount = 0

        let mockSession = URLSession(configuration: mockSessionConfig(MockTranscriptionURLProtocol.self))
        let service = CloudTranscriptionService(session: mockSession)
        await service.setRetryDelay(0.01)

        let model = CloudModel(
            id: "gemini-transcribe",
            name: "Google Gemini 3.5 Transcribe",
            provider: "Google",
            apiURL: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions",
            modelName: "gemini-2.5-flash",
            supportsAudio: true,
            audioEndpointType: .chatAudio
        )

        let result = try await service.transcribeSamples(
            samples: [Float](repeating: 0.05, count: 3200),
            sampleRate: 16000,
            hotwords: "",
            model: model,
            apiKey: "mock-key"
        )

        XCTAssertEqual(result, "429 退避重试成功输出文本。")
        XCTAssertEqual(MockTranscriptionURLProtocol.requestCount, 3)
    }

    func testHttp429ExhaustedRetriesThrows() async throws {
        // 连续 4 次 429（超出 maxRetries 3 次重试）
        MockTranscriptionURLProtocol.responseStatusCodes = [429, 429, 429, 429]
        MockTranscriptionURLProtocol.requestCount = 0

        let mockSession = URLSession(configuration: mockSessionConfig(MockTranscriptionURLProtocol.self))
        let service = CloudTranscriptionService(session: mockSession)
        await service.setRetryDelay(0.01)

        let model = CloudModel(
            id: "gemini-transcribe",
            name: "Google Gemini 3.5 Transcribe",
            provider: "Google",
            apiURL: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions",
            modelName: "gemini-2.5-flash",
            supportsAudio: true,
            audioEndpointType: .chatAudio
        )

        do {
            _ = try await service.transcribeSamples(
                samples: [Float](repeating: 0.05, count: 3200),
                sampleRate: 16000,
                hotwords: "",
                model: model,
                apiKey: "mock-key"
            )
            XCTFail("超出最大重试次数应抛出异常")
        } catch let error as CloudTranscriptionError {
            switch error {
            case .httpError(let statusCode, _):
                XCTAssertEqual(statusCode, 429)
            default:
                XCTFail("错误类型非 httpError 429: \(error)")
            }
        } catch {
            XCTFail("非预期的错误类型: \(error)")
        }

        XCTAssertEqual(MockTranscriptionURLProtocol.requestCount, 4)
    }

    // MARK: - 本地模型清理测试

    func testSettingsManagerRemoveLocalModels() {
        let settings = SettingsManager.shared
        // 验证清理方法执行无异常且重置状态
        settings.removeAllLocalASRModels()
        XCTAssertFalse(settings.isFp32ModelAvailable)
        XCTAssertEqual(settings.legacyModelCacheBytes, 0)
    }

    private func mockSessionConfig(_ protocolClass: AnyClass) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [protocolClass]
        return config
    }
}

// MARK: - Mock URLProtocol 用于网络转写测试

final class MockTranscriptionURLProtocol: URLProtocol {
    nonisolated(unsafe) static var mockContent: String = "大家好，今天我们进行季度项目复盘评审。"
    nonisolated(unsafe) static var responseStatusCodes: [Int] = []
    nonisolated(unsafe) static var mockErrors: [URLError] = []
    nonisolated(unsafe) static var requestCount: Int = 0
    nonisolated(unsafe) static var azureResponse: ((URLRequest) -> Data)?

    override class func canInit(with request: URLRequest) -> Bool {
        return true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        return request
    }

    override func startLoading() {
        MockTranscriptionURLProtocol.requestCount += 1

        if let makeResponse = Self.azureResponse, let url = request.url,
           let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: makeResponse(request))
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        if !MockTranscriptionURLProtocol.mockErrors.isEmpty {
            let error = MockTranscriptionURLProtocol.mockErrors.removeFirst()
            client?.urlProtocol(self, didFailWithError: error)
            return
        }

        let statusCode: Int
        if !MockTranscriptionURLProtocol.responseStatusCodes.isEmpty {
            statusCode = MockTranscriptionURLProtocol.responseStatusCodes.removeFirst()
        } else {
            statusCode = 200
        }

        let url = request.url ?? URL(string: "https://mock.transcribe.api")!

        if statusCode != 200 {
            let errorData = "{\"error\": {\"code\": \(statusCode), \"message\": \"Rate limit exceeded (15 RPM)\"}}".data(using: .utf8)!
            let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: errorData)
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        let responseJson: [String: Any] = [
            "id": "mock_chat_123",
            "choices": [
                [
                    "index": 0,
                    "message": [
                        "role": "assistant",
                        "content": MockTranscriptionURLProtocol.mockContent
                    ]
                ]
            ]
        ]

        guard let responseData = try? JSONSerialization.data(withJSONObject: responseJson),
              let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
              ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: responseData)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
