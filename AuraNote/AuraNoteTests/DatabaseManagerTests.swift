import XCTest
@testable import AuraNote

extension XCTestCase {
    func makeTemporaryDatabaseDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AuraNoteTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock {
            try FileManager.default.removeItem(at: directory)
        }
        return directory
    }
}

@MainActor
final class DatabaseManagerTests: XCTestCase {

    private func isolateMeetingSettings() {
        let previous = SettingsManager.shared.defaults
        let suite = "MeetingSessionTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        SettingsManager.shared.defaults = defaults
        defaults.set(TranscriptionEngineType.officialCloud.rawValue, forKey: "transcription_engine")
        addTeardownBlock { @MainActor in
            SettingsManager.shared.defaults = previous
            defaults.removePersistentDomain(forName: suite)
        }
    }

    func testRecordingSheetStartsOnceWithChosenEngineAndFreshMetadata() async throws {
        isolateMeetingSettings()
        let directory = try makeTemporaryDatabaseDirectory()
        let db = DatabaseManager(dataDirectory: directory)
        let recorder = AudioRecorder()
        var services = RecordingViewModel.RecordingStartServices(recorder: recorder)
        services.audioDirectory = { directory }
        let permissionRequested = expectation(description: "Capture permission requested")
        var pending: CheckedContinuation<Bool, Never>?
        var captures = 0
        services.checkEngine = { engine, locale in
            XCTAssertEqual(engine, .localFunASR)
            XCTAssertEqual(locale, SettingsManager.shared.appleSpeechLocale)
            return .ready
        }
        services.requestPermission = {
            await withCheckedContinuation {
                pending = $0
                permissionRequested.fulfill()
            }
        }
        services.startCapture = { _, _, hotwords, officialHotwords, _, engine in
            XCTAssertEqual(engine, .localFunASR)
            XCTAssertTrue(hotwords.isEmpty)
            XCTAssertTrue(officialHotwords.isEmpty)
            captures += 1
        }
        let vm = RecordingViewModel(audioRecorder: recorder, databaseManager: db, recordingStart: services)
        vm.onTapStartRecording()
        XCTAssertEqual(vm.formTranscriptionEngine, .officialCloud)
        vm.formTitle = "Cancelled import"
        vm.formLocation = "Old location"
        vm.formAttendees = "Old attendee"
        vm.formHotwordCategories = ["__custom__"]
        vm.shouldExtendLastMeeting = true
        vm.selectedParentMeetingId = "old-id"
        vm.formCreatedAt = .distantPast
        vm.recordingMode = .importFile
        vm.showNewMeetingSheet = false

        let started = Date()
        vm.onTapStartRecording()
        XCTAssertEqual(vm.recordingMode, .liveRecording)
        let start = Task { await vm.startRecording(engine: .localFunASR, speechLocale: vm.formSpeechLocale) }
        await fulfillment(of: [permissionRequested], timeout: 3)
        XCTAssertTrue(vm.isStartingRecording)
        vm.onTapStartRecording()
        XCTAssertTrue(vm.showNewMeetingSheet)
        _ = await vm.startRecording(engine: .cloudModel, speechLocale: "en-US")
        pending?.resume(returning: true)
        let consent = await start.value
        XCTAssertNil(consent)
        XCTAssertFalse(vm.isStartingRecording)
        XCTAssertEqual(vm.meetingStatus, .recording)
        _ = await vm.startRecording(engine: .localFunASR, speechLocale: vm.formSpeechLocale)
        XCTAssertEqual(captures, 1)
        XCTAssertEqual(SettingsManager.shared.sessionTranscriptionEngine, .localFunASR)
        XCTAssertEqual(SettingsManager.shared.transcriptionEngine, .officialCloud)
        let saved = try XCTUnwrap(db.fetchAllMeetings().first)
        XCTAssertEqual(db.fetchAllMeetings().count, 1)
        XCTAssertNotEqual(saved.title, "Cancelled import")
        XCTAssertNil(saved.location)
        XCTAssertNil(saved.parentMeetingId)
        XCTAssertNil(saved.attendees)
        XCTAssertNil(saved.hotwordCategories)
        XCTAssertGreaterThanOrEqual(saved.createdAt.timeIntervalSince1970, started.timeIntervalSince1970 - 0.001)
    }

    func testRecordingConsentAndUnavailableEngineDoNotOpenMicrophone() async throws {
        isolateMeetingSettings()
        let directory = try makeTemporaryDatabaseDirectory()
        let db = DatabaseManager(dataDirectory: directory)
        let recorder = AudioRecorder()
        var services = RecordingViewModel.RecordingStartServices(recorder: recorder)
        services.checkEngine = { engine, _ in
            engine == .officialCloud ? .needsConsent(.aliyunQwen) : .unavailable("BYOK unavailable")
        }
        services.requestPermission = { XCTFail("No microphone prompt before eligibility"); return false }
        services.startCapture = { _, _, _, _, _, _ in XCTFail("No recorder start") }
        let vm = RecordingViewModel(audioRecorder: recorder, databaseManager: db, recordingStart: services)
        vm.onTapStartRecording()
        let provider = await vm.startRecording(engine: .officialCloud, speechLocale: "en-US")
        XCTAssertEqual(provider, .aliyunQwen)
        XCTAssertNil(vm.errorAlert)
        let denied = await vm.startRecording(engine: .cloudModel, speechLocale: "en-US")
        XCTAssertNil(denied)
        XCTAssertEqual(vm.errorAlert, "BYOK unavailable")
        XCTAssertEqual(SettingsManager.shared.sessionTranscriptionEngine, .officialCloud)
        XCTAssertFalse(vm.isStartingRecording)
        XCTAssertTrue(db.fetchAllMeetings().isEmpty)
        XCTAssertNil(vm.recordingEngineUnavailableReason(.localFunASR, localAvailability: true))
        XCTAssertNotNil(vm.recordingEngineUnavailableReason(.localFunASR, localAvailability: false))
    }

