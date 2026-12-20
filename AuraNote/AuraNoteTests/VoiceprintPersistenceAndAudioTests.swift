import AVFoundation
import XCTest
@testable import AuraNote

/// 联系人声纹演进、会议声纹改键、档案加载与音频采样（P1-1 / P1-3 / P1-4）
@MainActor
final class VoiceprintPersistenceAndAudioTests: XCTestCase {

    private func assertVector(_ actual: [Float]?, _ expected: [Float], _ message: String = "",
                              file: StaticString = #filePath, line: UInt = #line) {
        guard let actual else { return XCTFail("missing vector \(message)", file: file, line: line) }
        XCTAssertEqual(actual.count, expected.count, message, file: file, line: line)
        for (a, e) in zip(actual, expected) { XCTAssertEqual(a, e, accuracy: 0.0001, message, file: file, line: line) }
    }

    private func normalized(_ v: [Float]) -> [Float] { FastAgglomerativeClusterer.l2Normalize(v) }

    // MARK: - P1-4 球面滑动平均

    func testContactVoiceprintBlendRules() {
        assertVector(DatabaseManager.blendedContactEmbedding(existing: nil, new: [3, 4], newDuration: 1), [0.6, 0.8])
        XCTAssertNil(DatabaseManager.blendedContactEmbedding(existing: [1, 0], new: [0, 1], newDuration: 1.5),
                     "已有声纹时，2 秒以下的短样本不更新")
        assertVector(DatabaseManager.blendedContactEmbedding(existing: [10, 0], new: [0, 1], newDuration: 12),
                     normalized([0.8, 0.2]))
        assertVector(DatabaseManager.blendedContactEmbedding(existing: [1, 0], new: [0, 1], newDuration: 600),
                     normalized([0.6, 0.4]), "单场样本权重最多 0.4")
        assertVector(DatabaseManager.blendedContactEmbedding(existing: [1, 0, 0], new: [0, 1], newDuration: 30),
                     [0, 1], "维度变化时直接替换")
    }

    func testMergeContactEmbeddingBlendsAndAccumulatesDuration() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        let contact = Contact.create(name: "Alice")
        try db.saveContact(contact)
        try db.mergeContactEmbedding(contactId: contact.id, newEmbedding: [1, 0], newDuration: 10)
        try db.mergeContactEmbedding(contactId: contact.id, newEmbedding: [0, 1], newDuration: 30)
        assertVector(db.fetchContactEmbedding(contactId: contact.id), normalized([0.6, 0.4]))
        XCTAssertEqual(db.fetchContactEmbeddingDuration(contactId: contact.id), 40)
        try db.mergeContactEmbedding(contactId: contact.id, newEmbedding: [0, 1], newDuration: 1)
        XCTAssertEqual(db.fetchContactEmbeddingDuration(contactId: contact.id), 40, "过短样本不累计时长")
    }

    // MARK: - P1-1 会议声纹改键与档案

    func testMeetingVoiceprintRenameAndParentProfiles() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        let parent = Meeting.create(title: "Week 1")
        try db.createMeeting(parent)
        try db.saveMeetingEmbeddings(meetingId: parent.id, embeddings: ["Speaker_A": [1, 0], "Bob": [0, 1]])

        try db.renameMeetingEmbedding(meetingId: parent.id, from: "Speaker_A", to: "Alice")
        XCTAssertEqual(Set(db.fetchMeetingEmbeddings(meetingId: parent.id).keys), ["Alice", "Bob"])
        try db.renameMeetingEmbedding(meetingId: parent.id, from: "Alice", to: "Bob")
        assertVector(db.fetchMeetingEmbeddings(meetingId: parent.id)["Bob"], normalized([1, 1]), "同名合并取平均")
        try db.renameMeetingEmbedding(meetingId: parent.id, from: "Missing", to: "Bob")

        let contact = Contact.create(name: "Carol")
        try db.saveContact(contact)
        try db.saveContactEmbedding(contactId: contact.id, embedding: [0.5, 0.5])
        let withoutParent = db.fetchVoiceprintProfiles(parentMeetingId: nil)
        XCTAssertEqual(withoutParent.map(\.name), ["Carol"])
        let withParent = db.fetchVoiceprintProfiles(parentMeetingId: parent.id)
        XCTAssertEqual(Set(withParent.map(\.name)), ["Carol", "Bob"])
        XCTAssertEqual(withParent.first { $0.name == "Bob" }?.sourceType, .parentMeeting)
    }

    // MARK: - P1-3 采样与静态增益

    func testExportReplacesAnExistingFileOnlyAfterReadingTheOriginal() throws {
        let directory = try makeTemporaryDatabaseDirectory()
        let source = directory.appendingPathComponent("original.wav")
        let target = directory.appendingPathComponent("export.wav")
        let bytes = Data([1, 2, 3, 4])
        try bytes.write(to: source)
        try Data([7, 8]).write(to: target)
        try RecordingAudioReader.exportOriginal(from: source, to: target)
        XCTAssertEqual(try Data(contentsOf: target), bytes)
        try RecordingAudioReader.exportOriginal(from: source, to: source)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertThrowsError(try RecordingAudioReader.exportOriginal(from: directory.appendingPathComponent("missing.wav"), to: target))
        XCTAssertEqual(try Data(contentsOf: target), bytes)
    }

    func testAudioIsDecodedDirectlyAt16kHz() async throws {
        let url = try makeTemporaryDatabaseDirectory().appendingPathComponent("tone48k.wav")
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        buffer.frameLength = 48_000
        for i in 0..<48_000 {
            buffer.floatChannelData![0][i] = 0.3 * sin(2 * .pi * 440 * Float(i) / 48_000)
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }

        let samples = try await DiarizationService.shared.loadAudioSamples(url)
        XCTAssertEqual(Double(samples.count), 16_000, accuracy: 200)
        let peak = samples.map(abs).max() ?? 0
        XCTAssertEqual(peak, 0.3, accuracy: 0.03, "重采样不改变电平")
    }

    func testStaticASRGainRaisesQuietSpeechOnly() {
        let quiet: [Float] = [0.1, -0.05, 0.02]
        let raised = AudioLevelNormalizer.normalizedForASR(quiet, targetPeak: 0.7, maxGain: 30, noiseGate: 0.002)
        assertVector(raised, quiet.map { $0 * 7 }, "整段只用一个倍数")

        let noise: [Float] = [0.001, -0.0015]
        XCTAssertEqual(AudioLevelNormalizer.normalizedForASR(noise, targetPeak: 0.7, maxGain: 30, noiseGate: 0.002), noise)

        let loud: [Float] = [0.9, -0.2]
        XCTAssertEqual(AudioLevelNormalizer.normalizedForASR(loud, targetPeak: 0.7, maxGain: 30, noiseGate: 0.002), loud)

        let faint: [Float] = [0.005]
        assertVector(AudioLevelNormalizer.normalizedForASR(faint, targetPeak: 0.7, maxGain: 30, noiseGate: 0.002), [0.15],
                     "受最大增益限制")
    }
}
