import XCTest
@testable import AuraNote

/// 语音切片器与实时声纹批次时间轴（P0-1 / P1-2 / P1-5）
final class SpeechSliceAndBatchTimelineTests: XCTestCase {

    private let rate = 16000

    private func tone(_ seconds: Double, level: Float = 0.1) -> [Float] {
        (0..<Int(seconds * Double(rate))).map { level * (($0 % 2 == 0) ? 1 : -1) }
    }

    private func silence(_ seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * Double(rate)))
    }

    // MARK: - SpeechSliceCutter

    func testSlicesFollowSilenceAndMergeShortPauses() {
        let audio = silence(1) + tone(2) + silence(1) + tone(1) + silence(1)
        var options = SpeechSliceCutter.Options(maxDuration: 15, padding: 0)
        let separate = SpeechSliceCutter.intervals(samples: audio, sampleRate: rate, options: options)
        XCTAssertEqual(separate.count, 2)
        XCTAssertEqual(separate[0].start, 1.0, accuracy: 0.02)
        XCTAssertEqual(separate[0].end, 3.0, accuracy: 0.02)
        XCTAssertEqual(separate[1].start, 4.0, accuracy: 0.02)
        XCTAssertEqual(separate[1].end, 5.0, accuracy: 0.02)

        options.mergeGap = 1.5
        let merged = SpeechSliceCutter.intervals(samples: audio, sampleRate: rate, options: options)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].start, 1.0, accuracy: 0.02)
        XCTAssertEqual(merged[0].end, 5.0, accuracy: 0.02)

        XCTAssertTrue(SpeechSliceCutter.slices(samples: silence(3), sampleRate: rate, options: options).isEmpty)
    }

    func testLongSpeechIsCutAtQuietValleyWithinLimit() {
        // 40 秒持续发言，13.5 秒处有 0.1 秒的轻声低谷（短于停顿门限，不构成静音段）
        let audio = tone(13.5) + tone(0.1, level: 0.001) + tone(26.4)
        let options = SpeechSliceCutter.Options(maxDuration: 15, padding: 0)
        let slices = SpeechSliceCutter.intervals(samples: audio, sampleRate: rate, options: options)
        XCTAssertGreaterThanOrEqual(slices.count, 3)
        XCTAssertEqual(slices[0].end, 13.55, accuracy: 0.05, "应在能量谷底切开，而不是 15 秒处硬切")
        for slice in slices {
            XCTAssertLessThanOrEqual(slice.end - slice.start, 15.0001)
        }
        for (left, right) in zip(slices, slices.dropFirst()) {
            XCTAssertEqual(left.end, right.start, accuracy: 0.0001, "长段切开后首尾相接，不丢音频")
        }
    }

    func testPaddingNeverCrossesTheMidpointBetweenSlices() {
        let audio = tone(1) + silence(0.6) + tone(1)
        let options = SpeechSliceCutter.Options(maxDuration: 15, padding: 0.5)
        let slices = SpeechSliceCutter.intervals(samples: audio, sampleRate: rate, options: options)
        XCTAssertEqual(slices.count, 2)
        XCTAssertLessThanOrEqual(slices[0].end, slices[1].start + 0.0001)
        XCTAssertEqual(slices[0].start, 0, accuracy: 0.0001)
    }

    func testStreamingCloudEstimateMatchesTranscriptionAcrossPartialFramesAndLeases() {
        let burst = tone(0.41) + silence(1.7)
        let samples = Array(repeating: burst, count: 13).flatMap { $0 } + tone(0.59)
        var frames = SpeechSliceCutter.FrameEnergies(sampleRate: rate)
        samples.withUnsafeBufferPointer { buffer in
            for start in stride(from: 0, to: buffer.count, by: 707) {
                frames.append(UnsafeBufferPointer(rebasing: buffer[start..<min(start + 707, buffer.count)]))
            }
        }
        for provider in [OfficialCloudProvider.aliyunQwen, .microsoftMAI] {
            let options = OfficialCloudTranscriptionService.OfflinePlan.options(for: provider)
            let billing = SpeechSliceCutter.slices(samples: samples, sampleRate: rate, options: options)
            XCTAssertEqual(frames.slices(options: options), billing)
            let plan = OfficialCloudTranscriptionService.OfflinePlan(slices: billing, sampleRate: rate, provider: provider)
            XCTAssertEqual(plan.batches.count, provider == .aliyunQwen ? 2 : billing.count)
            XCTAssertEqual(plan.batches.first?.count, provider == .aliyunQwen ? 8 : 1)
            let rounded = plan.batches.map { batch in
                Int(ceil(Double(batch.reduce(0) { $0 + $1.count }) / Double(rate)))
            }
            XCTAssertEqual(plan.requiredSeconds, rounded.reduce(0, +))
            XCTAssertLessThan(plan.requiredSeconds, samples.count / rate)
        }
    }

    func testRerunRequiresEnoughKnownCreditForChargeableSpeech() {
        let usage = RetranscriptionUsage.estimated(92)
        XCTAssertTrue(usage.canStart(balance: 92))
        XCTAssertTrue(usage.isInsufficient(balance: 91))
        XCTAssertFalse(usage.canStart(balance: 91))
        XCTAssertFalse(usage.canStart(balance: nil))
        XCTAssertFalse(usage.isInsufficient(balance: nil))
        XCTAssertFalse(RetranscriptionUsage.estimated(0).canStart(balance: 100))
        XCTAssertFalse(RetranscriptionUsage.estimated(0).isInsufficient(balance: 0))
        XCTAssertFalse(RetranscriptionUsage.calculating.canStart(balance: 100))
        XCTAssertFalse(RetranscriptionUsage.unreadable.canStart(balance: 100))
    }

    // MARK: - VoiceprintBatchTimeline

    func testBatchTimelineInsertsGapsAndMapsBackToRecordingTime() {
        let timeline = VoiceprintBatchTimeline(chunks: [
            .init(id: "a", globalStart: 10, samples: tone(1)),
            .init(id: "b", globalStart: 20, samples: tone(0.5))
        ], gap: 0.4, sampleRate: rate)

        XCTAssertEqual(timeline.samples.count, rate + Int(0.4 * Double(rate)) + rate / 2)
        XCTAssertEqual(timeline.entries.map(\.chunkId), ["a", "b"])
        XCTAssertEqual(timeline.entries[1].localStart, 1.4, accuracy: 0.0001)

        let spanning = try? XCTUnwrap(timeline.globalInterval(localStart: 0.5, localEnd: 1.6))
        XCTAssertEqual(spanning?.start ?? 0, 10.5, accuracy: 0.0001)
        XCTAssertEqual(spanning?.end ?? 0, 20.2, accuracy: 0.0001)

        let pieces = timeline.pieces(localStart: 0.5, localEnd: 1.6)
        XCTAssertEqual(pieces.map(\.chunkId), ["a", "b"])
        XCTAssertEqual(pieces[0].start, 10.5, accuracy: 0.0001)
        XCTAssertEqual(pieces[0].end, 11.0, accuracy: 0.0001)
        XCTAssertEqual(pieces[1].start, 20.0, accuracy: 0.0001)
        XCTAssertEqual(pieces[1].end, 20.2, accuracy: 0.0001)

        XCTAssertNil(timeline.globalInterval(localStart: 1.05, localEnd: 1.35), "完全落在插入的静音里")
        XCTAssertTrue(timeline.pieces(localStart: 1.05, localEnd: 1.35).isEmpty)
    }

    func testOverlappingTurnsOfSameSpeakerAreMergedOnce() {
        let turns = [
            AudioRecorder.VoiceprintTurn(start: 0, end: 1, label: "Speaker_A", contactID: nil, embedding: [1]),
            AudioRecorder.VoiceprintTurn(start: 0.5, end: 1.5, label: "Speaker_A", contactID: nil, embedding: [1]),
            AudioRecorder.VoiceprintTurn(start: 2, end: 3, label: "Alice", contactID: "alice", embedding: [0])
        ]
        let merged = AudioRecorder.mergeOverlappingTurns(turns)
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].end, 1.5)
        XCTAssertEqual(merged[1].contactID, "alice")
    }
}
