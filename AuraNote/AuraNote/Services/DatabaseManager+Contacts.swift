import Foundation
import SQLite3

extension Notification.Name {
    static let contactDirectoryDidChange = Notification.Name("AuraNote.contactDirectoryDidChange")
}

struct ContactActivity {
    var hasVoiceprint = false
    var meetings = 0
    var clips = 0
    var seconds: Double = 0
}

// MARK: - Contacts CRUD 扩展

extension DatabaseManager {

    private func runContactStatement(_ sql: String, _ values: [String], row: (OpaquePointer?) -> Void = { _ in }) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DBError.prepareFailed(lastError)
        }
        defer { sqlite3_finalize(stmt) }
        for (offset, value) in values.enumerated() {
            sqlite3_bind_text(stmt, Int32(offset + 1), value.cString, -1, SQLITE_TRANSIENT)
        }
        var result = sqlite3_step(stmt)
        while result == SQLITE_ROW {
            row(stmt)
            result = sqlite3_step(stmt)
        }
        guard result == SQLITE_DONE else { throw DBError.executeFailed(lastError) }
    }

    func deleteContact(id: String) throws {
        try deleteContacts(ids: [id])
    }

    func deleteContacts(ids: Set<String>) throws {
        try beginTransaction()
        do {
            for id in ids {
                try runContactStatement("UPDATE speech_clips SET contact_id = NULL WHERE contact_id = ?", [id])
                try runContactStatement("DELETE FROM contacts WHERE id = ?", [id])
            }
            try commitTransaction()
        } catch {
            try? rollbackTransaction()
            throw error
        }
    }

    func saveContactProfile(_ contact: Contact, previousName: String?) throws {
        try beginTransaction()
        do {
            try saveContact(contact)
            if let previousName, previousName != contact.name {
                try runContactStatement("UPDATE speech_clips SET speaker_label = ? WHERE contact_id = ? AND speaker_label = ?",
                                        [contact.name, contact.id, previousName])
                try renameInMeetingRosters(contact: contact, previousName: previousName)
            }
            try commitTransaction()
        } catch {
            try? rollbackTransaction()
            throw error
        }
    }

    // Rosters store names. Linked clips identify their owner even when two contacts share a name.
    private func renameInMeetingRosters(contact: Contact, previousName: String) throws {
        var hasNamesake = false
        try runContactStatement("SELECT 1 FROM contacts WHERE name = ? AND id != ? LIMIT 1",
                                [previousName, contact.id]) { _ in hasNamesake = true }
        let sql = """
        WITH linked AS (SELECT DISTINCT meeting_id FROM speech_clips WHERE contact_id = ?),
             ambiguous AS (SELECT DISTINCT meeting_id FROM speech_clips WHERE speaker_label = ?
                           AND (contact_id IS NULL OR contact_id != ?))
        SELECT m.id, m.attendees, m.id IN linked, m.id IN ambiguous
        FROM meetings m WHERE m.id IN linked OR length(m.attendees) > 0
        """
        var updates: [(String, String)] = []
        try runContactStatement(sql, [contact.id, previousName, contact.id]) { stmt in
            let names = MeetingAttendees.names(in: columnOptionalText(stmt, index: 1))
            let linked = sqlite3_column_int(stmt, 2) != 0
            let canReplace = !hasNamesake && sqlite3_column_int(stmt, 3) == 0 && names.contains(previousName)
            guard linked || canReplace else { return }
            var result = canReplace ? names.map { $0 == previousName ? contact.name : $0 } : names
            if !result.contains(contact.name) { result.append(contact.name) }
            if result != names { updates.append((columnText(stmt, index: 0), MeetingAttendees.store(result))) }
        }
        for (id, value) in updates { try updateMeetingAttendees(id: id, attendees: value) }
    }

    func assignDirectoryClip(_ clip: SpeechClip, to contact: Contact, creatingContact: Bool = false) throws {
        try beginTransaction()
        do {
            let sql = """
            SELECT m.attendees, c.id, c.name FROM speech_clips s JOIN meetings m ON m.id = s.meeting_id
            LEFT JOIN contacts c ON c.id = s.contact_id WHERE s.id = ? AND m.id = ?
            """
            var names: [String]?
            var oldContact: (id: String, name: String)?
            try runContactStatement(sql, [clip.id, clip.meetingId]) { stmt in
                names = MeetingAttendees.names(in: columnOptionalText(stmt, index: 0))
                if let id = columnOptionalText(stmt, index: 1) { oldContact = (id, columnText(stmt, index: 2)) }
            }
            guard let names else { throw DBError.executeFailed(loc("no_speech_records")) }
            if creatingContact { try saveContact(contact) }
            try updateSpeechClipContact(clipId: clip.id, speakerLabel: contact.name, contactId: contact.id, isManualEdit: true)

            var revised = names
            if let oldContact, oldContact.name != contact.name, names.contains(oldContact.name) {
                var stillUsed = false
                let check = """
                SELECT 1 FROM contacts WHERE name = ? AND id != ?
                UNION ALL SELECT 1 FROM speech_clips WHERE meeting_id = ? AND (contact_id = ? OR speaker_label = ?) LIMIT 1
                """
                try runContactStatement(check, [oldContact.name, oldContact.id, clip.meetingId, oldContact.id, oldContact.name]) { _ in
                    stillUsed = true
                }
                if !stillUsed { revised = revised.map { $0 == oldContact.name ? contact.name : $0 } }
            }
            if !revised.contains(contact.name) { revised.append(contact.name) }
            if revised != names {
                try updateMeetingAttendees(id: clip.meetingId, attendees: MeetingAttendees.store(revised))
            }
            try commitTransaction()
        } catch {
            try? rollbackTransaction()
            throw error
        }
    }

    /// Directory statistics use the same explicit contact association as the personal meeting history.
    func fetchContactActivity() -> [String: ContactActivity] {
        let sql = """
        SELECT c.id, length(c.voice_embedding) > 0, COUNT(DISTINCT s.meeting_id), COUNT(s.id),
               COALESCE(SUM(MAX(0.0, s.end_time - s.start_time)), 0.0)
        FROM contacts c LEFT JOIN speech_clips s ON s.contact_id = c.id
        GROUP BY c.id
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(stmt) }
        var result: [String: ContactActivity] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            result[columnText(stmt, index: 0)] = ContactActivity(
                hasVoiceprint: sqlite3_column_int(stmt, 1) != 0,
                meetings: Int(sqlite3_column_int64(stmt, 2)),
                clips: Int(sqlite3_column_int64(stmt, 3)),
                seconds: sqlite3_column_double(stmt, 4)
            )
        }
        return result
    }

    @discardableResult
    func deleteContactClips(contactId: String, meetingId: String? = nil) throws -> [String] {
        var deleted: [String] = []
        let sql = "DELETE FROM speech_clips WHERE contact_id = ?" + (meetingId == nil ? "" : " AND meeting_id = ?") + " RETURNING id"
        try runContactStatement(sql, [contactId, meetingId].compactMap { $0 }) { stmt in
            deleted.append(columnText(stmt, index: 0))
        }
        return deleted
    }

    @discardableResult
    func deleteContactClips(contactId: String, clipIds: Set<String>) throws -> [String] {
        var deleted: [String] = []
        try beginTransaction()
        do {
            let sql = "DELETE FROM speech_clips WHERE contact_id = ? AND id = ? RETURNING id"
            for clipId in clipIds {
                try runContactStatement(sql, [contactId, clipId]) { stmt in deleted.append(columnText(stmt, index: 0)) }
            }
            try commitTransaction()
            return deleted
        } catch {
            try? rollbackTransaction()
            throw error
        }
    }

    func saveContactEmbedding(contactId: String, embedding: [Float]) throws {
        let data = embedding.withUnsafeBytes { Data($0) }
        let sql = "UPDATE contacts SET voice_embedding = ? WHERE id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DBError.prepareFailed(lastError)
        }
        defer { sqlite3_finalize(stmt) }
        _ = data.withUnsafeBytes { ptr in
            sqlite3_bind_blob(stmt, 1, ptr.baseAddress, Int32(data.count), SQLITE_TRANSIENT)
        }
        sqlite3_bind_text(stmt, 2, contactId.cString, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DBError.executeFailed(lastError)
        }
    }

    /// 用新样本更新联系人声纹：球面滑动平均，避免单场嘈杂录音冲掉历史声纹
    /// - 无历史声纹或维度变化：直接保存归一化后的新向量
    /// - 有历史声纹：`normalize((1-α)·old + α·new)`，`α = clamp(时长/60, 0.1, 0.4)`；新样本短于 2 秒时不更新
    /// - Parameters:
    ///   - contactId: 目标联系人 ID
    ///   - newEmbedding: 本次新提取的声纹向量
    ///   - newDuration: 新样本对应的发言时长（秒）
    func mergeContactEmbedding(contactId: String, newEmbedding: [Float], newDuration: Float) throws {
        guard !newEmbedding.isEmpty else { return }
        let existing = fetchContactEmbedding(contactId: contactId)
        guard let merged = Self.blendedContactEmbedding(existing: existing, new: newEmbedding, newDuration: newDuration) else {
            AppLog.info("mergeContactEmbedding: skipped, newDuration=\(String(format: "%.1f", newDuration))s too short")
            return
        }
        let hasHistory = existing.map { $0.count == newEmbedding.count } ?? false
        let total = (hasHistory ? fetchContactEmbeddingDuration(contactId: contactId) : 0) + max(0, newDuration)
        try saveContactEmbedding(contactId: contactId, embedding: merged)
        try updateContactEmbeddingDuration(contactId: contactId, duration: total)
        AppLog.info("mergeContactEmbedding: \(hasHistory ? "blended" : "first save"), newDuration=\(String(format: "%.1f", newDuration))s, total=\(String(format: "%.1f", total))s")
    }

    /// 声纹融合规则（纯函数，便于测试）。返回 nil 表示不更新。
    nonisolated static func blendedContactEmbedding(existing: [Float]?, new: [Float], newDuration: Float) -> [Float]? {
        guard !new.isEmpty else { return nil }
        let fresh = FastAgglomerativeClusterer.l2Normalize(new)
        guard let existing, existing.count == new.count else { return fresh }
        guard newDuration >= 2 else { return nil }
        let alpha = min(0.4, max(0.1, newDuration / 60))
        let old = FastAgglomerativeClusterer.l2Normalize(existing)
        var blended = [Float](repeating: 0, count: old.count)
        for i in 0..<old.count { blended[i] = (1 - alpha) * old[i] + alpha * fresh[i] }
        return FastAgglomerativeClusterer.l2Normalize(blended)
    }

    /// 读取联系人的累计声纹采样时长
    func fetchContactEmbeddingDuration(contactId: String) -> Float {
        let sql = "SELECT voice_embedding_duration FROM contacts WHERE id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, contactId.cString, -1, SQLITE_TRANSIENT)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return Float(sqlite3_column_double(stmt, 0))
        }
        return 0
    }

    /// 更新联系人的累计声纹采样时长
    private func updateContactEmbeddingDuration(contactId: String, duration: Float) throws {
        let sql = "UPDATE contacts SET voice_embedding_duration = ? WHERE id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DBError.prepareFailed(lastError)
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, Double(duration))
        sqlite3_bind_text(stmt, 2, contactId.cString, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DBError.executeFailed(lastError)
        }
    }

    /// 将某场会议中指定发言人的声纹合并到目标联系人
    /// - Parameters:
    ///   - meetingId: 会议 ID（用于查找该会议的声纹存档）
    ///   - speakerLabel: 源发言人标签（如 Speaker_S0）
    ///   - contactId: 目标联系人 ID
    ///   - duration: 新样本的发言时长（秒），用于时长加权
    func mergeSpeakerEmbeddingToContact(meetingId: String, speakerLabel: String, contactId: String, duration: Float = 0) throws {
        let embeddings = fetchMeetingEmbeddings(meetingId: meetingId)
        guard let emb = embeddings[speakerLabel] else {
            AppLog.info("mergeSpeakerEmbeddingToContact: no embedding for \(speakerLabel) in meeting \(meetingId)")
            return
        }
        try mergeContactEmbedding(contactId: contactId, newEmbedding: emb, newDuration: duration)
        AppLog.info("mergeSpeakerEmbeddingToContact: \(speakerLabel) -> \(contactId) from meeting \(meetingId), duration=\(String(format: "%.1f", duration))s")
    }

    /// 读取单个联系人的声纹向量
    func fetchContactEmbedding(contactId: String) -> [Float]? {
        let sql = "SELECT voice_embedding FROM contacts WHERE id = ? AND voice_embedding IS NOT NULL"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, contactId.cString, -1, SQLITE_TRANSIENT)
        if sqlite3_step(stmt) == SQLITE_ROW {
            if let blob = sqlite3_column_blob(stmt, 0) {
                let count = Int(sqlite3_column_bytes(stmt, 0))
                let data = Data(bytes: blob, count: count)
                return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            }
        }
        return nil
    }
    
    /// 清除单个联系人的声纹特征
    func clearContactEmbedding(contactId: String) throws {
        let sql = "UPDATE contacts SET voice_embedding = NULL, voice_embedding_duration = 0 WHERE id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DBError.prepareFailed(lastError)
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, contactId.cString, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DBError.executeFailed(lastError)
        }
    }
    
    /// 清除所有联系人的声纹特征
    func clearAllContactEmbeddings() throws {
        let sql = "UPDATE contacts SET voice_embedding = NULL, voice_embedding_duration = 0"
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw DBError.executeFailed(lastError)
        }
    }

    func fetchContactsWithEmbeddings() -> [(id: String, name: String, embedding: [Float])] {
        let sql = "SELECT id, name, voice_embedding FROM contacts WHERE voice_embedding IS NOT NULL"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var results: [(id: String, name: String, embedding: [Float])] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = columnText(stmt, index: 0)
            let name = columnText(stmt, index: 1)
            if let blob = sqlite3_column_blob(stmt, 2) {
                let count = Int(sqlite3_column_bytes(stmt, 2))
                let data = Data(bytes: blob, count: count)
                let embedding = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                if !embedding.isEmpty {
                    results.append((id: id, name: name, embedding: embedding))
                }
            }
        }
        return results
    }

    func saveMeetingEmbeddings(meetingId: String, embeddings: [String: [Float]]) throws {
        let data = try JSONEncoder().encode(embeddings)
        let sql = "UPDATE meetings SET embedding_blob = ? WHERE id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DBError.prepareFailed(lastError)
        }
        defer { sqlite3_finalize(stmt) }
        _ = data.withUnsafeBytes { ptr in
            sqlite3_bind_blob(stmt, 1, ptr.baseAddress, Int32(data.count), SQLITE_TRANSIENT)
        }
        sqlite3_bind_text(stmt, 2, meetingId.cString, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DBError.executeFailed(lastError)
        }
    }

    func fetchMeetingEmbeddings(meetingId: String) -> [String: [Float]] {
        let sql = "SELECT embedding_blob FROM meetings WHERE id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, meetingId.cString, -1, SQLITE_TRANSIENT)
        if sqlite3_step(stmt) == SQLITE_ROW {
            if let blob = sqlite3_column_blob(stmt, 0) {
                let count = Int(sqlite3_column_bytes(stmt, 0))
                let data = Data(bytes: blob, count: count)
                return (try? JSONDecoder().decode([String: [Float]].self, from: data)) ?? [:]
            }
        }
        return [:]
    }

    /// 把会议声纹的键从临时标签改为最终姓名，供「延续上一次会议」按姓名继承。
    /// 目标键已存在时取两者归一化后的平均。
    func renameMeetingEmbedding(meetingId: String, from oldKey: String, to newKey: String) throws {
        guard oldKey != newKey else { return }
        var embeddings = fetchMeetingEmbeddings(meetingId: meetingId)
        guard let vector = embeddings.removeValue(forKey: oldKey) else { return }
        if let existing = embeddings[newKey], existing.count == vector.count {
            let a = FastAgglomerativeClusterer.l2Normalize(existing)
            let b = FastAgglomerativeClusterer.l2Normalize(vector)
            embeddings[newKey] = FastAgglomerativeClusterer.l2Normalize(zip(a, b).map { $0 + $1 })
        } else {
            embeddings[newKey] = vector
        }
        try saveMeetingEmbeddings(meetingId: meetingId, embeddings: embeddings)
    }

    /// 声纹匹配档案：通讯录声纹 + 父会议（「延续上一次会议」）中已出现的说话人
    func fetchVoiceprintProfiles(parentMeetingId: String?) -> [VoiceprintProfile] {
        var profiles = fetchContactsWithEmbeddings().map {
            VoiceprintProfile(id: $0.id, name: $0.name, embedding: $0.embedding, sourceType: .contact)
        }
        if let parentMeetingId, !parentMeetingId.isEmpty {
            profiles += SpeakerIdentityResolver.parentProfiles(from: fetchMeetingEmbeddings(meetingId: parentMeetingId))
        }
        return profiles
    }

    func fetchAllContacts() -> [Contact] {
        let sql = "SELECT id, name, role, company, avatar_url, created_at, updated_at FROM contacts ORDER BY name ASC"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var contacts: [Contact] = []

        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = columnText(stmt, index: 0)
            let name = columnText(stmt, index: 1)
            let role = columnOptionalText(stmt, index: 2)
            let company = columnOptionalText(stmt, index: 3)
            let avatar = columnOptionalText(stmt, index: 4)
            let created = Self.dateFormatter.date(from: columnText(stmt, index: 5)) ?? Date()
            let updated = Self.dateFormatter.date(from: columnText(stmt, index: 6)) ?? Date()

            contacts.append(Contact(id: id, name: name, role: role, company: company, avatarUrl: avatar, createdAt: created, updatedAt: updated))
        }
        return contacts
    }

    func saveContact(_ contact: Contact) throws {
        let sql = """
        INSERT INTO contacts (id, name, role, company, avatar_url, created_at, updated_at) 
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET 
            name = excluded.name, 
            role = excluded.role,
            company = excluded.company,
            avatar_url = excluded.avatar_url, 
            updated_at = excluded.updated_at
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DBError.prepareFailed(lastError)
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, contact.id.cString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, contact.name.cString, -1, SQLITE_TRANSIENT)
        bindOptionalText(stmt, index: 3, value: contact.role)
        bindOptionalText(stmt, index: 4, value: contact.company)
        bindOptionalText(stmt, index: 5, value: contact.avatarUrl)
        sqlite3_bind_text(stmt, 6, Self.dateFormatter.string(from: contact.createdAt).cString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 7, Self.dateFormatter.string(from: contact.updatedAt).cString, -1, SQLITE_TRANSIENT)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DBError.executeFailed(lastError)
        }
    }

    func fetchContact(byName name: String) -> Contact? {
        let sql = "SELECT id, name, role, company, avatar_url, created_at, updated_at FROM contacts WHERE name = ? LIMIT 1"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, name.cString, -1, SQLITE_TRANSIENT)

        if sqlite3_step(stmt) == SQLITE_ROW {
            let id = columnText(stmt, index: 0)
            let fetchedName = columnText(stmt, index: 1)
            let role = columnOptionalText(stmt, index: 2)
            let company = columnOptionalText(stmt, index: 3)
            let avatar = columnOptionalText(stmt, index: 4)
            let created = Self.dateFormatter.date(from: columnText(stmt, index: 5)) ?? Date()
            let updated = Self.dateFormatter.date(from: columnText(stmt, index: 6)) ?? Date()

            return Contact(id: id, name: fetchedName, role: role, company: company, avatarUrl: avatar, createdAt: created, updatedAt: updated)
        }
        return nil
    }

    func saveOrUpdateSpeakerContact(speakerId: String, name: String, embedding: [Float]) throws {
        guard !speakerId.hasPrefix("Speaker_"), speakerId != "?", speakerId != "Speaker_1", !embedding.isEmpty else { return }
        let contact = Contact(
            id: speakerId,
            name: name,
            role: nil,
            company: nil,
            avatarUrl: nil,
            createdAt: Date(),
            updatedAt: Date()
        )
        try saveContact(contact)
        try saveContactEmbedding(contactId: speakerId, embedding: embedding)
    }
}