    func testAdvancedRecordingPreservesDetailsAfterFailedStartAndAllowsRetry() async throws {
        isolateMeetingSettings()
        let directory = try makeTemporaryDatabaseDirectory()
        let db = DatabaseManager(dataDirectory: directory)
        let recorder = AudioRecorder()
        var services = RecordingViewModel.RecordingStartServices(recorder: recorder)
        services.audioDirectory = { directory }
        var hasPermission = false
        var deviceReady = false
        services.checkEngine = { _, _ in .ready }
        services.requestPermission = { hasPermission }
        services.startCapture = { _, _, _, _, _, _ in
            if !deviceReady { throw URLError(.cannotConnectToHost) }
        }
        let vm = RecordingViewModel(audioRecorder: recorder, databaseManager: db, recordingStart: services)
        vm.onTapStartRecording()
        vm.formTitle = "Design review"
        vm.formLocation = "Library"
        XCTAssertEqual(vm.formTitle, "Design review")
        _ = await vm.startRecording(engine: .cloudModel, speechLocale: "en-US")
        XCTAssertNotNil(vm.errorAlert)
        XCTAssertTrue(vm.showNewMeetingSheet)
        XCTAssertTrue(db.fetchAllMeetings().isEmpty)
        hasPermission = true
        _ = await vm.startRecording(engine: .cloudModel, speechLocale: "en-US")
        XCTAssertTrue(db.fetchAllMeetings().isEmpty)
        XCTAssertEqual(SettingsManager.shared.sessionTranscriptionEngine, .officialCloud)
        XCTAssertFalse(vm.isStartingRecording)
        deviceReady = true
        _ = await vm.startRecording(engine: .cloudModel, speechLocale: "en-US")
        XCTAssertEqual(db.fetchAllMeetings().map(\.title), ["Design review"])
        XCTAssertEqual(vm.currentMeeting?.location, "Library")
        XCTAssertEqual(SettingsManager.shared.sessionTranscriptionEngine, .cloudModel)
        let revisedDate = Date(timeIntervalSince1970: 1_735_000_000)
        vm.updateMeetingMetadata(title: "Revised", location: "Room A", createdAt: revisedDate, attendees: "Alex", duration: 7200)
        let edited = try XCTUnwrap(db.fetchAllMeetings().first)
        XCTAssertEqual(edited.title, "Revised")
        XCTAssertEqual(edited.location, "Room A")
        XCTAssertEqual(edited.duration, 0, "Live duration is determined by the recording, not the editing controls.")
        XCTAssertEqual(edited.createdAt, revisedDate)
        XCTAssertEqual(vm.currentMeeting?.title, edited.title)
        XCTAssertEqual(vm.meetingStatus, .recording)
        XCTAssertFalse(vm.showNewMeetingSheet)
    }

    func testAcceptedImportRemembersEngineAndExplicitDateWhileFailedImportPreservesPreference() async throws {
        isolateMeetingSettings()
        let directory = try makeTemporaryDatabaseDirectory()
        let db = DatabaseManager(dataDirectory: directory)
        let recorder = AudioRecorder()
        var services = RecordingViewModel.RecordingStartServices(recorder: recorder)
        services.audioDirectory = { directory }
        services.checkEngine = { _, _ in .ready }
        services.requestPermission = { XCTFail("Import must not request a microphone"); return false }
        var transcribed: [TranscriptionEngineType] = []
        services.transcribeImport = { _, _, url, engine, _ in
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            transcribed.append(engine)
        }
        let vm = RecordingViewModel(audioRecorder: recorder, databaseManager: db, recordingStart: services)
        SettingsManager.shared.sessionTranscriptionEngine = .localFunASR
        vm.onTapStartRecording()
        XCTAssertEqual(vm.formTranscriptionEngine, .localFunASR)
        vm.formTranscriptionEngine = .cloudModel
        vm.showNewMeetingSheet = false
        vm.onTapStartRecording()
        XCTAssertEqual(vm.formTranscriptionEngine, .localFunASR)

        let file = directory.appendingPathComponent("source.wav")
        let missing = await vm.importAudioFile(from: file, title: nil, location: nil, engine: .cloudModel, speechLocale: "en-US")
        XCTAssertFalse(missing)
        XCTAssertTrue(transcribed.isEmpty)
        XCTAssertEqual(SettingsManager.shared.sessionTranscriptionEngine, .localFunASR)
        let samples = Array(repeating: Float(0), count: 16_000)
        try WAVDataEncoder.encodeToWAVData(samples: samples, sampleRate: 16_000).write(to: file)
        let date = Date(timeIntervalSince1970: 1_735_001_234)
        let imported = await vm.importAudioFile(from: file, title: "Import", location: "Studio", engine: .cloudModel,
                                                speechLocale: "en-US", createdAt: date)
        XCTAssertTrue(imported)
        XCTAssertEqual(transcribed, [.cloudModel])
        XCTAssertEqual(SettingsManager.shared.sessionTranscriptionEngine, .cloudModel)
        XCTAssertEqual(SettingsManager.shared.transcriptionEngine, .officialCloud)
        let saved = try XCTUnwrap(db.fetchAllMeetings().first)
        XCTAssertEqual(saved.createdAt, date)
        XCTAssertEqual(saved.duration, 1)
        XCTAssertEqual(saved.title, "Import")
        XCTAssertNotEqual(saved.audioPath, file.path)
        let next = RecordingViewModel(audioRecorder: recorder, databaseManager: db, recordingStart: services)
        next.onTapStartRecording()
        XCTAssertEqual(next.formTranscriptionEngine, .cloudModel)
    }

