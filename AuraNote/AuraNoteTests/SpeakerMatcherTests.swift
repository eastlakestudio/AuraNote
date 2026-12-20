import XCTest
@testable import AuraNote

final class SpeakerMatcherTests: XCTestCase {

    func testFinalAlignmentDropsUncoveredLiveGroupAndItsContact() {
        let transcript = [
            TranscriptSegment(id: "first", startTime: 0, endTime: 1, text: "first", speakerLabel: "Speaker_A", contactId: "live-a", isFinal: true),
            TranscriptSegment(id: "gap", startTime: 2, endTime: 3, text: "gap", speakerLabel: "Speaker_12345", contactId: "live-b", isFinal: true),
            TranscriptSegment(id: "last", startTime: 4, endTime: 5, text: "last", speakerLabel: "Speaker_C", contactId: "live-c", isFinal: true)
        ]
        let turns = [DiarizedSegment(speakerId: "Speaker_A", startTime: 0, endTime: 1),
                     DiarizedSegment(speakerId: "Speaker_A", startTime: 4, endTime: 5)]

        let result = SpeakerAlignmentService.align(transcripts: transcript, diarization: turns)
        XCTAssertEqual(result.map(\.speakerLabel), ["Speaker_A", "?", "Speaker_A"])
        XCTAssertEqual(result.map(\.contactId), [nil, nil, nil])
        XCTAssertEqual(result.map(\.text), transcript.map(\.text))
        XCTAssertEqual(result.map(\.id), transcript.map(\.id))
        let interim = SpeakerAlignmentService.align(transcripts: transcript, diarization: turns, isFinal: false)
        XCTAssertEqual(interim[1], transcript[1])
        XCTAssertEqual(SpeakerAlignmentService.align(transcripts: transcript, diarization: []), transcript)
    }

    func testFinalAlignmentKeepsTwoSpeakersAndManualAssignments() {
        let transcript = [
            TranscriptSegment(id: "left", startTime: 0, endTime: 1, text: "one", speakerLabel: "Amy", contactId: "amy", isFinal: true),
            TranscriptSegment(id: "right", startTime: 2, endTime: 3, text: "two", speakerLabel: "Speaker_A", contactId: "live-a", isFinal: true),
            TranscriptSegment(id: "manual", startTime: 3, endTime: 5, text: "my assignment", speakerLabel: "Speaker_A", contactId: "chosen", isFinal: true, isManualEdit: true),
            TranscriptSegment(id: "name", startTime: 8, endTime: 9, text: "name", speakerLabel: "Ben", contactId: "ben", isFinal: true)
        ]
        let turns = [DiarizedSegment(speakerId: "Speaker_A", startTime: 0, endTime: 1),
                     DiarizedSegment(speakerId: "Speaker_B", startTime: 2, endTime: 5)]

        let result = SpeakerAlignmentService.align(transcripts: transcript, diarization: turns)
        XCTAssertEqual(result.map(\.speakerLabel), ["Speaker_A", "Speaker_B", "Speaker_A", "Ben"])
        XCTAssertEqual(result.map(\.contactId), [nil, nil, "chosen", "ben"])
        XCTAssertEqual(result[2], transcript[2])
    }

    func testEquallyOverlappingFinalSpeakersLeaveAnonymousSentenceUnassigned() {
        let gap = TranscriptSegment(id: "ambiguous", startTime: 0, endTime: 1, text: "who?",
                                    speakerLabel: "Speaker_A", contactId: "old", isFinal: true)
        let turns = [DiarizedSegment(speakerId: "Speaker_A", startTime: 0, endTime: 1),
                     DiarizedSegment(speakerId: "Speaker_B", startTime: 0, endTime: 1)]
        for order in [turns, Array(turns.reversed())] {
            let aligned = SpeakerAlignmentService.align(transcripts: [gap], diarization: order)
            XCTAssertEqual(aligned.first?.speakerLabel, "?")
            XCTAssertNil(aligned.first?.contactId)
        }
    }

    func testFinalSpeakerAlignmentKeepsOnlyExplicitCorrections() {
        let automatic = TranscriptSegment(id: "live", startTime: 0, endTime: 6, text: "draft",
                                          speakerLabel: "Old contact", contactId: "old", isFinal: true)
        let correction = TranscriptSegment(id: "edited", startTime: 3, endTime: 6, text: "edited",
                                           speakerLabel: "Alice", contactId: "alice", isFinal: true, isManualEdit: true)
        let final = [
            TranscriptSegment(id: "a", startTime: 0, endTime: 3, text: "first", speakerLabel: "Speaker_B", isFinal: true),
            TranscriptSegment(id: "b", startTime: 3, endTime: 6, text: "second", speakerLabel: "Speaker_A", isFinal: true),
            TranscriptSegment(id: "c", startTime: 7, endTime: 9, text: "third", speakerLabel: "Speaker_A", isFinal: true)
        ]

        let restored = SpeakerAlignmentService.restoreSpeakerEdits(in: final, from: [automatic, correction], globalRenames: [:])
        XCTAssertEqual(restored.map(\.speakerLabel), ["Speaker_B", "Alice", "Speaker_A"])
        XCTAssertEqual(restored.map(\.contactId), [nil, "alice", nil])
        XCTAssertEqual(restored.map(\.isManualEdit), [false, true, false])
        XCTAssertEqual(restored.map(\.text), final.map(\.text))
    }

