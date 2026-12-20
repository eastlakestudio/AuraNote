import Foundation

struct MeetingMinutesReport {
    enum Section: CaseIterable, Hashable {
        case summary, minutes, transcript

        var heading: String {
            switch self {
            case .summary: loc("report_summary_heading")
            case .minutes: loc("report_minutes_heading")
            case .transcript: loc("report_transcript_heading")
            }
        }
    }

    struct Turn: Identifiable {
        let id: String
        let speaker: String
        var text: String
    }

    struct Utterance: Identifiable {
        let id: String
        let speaker: String
        let timeRange: String
        let original: String
    }

    struct Refinement {
        let clipID: String
        let original: String
        let text: String
    }

    let title: String
    let summary: String?
    private(set) var turns: [Turn] = []
    private(set) var utterances: [Utterance] = []
    private(set) var refinements: [Refinement] = []

    static func canExport(meeting: Meeting?, segments: [TranscriptSegment]) -> Bool {
        guard let meeting else { return false }
        return meeting.savedSummary != nil || segments.contains(where: hasFinalText)
    }

    private static func hasFinalText(_ segment: TranscriptSegment) -> Bool {
        segment.isFinal && !segment.isPlaceholder && segment.text.contains { !$0.isWhitespace }
    }

    init(meeting: Meeting, segments: [TranscriptSegment], speakers: MeetingSpeakerNames) {
        title = meeting.title
        summary = meeting.savedSummary
        var previous: MeetingSpeakerIdentity?
        var previousEnd = 0.0
        var paragraphSize = 0
        for segment in segments.filter(Self.hasFinalText).sorted(by: { $0.startTime < $1.startTime }) {
            let identity = speakers.identity(label: segment.speakerLabel, contactID: segment.contactId, manual: segment.isManualEdit)
            let unassigned = identity.contactID == nil && identity.label == "?"
            let name = unassigned ? loc("unassigned_speaker")
                : speakers.name(label: segment.speakerLabel, contactID: segment.contactId, manual: segment.isManualEdit)
            utterances.append(.init(id: segment.id, speaker: name, timeRange: "\(segment.formattedTime)–\(segment.formattedEndTime)",
                                    original: segment.text))

            let clean: String
            if let stored = segment.cleanedText, stored.contains(where: { !$0.isWhitespace }) {
                clean = stored.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                clean = Self.cleanForMinutes(segment.text)
                if clean != segment.text {
                    refinements.append(.init(clipID: segment.id, original: segment.text, text: clean))
                }
            }
            if !unassigned, previous == identity, let index = turns.indices.last {
                let gap = segment.startTime - previousEnd
                let newParagraph = gap >= 15 || (paragraphSize >= 320 && gap >= 3.5) || paragraphSize >= 520
                let joiner = newParagraph ? "\n\n" : Self.joiner(after: turns[index].text, before: clean)
                turns[index].text += joiner + clean
                paragraphSize = newParagraph ? clean.count : paragraphSize + joiner.count + clean.count
            } else {
                turns.append(.init(id: segment.id, speaker: name, text: clean))
                paragraphSize = clean.count
            }
            previous = identity
            previousEnd = segment.endTime
        }
    }

    // Only remove a detached hesitation when there is speech after it. A standalone reply stays intact.
    private static func cleanForMinutes(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，、。…"))
        var remainder = trimmed[...]
        while let boundary = remainder.rangeOfCharacter(from: separators),
              ["呃", "嗯", "唔", "uh", "um", "umm"].contains(remainder[..<boundary.lowerBound].lowercased()) {
            let next = remainder[boundary.upperBound...].drop { $0.unicodeScalars.allSatisfy(separators.contains) }
            guard !next.isEmpty else { break }
            remainder = next
        }
        return String(remainder)
    }

    private static func joiner(after left: String, before right: String) -> String {
        guard let a = left.last, let b = right.first, !a.isWhitespace, !b.isWhitespace else { return "" }
        if b.isASCII && (b.isLetter || b.isNumber) && a.isASCII { return " " }
        return ""
    }

    func exportHeading(_ section: Section) -> String {
        guard summary == nil else { return section.heading }
        switch section {
        case .minutes: return loc("record_minutes_heading")
        case .transcript: return loc("record_transcript_heading")
        case .summary: return section.heading
        }
    }

    func document(markdown: Bool, metadata: String? = nil) -> String {
        let heading = markdown ? "## " : ""
        var parts = [(markdown ? "# " : "") + title]
        if summary != nil { parts.append(heading + Section.summary.heading) }
        if let metadata { parts.append(metadata) }
        if let summary { parts.append(summary) }
        parts.append(heading + exportHeading(.minutes))
        parts += turns.map { turn in
            markdown ? "**\(Self.markdownLabel(turn.speaker))**\n\n\(turn.text)" : "\(turn.speaker)\n\(turn.text)"
        }
        parts.append(heading + exportHeading(.transcript))
        parts += utterances.map { row in
            markdown ? "`\(row.timeRange)` **\(Self.markdownLabel(row.speaker))**\n\n\(row.original)"
                     : "[\(row.timeRange)] \(row.speaker): \(row.original)"
        }
        return parts.joined(separator: "\n\n")
    }

    private static func markdownLabel(_ label: String) -> String {
        label.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "*", with: "\\*")
    }
}