    func testSpeakerAssignmentIsScopedByMeetingAndContactIDAndPreservesClipMetadata() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        var meeting = Meeting.create(title: "Speaker scope")
        meeting.hotwordCategories = "medical"
        let other = Meeting.create(title: "Other meeting")
        try db.createMeeting(meeting)
        try db.createMeeting(other)
        let first = Contact.create(name: "Alex", company: "One")
        let second = Contact.create(name: "Alex", company: "Two")
        try db.saveContact(first)
        try db.saveContact(second)
        for (index, owner, contact) in [(0, meeting.id, first), (1, meeting.id, first),
                                         (2, meeting.id, second), (3, other.id, first)] {
            try db.saveSpeechClip(SpeechClip(id: "row-\(index)", meetingId: owner, speakerLabel: "Alex",
                                             contactId: contact.id, startTime: Double(index), endTime: Double(index + 1),
                                             originalText: "original", cleanedText: "clean", audioClipPath: "audio.wav", isKeyClip: true))
        }
        let vm = RecordingViewModel(audioRecorder: AudioRecorder(), databaseManager: db)
        vm.currentMeeting = meeting
        vm.meetingStatus = .reviewing
        vm.loadSegmentsFromDatabase(meetingId: meeting.id)
        vm.transcriptSegments[0].text = "pending edit"
        XCTAssertEqual(vm.matchingSpeakerCount(segmentID: "row-0"), 2)
        XCTAssertEqual(try vm.assignSpeaker(segmentID: "row-0", to: .newContact(name: "Alex Chen", role: "PM", company: "Three"), allMatching: true), 2)
        let assigned = try XCTUnwrap(db.fetchAllContacts().first(where: { $0.name == "Alex Chen" }))
        XCTAssertEqual(vm.transcriptSegments.map(\.contactId), [assigned.id, assigned.id, second.id])
        XCTAssertEqual(MeetingAttendees.names(in: vm.currentMeeting?.attendees), ["Alex Chen"])
        XCTAssertEqual(db.fetchAllMeetings().first(where: { $0.id == meeting.id })?.hotwordCategories, "medical")
        XCTAssertEqual(db.fetchSpeechClips(meetingId: other.id).first?.contactId, first.id)
        try db.updateSpeechClipContact(clipId: "row-0", speakerLabel: second.name, contactId: second.id, isManualEdit: true)
        vm.refreshMeetingContactAssignments()
        XCTAssertEqual(vm.transcriptSegments[0].contactId, second.id)
        XCTAssertEqual(vm.transcriptSegments[0].text, "pending edit")
        vm.saveSegmentsToDatabase(meetingId: meeting.id)
        let saved = try XCTUnwrap(db.fetchSpeechClips(meetingId: meeting.id).first)
        XCTAssertEqual(saved.cleanedText, "clean")
        XCTAssertEqual(saved.audioClipPath, "audio.wav")
        XCTAssertTrue(saved.isKeyClip)
        XCTAssertEqual(saved.isManualEdit, true)
        vm.loadSegmentsFromDatabase(meetingId: meeting.id)
        XCTAssertTrue(vm.transcriptSegments[0].isManualEdit)
        XCTAssertEqual(vm.transcriptSegments[0].text, "pending edit")
    }

    func testLiveUnassignmentAndSameNamedContactSurviveReloadAndNewTranscriptIDs() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        let meeting = Meeting.create(title: "Live")
        try db.createMeeting(meeting)
        let contact = Contact.create(name: "Taylor")
        try db.saveContact(contact)
        let recorder = AudioRecorder()
        let vm = RecordingViewModel(audioRecorder: recorder, databaseManager: db)
        vm.currentMeeting = meeting
        vm.meetingStatus = .recording
        for index in 0..<3 {
            let start = Double(index) * 3.0
            let label: String? = index == 2 ? nil : "?"
            let chunk = AudioChunk(id: "live-\(index)", meetingId: meeting.id, startTime: start, endTime: start + 3,
                                   audioSamples: [], text: "draft", isTranscribing: false, speakerLabel: label, embedding: nil)
            recorder.audioChunks.append(chunk)
        }
        vm.audioChunks = recorder.audioChunks
        XCTAssertEqual(vm.matchingSpeakerCount(segmentID: "live-0"), 1)
        try vm.assignSpeaker(segmentID: "live-0", to: .contact(id: contact.id), allMatching: true)
        try vm.assignSpeaker(segmentID: "live-1", to: .unassigned, allMatching: true)
        XCTAssertEqual(recorder.audioChunks[0].contactId, contact.id)
        XCTAssertTrue(recorder.audioChunks[1].isManualEdit)
        XCTAssertFalse(recorder.audioChunks[2].isManualEdit)
        vm.meetingStatus = .reviewing
        vm.loadSegmentsFromDatabase(meetingId: meeting.id)
        var replacement: [TranscriptSegment] = []
        for index in 0..<3 {
            let start = Double(index) * 3.0
            replacement.append(TranscriptSegment(id: "final-\(index)", startTime: start, endTime: start + 3,
                                                 text: "final text", speakerLabel: "Speaker_A", isFinal: true))
        }
        vm.finishCloudOfflineTranscription(meetingId: meeting.id, segments: replacement)
        XCTAssertEqual(vm.transcriptSegments.map(\.speakerLabel), ["Taylor", "?", "Speaker_A"])
        XCTAssertEqual(vm.transcriptSegments.map(\.isManualEdit), [true, true, false])
        XCTAssertEqual(vm.transcriptSegments.map(\.contactId), [contact.id, nil, nil])
        XCTAssertEqual(db.fetchSpeechClips(meetingId: meeting.id).map(\.id), replacement.map(\.id))
    }

    func testDirectlySavingALiveSingleClipLearnsItsActualVoiceAndRetainsTemporaryContactID() throws {
        let directory = try makeTemporaryDatabaseDirectory()
        let db = DatabaseManager(dataDirectory: directory)
        let meeting = Meeting.create(title: "Live", attendees: "Speaker_A")
        try db.createMeeting(meeting)
        let recorder = AudioRecorder()
        let vm = RecordingViewModel(audioRecorder: recorder, databaseManager: db)
        vm.currentMeeting = meeting
        vm.meetingStatus = .recording
        let original = vm.getOrCreateMemoryContact(for: "Speaker_A")
        vm.pendingNewEmbeddings["Speaker_B"] = [0, 1]
        recorder.audioChunks = [
            AudioChunk(id: "live", meetingId: meeting.id, startTime: 1, endTime: 3, audioSamples: [],
                       text: "Voice", isTranscribing: false, speakerLabel: "Speaker_A", embedding: [1, 0])
        ]
        vm.audioChunks = recorder.audioChunks
        XCTAssertTrue(vm.canSaveDetectedSpeaker(segmentID: "live"))
        XCTAssertThrowsError(try vm.saveDetectedSpeaker(segmentID: "live", name: " ? "))
        XCTAssertTrue(db.fetchAllContacts().isEmpty)
        let saved = try vm.saveDetectedSpeaker(segmentID: "live", name: "  Alex Chen  ",
                                              role: " Host ", company: " Studio ")
        XCTAssertEqual(saved.id, original.id)
        XCTAssertEqual(saved.name, "Alex Chen")
        let stored = try XCTUnwrap(DatabaseManager(dataDirectory: directory).fetchAllContacts().first { $0.id == saved.id })
        XCTAssertEqual(stored.role, "Host")
        XCTAssertEqual(stored.company, "Studio")
        XCTAssertEqual(db.fetchContactEmbedding(contactId: original.id), [1, 0])
        XCTAssertEqual(db.fetchContactEmbeddingDuration(contactId: original.id), 2)
        XCTAssertEqual(MeetingAttendees.names(in: try db.fetchMeetingAttendees(id: meeting.id)), ["Alex Chen"])
        XCTAssertNil(vm.pendingNewContacts["Speaker_A"])
        XCTAssertFalse(vm.canSaveDetectedSpeaker(segmentID: "live"))
        XCTAssertEqual(recorder.audioChunks.first?.contactId, original.id)
        XCTAssertEqual(db.fetchSpeechClips(meetingId: meeting.id).first?.contactId, original.id)
    }

    func testOneSentenceCorrectionNeverLearnsClusterVoiceAndGroupCountExcludesManualRows() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        let meeting = Meeting.create(title: "Detected groups", attendees: "Speaker_A")
        try db.createMeeting(meeting)
        let vm = RecordingViewModel(audioRecorder: AudioRecorder(), databaseManager: db)
        vm.currentMeeting = meeting
        vm.meetingStatus = .reviewing
        let original = vm.getOrCreateMemoryContact(for: "Speaker_A", embedding: [0, 1])
        for i in 0..<4 {
            vm.transcriptSegments.append(TranscriptSegment(id: "clip-\(i)", startTime: Double(i), endTime: Double(i + 1),
                                                          text: "text", speakerLabel: "Speaker_A",
                                                          contactId: i == 0 ? original.id : nil, isFinal: true, isManualEdit: i == 3))
        }
        XCTAssertEqual(vm.detectedSpeakerCount(segmentID: "clip-0"), 3)
        let otherPerson = Contact.create(name: "Taylor")
        try db.saveContact(otherPerson)
        try vm.assignSpeaker(segmentID: "clip-1", to: .contact(id: otherPerson.id), allMatching: false)
        XCTAssertNil(db.fetchContactEmbedding(contactId: otherPerson.id))
        XCTAssertEqual(vm.detectedSpeakerCount(segmentID: "clip-2"), 2)
        XCTAssertFalse(vm.canSaveDetectedSpeaker(segmentID: "clip-3"))
        let saved = try vm.saveDetectedSpeaker(segmentID: "clip-2", name: "Taylor")
        XCTAssertNotEqual(saved.id, otherPerson.id)
        XCTAssertEqual(saved.id, original.id)
        let nameOnly = try XCTUnwrap(db.fetchAllContacts().first { $0.id == saved.id })
        XCTAssertNil(nameOnly.company)
        XCTAssertNil(nameOnly.role)
        XCTAssertEqual(db.fetchContactEmbedding(contactId: saved.id), [0, 1])
        XCTAssertEqual(vm.transcriptSegments.map(\.contactId), [saved.id, otherPerson.id, saved.id, nil])
        XCTAssertEqual(vm.transcriptSegments[3].speakerLabel, "Speaker_A")
        vm.finishReview()
        XCTAssertFalse(vm.showSaveNewContactsAlert)
    }

    func testDeferredConfirmationRenamesByIDAndRollsBackTheEntireSelectionOnConflict() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        let meeting = Meeting.create(title: "Two speakers", attendees: "Speaker_A Speaker_B")
        let other = Meeting.create(title: "Other")
        try db.createMeeting(meeting)
        try db.createMeeting(other)
        let vm = RecordingViewModel(audioRecorder: AudioRecorder(), databaseManager: db)
        vm.currentMeeting = meeting
        vm.meetingStatus = .reviewing
        let a = vm.getOrCreateMemoryContact(for: "Speaker_A", embedding: [1, 0])
        let b = vm.getOrCreateMemoryContact(for: "Speaker_B")
        try db.saveMeetingEmbeddings(meetingId: meeting.id, embeddings: ["Speaker_B": [0, 1]])
        vm.transcriptSegments = [
            TranscriptSegment(id: "a", startTime: 0, endTime: 1, text: "First", speakerLabel: a.name, contactId: a.id, isFinal: true),
            TranscriptSegment(id: "b", startTime: 1, endTime: 2, text: "Second", speakerLabel: b.name, contactId: b.id, isFinal: true)
        ]
        vm.finishReview()
        XCTAssertTrue(vm.showSaveNewContactsAlert)
        XCTAssertThrowsError(try vm.confirmSaveNewContacts(namesByContactID: [a.id: "Chris", b.id: " "]))
        try db.deleteSpeechClip(id: "b")
        try db.saveSpeechClip(SpeechClip(id: "b", meetingId: other.id, speakerLabel: "Other", startTime: 0,
                                         endTime: 1, originalText: "Another meeting", isKeyClip: false))
        let names = [a.id: "Chris", b.id: "Chris"]
        XCTAssertThrowsError(try vm.confirmSaveNewContacts(namesByContactID: names))
        XCTAssertTrue(db.fetchAllContacts().isEmpty)
        XCTAssertNil(db.fetchSpeechClips(meetingId: meeting.id).first?.contactId)
        XCTAssertNotNil(vm.pendingNewContacts["Speaker_A"])
        XCTAssertTrue(vm.showSaveNewContactsAlert)
        XCTAssertEqual(MeetingAttendees.names(in: try db.fetchMeetingAttendees(id: meeting.id)), ["Speaker_A", "Speaker_B"])
        try db.deleteSpeechClip(id: "b")
        try vm.confirmSaveNewContacts(namesByContactID: names)
        XCTAssertEqual(Set(db.fetchAllContacts().map(\.id)), [a.id, b.id])
        XCTAssertEqual(db.fetchSpeechClips(meetingId: meeting.id).map(\.contactId), [a.id, b.id])
        XCTAssertEqual(db.fetchSpeechClips(meetingId: meeting.id).map(\.speakerLabel), ["Chris", "Chris"])
        XCTAssertEqual(db.fetchContactEmbedding(contactId: a.id), [1, 0])
        XCTAssertEqual(db.fetchContactEmbedding(contactId: b.id), [0, 1])
        XCTAssertEqual(MeetingAttendees.names(in: try db.fetchMeetingAttendees(id: meeting.id)), ["Chris"])
        XCTAssertFalse(vm.showSaveNewContactsAlert)
    }

    func testDeferredSpeakerCanSaveTranscriptWithoutClaimingAnExplicitMeetingOnlyLabel() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        let meeting = Meeting.create(title: "Deferred speaker")
        try db.createMeeting(meeting)
        let vm = RecordingViewModel(audioRecorder: AudioRecorder(), databaseManager: db)
        vm.currentMeeting = meeting
        vm.meetingStatus = .reviewing
        let pending = vm.getOrCreateMemoryContact(for: "Speaker_A")
        vm.transcriptSegments = [
            TranscriptSegment(id: "pending", startTime: 0, endTime: 1, text: "First", speakerLabel: pending.name,
                              contactId: pending.id, isFinal: true),
            TranscriptSegment(id: "only-label", startTime: 1, endTime: 2, text: "Second", speakerLabel: pending.name,
                              isFinal: true, isManualEdit: true)
        ]
        vm.finishReview()
        XCTAssertEqual(db.fetchSpeechClips(meetingId: meeting.id).count, 2)
        XCTAssertTrue(vm.showSaveNewContactsAlert)
        vm.confirmSaveNewContacts([pending])
        let saved = db.fetchSpeechClips(meetingId: meeting.id)
        XCTAssertEqual(saved.map(\.contactId), [pending.id, nil])
        XCTAssertEqual(saved.map(\.isManualEdit), [true, true])
    }

    func testDirectoryDeletionRefreshPreservesDraftAndDoesNotResurrectClipAtExit() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        let meeting = Meeting.create(title: "Refresh")
        try db.createMeeting(meeting)
        let vm = RecordingViewModel(audioRecorder: AudioRecorder(), databaseManager: db)
        vm.currentMeeting = meeting
        vm.meetingStatus = .reviewing
        vm.transcriptSegments = ["remove", "keep"].enumerated().map { index, id in
            TranscriptSegment(id: id, startTime: Double(index), endTime: Double(index + 1),
                              text: id, speakerLabel: "Speaker_A", isFinal: true)
        }
        vm.saveSegmentsToDatabase(meetingId: meeting.id)
        vm.transcriptSegments[1].text = "pending local edit"
        vm.transcriptSegments.append(TranscriptSegment(id: "draft", startTime: 2, endTime: 3, text: "new",
                                                       speakerLabel: "?", isFinal: true))
        try db.deleteSpeechClip(id: "remove")
        try db.updateMeetingAttendees(id: meeting.id, attendees: MeetingAttendees.store(["Alex Chen"]))
        let notice = Notification(name: .contactDirectoryDidChange, object: db, userInfo: ["deletedClipIDs": ["remove"]])
        let ids = Set(try XCTUnwrap(notice.userInfo?["deletedClipIDs"] as? [String]))
        vm.refreshMeetingContactAssignments(deletedClipIDs: ids)
        vm.refreshMeetingContactAssignments(deletedClipIDs: ids)
        XCTAssertEqual(vm.transcriptSegments.map(\.id), ["keep", "draft"])
        XCTAssertEqual(MeetingAttendees.names(in: vm.currentMeeting?.attendees), ["Alex Chen"])
        vm.finishReview()
        XCTAssertEqual(db.fetchSpeechClips(meetingId: meeting.id).map(\.originalText), ["pending local edit", "new"])
    }

    func testConflictingMeetingRowRollsBackContactAndAssignment() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        let meeting = Meeting.create(title: "Current")
        let other = Meeting.create(title: "Other")
        try db.createMeeting(meeting)
        try db.createMeeting(other)
        try db.saveSpeechClip(SpeechClip(id: "taken", meetingId: other.id, speakerLabel: "Speaker_A",
                                         startTime: 0, endTime: 1, originalText: "elsewhere", isKeyClip: false))
        let vm = RecordingViewModel(audioRecorder: AudioRecorder(), databaseManager: db)
        vm.currentMeeting = meeting
        vm.transcriptSegments = ["new", "taken"].map { TranscriptSegment(id: $0, startTime: 0, endTime: 1,
                                                                         text: "draft", speakerLabel: "Speaker_A", isFinal: true) }
        XCTAssertThrowsError(try vm.assignSpeaker(segmentID: "new", to: .newContact(name: "Pat", role: nil, company: nil), allMatching: true))
        XCTAssertTrue(db.fetchSpeechClips(meetingId: meeting.id).isEmpty)
        XCTAssertNil(db.fetchContact(byName: "Pat"))
        XCTAssertNil(vm.transcriptSegments.first?.contactId)
    }

    private func makeReviewPolicy() -> MeetingReviewPolicy {
        let suite = "MeetingReviewTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return MeetingReviewPolicy(defaults: defaults)
    }

    func testReviewOpportunityOnlyAfterLeavingDistinctSuccessfullyTranscribedMeetings() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        let vm = RecordingViewModel(audioRecorder: AudioRecorder(), databaseManager: db, reviewPolicy: makeReviewPolicy())

        func reviewMeeting(_ meeting: Meeting, with segments: [TranscriptSegment]) {
            vm.currentMeeting = meeting
            vm.meetingStatus = .reviewing
            vm.finishCloudOfflineTranscription(meetingId: meeting.id, segments: segments)
            XCTAssertFalse(vm.takeReviewOpportunity())
            vm.finishReview()
        }

        XCTAssertFalse(vm.takeReviewOpportunity())
        let silentMeeting = Meeting.create(title: "Silence")
        try db.createMeeting(silentMeeting)
        reviewMeeting(silentMeeting, with: [])
        XCTAssertFalse(vm.takeReviewOpportunity())

        let processingMeeting = Meeting.create(title: "Still processing")
        try db.createMeeting(processingMeeting)
        vm.currentMeeting = processingMeeting
        vm.meetingStatus = .reviewing
        vm.isTranscribingOffline = true
        vm.finishReview()
        XCTAssertFalse(vm.takeReviewOpportunity())
        vm.isTranscribingOffline = false

        for index in 1...3 {
            let meeting = Meeting.create(title: "Meeting \(index)")
            try db.createMeeting(meeting)
            let newSegment = TranscriptSegment(id: UUID().uuidString, startTime: 0, endTime: 1, text: "Meeting notes",
                                               speakerLabel: "Speaker_A", isFinal: true)
            reviewMeeting(meeting, with: [newSegment])
            XCTAssertEqual(vm.takeReviewOpportunity(), index == 3)
            XCTAssertFalse(vm.takeReviewOpportunity())

            // Opening a saved meeting, or transcribing it again, must not count as a new meeting.
            vm.currentMeeting = db.fetchAllMeetings().first { $0.id == meeting.id }
            vm.meetingStatus = .reviewing
            vm.loadSegmentsFromDatabase(meetingId: meeting.id)
            vm.finishReview()
            XCTAssertFalse(vm.takeReviewOpportunity())
            reviewMeeting(meeting, with: [newSegment])
            XCTAssertFalse(vm.takeReviewOpportunity())
        }
    }

    func testReviewRequestRequiresThreeMeetingsANewVersionAnd120Days() {
        let policy = makeReviewPolicy()
        let start = Date(timeIntervalSince1970: 0)
        let later = start.addingTimeInterval(120 * 24 * 60 * 60)
        XCTAssertFalse(policy.recordCompletion(meetingID: "a"))
        XCTAssertFalse(policy.recordCompletion(meetingID: "b"))
        XCTAssertFalse(policy.recordCompletion(meetingID: "a"))
        XCTAssertFalse(policy.claimRequest(version: "2.0", now: start))
        XCTAssertTrue(policy.recordCompletion(meetingID: "c"))
        XCTAssertTrue(policy.claimRequest(version: "2.0", now: start))
        XCTAssertFalse(policy.claimRequest(version: "2.0", now: later))
        XCTAssertFalse(policy.claimRequest(version: "2.1", now: later.addingTimeInterval(-1)))
        XCTAssertTrue(policy.claimRequest(version: "2.1", now: later))
        XCTAssertFalse(policy.claimRequest(version: "2.0", now: later.addingTimeInterval(365 * 24 * 60 * 60)))
    }

    func testMeetingCreation() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        let meeting = Meeting.create(title: "测试会议", location: "会议室 A")

        try db.createMeeting(meeting)

        let meetings = db.fetchAllMeetings()
        XCTAssertEqual(meetings.count, 1)
        let found = meetings.first { $0.id == meeting.id }
        XCTAssertNotNil(found)
        XCTAssertEqual(found?.title, "测试会议")
        XCTAssertEqual(found?.location, "会议室 A")
        XCTAssertEqual(found?.status, .recording)
    }

    func testMeetingStatusUpdate() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        let meeting = Meeting.create(title: "状态测试")
        try db.createMeeting(meeting)

        try db.updateMeetingStatus(id: meeting.id, status: .completed, duration: 120)

        let meetings = db.fetchAllMeetings()
        let updated = meetings.first { $0.id == meeting.id }
        XCTAssertEqual(updated?.status, .completed)
        XCTAssertEqual(updated?.duration, 120)
    }

    func testSavingSingleTranscriptSegmentInsertsNewClip() throws {
        let database = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        let meeting = Meeting.create(title: "Single transcript segment")
        try database.createMeeting(meeting)
        let viewModel = RecordingViewModel(audioRecorder: AudioRecorder(), databaseManager: database)
        let segment = TranscriptSegment(
            id: UUID().uuidString,
            startTime: 1.2,
            endTime: 2.4,
            text: "A recording that only produced one segment.",
            speakerLabel: "Speaker_A",
            isFinal: true
        )

        viewModel.saveSegmentsToDatabase(meetingId: meeting.id, segments: [segment])

        let clips = database.fetchSpeechClips(meetingId: meeting.id)
        XCTAssertEqual(clips.count, 1)
        XCTAssertEqual(clips.first?.id, segment.id)
        XCTAssertEqual(clips.first?.originalText, segment.text)
    }

    func testRetranscriptionWithoutAudioPreservesTranscriptAndMeetingStatus() throws {
        let directory = try makeTemporaryDatabaseDirectory()
        let db = DatabaseManager(dataDirectory: directory)
        var meeting = Meeting.create(title: "Missing audio")
        meeting.status = .completed
        try db.createMeeting(meeting)
        let vm = RecordingViewModel(audioRecorder: AudioRecorder(), databaseManager: db)
        vm.currentMeeting = meeting
        vm.transcriptSegments = [
            TranscriptSegment(id: UUID().uuidString, startTime: 0, endTime: 1,
                              text: "Keep this", speakerLabel: "Alice", isFinal: true)
        ]
        vm.saveSegmentsToDatabase(meetingId: meeting.id, segments: vm.transcriptSegments)

        vm.retryOfflineTranscription(for: meeting.id, audioURL: directory.appendingPathComponent("missing.wav"), engine: .localFunASR)

        XCTAssertNotNil(vm.errorAlert)
        XCTAssertFalse(vm.isTranscribingOffline)
        XCTAssertEqual(vm.transcriptSegments.first?.text, "Keep this")
        XCTAssertEqual(vm.transcriptSegments.first?.speakerLabel, "Alice")
        XCTAssertEqual(db.fetchAllMeetings().first?.status, .completed)
        XCTAssertEqual(db.fetchSpeechClips(meetingId: meeting.id).first?.originalText, "Keep this")
    }

    func testSplitSpeechClip() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        let meeting = Meeting.create(title: "拆分测试")
        try db.createMeeting(meeting)
        
        let oldClip = SpeechClip(
            id: UUID().uuidString,
            meetingId: meeting.id,
            speakerLabel: "Speaker_S1",
            contactId: nil,
            startTime: 0.0,
            endTime: 10.0,
            originalText: "这是一句很长的话我想把它拆开",
            cleanedText: nil,
            audioClipPath: nil,
            isKeyClip: false
        )
        try db.saveSpeechClip(oldClip)
        
        let newClip1 = SpeechClip(
            id: UUID().uuidString,
            meetingId: meeting.id,
            speakerLabel: "Speaker_S1",
            contactId: nil,
            startTime: 0.0,
            endTime: 5.0,
            originalText: "这是一句很长的话",
            cleanedText: nil,
            audioClipPath: nil,
            isKeyClip: false
        )
        
        let newClip2 = SpeechClip(
            id: UUID().uuidString,
            meetingId: meeting.id,
            speakerLabel: "lmh",
            contactId: nil,
            startTime: 5.0,
            endTime: 10.0,
            originalText: "我想把它拆开",
            cleanedText: nil,
            audioClipPath: nil,
            isKeyClip: false
        )
        
        try db.splitSpeechClip(oldClipId: oldClip.id, newClip1: newClip1, newClip2: newClip2)
        
        let clips = db.fetchSpeechClips(meetingId: meeting.id)
        
        // 验证旧片段已被删除，且成功保存了两个新片段
        XCTAssertEqual(clips.count, 2)
        XCTAssertFalse(clips.contains { $0.id == oldClip.id })
        XCTAssertTrue(clips.contains { $0.id == newClip1.id })
        XCTAssertTrue(clips.contains { $0.id == newClip2.id })
        
        // 验证第二段的说话人已按指定的值（lmh）保存
        let clip2 = clips.first { $0.id == newClip2.id }
        XCTAssertEqual(clip2?.speakerLabel, "lmh")
    }

    func testSplitShortSegmentKeepsOriginalAudioBoundsAndSpeakerAfterReload() throws {
        let directory = try makeTemporaryDatabaseDirectory()
        let db = DatabaseManager(dataDirectory: directory)
        let meeting = Meeting.create(title: "短片段拆分")
        try db.createMeeting(meeting)

        let original = TranscriptSegment(
            id: UUID().uuidString, startTime: 4.25, endTime: 4.65,
            text: "甲乙丙丁", speakerLabel: "Speaker_1", isFinal: true
        )
        try db.saveSpeechClip(makeClip(from: original, meetingId: meeting.id))

        let (first, second) = try XCTUnwrap(original.split(firstText: "甲", secondText: "乙丙丁"))
        try db.splitSpeechClip(
            oldClipId: original.id,
            newClip1: makeClip(from: first, meetingId: meeting.id),
            newClip2: makeClip(from: second, meetingId: meeting.id)
        )

        let clips = DatabaseManager(dataDirectory: directory).fetchSpeechClips(meetingId: meeting.id)
        XCTAssertEqual(clips.map(\.id), [original.id, second.id])
        XCTAssertEqual(clips.map(\.originalText), ["甲", "乙丙丁"])
        XCTAssertEqual(clips.map(\.speakerLabel), [original.speakerLabel, original.speakerLabel])
        XCTAssertEqual(first.startTime, original.startTime)
        XCTAssertEqual(first.endTime, 4.35, accuracy: 0.000_001)
        XCTAssertEqual(second.startTime, first.endTime)
        XCTAssertEqual(second.endTime, original.endTime)
        XCTAssertEqual(clips.map(\.startTime), [first.startTime, second.startTime])
        XCTAssertEqual(clips.map(\.endTime), [first.endTime, second.endTime])
    }

    func testSplitRollsBackWhenSecondInsertFails() throws {
        let directory = try makeTemporaryDatabaseDirectory()
        let db = DatabaseManager(dataDirectory: directory)
        let meeting = Meeting.create(title: "拆分回滚")
        try db.createMeeting(meeting)

        let original = TranscriptSegment(
            id: UUID().uuidString, startTime: 0, endTime: 0.2,
            text: "甲乙", speakerLabel: "Speaker_1", isFinal: true
        )
        try db.saveSpeechClip(makeClip(from: original, meetingId: meeting.id))
        let (first, second) = try XCTUnwrap(original.split(firstText: "甲", secondText: "乙"))
        let firstClip = makeClip(from: first, meetingId: meeting.id)
        let secondClip = makeClip(from: second, meetingId: UUID().uuidString)

        XCTAssertThrowsError(try db.splitSpeechClip(oldClipId: original.id, newClip1: firstClip, newClip2: secondClip))

        let clips = DatabaseManager(dataDirectory: directory).fetchSpeechClips(meetingId: meeting.id)
        XCTAssertEqual(clips.map(\.id), [original.id])
        XCTAssertEqual(clips.map(\.originalText), [original.text])
        XCTAssertEqual(clips.map(\.endTime), [original.endTime])
    }

    private func makeClip(from segment: TranscriptSegment, meetingId: String) -> SpeechClip {
        SpeechClip(
            id: segment.id, meetingId: meetingId, speakerLabel: segment.speakerLabel,
            contactId: segment.contactId, startTime: segment.startTime, endTime: segment.endTime,
            originalText: segment.text, cleanedText: nil, audioClipPath: nil, isKeyClip: false
        )
    }

    func testSaveOrUpdateSpeakerContact() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        
        // 1. 测试裸 Speaker_ 开头的标签应被拦截不存入通讯录
        let nakedSpkId = "Speaker_Test_99"
        let emb: [Float] = [0.1, 0.5, 0.9]
        try db.saveOrUpdateSpeakerContact(speakerId: nakedSpkId, name: nakedSpkId, embedding: emb)
        let contacts1 = db.fetchContactsWithEmbeddings()
        XCTAssertFalse(contacts1.contains { $0.id == nakedSpkId })

        // 2. 测试带会议 ID 前缀的临时说话人可以正常存入通讯录
        let tempSpkId = "M101_Speaker_A"
        let tempName = "周报会议_Speaker_A"
        try db.saveOrUpdateSpeakerContact(speakerId: tempSpkId, name: tempName, embedding: emb)
        let contacts2 = db.fetchContactsWithEmbeddings()
        XCTAssertTrue(contacts2.contains { $0.id == tempSpkId && $0.name == tempName && $0.embedding.count == 3 })
    }
}