    func testGlobalRenameFollowsTheFinalSpeakerWhenClusterIDsSwap() {
        let edit = TranscriptSegment(id: "old", startTime: 0, endTime: 3, text: "draft",
                                     speakerLabel: "Alice", isFinal: true, isManualEdit: true)
        let final = [
            TranscriptSegment(id: "a", startTime: 0, endTime: 3, text: "first", speakerLabel: "Speaker_B", isFinal: true),
            TranscriptSegment(id: "b", startTime: 3, endTime: 6, text: "second", speakerLabel: "Speaker_A", isFinal: true),
            TranscriptSegment(id: "c", startTime: 7, endTime: 9, text: "third", speakerLabel: "Speaker_B", isFinal: true)
        ]

        let restored = SpeakerAlignmentService.restoreSpeakerEdits(
            in: final, from: [edit], globalRenames: ["Speaker_A": ("Alice", "alice")]
        )
        XCTAssertEqual(restored.map(\.speakerLabel), ["Alice", "Speaker_A", "Alice"])
        XCTAssertEqual(restored.map(\.contactId), ["alice", nil, "alice"])
    }

    func testCosineSimilarity() {
        let vecA: [Float] = [1.0, 0.0, 0.0]
        let vecB: [Float] = [1.0, 0.0, 0.0]
        let vecC: [Float] = [0.0, 1.0, 0.0]

        let simSame = DiarizationService.cosineSimilarity(vecA, vecB)
        let simOrthogonal = DiarizationService.cosineSimilarity(vecA, vecC)

        XCTAssertEqual(simSame, 1.0, accuracy: 0.0001, "相同向量的余弦相似度应为 1.0")
        XCTAssertEqual(simOrthogonal, 0.0, accuracy: 0.0001, "正交向量的余弦相似度应为 0.0")
    }

    func testSpeakerMatcherWithKnownContacts() {
        let emb1: [Float] = [0.9, 0.1, 0.0]
        let emb2: [Float] = [0.0, 0.1, 0.9]

        let knownContacts: [(id: String, name: String, embedding: [Float])] = [
            (id: "c1", name: "UnitTest_UserA", embedding: [0.91, 0.09, 0.0]),
            (id: "c2", name: "UnitTest_UserB", embedding: [0.01, 0.08, 0.92])
        ]

        let newEmbeddings: [String: [Float]] = [
            "Speaker_0": emb1,
            "Speaker_1": emb2
        ]

        let result = SpeakerMatcher.match(embeddings: newEmbeddings, against: knownContacts)

        XCTAssertEqual(result.highConfidence.count, 2, "应成功匹配出 2 个高置信度联系人")
        XCTAssertEqual(result.highConfidence["Speaker_0"]?.name, "UnitTest_UserA")
        XCTAssertEqual(result.highConfidence["Speaker_1"]?.name, "UnitTest_UserB")
        XCTAssertTrue(result.matchedSpeakerIds.contains("Speaker_0"))
        XCTAssertTrue(result.matchedSpeakerIds.contains("Speaker_1"))
    }

    func testSpeakerMatcherWithPriorEmbeddings() {
        let embNew: [Float] = [0.8, 0.2, 0.1]

        let profiles: [VoiceprintProfile] = [
            VoiceprintProfile(id: "c1", name: "UnitTest_UserC", embedding: [0.1, 0.9, 0.0], sourceType: .contact),
            VoiceprintProfile(id: "spk_prev", name: "UnitTest_UserD", embedding: [0.82, 0.18, 0.1], sourceType: .priorSession)
        ]

        let newEmbeddings: [String: [Float]] = [
            "Speaker_New": embNew
        ]

        let result = SpeakerMatcher.match(embeddings: newEmbeddings, against: profiles)

        XCTAssertEqual(result.highConfidence.count, 1)
        XCTAssertEqual(result.highConfidence["Speaker_New"]?.name, "UnitTest_UserD")
        XCTAssertEqual(result.highConfidence["Speaker_New"]?.contactId, "spk_prev")
    }
}
