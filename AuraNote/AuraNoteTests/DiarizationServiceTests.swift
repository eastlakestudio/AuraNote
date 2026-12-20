import XCTest
@testable import AuraNote

final class DiarizationServiceTests: XCTestCase {
    private let alternatingSpeakers: [[Float]] = [
        [1, 0, 0], [0, 1, 0], [1, 0, 0], [0, 1, 0]
    ]

    func testMissingEvidenceLeavesSpeakingTurnUnassigned() async {
        let clustering = IncrementalSpeakerClustering(mergeDistanceThreshold: 0.45)
        let empty = await clustering.addEmbedding([])
        _ = await clustering.addEmbedding([1, 0])
        let wrongDimension = await clustering.addEmbedding([1])
        let zero = await clustering.addEmbedding([0, 0])
        XCTAssertEqual([empty, wrongDimension, zero], ["?", "?", "?"])
        let turns = [DiarizedSegment(speakerId: "Speaker_A", startTime: 50, endTime: 60)]
        let segment = TranscriptSegment(id: "s", startTime: 0, endTime: 2, text: "hello", speakerLabel: "?", isFinal: true)
        XCTAssertEqual(SpeakerAlignmentService.align(transcripts: [segment], diarization: turns).first?.speakerLabel, "?")
        XCTAssertEqual(DiarizationService.assignSpeakerByOverlap(segStart: 0, segEnd: 2, speakerIntervals: turns), "?")
    }

    func testDistinctSpeakerWithOneLongTurnSurvivesFinalClustering() {
        let result = IncrementalSpeakerClustering.performGlobalAgglomerativeRefinement(
            embeddings: alternatingSpeakers + [[0, 0, 1]],
            durations: [3, 3, 3, 3, 8]
        )
        XCTAssertEqual(Set(result.labels).count, 3)
        XCTAssertEqual(result.labels[0], result.labels[2])
        XCTAssertEqual(result.labels[1], result.labels[3])
        XCTAssertEqual(result.centroids[result.labels[4]], [0, 0, 1])
    }

    func testShortIsolatedNoiseDoesNotCreateSpeaker() {
        let result = IncrementalSpeakerClustering.performGlobalAgglomerativeRefinement(
            embeddings: alternatingSpeakers + [[0, 0, 1]],
            durations: [3, 3, 3, 3, 0.4]
        )
        XCTAssertEqual(result.centroids.count, 2)
        XCTAssertEqual(Set(result.labels.prefix(4)).count, 2)
        XCTAssertEqual(result.labels.last, "?")
        XCTAssertNil(result.centroids["?"])
    }

    func testIsolatedShortTurnCannotCreateASecondSpeakerOrPolluteTheContactVoiceprint() {
        let main: [Float] = [1, 0, 0]
        for count in [1, 3, 10, 79] {
            let speech = Array(repeating: main, count: count)
            let durations = Array(repeating: 3.0, count: count)
            let baseline = IncrementalSpeakerClustering.performGlobalAgglomerativeRefinement(
                embeddings: speech, durations: durations
            )
            for short in [[Float(0), 1, 0], [0.95, 0.1, 0]] {
                let result = IncrementalSpeakerClustering.performGlobalAgglomerativeRefinement(
                    embeddings: [short] + speech, durations: [0.4] + durations
                )
                XCTAssertEqual(Set(result.labels.dropFirst()), ["Speaker_A"])
                XCTAssertEqual(result.labels.first, short[0] == 0 ? "?" : "Speaker_A")
                XCTAssertEqual(result.centroids, baseline.centroids)
            }
        }
    }

    func testDistinctRepeatedShortRepliesAndSingleReliableTurnSurvive() {
        let a: [Float] = [1, 0, 0], b: [Float] = [0, 1, 0], c: [Float] = [0, 0, 1]
        for duration in [0.4, 1.1] {
            let result = IncrementalSpeakerClustering.performGlobalAgglomerativeRefinement(
                embeddings: [a, b, c, a, b, c], durations: [3, 4, duration, 3, 4, duration]
            )
            XCTAssertEqual(result.centroids.count, 3)
            XCTAssertEqual(Array(result.labels.prefix(3)), Array(result.labels.suffix(3)))
            XCTAssertEqual(Set(result.labels.prefix(3)).count, 3)
        }
        let oneTurn = IncrementalSpeakerClustering.performGlobalAgglomerativeRefinement(
            embeddings: [a, b, a, a], durations: [3, 1.1, 3, 3]
        )
        XCTAssertEqual(oneTurn.centroids.count, 2)
        XCTAssertNotEqual(oneTurn.labels[1], oneTurn.labels[0])
    }