@MainActor
final class ContactDirectoryTests: XCTestCase {
    func testRosterHidesUnconfirmedMachineLabelsWithoutLosingStoredEntries() {
        let legacy = ["Speaker_S0", "Speaker_12", "Alex Chen", "Speaker_A", "?", "Speaker_B"]
        let shown = MeetingRosterSelection.visible(legacy, contactNames: ["Speaker_12"], manualAliases: ["Speaker_A"])
        XCTAssertEqual(shown, ["Speaker_12", "Alex Chen", "Speaker_A"])

        let changedInBackground = legacy + ["New arrival"]
        XCTAssertEqual(MeetingRosterSelection.applying(initial: Set(shown), selection: shown, to: changedInBackground),
                       changedInBackground)
        let edits = MeetingRosterSelection.applying(initial: Set(shown), selection: ["Alex Chen", "Speaker_A", "王晨"],
                                                    to: changedInBackground)
        XCTAssertEqual(edits, ["Speaker_S0", "Alex Chen", "Speaker_A", "?", "Speaker_B", "New arrival", "王晨"])
    }

    private func clip(_ id: String, in meeting: Meeting, contact: Contact?, end: Double) -> SpeechClip {
        SpeechClip(id: id, meetingId: meeting.id, speakerLabel: contact?.name ?? "Same",
                   contactId: contact?.id, startTime: 0, endTime: end, originalText: id,
                   cleanedText: nil, audioClipPath: nil, isKeyClip: false)
    }

