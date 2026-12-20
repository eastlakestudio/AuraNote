import XCTest
@testable import AuraNote

final class OfflineDiarizationEngineTests: XCTestCase {
    #if os(macOS) && arch(arm64)
    @MainActor
    func testBundledCommunityModelTreatsSilenceAsACompleteAnalysis() async throws {
        let service = DiarizationService.shared
        let settings = SettingsManager.shared
        let savedDefaults = settings.defaults
        let suite = "OfflineDiarizationEngineTests." + UUID().uuidString
        settings.defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            settings.defaults.removePersistentDomain(forName: suite)
            settings.defaults = savedDefaults
        }
        XCTAssertEqual(settings.offlineDiarizationEngine, .community1)
        let silence = [Float](repeating: 0, count: 16_000 * 8)
        // The alignment entry point already received the audio. A second disk read would
        // indicate that the valid, empty Community-1 result fell through to the old pipeline.
        let unusedURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let result = try await service.diarizeForAlignment(audioURL: unusedURL, samples: silence)

        XCTAssertEqual(result.engine, .community1)
        XCTAssertTrue(result.segments.isEmpty)
        XCTAssertTrue(result.embeddings.isEmpty)

        settings.offlineDiarizationEngine = .classic
        settings.defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertEqual(settings.offlineDiarizationEngine, .classic)
    }
    #endif

    func testExplicitClassicChoiceReportsClassicEngine() async throws {
        let silence = [Float](repeating: 0, count: 16_000)
        let result = try await DiarizationService.shared.diarizeWithEmbeddings(samples: silence, engine: .classic)

        XCTAssertEqual(result.engine, .classic)
        XCTAssertTrue(result.segments.isEmpty)
        XCTAssertTrue(result.embeddings.isEmpty)
    }

    func testContactWindowsKeepOnlySoloSpeechEvenWithOverlappingTurnsFromTheSameSpeaker() throws {
        let samples = [Float](repeating: 0.2, count: 16_000 * 8)
        let turns = [
            DiarizedSegment(speakerId: "A", startTime: 1, endTime: 5),
            DiarizedSegment(speakerId: "A", startTime: 0, endTime: 3),
            DiarizedSegment(speakerId: "B", startTime: 3, endTime: 8)
        ]
        let windows = try CommunitySpeakerVoiceprints.windows(turns: turns, samples: samples)

        XCTAssertEqual(windows["A"], [1_920..<46_080])       // A alone at 0–3 s
        XCTAssertEqual(windows["B"], [81_920..<126_080])    // B alone at 5–8 s
    }

    func testForeignOrInvalidEmbeddingCannotBecomeAContactVoiceprint() throws {
        let samples = [Float](repeating: 0.2, count: 16_000 * 3)
        let turns = [DiarizedSegment(speakerId: "A", startTime: 0, endTime: 3)]
        for invalid in [[Float](repeating: 1, count: 256),
                        [Float](repeating: .nan, count: 512),
                        [Float](repeating: 0, count: 512)] {
            let result = try CommunitySpeakerVoiceprints.centroids(turns: turns, samples: samples) { _ in invalid }
            XCTAssertTrue(result.isEmpty)
        }
    }

    func testShortTurnKeepsItsMeetingLabelWithoutAContactVoiceprint() throws {
        let samples = [Float](repeating: 0.2, count: 16_000)
        let turns = [DiarizedSegment(speakerId: "Speaker_A", startTime: 0, endTime: 1)]
        let embeddings = try CommunitySpeakerVoiceprints.centroids(turns: turns, samples: samples) { _ in
            XCTFail("An isolated one-second reply has no eligible contact window")
            return []
        }
        let transcript = TranscriptSegment(id: "reply", startTime: 0, endTime: 1,
                                          text: "嗯。", speakerLabel: "?", isFinal: true)
        let known = VoiceprintProfile(id: "contact", name: "Known", embedding: [Float](repeating: 1, count: 512))
        let parent = VoiceprintProfile(id: "parent", name: "Speaker_A", embedding: known.embedding,
                                      sourceType: .parentMeeting)
        let diarization = DiarizationOutput(segments: turns, embeddings: embeddings, engine: .community1)
        for (profiles, expected) in [([known], "Speaker_A"), ([known, parent], "Speaker_B")] {
            let result = OfflineVoiceprintAttributor.attribute(segments: [transcript], diarization: diarization,
                                                               profiles: profiles)
            XCTAssertEqual(result.segments.first?.speakerLabel, expected)
            XCTAssertNil(result.segments.first?.contactId)
            XCTAssertEqual(result.anonymousLabels, [expected])
            XCTAssertTrue(result.embeddings.isEmpty)
        }
    }
}
