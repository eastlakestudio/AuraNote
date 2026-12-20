import XCTest
@testable import AuraNote

/// 跨会议身份解析与离线声纹归属（P1-1）
final class SpeakerIdentityAndAttributionTests: XCTestCase {

    private func segment(_ id: String, _ start: Double, _ end: Double, label: String = "?", manual: Bool = false) -> TranscriptSegment {
        TranscriptSegment(id: id, startTime: start, endTime: end, text: "spoken words", speakerLabel: label,
                          isFinal: true, isManualEdit: manual)
    }

    func testClusterWithoutVisibleSpeechCannotClaimAContact() {
        let aligned = [segment("a", 0, 2, label: "Speaker_A")]
        let embeddings: [String: [Float]] = ["Speaker_A": [0, 1, 0], "Speaker_B": [1, 0, 0]]
        let profiles = [VoiceprintProfile(id: "alice", name: "Alice", embedding: [1, 0, 0])]
        let result = SpeakerIdentityResolver.represented(alignedSegments: aligned, embeddings: embeddings, profiles: profiles)
        XCTAssertNil(result.labels["Speaker_B"], "没有对应文字的咳嗽、关门声簇不参与匹配")
        XCTAssertNil(result.labels["Speaker_A"])
        XCTAssertEqual(Set(result.embeddings.keys), ["Speaker_A"])
    }

    func testParentMeetingNameIsInheritedAndLocalCollisionIsRenumbered() {
        let profiles = SpeakerIdentityResolver.parentProfiles(from: ["Speaker_A": [0, 1]])
        XCTAssertEqual(profiles.first?.sourceType, .parentMeeting)
        let aligned = [segment("x", 0, 2, label: "Speaker_A"), segment("y", 3, 5, label: "Speaker_B")]
        let embeddings: [String: [Float]] = ["Speaker_A": [1, 0], "Speaker_B": [0, 1]]
        let result = SpeakerIdentityResolver.represented(alignedSegments: aligned, embeddings: embeddings, profiles: profiles)

        XCTAssertEqual(result.labels["Speaker_B"]?.name, "Speaker_A", "与父会议 Speaker_A 声纹一致的人沿用其名字")
        XCTAssertNil(result.labels["Speaker_B"]?.contactId ?? nil, "父会议说话人不是通讯录联系人")
        XCTAssertEqual(result.labels["Speaker_A"]?.name, "Speaker_B", "本场另一个人不能与父会议的 Speaker_A 同名")
        XCTAssertEqual(result.embeddings["Speaker_A"], [0, 1])
        XCTAssertEqual(result.embeddings["Speaker_B"], [1, 0])
    }

    func testAttributionAppliesContactsKeepsManualRowsAndKeysVoiceprintsByName() {
        let segments = [
            segment("s1", 0, 2),
            segment("s2", 3, 5),
            segment("s3", 6, 8, label: "Taylor", manual: true)
        ]
        let diarization = DiarizationOutput(
            segments: [
                DiarizedSegment(speakerId: "Speaker_A", startTime: 0, endTime: 2),
                DiarizedSegment(speakerId: "Speaker_B", startTime: 3, endTime: 5),
                DiarizedSegment(speakerId: "Speaker_A", startTime: 6, endTime: 8)
            ],
            embeddings: ["Speaker_A": [1, 0, 0], "Speaker_B": [0, 1, 0]]
        )
        let profiles = [VoiceprintProfile(id: "alice-id", name: "Alice", embedding: [1, 0, 0])]
        let result = OfflineVoiceprintAttributor.attribute(
            segments: segments,
            diarization: diarization,
            profiles: profiles,
            existingEmbeddings: ["Taylor": [0, 0, 1], "Old": [1, 1, 1]]
        )

        XCTAssertEqual(result.segments.map(\.speakerLabel), ["Alice", "Speaker_B", "Taylor"])
        XCTAssertEqual(result.segments.map(\.contactId), ["alice-id", nil, nil])
        XCTAssertEqual(result.matchedNames, ["Alice"])
        XCTAssertEqual(result.anonymousLabels, ["Speaker_B"])
        XCTAssertEqual(Set(result.embeddings.keys), ["Alice", "Speaker_B", "Taylor"], "手动指定的人保留已存声纹，过期键被丢弃")
    }
}
