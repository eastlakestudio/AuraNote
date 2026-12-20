import XCTest
#if os(macOS)
import AppKit
#endif
@testable import AuraNote

@MainActor
final class MeetingMinutesTests: XCTestCase {
    #if os(macOS)
    func testWordExportOpensWithAllThreeSectionsAndPreservesLiteralSpeech() throws {
        var meeting = Meeting.create(title: "产品 & QA <Review>")
        meeting.summary = "## 交付计划\n\n周五交付 **A & B**。"
        let segments = [
            TranscriptSegment(id: "a", startTime: 3, endTime: 6, text: "嗯，按 *草案* 交付。",
                              speakerLabel: "Lin & Li", isFinal: true, cleanedText: "按草案交付。"),
            TranscriptSegment(id: "b", startTime: 7, endTime: 9, text: "<确认>\n第二行✅", speakerLabel: "周", isFinal: true)
        ]
        let report = MeetingMinutesReport(meeting: meeting, segments: segments, speakers: MeetingSpeakerNames())
        let data = try MeetingMinutesWordDocument.data(for: report)
        let reopened = try NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
                                              documentAttributes: nil).string
        let headings = try MeetingMinutesReport.Section.allCases.map { try XCTUnwrap(reopened.range(of: $0.heading)) }
        XCTAssertTrue(reopened.contains(meeting.title))
        let summary = reopened[headings[0].upperBound..<headings[1].lowerBound]
        let minutes = reopened[headings[1].upperBound..<headings[2].lowerBound]
        let original = reopened[headings[2].upperBound...]
        XCTAssertTrue(summary.contains("周五交付 A & B。"))
        XCTAssertTrue(minutes.contains("按草案交付。"))
        XCTAssertFalse(minutes.contains("00:03"))
        for literal in ["[00:03–00:06]", "Lin & Li", "嗯，按 *草案* 交付。", "[00:07–00:09]", "<确认>", "第二行✅"] {
            XCTAssertTrue(original.contains(literal), literal)
        }
    }

    func testDocumentExportRequiresFinalSpeechOrASavedSummary() {
        var meeting = Meeting.create(title: "New meeting")
        var line = TranscriptSegment(id: "a", startTime: 1, endTime: 2, text: "Draft", speakerLabel: "Lin", isFinal: false)
        XCTAssertFalse(MeetingMinutesReport.canExport(meeting: meeting, segments: []))
        XCTAssertFalse(MeetingMinutesReport.canExport(meeting: meeting, segments: [line]))
        line.isFinal = true
        line.text = " \n"
        XCTAssertFalse(MeetingMinutesReport.canExport(meeting: meeting, segments: [line]))
        line.text = "Hello"
        XCTAssertTrue(MeetingMinutesReport.canExport(meeting: meeting, segments: [line]))
        meeting.summary = "Saved"
        XCTAssertTrue(MeetingMinutesReport.canExport(meeting: meeting, segments: []))
    }

    func testLocalMeetingExportsWordAndMarkdownWithoutGeneratingAnything() throws {
        var meeting = Meeting.create(title: "Local discussion")
        meeting.summary = "  \n"
        let segments = [
            TranscriptSegment(id: "a", startTime: 3, endTime: 6, text: "周五交付。",
                              speakerLabel: "Chen", isFinal: true),
            TranscriptSegment(id: "b", startTime: 7, endTime: 9, text: "Draft", speakerLabel: "?", isFinal: false)
        ]
        let report = MeetingMinutesReport(meeting: meeting, segments: segments, speakers: MeetingSpeakerNames())
        let data = try MeetingMinutesWordDocument.data(for: report)
        let word = try NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
                                          documentAttributes: nil).string
        for document in [word, report.document(markdown: true)] {
            for field in [meeting.title, loc("record_minutes_heading"), loc("record_transcript_heading"),
                          "Chen", "00:03–00:06", "周五交付。"] {
                XCTAssertTrue(document.contains(field), field)
            }
            XCTAssertFalse(document.contains(loc("summary_empty")))
            XCTAssertFalse(document.contains(loc("report_summary_heading")))
            XCTAssertFalse(document.contains("Draft"))
        }
    }

    func testWordSummaryHasEditableTableCellsAndHeadingStyles() throws {
        let markdown = "## 排期\n\n| 项目 | 负责人 |\n| --- | --- |\n| **A & B** | 林 |\n| 待定 | |\n\n下次确认。"
        let blocks = MeetingMinutesWordDocument.summaryBlocks(markdown)
        let xml = try XMLDocument(xmlString: "<w:body xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">\(blocks)</w:body>")
        let rows = try xml.nodes(forXPath: "//w:tbl/w:tr")
        XCTAssertEqual(rows.count, 3)
        let firstBodyRow = try XCTUnwrap(rows.dropFirst().first)
        XCTAssertEqual(try firstBodyRow.nodes(forXPath: "w:tc").compactMap(\.stringValue), ["A & B", "林"])
        XCTAssertEqual(try rows.last?.nodes(forXPath: "w:tc").count, 2)
        XCTAssertEqual(try xml.nodes(forXPath: "//w:pStyle[@w:val='Heading2']").count, 1)
        XCTAssertEqual(try xml.nodes(forXPath: "//w:tblHeader").count, 1)
        XCTAssertTrue(try xml.nodes(forXPath: "//w:r[w:rPr/w:b]/w:t").contains { $0.stringValue == "A & B" })
    }
    #endif

    func testSavedSummaryReopensWithItsMeetingAndPrecedesTranscriptInBothExports() async throws {
        let directory = try makeTemporaryDatabaseDirectory()
        let db = DatabaseManager(dataDirectory: directory)
        var meeting = Meeting.create(title: "Design Review")
        meeting.summary = "First version"
        try db.createMeeting(meeting)
        let other = Meeting.create(title: "Other meeting")
        try db.createMeeting(other)
        XCTAssertEqual(db.fetchAllMeetings().first { $0.id == meeting.id }?.savedSummary, "First version")

        let text = "# 纪要\n\n| 项目 | 负责人 |\n| --- | --- |\n| 交付 | Lin |\n\n最后一行。\n"
        let generation = MeetingSummaryGeneration()
        let saved = expectation(description: "Summary persisted")
        generation.start(for: meeting.id, database: db) { text } didSave: {
            XCTAssertEqual($0, text)
            saved.fulfill()
        }
        await fulfillment(of: [saved], timeout: 2)
        let reopened = DatabaseManager(dataDirectory: directory).fetchAllMeetings()
        let record = try XCTUnwrap(reopened.first { $0.id == meeting.id })
        XCTAssertEqual(record.savedSummary, text)
        XCTAssertNil(reopened.first { $0.id == other.id }?.savedSummary)
        let segments = [TranscriptSegment(id: "1", startTime: 3, endTime: 6, text: "Keep this.", speakerLabel: "Lin", isFinal: true),
                        TranscriptSegment(id: "2", startTime: 6, endTime: 7, text: "Pending draft", speakerLabel: "Lin", isFinal: false)]
        for target in [MeetingRecordText.file, .clipboard] {
            let export = target.render(meeting: record, attendees: "Lin", segments: segments, speakers: MeetingSpeakerNames())
            let summary = try XCTUnwrap(export.range(of: text))
            let transcript = try XCTUnwrap(export.range(of: "[00:03–00:06] Lin: Keep this."))
            XCTAssertLessThanOrEqual(summary.upperBound, transcript.lowerBound)
            XCTAssertFalse(export.contains("Pending draft"))
        }
    }

    func testThreeSectionsShareSavedTextAndKeepOriginalWordsTimesAndTurnOrder() throws {
        let directory = try makeTemporaryDatabaseDirectory()
        let db = DatabaseManager(dataDirectory: directory)
        let meeting = Meeting.create(title: "Team")
        try db.createMeeting(meeting)
        let clips = [
            SpeechClip(id: "a", meetingId: meeting.id, speakerLabel: "Lin", startTime: 3, endTime: 6, originalText: "嗯，周五交付。", isKeyClip: false),
            SpeechClip(id: "b", meetingId: meeting.id, speakerLabel: "Lin", startTime: 6, endTime: 9, originalText: "下周一复核。", isKeyClip: false),
            SpeechClip(id: "c", meetingId: meeting.id, speakerLabel: "Lee", startTime: 9, endTime: 11, originalText: "嗯。", isKeyClip: false),
            SpeechClip(id: "d", meetingId: meeting.id, speakerLabel: "Lin", startTime: 11, endTime: 14, originalText: "Um, yes.",
                       cleanedText: "Yes.", isKeyClip: false)
        ]
        for clip in clips { try db.saveSpeechClip(clip) }
        let vm = RecordingViewModel(audioRecorder: AudioRecorder(), databaseManager: db)
        vm.currentMeeting = meeting
        vm.loadSegmentsFromDatabase(meetingId: meeting.id)
        let draft = MeetingMinutesReport(meeting: meeting, segments: vm.transcriptSegments, speakers: vm.speakerDisplayNames)
        try db.saveMeetingMinutes(id: meeting.id, summary: "周五交付。", refinements: draft.refinements)

        let reopened = DatabaseManager(dataDirectory: directory)
        let saved = try XCTUnwrap(reopened.fetchAllMeetings().first)
        let savedClips = reopened.fetchSpeechClips(meetingId: meeting.id)
        XCTAssertEqual(savedClips.map(\.originalText), clips.map(\.originalText))
        XCTAssertEqual(savedClips.first?.cleanedText, "周五交付。")
        let reopenedVM = RecordingViewModel(audioRecorder: AudioRecorder(), databaseManager: reopened)
        reopenedVM.currentMeeting = saved
        reopenedVM.loadSegmentsFromDatabase(meetingId: saved.id)
        let report = MeetingMinutesReport(meeting: saved, segments: reopenedVM.transcriptSegments, speakers: reopenedVM.speakerDisplayNames)
        XCTAssertEqual(report.turns.map(\.speaker), ["Lin", "Lee", "Lin"])
        XCTAssertEqual(report.turns.map(\.text), ["周五交付。下周一复核。", "嗯。", "Yes."])
        XCTAssertEqual(report.utterances.map(\.original), clips.map(\.originalText))
        for markdown in [true, false] {
            let document = report.document(markdown: markdown)
            let first = try XCTUnwrap(document.range(of: MeetingMinutesReport.Section.summary.heading))
            let second = try XCTUnwrap(document.range(of: MeetingMinutesReport.Section.minutes.heading))
            let third = try XCTUnwrap(document.range(of: MeetingMinutesReport.Section.transcript.heading))
            XCTAssertLessThan(first.lowerBound, second.lowerBound)
            XCTAssertLessThan(second.lowerBound, third.lowerBound)
            let minutes = document[second.upperBound..<third.lowerBound]
            XCTAssertTrue(minutes.contains("周五交付。下周一复核。"))
            XCTAssertFalse(minutes.contains("00:03"))
            XCTAssertTrue(document[third.upperBound...].contains("00:03–00:06"))
            XCTAssertTrue(document[third.upperBound...].contains("嗯，周五交付。"))
        }
        try reopened.updateSpeechClipText(clipId: "a", text: "周一交付。")
        try reopened.saveMeetingMinutes(id: meeting.id, summary: "Updated", refinements: draft.refinements)
        XCTAssertNil(reopened.fetchSpeechClips(meetingId: meeting.id).first?.cleanedText)
    }

    func testReportPreservesDifferentContactsAndUnassignedTurns() {
        func segment(_ id: String, _ speaker: String, _ contact: String?) -> TranscriptSegment {
            TranscriptSegment(id: id, startTime: Double(id)!, endTime: Double(id)! + 1, text: "OK", speakerLabel: speaker, contactId: contact, isFinal: true)
        }
        let segments = [segment("1", "Alex", "person-a"), segment("2", "Alex", "person-b"),
                        segment("3", "?", nil), segment("4", "?", nil)]
        let report = MeetingMinutesReport(meeting: Meeting.create(title: "Test"), segments: segments, speakers: MeetingSpeakerNames())
        XCTAssertEqual(report.turns.map(\.id), ["1", "2", "3", "4"])
    }

    func testNoSummarySectionForOlderOrBlankRecords() {
        var meeting = Meeting.create(title: "Older meeting")
        for missing in [nil, "", "  \n "] as [String?] {
            meeting.summary = missing
            XCTAssertNil(meeting.savedSummary)
            for target in [MeetingRecordText.file, .clipboard] {
                let export = target.render(meeting: meeting, attendees: "Lin", segments: [], speakers: MeetingSpeakerNames())
                XCTAssertFalse(export.contains(loc("ai_summary_title")))
                XCTAssertTrue(export.contains(meeting.title))
            }
        }
    }

    func testDuplicateCancelledAndFailedRequestsKeepTheLastSuccessfulSummary() async throws {
        let db = DatabaseManager(dataDirectory: try makeTemporaryDatabaseDirectory())
        var meeting = Meeting.create(title: "Retry")
        meeting.summary = "Original"
        try db.createMeeting(meeting)
        let id = meeting.id
        let generation = MeetingSummaryGeneration()
        let started = expectation(description: "Old request started")
        let returned = expectation(description: "Old request returned after cancellation")
        var release: CheckedContinuation<String, Never>?
        generation.start(for: id, database: db) {
            let value: String = await withCheckedContinuation {
                release = $0
                started.fulfill()
            }
            returned.fulfill()
            return value
        } didSave: { _ in XCTFail("Cancelled result replaced saved minutes") }
        await fulfillment(of: [started], timeout: 2)
        generation.start(for: id, database: db) { XCTFail("Duplicate request"); return "Duplicate" } didSave: { _ in }
        generation.cancel(for: id)
        let saved = expectation(description: "Retry saved")
        generation.start(for: id, database: db) { "Replacement" } didSave: { _ in saved.fulfill() }
        await fulfillment(of: [saved], timeout: 2)
        release?.resume(returning: "Stale result")
        await fulfillment(of: [returned], timeout: 2)

        generation.start(for: id, database: db) { throw CloudLLMError.timeout } didSave: { _ in XCTFail("Failure saved") }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while generation.isGenerating(for: id), clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(generation.errors[id])
        XCTAssertEqual(db.fetchAllMeetings().first?.summary, "Replacement")
    }
}
