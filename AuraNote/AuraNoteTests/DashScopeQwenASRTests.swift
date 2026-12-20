import XCTest
@testable import AuraNote

/// 阿里云百炼 `qwen-audio-3.1-asr-flash` 原生协议、毫秒级切句与 M4A 编码器单元测试（100% 本地 Mock，零真实计费请求）
final class DashScopeQwenASRTests: XCTestCase {

    // MARK: - 1. 热词权重字典组装测试

    func testExplicitAndMissingWordSpeakers() {
        let data = Data("""
            {"output":{"sentences":[{"words":[{"text":"one","speaker_id":1},{"text":"two","speaker_id":2},{"text":"three"}]},{"text":"four","speaker_id":7}]}}
            """.utf8)
        let sentences = DashScopeQwenASRService.parseResponse(data: data)
        XCTAssertEqual(sentences.map(\.speaker), ["Speaker_1", "Speaker_2", "?", "Speaker_7"])
        XCTAssertEqual(sentences.map(\.text), ["one", "two", "three", "four"])
    }

    func testImportedWordOnsetsRemainOnTheRecordingTimelineWithoutPunctuation() async throws {
        let data = Data(#"{"output":{"sentences":[{"words":[{"text":"应急","begin_time":100,"end_time":400},{"text":"通信","begin_time":400,"end_time":700},{"text":"标准","begin_time":700,"end_time":1200},{"text":"其实","begin_time":1450,"end_time":1600},{"text":"AI","begin_time":1600,"end_time":1850,"punctuation":"。"}]},{"text":"无时间词"}]}}"#.utf8)
        let sentences = DashScopeQwenASRService.parseResponse(data: data)
        let segments = await CloudTranscriptionService().buildSegmentsFromSentences(
            sentences: sentences, windowStartSec: 96, windowEndSec: 100, meetingId: "import"
        )
        XCTAssertEqual(segments.map(\.text), ["应急通信标准其实AI。", "无时间词"])
        let starts = try XCTUnwrap(segments[0].tokenTimestamps)
        XCTAssertEqual(starts, [96.1, 96.1, 96.4, 96.4, 96.7, 96.7, 97.45, 97.45, 97.6, 97.6, 97.6])
        XCTAssertEqual(segments[0].lastTokenDuration, 0.25, accuracy: 0.001)
        XCTAssertEqual(segments[1].startTime, 97.85, accuracy: 0.001)
        XCTAssertNil(segments[1].tokenTimestamps)
    }

    func testMissingWordTimesNeverBecomeZeroSecondWordStarts() async {
        let data = Data(#"{"output":{"sentence":{"words":[{"text":"Before","begin_time":0,"end_time":200},{"text":"missing"},{"text":"after","begin_time":400,"end_time":600}]}}}"#.utf8)
        let segments = await CloudTranscriptionService().buildSegmentsFromSentences(
            sentences: DashScopeQwenASRService.parseResponse(data: data), windowStartSec: 4, windowEndSec: 6, meetingId: "import"
        )
        XCTAssertEqual(segments.first?.text, "Before missing after")
        XCTAssertNil(segments.first?.tokenTimestamps)
    }

    func testBuildVocabularyFiltersAndClampsWeights() {
        let vocab = DashScopeQwenASRService.buildVocabulary(
            hotwords: "傅里叶 听纪  A  Speaker_1, 阿里云百炼，傅里叶",
            contextSpeakers: ["刘明华", "Speaker_2", "张工"],
            weight: 8 // 超出上限应钳制为 5
        )

        XCTAssertEqual(vocab["傅里叶"], 5)
        XCTAssertEqual(vocab["听纪"], 5)
        XCTAssertEqual(vocab["阿里云百炼"], 5)
        XCTAssertEqual(vocab["刘明华"], 5)
        XCTAssertEqual(vocab["张工"], 5)
        XCTAssertNil(vocab["A"], "单字符词条应被过滤")
        XCTAssertNil(vocab["Speaker_1"], "匿名占位标签不应写入热词表")
        XCTAssertNil(vocab["Speaker_2"])
    }

    // MARK: - 2. 请求体 JSON 结构测试

    func testBuildRequestBodyMatchesBailianMultimodalSchema() throws {
        let bodyData = try DashScopeQwenASRService.buildRequestBody(
            dataURI: "data:audio/mp4;base64,AAAA",
            format: "m4a",
            sampleRate: 16000,
            modelName: "qwen-audio-3.1-asr-flash",
            vocabulary: ["傅里叶": 4]
        )

        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(root["model"] as? String, "qwen-audio-3.1-asr-flash")

        let params = try XCTUnwrap(root["parameters"] as? [String: Any])
        XCTAssertEqual(params["format"] as? String, "m4a")
        XCTAssertEqual(params["sample_rate"] as? Int, 16000)
        XCTAssertEqual((params["vocabulary"] as? [String: Int])?["傅里叶"], 4)

        let input = try XCTUnwrap(root["input"] as? [String: Any])
        let messages = try XCTUnwrap(input["messages"] as? [[String: Any]])
        let content = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
        let inputAudio = try XCTUnwrap(content.first?["input_audio"] as? [String: Any])
        XCTAssertEqual(inputAudio["data"] as? String, "data:audio/mp4;base64,AAAA")
    }

    // MARK: - 3. 毫秒级 words 时间戳自然切句测试

    func testParseResponseSplitsMillisecondWordsByPunctuationAndPause() throws {
        let mockJSON: [String: Any] = [
            "output": [
                "output": [
                    "sentence": [
                        "begin_time": 120,
                        "end_time": 5200,
                        "text": "大家好。今天讨论傅里叶变换，开始吧！",
                        "words": [
                            ["begin_time": 120, "end_time": 420, "text": "大家", "punctuation": ""],
                            ["begin_time": 420, "end_time": 680, "text": "好", "punctuation": "。"],
                            ["begin_time": 800, "end_time": 1150, "text": "今天", "punctuation": ""],
                            ["begin_time": 1150, "end_time": 1600, "text": "讨论", "punctuation": ""],
                            ["begin_time": 1600, "end_time": 2300, "text": "傅里叶", "punctuation": ""],
                            ["begin_time": 2300, "end_time": 2800, "text": "变换", "punctuation": "，"],
                            // 停顿超过 800ms (2800 -> 3900 = 1100ms) 触发自然断句
                            ["begin_time": 3900, "end_time": 4500, "text": "开始", "punctuation": ""],
                            ["begin_time": 4500, "end_time": 5200, "text": "吧", "punctuation": "！"]
                        ]
                    ]
                ]
            ]
        ]

        let data = try JSONSerialization.data(withJSONObject: mockJSON)
        let sentences = DashScopeQwenASRService.parseResponse(data: data)

        XCTAssertEqual(sentences.count, 3)
        XCTAssertEqual(sentences.map(\.speaker), ["?", "?", "?"])
        XCTAssertEqual(sentences[0].text, "大家好。")
        XCTAssertEqual(sentences[0].startTime ?? -1, 0.12, accuracy: 0.001)
        XCTAssertEqual(sentences[0].endTime ?? -1, 0.68, accuracy: 0.001)

        XCTAssertEqual(sentences[1].text, "今天讨论傅里叶变换，")
        XCTAssertEqual(sentences[1].startTime ?? -1, 0.80, accuracy: 0.001)
        XCTAssertEqual(sentences[1].endTime ?? -1, 2.80, accuracy: 0.001)

        XCTAssertEqual(sentences[2].text, "开始吧！")
        XCTAssertEqual(sentences[2].startTime ?? -1, 3.90, accuracy: 0.001)
        XCTAssertEqual(sentences[2].endTime ?? -1, 5.20, accuracy: 0.001)
    }

    // MARK: - 4. M4A 压缩编码器体积优势与短帧 WAV 回退测试

    func testM4AAudioEncoderCompressesFiveSecondAudioAndFallsBackOnShortFrame() {
        // 5.0 秒 440Hz 正弦波 @ 16kHz (80,000 采样点，无损 WAV 约 160KB，32kbps M4A 约 42KB)
        let sampleRate = 16000
        let samples: [Float] = (0..<80000).map { i in
            0.3 * sin(2.0 * .pi * 440.0 * Float(i) / Float(sampleRate))
        }
        let encoded = M4AAudioEncoder.encode(samples: samples, sampleRate: sampleRate)
        let rawWav = WAVDataEncoder.encodeToWAVData(samples: samples, sampleRate: sampleRate)

        XCTAssertEqual(encoded.format, "m4a")
        XCTAssertEqual(encoded.mimeType, "audio/mp4")
        XCTAssertLessThan(encoded.data.count, rawWav.count / 3, "5 秒以上 M4A 体积应小于无损 WAV 的 1/3")

        // 0.25 秒短帧 (4,000 采样点) 自动择优回退 WAV，规避 MP4 容器头部开销
        let shortSamples = Array(samples.prefix(4000))
        let shortEncoded = M4AAudioEncoder.encode(samples: shortSamples, sampleRate: sampleRate)
        XCTAssertEqual(shortEncoded.format, "wav")
        XCTAssertEqual(shortEncoded.mimeType, "audio/wav")
        XCTAssertFalse(shortEncoded.data.isEmpty)
    }
}
