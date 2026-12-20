import AVFoundation
import CoreMedia
import Speech
import XCTest
@testable import AuraNote

/// AuraNote 2.0.0 Apple 原生端侧语音引擎、远场预加重、声纹抗混响聚类及 AppTransaction 2.0.0+ 网关握手契约测试
final class AppleSpeechAndDiarizationOptimizationTests: XCTestCase {

    // MARK: - 1. Apple Speech 多语段聚合与伪句号缝合测试

    func testAppleWordTimeRangesSurviveUtteranceStitchingAndInputPadding() throws {
        guard #available(macOS 26.0, *) else { throw XCTSkip("SpeechTranscriber requires macOS 26") }
        func timeRange(_ start: Double, _ duration: Double) -> CMTimeRange {
            CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 1000),
                        duration: CMTime(seconds: duration, preferredTimescale: 1000))
        }
        var standard = AttributedString(" 标准。")
        standard.audioTimeRange = timeRange(0.2, 0.4)
        var actually = AttributedString("其实")
        actually.audioTimeRange = timeRange(0.75, 0.35)
        var accumulator = SpeechResultAccumulator()
        accumulator.ingest(range: timeRange(0.2, 0.4), isFinal: true, attributed: standard)
        accumulator.ingest(range: timeRange(0.75, 0.35), isFinal: true, attributed: actually)

        let result = accumulator.mergedOfflineOutput()
        XCTAssertEqual(result.text, "标准其实")
        let timing = try XCTUnwrap(result.wordTiming?.placed(in: 96.5...98, leadingPadding: 0.1))
        XCTAssertEqual(timing.starts, [96.6, 96.6, 97.15, 97.15])
        XCTAssertEqual(timing.lastDuration, 0.35, accuracy: 0.000_001)
    }

    func testLegacyWordRangesUseUTF16AndRejectUnobservedWords() throws {
        let source = "  𠮷野， AI。 "
        let spans: [TranscriptWordTiming.Span] = [
            .init(range: (source as NSString).range(of: "𠮷野"), start: 0.2, end: 0.6),
            .init(range: (source as NSString).range(of: "AI"), start: 0.9, end: 1.1)
        ]
        let text = source.trimmingCharacters(in: .whitespaces)
        let timing = try XCTUnwrap(TranscriptWordTiming(source: source, text: text, spans: spans))
        XCTAssertEqual(timing.starts, [0.2, 0.2, 0.2, 0.2, 0.9, 0.9, 0.9])
        XCTAssertNil(TranscriptWordTiming(source: source, text: text, spans: Array(spans.prefix(1))))
    }

    func testEditingTranscriptInvalidatesWordTimesEvenAtTheSameLength() {
        var row = TranscriptSegment(id: "row", startTime: 0, endTime: 2, text: "标准其实",
                                    speakerLabel: "A", isFinal: true,
                                    tokenTimestamps: [0.1, 0.1, 1.1, 1.1], lastTokenDuration: 0.3)
        row.text = "标准其实"
        XCTAssertNotNil(row.tokenTimestamps)
        row.text = "实际情况"
        XCTAssertNil(row.tokenTimestamps)
        XCTAssertEqual(row.lastTokenDuration, 0)
    }

    func testSpeechResultAccumulatorStitchesSyntheticPeriodAndPreservesRealPause() {
        var accContinuous = SpeechResultAccumulator()
        accContinuous.ingest(
            range: CMTimeRange(start: CMTime(seconds: 0.0, preferredTimescale: 1000),
                               duration: CMTime(seconds: 2.0, preferredTimescale: 1000)),
            isFinal: true,
            attributed: AttributedString("今天评审管理系。")
        )
        // 间隔仅 80ms (< 180ms)：属于连续发音跨包伪句号，应自动剥离前句末尾句号
        accContinuous.ingest(
            range: CMTimeRange(start: CMTime(seconds: 2.08, preferredTimescale: 1000),
                               duration: CMTime(seconds: 1.5, preferredTimescale: 1000)),
            isFinal: true,
            attributed: AttributedString("统架构设计。")
        )
        let stitched = accContinuous.mergedOfflineOutput()
        XCTAssertEqual(stitched.text, "今天评审管理系统架构设计。")

        // 间隔 480ms (>= 180ms)：属于真实句间停顿，必须保留前句末尾句号
        var accPaused = SpeechResultAccumulator()
        accPaused.ingest(
            range: CMTimeRange(start: CMTime(seconds: 0.0, preferredTimescale: 1000),
                               duration: CMTime(seconds: 2.0, preferredTimescale: 1000)),
            isFinal: true,
            attributed: AttributedString("今天先确认预算。")
        )
        accPaused.ingest(
            range: CMTimeRange(start: CMTime(seconds: 2.48, preferredTimescale: 1000),
                               duration: CMTime(seconds: 1.8, preferredTimescale: 1000)),
            isFinal: true,
            attributed: AttributedString("下周一正式上线。")
        )
        let paused = accPaused.mergedOfflineOutput()
        XCTAssertEqual(paused.text, "今天先确认预算。下周一正式上线。")
    }

    func testSpeechResultAccumulatorMonotonicLexicalCursorAndFillerGuard() {
        var acc = SpeechResultAccumulator()
        let r1 = CMTimeRange(
            start: CMTime(seconds: 0.0, preferredTimescale: 1000),
            duration: CMTime(seconds: 1.2, preferredTimescale: 1000)
        )
        acc.ingest(range: r1, isFinal: false, attributed: AttributedString("我们开始"))
        XCTAssertEqual(acc.takeUnconsumedText(), "我们开始")
        // 再次拉取无新增词时应返回空串，绝不重复吐字
        XCTAssertEqual(acc.takeUnconsumedText(), "")

        // 同一语段修正并增长为定稿句时，仅吐出新增后缀
        let r1Final = CMTimeRange(
            start: CMTime(seconds: 0.0, preferredTimescale: 1000),
            duration: CMTime(seconds: 2.4, preferredTimescale: 1000)
        )
        acc.ingest(range: r1Final, isFinal: true, attributed: AttributedString("我们开始讨论产品方案。"))
        XCTAssertEqual(acc.takeUnconsumedText(), "讨论产品方案。")

        // 短语气词幻觉过滤契约
        XCTAssertTrue(SpeechResultAccumulator.isShortFillerHallucination("嗯。"))
        XCTAssertTrue(SpeechResultAccumulator.isShortFillerHallucination("uh"))
        XCTAssertFalse(SpeechResultAccumulator.isShortFillerHallucination("嗯，同意这个方案"))
    }

    // MARK: - 2. 远场音频去敲击尖峰、闷音预加重与热词解析测试

    func testFarFieldAudioEnhancerSuppressesSpikeAndBoostsMuffledSpeech() {
        let sampleRate = 16000
        let count = sampleRate // 1.0s
        // 构造低频主导的远场闷音信号 (220Hz 正弦波，幅值 0.015) + 单个 0.96 桌面敲击尖峰
        var samples = (0..<count).map { i -> Float in
            0.015 * sinf(2.0 * .pi * 220.0 * Float(i) / Float(sampleRate))
        }
        samples[500] = 0.96

        let despiked = FarFieldAudioEnhancer.suppressIsolatedImpulseSpikes(samples)
        XCTAssertLessThan(abs(despiked[500]), 0.25, "孤立微秒级桌面敲击尖峰应被有效压制")

        let beforeHFRatio = FarFieldAudioEnhancer.highFrequencyEnergyRatio(despiked)
        let enhanced = FarFieldAudioEnhancer.prepareForASR(samples, isFarField: true, boostQuietSpeech: true)
        let afterHFRatio = FarFieldAudioEnhancer.highFrequencyEnergyRatio(enhanced)
        let afterRMS = FarFieldAudioEnhancer.computeRMS(enhanced)

        XCTAssertGreaterThan(afterHFRatio, beforeHFRatio, "远场闷音预加重后高频差分能量占比应提升")
        XCTAssertGreaterThan(afterRMS, 0.025, "远场弱音经软膝增益后应达到识别器适宜电平")

        let pcm = FarFieldAudioEnhancer.makePCMBuffer(from: enhanced, sampleRate: Double(sampleRate))
        XCTAssertNotNil(pcm)
        XCTAssertEqual(Int(pcm?.frameLength ?? 0), count)
    }

    func testAppleSpeechHotwordContextualStringsParser() {
        let raw = "AuraNote 5, 阿里云百炼:3.5\nVoxNotes；Qwen-Audio 2.0, AuraNote"
        let parsed = AppleSpeechService.parseContextualStrings(from: raw)
        XCTAssertEqual(parsed, ["AuraNote", "阿里云百炼", "VoxNotes", "Qwen-Audio"])
    }

    // MARK: - 3. 声纹全局凝聚层次聚类（房间混响中心化 + 长会议次要参会人保护）测试

    func testGlobalAgglomerativeRefinementSeparatesReverbCoupledSpeakers() {
        // 构造共享强房间混响共模偏置 [0.90, ...] 的两位说话人（原始余弦相似度高达 ~0.95，直接聚类极易粘连）
        var embeddings: [[Float]] = []
        var durations: [Double] = []

        for i in 0..<6 {
            let jitter = Float(i) * 0.004
            embeddings.append([0.90, 0.24 + jitter, -0.18, 0.05])
            durations.append(3.2)
        }
        for i in 0..<6 {
            let jitter = Float(i) * 0.004
            embeddings.append([0.90, -0.24 - jitter, 0.19, -0.04])
            durations.append(3.0)
        }

        let refined = IncrementalSpeakerClustering.performGlobalAgglomerativeRefinement(
            embeddings: embeddings,
            durations: durations,
            distanceThreshold: 0.88,
            enableMicroPruning: true,
            useMeanCentering: true
        )

        XCTAssertEqual(refined.labels.count, 12)
        let firstGroupLabel = refined.labels[0]
        let secondGroupLabel = refined.labels[6]
        XCTAssertNotEqual(firstGroupLabel, secondGroupLabel, "去混响均值中心化 + AHC 应精准拆开共享房间混响的两位说话人")
        XCTAssertTrue(refined.labels[0..<6].allSatisfy { $0 == firstGroupLabel })
        XCTAssertTrue(refined.labels[6..<12].allSatisfy { $0 == secondGroupLabel })

        // 对照断言：单人独白含均匀轻微抖动时，绝不应因均值中心化被误拆为多人
        let soloEmbeddings: [[Float]] = (0..<8).map { i in
            let angle = Float(i) * 0.785
            return [0.92, 0.04 * cosf(angle), 0.04 * sinf(angle), 0.02]
        }
        let soloRefined = IncrementalSpeakerClustering.performGlobalAgglomerativeRefinement(
            embeddings: soloEmbeddings,
            durations: Array(repeating: 2.5, count: 8),
            distanceThreshold: 0.88,
            enableMicroPruning: true,
            useMeanCentering: true
        )
        XCTAssertEqual(Set(soloRefined.labels).count, 1, "单人独白不应被均值中心化误拆为多人")
    }

    func testCenteringIgnoresIndividualEmbeddingMagnitudes() {
        let directions: [[Float]] = [[1, 0], [0.5, sqrt(0.75)]]
        for count in [6, LongSessionClusteringPolicy.longSessionMinSampleCount] {
            let original = (0..<count).map { directions[$0 % 2] }
            let scaled = original.enumerated().map { index, vector in
                vector.map { $0 * Float(index + 1) }
            }
            let expected = LongSessionClusteringPolicy.balancedMeanCenterAndNormalize(original)
            let actual = LongSessionClusteringPolicy.balancedMeanCenterAndNormalize(scaled)
            XCTAssertEqual(actual.count, expected.count)
            for (left, right) in zip(actual, expected) {
                XCTAssertEqual(FastAgglomerativeClusterer.cosineDistance(left, right), 0, accuracy: 0.00001)
            }
        }
    }

    func testLongSessionPreservesDistinctSpeakersWithLargeEmbeddingMagnitudes() {
        let count = LongSessionClusteringPolicy.longSessionMinSampleCount
        let first: [Float] = [10, 0]
        let second: [Float] = [5, sqrt(75)]
        let embeddings = (0..<count).map { $0.isMultiple(of: 2) ? first : second }
        let result = IncrementalSpeakerClustering.performGlobalAgglomerativeRefinement(
            embeddings: embeddings,
            durations: Array(repeating: 2, count: count)
        )
        XCTAssertEqual(result.labels.count, count)
        XCTAssertEqual(Set(result.labels).count, 2)
        for index in result.labels.indices {
            XCTAssertEqual(result.labels[index], result.labels[index % 2])
        }
    }

    func testLongSessionPolicyCapsDominantThresholdAndProtectsSecondarySpeaker() {
        // 2 小时会议（7200s 有效语音）：主干门槛必须对数封顶于 <= 45.0s，防止 4% = 288s 吞掉少言参会人
        let cap = LongSessionClusteringPolicy.effectiveDominantMinDuration(totalSpeech: 7200.0, baseMinDuration: 3.5)
        XCTAssertLessThanOrEqual(cap, 45.0)
        XCTAssertGreaterThan(cap, 25.0)

        let mainSpeakerSamples: [[Float]] = (0..<10).map { i in
            FastAgglomerativeClusterer.l2Normalize([0.95, 0.05 + Float(i) * 0.005, 0.0, 0.0])
        }
        let secondarySpeakerReliable: [[Float]] = [
            FastAgglomerativeClusterer.l2Normalize([0.05, 0.96, 0.12, 0.0]),
            FastAgglomerativeClusterer.l2Normalize([0.07, 0.95, 0.10, 0.02]),
            FastAgglomerativeClusterer.l2Normalize([0.04, 0.97, 0.11, -0.01])
        ]
        XCTAssertTrue(
            LongSessionClusteringPolicy.shouldRetainSecondarySpeaker(
                reliableEmbeddings: secondarySpeakerReliable,
                mainSampleEmbeddings: mainSpeakerSamples
            ),
            "声纹内聚且与主讲人显著分离的少言真实参会人应受保护免于吞并"
        )
    }

    // MARK: - Acoustic speaker handoffs

    private let handoffTurns = [
        DiarizedSegment(speakerId: "A", startTime: 0, endTime: 2),
        DiarizedSegment(speakerId: "B", startTime: 2, endTime: 4)
    ]

    private func handoffAudio() -> [Float] {
        var audio = [Float](repeating: 0.2, count: 4000)
        audio.replaceSubrange(1900..<2100, with: repeatElement(Float.zero, count: 200))
        return audio
    }

    func testUnpunctuatedHandoffPreservesWordGroupsAndIgnoresEarlierPunctuation() throws {
        let boundaries = SpeakerTurnBoundary.detect(in: handoffAudio(), sampleRate: 1000, turns: handoffTurns)
        XCTAssertEqual(try XCTUnwrap(boundaries.first).time, 2, accuracy: 0.011)
        for prefix in ["应急通信标准", "3.14%，应急通信标准"] {
            let first = Array(repeating: 0.5, count: prefix.count - 2) + [1.64, 1.64]
            let row = TranscriptSegment(id: "row", startTime: 0.1, endTime: 4, text: prefix + "其实是下一句",
                                        speakerLabel: "?", isFinal: true,
                                        tokenTimestamps: first + [1.96, 1.96, 2.7, 3, 3, 3])
            let parts = SpeakerAlignmentService.align(transcripts: [row], diarization: handoffTurns, turnBoundaries: boundaries)
            XCTAssertEqual(parts.map(\.text), [prefix, "其实是下一句"])
            XCTAssertEqual(parts.map(\.speakerLabel), ["A", "B"])
            XCTAssertEqual(parts.first?.id, row.id)
            XCTAssertEqual(parts.first?.endTime, parts.last?.startTime)
            XCTAssertTrue(parts.allSatisfy { $0.tokenTimestamps?.count == $0.text.count })
            XCTAssertEqual(SpeakerAlignmentService.align(transcripts: parts, diarization: handoffTurns, turnBoundaries: boundaries), parts)
        }
    }

    func testShortWordBeforePauseStaysWithFirstSpeaker() {
        let turns = [DiarizedSegment(speakerId: "A", startTime: 0, endTime: 1.06),
                     DiarizedSegment(speakerId: "B", startTime: 1.06, endTime: 2.5)]
        let change = SpeakerTurnBoundary(left: turns[0], right: turns[1], pause: 1.0..<1.12)
        let row = TranscriptSegment(id: "row", startTime: 0, endTime: 2.5, text: "这样吧收到",
                                    speakerLabel: "?", isFinal: true, tokenTimestamps: [0.3, 0.3, 0.95, 1.20, 1.20])
        XCTAssertEqual(SpeakerTurnSubsplitter.splitSegments([row], boundaries: [change]).map(\.text), ["这样吧", "收到"])
    }

    func testPauseRequiresSpeakerChangeAndSpeechOnBothSides() {
        let same = handoffTurns.map { DiarizedSegment(speakerId: "A", startTime: $0.startTime, endTime: $0.endTime) }
        let overlap = [handoffTurns[0], DiarizedSegment(speakerId: "B", startTime: 1, endTime: 4)]
        for turns in [same, overlap] {
            XCTAssertTrue(SpeakerTurnBoundary.detect(in: handoffAudio(), sampleRate: 1000, turns: turns).isEmpty)
        }
        for level: Float in [0, 0.2] {
            XCTAssertTrue(SpeakerTurnBoundary.detect(in: [Float](repeating: level, count: 4000), sampleRate: 1000, turns: handoffTurns).isEmpty)
        }
    }

    func testInsufficientWordTimingKeepsMixedRowIntactAndPreservesManualAssignments() {
        let boundaries = SpeakerTurnBoundary.detect(in: handoffAudio(), sampleRate: 1000, turns: handoffTurns)
        var row = TranscriptSegment(id: "row", startTime: 0.1, endTime: 4, text: "标准。其实",
                                    speakerLabel: "A", isFinal: true)
        for unreliable: [Double]? in [nil, [0.1], [0.1, 0.1, 0.1, 0.1, 0.1], [1.9, 0.1, 1.9, 2, 2]] {
            row.tokenTimestamps = unreliable
            let result = SpeakerAlignmentService.align(transcripts: [row], diarization: handoffTurns, turnBoundaries: boundaries)
            XCTAssertEqual(result.map(\.text), [row.text])
            XCTAssertEqual(result.map(\.speakerLabel), ["?"])
        }
        row.isManualEdit = true
        XCTAssertEqual(SpeakerAlignmentService.align(transcripts: [row], diarization: handoffTurns, turnBoundaries: boundaries), [row])
    }

    func testSpeakerMatcherRejectsAmbiguousNearTieMargin() {
        let ambiguousSpeaker: [String: [Float]] = [
            "Speaker_A": [0.72, 0.69, 0.0]
        ]
        // 两位联系人与 Speaker_A 余弦相似度极为接近（差距 < 0.08 安全余量），绝不可武断自动改名
        let closeContacts: [(id: String, name: String, embedding: [Float])] = [
            (id: "c1", name: "张总", embedding: [0.75, 0.66, 0.0]),
            (id: "c2", name: "李总", embedding: [0.68, 0.73, 0.0])
        ]

        let result = SpeakerMatcher.match(
            embeddings: ambiguousSpeaker,
            against: closeContacts
        )
        XCTAssertTrue(result.highConfidence.isEmpty, "Top-1 与 Top-2 相似度差不足 0.08 时应拒绝高置信自动绑定，防张冠李戴")
    }

    // MARK: - 5. 网关 AppTransaction JWS 首装赠礼握手请求契约测试

    private final class QuotaJWSProtocol: URLProtocol {
        nonisolated(unsafe) static var capturedMethod: String?
        nonisolated(unsafe) static var capturedBody: [String: Any]?
        nonisolated(unsafe) static var capturedAppId: String?

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Self.capturedMethod = request.httpMethod
            Self.capturedAppId = request.value(forHTTPHeaderField: "X-App-Id")
            if let body = request.httpBody {
                Self.capturedBody = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            } else if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buf = [UInt8](repeating: 0, count: 1024)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buf, maxLength: buf.count)
                    if n > 0 { data.append(buf, count: n) } else { break }
                }
                Self.capturedBody = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            }

            let payload: [String: Any] = [
                "success": true,
                "remainingSeconds": 7200,
                "totalPurchasedSeconds": 0,
                "totalConsumedSeconds": 0,
                "welcomeGranted": true,
                "welcomeSeconds": 7200,
                "recommendedProvider": "qwen"
            ]
            let data = try! JSONSerialization.data(withJSONObject: payload)
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    func testFetchQuotaSendsAppTransactionJWSToVerify2_0FirstDownload() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [QuotaJWSProtocol.self]
        let session = URLSession(configuration: cfg)
        let client = CloudQuotaGatewayClient(
            appId: "auranote",
            session: session,
            baseURL: "https://padap.cn"
        )

        let snap = try await client.fetchQuota(
            proof: AuraNoteAccountProof(appTransactionID: "10000", environment: .sandbox,
                                        signedTransaction: "eyJhbGciOiJFUzI1NiJ9.mock_app_tx.sig"),
            regionTag: "CN"
        )

        XCTAssertEqual(QuotaJWSProtocol.capturedMethod, "POST")
        XCTAssertEqual(QuotaJWSProtocol.capturedAppId, "auranote")
        XCTAssertEqual(QuotaJWSProtocol.capturedBody?["appTransactionJWS"] as? String, "eyJhbGciOiJFUzI1NiJ9.mock_app_tx.sig")
        XCTAssertEqual(snap.remainingSeconds, 7200)
        XCTAssertTrue(snap.welcomeGranted)
        XCTAssertEqual(snap.welcomeSeconds, 7200)
    }
}
