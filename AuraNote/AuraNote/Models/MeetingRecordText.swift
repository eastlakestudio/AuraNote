import Foundation

enum MeetingRecordText {
    case file, clipboard

    func render(meeting: Meeting, attendees: String, segments: [TranscriptSegment], speakers: MeetingSpeakerNames) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = self == .file ? "yyyy-MM-dd HH:mm:ss" : "yyyy-MM-dd HH:mm"
        var metadata = [
            String(format: loc("copy_topic"), meeting.title),
            String(format: loc("copy_location"), meeting.location ?? loc("not_specified")),
            String(format: loc("copy_time"), formatter.string(from: meeting.createdAt))
        ]
        if self == .file {
            let duration = String(format: loc("duration_min_sec"), meeting.duration / 60, meeting.duration % 60)
            metadata.append(String(format: loc("record_duration_fmt"), duration))
        }
        metadata.append(String(format: loc("copy_attendees"), attendees))
        if meeting.savedSummary != nil {
            let report = MeetingMinutesReport(meeting: meeting, segments: segments, speakers: speakers)
            return report.document(markdown: false, metadata: metadata.dropFirst().joined(separator: "\n"))
        }
        var text = metadata.joined(separator: "\n") + "\n\n"
        if self == .file {
            let rule = String(repeating: "=", count: 40)
            text += "\(rule)\n\(loc("export_record_title"))\n\(rule)\n\n"
        }
        let separator = self == .file ? "\n\n" : "\n"
        for segment in segments where segment.isFinal && !segment.isPlaceholder {
            let speaker = speakers.name(label: segment.speakerLabel, contactID: segment.contactId, manual: segment.isManualEdit)
            text += "[\(segment.formattedTime)] \(speaker): \(segment.text)\(separator)"
        }
        return text
    }
}