    func testPersonalHistoryAndDeletionAreScopedToContactID() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        let first = Contact.create(name: "Same")
        let second = Contact.create(name: "Same")
        try db.saveContact(first)
        try db.saveContact(second)
        var one = Meeting.create(title: "One")
        one.audioPath = "imported-recording.m4a"
        one.attendees = MeetingAttendees.store(["Same", "Guest 1"])
        let two = Meeting.create(title: "Two")
        try db.createMeeting(one)
        try db.createMeeting(two)
        try db.saveContactEmbedding(contactId: first.id, embedding: [1, 0])
        for item in [clip("a", in: one, contact: first, end: 3.25), clip("b", in: one, contact: first, end: 1.5),
                     clip("c", in: two, contact: first, end: 5), clip("d", in: one, contact: second, end: 7),
                     clip("unbound", in: one, contact: nil, end: 1)] {
            try db.saveSpeechClip(item)
        }
        let activity = try XCTUnwrap(db.fetchContactActivity()[first.id])
        XCTAssertEqual(activity.meetings, 2)
        XCTAssertEqual(activity.clips, 3)
        XCTAssertEqual(activity.seconds, 9.75)
        XCTAssertTrue(activity.hasVoiceprint)
        XCTAssertEqual(db.fetchContactActivity()[second.id]?.hasVoiceprint, false)
        let history = db.fetchSpeechClipsGroupedByMeeting(forContact: first.id)
        XCTAssertEqual(history.first { $0.meeting.id == one.id }?.meeting.audioPath, one.audioPath)