    func testUncorroboratedShortTurnsAloneHaveNoContactVoiceprint() {
        let result = IncrementalSpeakerClustering.performGlobalAgglomerativeRefinement(
            embeddings: [[1, 0], [0, 1]], durations: [0.35, 0.45]
        )
        XCTAssertEqual(result.labels, ["?", "?"])
        XCTAssertTrue(result.centroids.isEmpty)
    }

    func testFinalClusteringRespectsSpeakerMergeSetting() {
        let voices = alternatingSpeakers + [[0.6, 0, 0.8]]
        let durations = [3.0, 3, 3, 3, 8]
        let strict = IncrementalSpeakerClustering.performGlobalAgglomerativeRefinement(
            embeddings: voices, durations: durations, mergeDistance: 0.35
        )
        let standard = IncrementalSpeakerClustering.performGlobalAgglomerativeRefinement(
            embeddings: voices, durations: durations
        )
        let permissive = IncrementalSpeakerClustering.performGlobalAgglomerativeRefinement(
            embeddings: voices, durations: durations, mergeDistance: 0.55
        )
        XCTAssertEqual(Set(strict.labels).count, 3)
        XCTAssertEqual(Set(standard.labels).count, 3)
        XCTAssertEqual(Set(permissive.labels).count, 2)
    }

    func testPrepareSamplesWithContextLongSegment() {
        // 构造 10 秒音频采样
        let sampleRate = 16000
        let totalSamples = 10 * sampleRate
        let samples = (0..<totalSamples).map { Float($0) }

        // 2秒~4秒区间（时长 2.0s，大于 1.6s 目标）
        let result = DiarizationService.prepareSamplesWithContext(
            allSamples: samples,
            startSec: 2.0,
            endSec: 4.0,
            sampleRate: sampleRate,
            targetDuration: 1.6
        )

        XCTAssertEqual(result.count, 2 * sampleRate)
        XCTAssertEqual(result.first, Float(2 * sampleRate))
    }

    func testPrepareSamplesWithContextMiddleShortSegment() {
        let sampleRate = 16000
        let totalSamples = 10 * sampleRate
        let samples = (0..<totalSamples).map { Float($0) }

        // 5.0秒~5.5秒区间（0.5s 短句，需补至 1.6s 即 25600 采样点）
        let result = DiarizationService.prepareSamplesWithContext(
            allSamples: samples,
            startSec: 5.0,
            endSec: 5.5,
            sampleRate: sampleRate,
            targetDuration: 1.6
        )

        let targetCount = Int(1.6 * Double(sampleRate))
        XCTAssertEqual(result.count, targetCount)
    }

    func testPrepareSamplesWithContextBoundaryStart() {
        let sampleRate = 16000
        let totalSamples = 10 * sampleRate
        let samples = (0..<totalSamples).map { Float($0) }

        // 0.0秒~0.5秒区间（处于音频最开头）
        let result = DiarizationService.prepareSamplesWithContext(
            allSamples: samples,
            startSec: 0.0,
            endSec: 0.5,
            sampleRate: sampleRate,
            targetDuration: 1.6
        )

        let targetCount = Int(1.6 * Double(sampleRate))
        XCTAssertEqual(result.count, targetCount)
        XCTAssertEqual(result.first, 0.0)
    }

    func testPrepareSamplesWithContextShortAudioPadding() {
        let sampleRate = 16000
        // 音频总时长仅 0.5 秒（8000 个采样点）
        let totalSamples = Int(0.5 * Double(sampleRate))
        let samples = (0..<totalSamples).map { Float($0) }

        let result = DiarizationService.prepareSamplesWithContext(
            allSamples: samples,
            startSec: 0.0,
            endSec: 0.5,
            sampleRate: sampleRate,
            targetDuration: 1.6
        )

        let targetCount = Int(1.6 * Double(sampleRate))
        XCTAssertEqual(result.count, targetCount)
    }

