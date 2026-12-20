import XCTest
@testable import AuraNote

final class MeetingPeopleTests: XCTestCase {
    func testParticipantNamesSurviveReopeningAMeeting() {
        let names = ["小林", "Mary Jane", "Lee, Jr.", "[Amy]", "Anne \"AJ\" Lee"]
        let saved = MeetingAttendees.store(names + ["小林", " "])
        XCTAssertEqual(MeetingAttendees.names(in: saved), names)
        XCTAssertEqual(MeetingAttendees.display(saved), names.joined(separator: ", "))
        XCTAssertEqual(MeetingAttendees.names(in: "小林  Alex 小林"), ["小林", "Alex"])
        XCTAssertEqual(MeetingAttendees.names(in: MeetingAttendees.store([])), [])
    }

    func testMeetingSpeakerGroupsUseContactIdentityWhenAvailable() {
        let first = MeetingSpeakerIdentity(label: "Alex", contactID: "one")
        let second = MeetingSpeakerIdentity(label: "Alex", contactID: "two")
        let renamed = MeetingSpeakerIdentity(label: "Alex Chen", contactID: "one")
        let unbound = MeetingSpeakerIdentity(label: "Alex", contactID: nil)
        XCTAssertEqual(Set([first, second, renamed, unbound]).count, 3)
        XCTAssertEqual(MeetingSpeakerIdentity(label: "", contactID: nil),
                       MeetingSpeakerIdentity(label: "?", contactID: ""))
    }

    func testEngineNumberingStaysSeparateFromLocalClustersAndNamesPeopleEntered() {
        var names = MeetingSpeakerNames()
        let rows: [MeetingSpeakerNames.Row] = [
            .init(label: "Speaker_1", contactID: nil, manual: false, start: 5),
            .init(label: "Speaker_A", contactID: "temp", manual: false, start: 1),
            .init(label: "Speaker_S0", contactID: nil, manual: false, start: 8),
            .init(label: "Speaker_A", contactID: "real", manual: false, start: 3),
            .init(label: "Speaker_1", contactID: nil, manual: true, start: 9),
            .init(label: "发言人 2", contactID: "real2", manual: false, start: 11)
        ]
        names.update(rows, pendingIDs: ["Speaker_A": "temp"])
        XCTAssertEqual(names.name(label: "Speaker_A", contactID: "temp"), "发言人 1")
        XCTAssertEqual(names.name(label: "Speaker_1", contactID: nil), "发言人 3")
        XCTAssertEqual(names.name(label: "Speaker_S0", contactID: nil), "发言人 4")
        XCTAssertEqual(names.name(label: "Speaker_A", contactID: "real"), "Speaker_A")
        XCTAssertEqual(names.name(label: "Speaker_1", contactID: nil, manual: true), "Speaker_1")
        XCTAssertEqual(names.name(label: "?", contactID: nil), "?")
        XCTAssertEqual(names.identity(label: "Speaker_A", contactID: nil), names.identity(label: "Speaker_A", contactID: "temp"))
        XCTAssertNotEqual(names.identity(label: "Speaker_1", contactID: nil, manual: true), names.identity(label: "Speaker_1", contactID: nil))

        names.update(rows.filter { $0.label != "Speaker_A" }, pendingIDs: [:])
        names.usesEnglish = true
        XCTAssertEqual(names.name(label: "Speaker_1", contactID: nil), "Speaker 3")
        XCTAssertTrue(MeetingSpeakerNames.isGeneratedLabel("Speaker_26"))
        XCTAssertTrue(MeetingSpeakerNames.isGeneratedLabel("Speaker_S10"))
        for realName in ["Speaker_Smith", "Speaker Team", "A", "Speaker_"] {
            XCTAssertFalse(MeetingSpeakerNames.isGeneratedLabel(realName))
        }
    }
}