        var renamed = first
        renamed.name = "New Name"
        try db.saveContactProfile(renamed, previousName: first.name)
        let roster = db.fetchAllMeetings().first { $0.id == one.id }?.attendees
        XCTAssertEqual(MeetingAttendees.names(in: roster), ["Same", "Guest 1", "New Name"])
        XCTAssertTrue(db.fetchSpeechClips(forContact: first.id).allSatisfy { $0.speakerLabel == renamed.name })
        XCTAssertEqual(db.fetchSpeechClips(forContact: second.id).first?.speakerLabel, second.name)
        XCTAssertEqual(try db.deleteContactClips(contactId: first.id, clipIds: ["a", "d", "unbound"]), ["a"])
        XCTAssertEqual(db.fetchContactActivity()[first.id]?.clips, 2)
        XCTAssertEqual(try db.deleteContactClips(contactId: first.id, meetingId: one.id), ["b"])
        XCTAssertEqual(db.fetchSpeechClips(forContact: first.id).map(\.id), ["c"])
        XCTAssertEqual(try db.deleteContactClips(contactId: first.id), ["c"])
        XCTAssertEqual(db.fetchContactActivity()[first.id]?.clips, 0)
        XCTAssertEqual(Set(db.fetchSpeechClips(meetingId: one.id).map(\.id)), ["d", "unbound"])
        try db.deleteContact(id: second.id)
        XCTAssertEqual(Set(db.fetchSpeechClips(meetingId: one.id).map(\.id)), ["d", "unbound"])
        XCTAssertTrue(db.fetchSpeechClips(meetingId: one.id).allSatisfy { $0.contactId == nil })
    }

    func testNewContactAndManualClipAssignmentAreAtomic() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        let meeting = Meeting.create(title: "Interview")
        let contact = Contact.create(name: "Assigned")
        try db.createMeeting(meeting)
        try db.saveMeetingEmbeddings(meetingId: meeting.id, embeddings: ["Same": [1, 0]])
        let recorded = clip("existing", in: meeting, contact: nil, end: 10)
        let missing = clip("missing", in: meeting, contact: nil, end: 2)
        try db.saveSpeechClip(recorded)
        XCTAssertThrowsError(try db.assignDirectoryClip(missing, to: contact, creatingContact: true))
        XCTAssertTrue(db.fetchAllContacts().isEmpty)
        try db.assignDirectoryClip(recorded, to: contact, creatingContact: true)
        let assigned = try XCTUnwrap(db.fetchSpeechClips(forContact: contact.id).first)
        XCTAssertEqual(assigned.id, recorded.id)
        XCTAssertEqual(assigned.speakerLabel, contact.name)
        XCTAssertEqual(assigned.isManualEdit, true)
        XCTAssertNil(db.fetchContactEmbedding(contactId: contact.id))
        XCTAssertEqual(MeetingAttendees.names(in: db.fetchAllMeetings().first?.attendees), ["Assigned"])
    }

    func testUnambiguousRosterRenameAndSingleClipReassignment() throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        var original = Contact.create(name: "Old")
        let target = Contact.create(name: "Mary Jones")
        for person in [original, target] { try db.saveContact(person) }
        var meeting = Meeting.create(title: "Focus group")
        meeting.attendees = "Old Guest"
        var silent = Meeting.create(title: "Attended without speaking")
        silent.attendees = "Old Guest"
        try db.createMeeting(meeting)
        try db.createMeeting(silent)
        let first = clip("one", in: meeting, contact: original, end: 8)
        let last = clip("two", in: meeting, contact: original, end: 2)
        try db.saveSpeechClip(first)
        try db.saveSpeechClip(last)
        original.name = "New Name"
        try db.saveContactProfile(original, previousName: "Old")
        func roster(_ id: String) -> [String] {
            MeetingAttendees.names(in: db.fetchAllMeetings().first { $0.id == id }?.attendees)
        }
        XCTAssertEqual(roster(meeting.id), ["New Name", "Guest"])
        XCTAssertEqual(roster(silent.id), ["New Name", "Guest"])
        try db.assignDirectoryClip(first, to: target)
        XCTAssertEqual(roster(meeting.id), ["New Name", "Guest", "Mary Jones"])
        try db.assignDirectoryClip(last, to: target)
        XCTAssertEqual(Set(roster(meeting.id)), ["Mary Jones", "Guest"])
        XCTAssertEqual(roster(silent.id), ["New Name", "Guest"])
    }
}
