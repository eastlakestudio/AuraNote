import XCTest
@testable import AuraNote

/// 聚类器阶跃停止与时间轴对齐、完成判定（P0-2 / P0-4）
final class DiarizationClusteringAndAlignmentTests: XCTestCase {

    private func unit(_ angle: Float) -> [Float] { [cos(angle), sin(angle)] }

    // MARK: - P0-2 首轮阶跃误停

    func testFirstMergeIsNotBlockedByAdaptiveJumpStop() {
        // 两条同人声纹距离 0.8：高于 0.85×0.88 的阶跃检查线，也大于阶跃量 0.2，但低于合并上限 0.88
        let pair: [[Float]] = [unit(0), [0.2, Float(0.96).squareRoot()]]
        let result = FastAgglomerativeClusterer.performAgglomerativeClustering(
            embeddings: pair, weights: [1, 1], distanceThreshold: 0.88, adaptiveJumpDelta: 0.2
        )
        XCTAssertEqual(Set(result.labels).count, 1, "尚未发生任何合并时不应触发阶跃停止")
    }

    func testJumpStopStillAppliesAfterAMerge() {
        // 前两条几乎相同（距离约 0.01），第三条与它们的平均距离约 0.80：合并前两条后距离骤增
        let close = [unit(0), unit(0.14), unit(1.44)]
        let withJump = FastAgglomerativeClusterer.performAgglomerativeClustering(
            embeddings: close, weights: [1, 1, 1], distanceThreshold: 0.88, adaptiveJumpDelta: 0.2
        )
        XCTAssertEqual(withJump.labels[0], withJump.labels[1])
        XCTAssertNotEqual(withJump.labels[0], withJump.labels[2], "已合并后距离骤增仍应停止")
        let withoutJump = FastAgglomerativeClusterer.performAgglomerativeClustering(
            embeddings: close, weights: [1, 1, 1], distanceThreshold: 0.88, adaptiveJumpDelta: nil
        )
        XCTAssertEqual(Set(withoutJump.labels).count, 1)
    }

    // MARK: - P0-4 时间轴对齐

    private func sentence(_ id: String, _ start: Double, _ end: Double, label: String = "?") -> TranscriptSegment {
        TranscriptSegment(id: id, startTime: start, endTime: end, text: "hello there", speakerLabel: label, isFinal: true)
    }

    func testSameSpeakerScoresAccumulateAcrossSplitTurns() {
        // 主讲人 A 被换气停顿切成两段，B 在中间插话且命中句子中点；A 的总得分更高
        let turns = [
            DiarizedSegment(speakerId: "Speaker_A", startTime: 0, endTime: 1.5),
            DiarizedSegment(speakerId: "Speaker_B", startTime: 1.5, endTime: 2.5),
            DiarizedSegment(speakerId: "Speaker_A", startTime: 2.5, endTime: 4.0)
        ]
        let aligned = SpeakerAlignmentService.align(transcripts: [sentence("s", 0, 4)], diarization: turns)
        XCTAssertEqual(aligned.first?.speakerLabel, "Speaker_A")
    }

    func testShortReplyFallsBackToNearbySpeaker() {
        let turns = [
            DiarizedSegment(speakerId: "Speaker_A", startTime: 0, endTime: 0.9),
            DiarizedSegment(speakerId: "Speaker_B", startTime: 2.5, endTime: 3.0)
        ]
        let gapOnly = SpeakerAlignmentService.align(transcripts: [sentence("gap", 1.0, 1.3)], diarization: turns)
        XCTAssertEqual(gapOnly.first?.speakerLabel, "Speaker_A", "0.1 秒间距内应回退到最近说话人")

        let sliver = SpeakerAlignmentService.align(transcripts: [sentence("sliver", 0.85, 1.15)], diarization: turns)
        XCTAssertEqual(sliver.first?.speakerLabel, "Speaker_A", "重叠不足时同样回退到最近说话人")

        let far = SpeakerAlignmentService.align(transcripts: [sentence("far", 5, 5.3)], diarization: turns)
        XCTAssertEqual(far.first?.speakerLabel, "?", "超过 0.8 秒的间距不做猜测")
    }

    func testTieStillLeavesSentenceUnassignedWithoutFallback() {
        let turns = [
            DiarizedSegment(speakerId: "Speaker_A", startTime: 0, endTime: 1),
            DiarizedSegment(speakerId: "Speaker_B", startTime: 0, endTime: 1)
        ]
        XCTAssertNil(SpeakerAlignmentService.resolveSpeaker(for: sentence("tie", 0, 1), in: turns, isFinal: true))
        XCTAssertNotNil(SpeakerAlignmentService.resolveSpeaker(for: sentence("tie", 0, 1), in: turns, isFinal: false))
    }

    // MARK: - 完成判定

    func testCompletionIgnoresIndividualUnknownSentences() {
        XCTAssertTrue(DiarizationCompletionPolicy.isComplete(diarizationSucceeded: true, hasUntranscribedSpeech: false))
        XCTAssertFalse(DiarizationCompletionPolicy.isComplete(diarizationSucceeded: false, hasUntranscribedSpeech: false))
        XCTAssertFalse(DiarizationCompletionPolicy.isComplete(diarizationSucceeded: true, hasUntranscribedSpeech: true))

        let partly = [sentence("a", 0, 1, label: "Speaker_A"), sentence("b", 1, 2, label: "?")]
        XCTAssertFalse(DiarizationCompletionPolicy.needsDiarization(partly))
        let none = [sentence("a", 0, 1), sentence("b", 1, 2, label: "")]
        XCTAssertTrue(DiarizationCompletionPolicy.needsDiarization(none))
        XCTAssertFalse(DiarizationCompletionPolicy.needsDiarization([]))
    }

    // MARK: - P0-3 资源闸门

    func testResetIsDeferredUntilLastOperationFinishes() {
        var gate = DiarizationResourceGate()
        XCTAssertTrue(gate.requestReset(), "无在途任务时立即释放")

        gate.begin()
        gate.begin()
        XCTAssertFalse(gate.requestReset())
        XCTAssertTrue(gate.pendingReset)
        XCTAssertFalse(gate.end(), "还有一个任务在途")
        XCTAssertTrue(gate.end(), "最后一个任务结束时执行延迟释放")
        XCTAssertFalse(gate.pendingReset)
        XCTAssertFalse(gate.end(), "多余的 end 不会再次触发释放")
        XCTAssertEqual(gate.activeOperations, 0)
    }
}