    func testSubBoundaryOverlapAssignment() {
        // 验证多个相互独立的子句段能够在有静音间隙的情况下精准由 assignSpeakerByOverlap 归属各自声纹
        let subIntervals = [
            DiarizedSegment(speakerId: "Speaker_S1", startTime: 1.0, endTime: 2.2),
            DiarizedSegment(speakerId: "Speaker_S2", startTime: 5.0, endTime: 6.5)
        ]

        // 切割点 1：落在第一段内，不应受到中间静音 [2.2, 5.0] 污染
        let spk1 = DiarizationService.assignSpeakerByOverlap(
            segStart: 1.0, segEnd: 2.2,
            speakerIntervals: subIntervals
        )
        XCTAssertEqual(spk1, "Speaker_S1")

        // 切割点 2：落在第二段内
        let spk2 = DiarizationService.assignSpeakerByOverlap(
            segStart: 5.0, segEnd: 6.5,
            speakerIntervals: subIntervals
        )
        XCTAssertEqual(spk2, "Speaker_S2")
    }

    /// 验证纯净自镜像填充：绝对不从前后借取外部音频
    func testPrepareSamplesWithContextPureSelfReflect() {
        let sampleRate = 16000
        // 构造一段 10 秒音频，其中 2.0s~2.5s (8000 个采样) 赋值为特定值 999.0
        // 前后其他时间全部为 0.0
        var samples = [Float](repeating: 0.0, count: 10 * sampleRate)
        let startIdx = 2 * sampleRate
        let endIdx = Int(2.5 * Double(sampleRate))
        for i in startIdx..<endIdx {
            samples[i] = 999.0
        }

        // 调用 prepareSamplesWithContext 提取 2.0s~2.5s 并要求填充至 1.6s
        let result = DiarizationService.prepareSamplesWithContext(
            allSamples: samples,
            startSec: 2.0,
            endSec: 2.5,
            sampleRate: sampleRate,
            targetDuration: 1.6
        )

        XCTAssertEqual(result.count, Int(1.6 * Double(sampleRate)))
        // 验证：所有生成的样本必须 100% 为 999.0，绝对不能向前后借到 0.0
        let zeroCount = result.filter { $0 == 0.0 }.count
        XCTAssertEqual(zeroCount, 0, "自镜像填充中绝不应包含任何外部相邻采样的 0.0")
    }

    /// 验证 IncrementalSpeakerClustering 的 L2 范数归一化
    func testIncrementalClusteringL2Normalize() {
        let unnormalized: [Float] = [3.0, 4.0, 0.0]  // 模长为 5.0
        let normalized = IncrementalSpeakerClustering.l2Normalize(unnormalized)

        XCTAssertEqual(normalized[0], 0.6, accuracy: 0.0001)
        XCTAssertEqual(normalized[1], 0.8, accuracy: 0.0001)
        XCTAssertEqual(normalized[2], 0.0, accuracy: 0.0001)

        let norm = sqrt(normalized.reduce(0) { $0 + $1 * $1 })
        XCTAssertEqual(norm, 1.0, accuracy: 0.0001, "归一化后模长必须严格为 1.0")
    }

    /// 验证短句连续性平滑继承机制：消除极短词被打 "?" 或误判为新人
    func testIncrementalClusteringContinuityInheritance() async {
        let clustering = IncrementalSpeakerClustering(mergeDistanceThreshold: 0.45)

        // 第一句：长句 3.0 秒（0.0s ~ 3.0s），音色向量 A
        let embA: [Float] = [1.0, 0.0, 0.0]
        let label1 = await clustering.addEmbedding(embA, duration: 3.0, startTime: 0.0, endTime: 3.0)
        XCTAssertEqual(label1, "Speaker_A")

        // 第二句：短句 0.6 秒（3.2s ~ 3.8s，停顿仅 0.2s），音色略有轻微浮动 [0.92, 0.38, 0.0] (余弦距离约 0.08)
        let embShort: [Float] = [0.92, 0.38, 0.0]
        let label2 = await clustering.addEmbedding(embShort, duration: 0.6, startTime: 3.2, endTime: 3.8)
        // 必须连续性继承为 Speaker_A，绝不能被丢弃为 "?" 或创建 Speaker_B
        XCTAssertEqual(label2, "Speaker_A", "停顿很短的短句应平滑继承前一位活跃说话人")
    }
}
