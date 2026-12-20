import Foundation
import SQLite3

// MARK: - SpeechClip CRUD 扩展

extension DatabaseManager {

    func saveSpeechClip(_ clip: SpeechClip) throws {
        let sql = """
        INSERT INTO speech_clips (id, meeting_id, speaker_label, contact_id, start_time, end_time, original_text, cleaned_text, audio_clip_path, is_key_clip, speaker_manually_assigned)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DBError.prepareFailed(lastError)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, clip.id.cString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, clip.meetingId.cString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, clip.speakerLabel.cString, -1, SQLITE_TRANSIENT)
        bindOptionalText(stmt, index: 4, value: clip.contactId)
        sqlite3_bind_double(stmt, 5, clip.startTime)
        sqlite3_bind_double(stmt, 6, clip.endTime)
        sqlite3_bind_text(stmt, 7, clip.originalText.cString, -1, SQLITE_TRANSIENT)
        bindOptionalText(stmt, index: 8, value: clip.cleanedText)
        bindOptionalText(stmt, index: 9, value: clip.audioClipPath)
        sqlite3_bind_int(stmt, 10, clip.isKeyClip ? 1 : 0)
        sqlite3_bind_int(stmt, 11, clip.isManualEdit == true ? 1 : 0)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DBError.executeFailed(lastError)
        }
    }

    func deleteSpeechClips(meetingId: String) throws {
        let sql = "DELETE FROM speech_clips WHERE meeting_id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DBError.prepareFailed(lastError)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, meetingId.cString, -1, SQLITE_TRANSIENT)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DBError.executeFailed(lastError)
        }
    }

    func fetchSpeechClipsCount(meetingId: String) -> Int {
        let sql = "SELECT COUNT(*) FROM speech_clips WHERE meeting_id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, meetingId.cString, -1, SQLITE_TRANSIENT)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int(stmt, 0))
        }
        return 0
    }

    func fetchSpeechClips(meetingId: String) -> [SpeechClip] {
        let sql = "SELECT id, meeting_id, speaker_label, contact_id, start_time, end_time, original_text, cleaned_text, audio_clip_path, is_key_clip, speaker_manually_assigned FROM speech_clips WHERE meeting_id = ? ORDER BY start_time ASC"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, meetingId.cString, -1, SQLITE_TRANSIENT)

        var clips: [SpeechClip] = []

        while sqlite3_step(stmt) == SQLITE_ROW {
            clips.append(makeSpeechClip(from: stmt))
        }
        return clips
    }

    func updateSpeechClipContact(clipId: String, speakerLabel: String, contactId: String?, isManualEdit: Bool? = nil) throws {
        let sql = "UPDATE speech_clips SET speaker_label = ?, contact_id = ?, speaker_manually_assigned = COALESCE(?, speaker_manually_assigned) WHERE id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DBError.prepareFailed(lastError)
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, speakerLabel.cString, -1, SQLITE_TRANSIENT)
        bindOptionalText(stmt, index: 2, value: contactId)
        if let isManualEdit { sqlite3_bind_int(stmt, 3, isManualEdit ? 1 : 0) }
        sqlite3_bind_text(stmt, 4, clipId.cString, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DBError.executeFailed(lastError)
        }
    }

    /// Newly transcribed or live fragments may not have reached the periodic snapshot yet.
    /// Existing rows keep their edited text, audio path, timestamps and other metadata.
    func persistSpeakerAssignment(_ segment: TranscriptSegment, meetingID: String,
                                  label: String, contactID: String?) throws {
        let sql = """
        UPDATE speech_clips SET speaker_label = ?, contact_id = ?, speaker_manually_assigned = 1
        WHERE meeting_id = ? AND id = ?
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DBError.prepareFailed(lastError)
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, label.cString, -1, SQLITE_TRANSIENT)
        bindOptionalText(stmt, index: 2, value: contactID)
        sqlite3_bind_text(stmt, 3, meetingID.cString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 4, segment.id.cString, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw DBError.executeFailed(lastError) }
        if sqlite3_changes(db) == 0 {
            try saveSpeechClip(SpeechClip(id: segment.id, meetingId: meetingID, speakerLabel: label,
                                          contactId: contactID, startTime: segment.startTime, endTime: segment.endTime,
                                          originalText: segment.text, isKeyClip: false, isManualEdit: true))
        }
    }

    func updateSpeechClipText(clipId: String, text: String) throws {
        let sql = "UPDATE speech_clips SET original_text = ?1, cleaned_text = CASE WHEN original_text = ?1 THEN cleaned_text END WHERE id = ?2"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DBError.prepareFailed(lastError)
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, text.cString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, clipId.cString, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DBError.executeFailed(lastError)
        }
    }

    func saveMeetingMinutes(id: String, summary: String, refinements: [MeetingMinutesReport.Refinement]) throws {
        try beginTransaction()
        do {
            let sql = """
            UPDATE speech_clips SET cleaned_text = ?
            WHERE meeting_id = ? AND id = ? AND original_text = ?
                  AND (cleaned_text IS NULL OR trim(cleaned_text) = '')
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw DBError.prepareFailed(lastError) }
            defer { sqlite3_finalize(stmt) }
            for row in refinements {
                sqlite3_reset(stmt)
                sqlite3_bind_text(stmt, 1, row.text.cString, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 2, id.cString, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 3, row.clipID.cString, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 4, row.original.cString, -1, SQLITE_TRANSIENT)
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw DBError.executeFailed(lastError) }
            }
            try updateMeetingSummary(id: id, summary: summary)
            try commitTransaction()
        } catch {
            try? rollbackTransaction()
            throw error
        }
    }

    func fetchSpeechClips(forContact contactId: String) -> [SpeechClip] {
        let sql = "SELECT id, meeting_id, speaker_label, contact_id, start_time, end_time, original_text, cleaned_text, audio_clip_path, is_key_clip, speaker_manually_assigned FROM speech_clips WHERE contact_id = ? ORDER BY start_time ASC"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, contactId.cString, -1, SQLITE_TRANSIENT)

        var clips: [SpeechClip] = []

        while sqlite3_step(stmt) == SQLITE_ROW {
            clips.append(makeSpeechClip(from: stmt))
        }
        return clips
    }

    func fetchSpeechClipsGroupedByMeeting(forContact contactId: String) -> [(meeting: Meeting, clips: [SpeechClip])] {
        let clipsSQL = """
        SELECT sc.id, sc.meeting_id, sc.speaker_label, sc.contact_id, sc.start_time, sc.end_time, 
               sc.original_text, sc.cleaned_text, sc.audio_clip_path, sc.is_key_clip, sc.speaker_manually_assigned,
               m.title, m.created_at as meeting_created, m.audio_path
        FROM speech_clips sc
        JOIN meetings m ON m.id = sc.meeting_id
        WHERE sc.contact_id = ?
        ORDER BY m.created_at DESC, m.id, sc.start_time ASC, sc.id
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, clipsSQL, -1, &stmt, nil) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, contactId.cString, -1, SQLITE_TRANSIENT)

        var groups: [String: (meeting: Meeting, clips: [SpeechClip])] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = columnText(stmt, index: 0)
            let meetingId = columnText(stmt, index: 1)
            let speaker = columnText(stmt, index: 2)
            let cid = columnOptionalText(stmt, index: 3)
            let start = sqlite3_column_double(stmt, 4)
            let end = sqlite3_column_double(stmt, 5)
            let text = columnText(stmt, index: 6)
            let cleaned = columnOptionalText(stmt, index: 7)
            let path = columnOptionalText(stmt, index: 8)
            let isKey = sqlite3_column_int(stmt, 9) != 0
            let title = columnText(stmt, index: 11)
            let meetingCreated = Self.parseDate(columnText(stmt, index: 12)) ?? .distantPast

            let clip = SpeechClip(id: id, meetingId: meetingId, speakerLabel: speaker, contactId: cid,
                                   startTime: start, endTime: end, originalText: text, cleanedText: cleaned,
                                   audioClipPath: path, isKeyClip: isKey, isManualEdit: sqlite3_column_int(stmt, 10) != 0)

            if groups[meetingId] == nil {
                let meeting = Meeting(id: meetingId, parentMeetingId: nil, title: title,
                                      location: nil, audioPath: columnText(stmt, index: 13), duration: 0, status: .completed,
                                      summary: nil, createdAt: meetingCreated, updatedAt: meetingCreated)
                groups[meetingId] = (meeting: meeting, clips: [])
            }
            groups[meetingId]?.clips.append(clip)
        }
        return groups.values.sorted {
            $0.meeting.createdAt == $1.meeting.createdAt
                ? $0.meeting.id < $1.meeting.id
                : $0.meeting.createdAt > $1.meeting.createdAt
        }
    }

    func splitSpeechClip(oldClipId: String, newClip1: SpeechClip, newClip2: SpeechClip) throws {
        try replaceSpeechClips(ids: [oldClipId], with: [newClip1, newClip2])
    }

    func replaceSpeechClips(ids: [String], with clips: [SpeechClip]) throws {
        guard sqlite3_exec(db, "BEGIN TRANSACTION", nil, nil, nil) == SQLITE_OK else {
            throw DBError.executeFailed("BEGIN TRANSACTION: " + lastError)
        }

        do {
            let deleteSql = "DELETE FROM speech_clips WHERE id = ?"
            var delStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, deleteSql, -1, &delStmt, nil) == SQLITE_OK else {
                throw DBError.prepareFailed("DELETE speech_clips: " + lastError)
            }
            defer { sqlite3_finalize(delStmt) }
            for id in ids {
                sqlite3_bind_text(delStmt, 1, id.cString, -1, SQLITE_TRANSIENT)
                guard sqlite3_step(delStmt) == SQLITE_DONE else {
                    throw DBError.executeFailed("DELETE step: " + lastError)
                }
                sqlite3_reset(delStmt)
            }

            for clip in clips {
                try saveSpeechClip(clip)
            }

            guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else {
                throw DBError.executeFailed("COMMIT: " + lastError)
            }
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }
}
