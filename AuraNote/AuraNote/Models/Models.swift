import Foundation

enum MeetingAttendees {
    static func names(in value: String?) -> [String] {
        guard let value, !value.isEmpty else { return [] }
        if value.hasPrefix("["), let names = try? JSONDecoder().decode([String].self, from: Data(value.utf8)) {
            return uniqueNames(names)
        }
        // 旧会议用空格分隔。
        return uniqueNames(value.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    static func store(_ names: [String]) -> String {
        let names = uniqueNames(names)
        guard !names.isEmpty else { return "" }
        let plain = names.joined(separator: " ")
        guard plain.hasPrefix("[") || names.contains(where: { $0.contains(where: \.isWhitespace) }) else {
            return plain
        }
        if let data = try? JSONEncoder().encode(names) {
            return String(decoding: data, as: UTF8.self)
        }
        return plain
    }

    static func display(_ value: String?) -> String {
        names(in: value).joined(separator: ", ")
    }

    private static func uniqueNames(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// 同名联系人按 ID 区分；尚未指派的发言按会议内的识别标签归组。
struct MeetingSpeakerIdentity: Hashable {
    let label: String
    let contactID: String?
    private let manualGeneratedLabel: Bool

    init(label: String?, contactID: String?, manual: Bool = false) {
        self.label = label.flatMap { $0.isEmpty ? nil : $0 } ?? "?"
        self.contactID = contactID.flatMap { $0.isEmpty ? nil : $0 }
        manualGeneratedLabel = manual && self.contactID == nil && MeetingSpeakerNames.isGeneratedLabel(self.label)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.contactID == rhs.contactID && (lhs.contactID != nil || (lhs.label == rhs.label && lhs.manualGeneratedLabel == rhs.manualGeneratedLabel))
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(contactID)
        if contactID == nil {
            hasher.combine(label)
            hasher.combine(manualGeneratedLabel)
        }
    }
}

/// Meeting-local display numbers. Raw recognition labels remain the keys for alignment and voiceprints.
struct MeetingSpeakerNames {
    struct Row {
        let label: String?
        let contactID: String?
        let manual: Bool
        let start: Double
    }

    var usesEnglish = false
    private var numbers: [String: Int] = [:]
    private var nextNumber = 1
    private var pendingIDs: [String: String] = [:]

    static func isGeneratedLabel(_ label: String) -> Bool {
        guard label.hasPrefix("Speaker_") else { return false }
        let suffix = label.dropFirst("Speaker_".count).utf8
        if suffix.count == 1, let letter = suffix.first, (65...90).contains(letter) { return true }
        let digits = suffix.first == 83 ? suffix.dropFirst() : suffix[...]
        return !digits.isEmpty && digits.allSatisfy { (48...57).contains($0) }
    }

    func isDetected(label: String?, contactID: String?, manual: Bool = false) -> Bool {
        Self.isDetected(label: label, contactID: contactID, manual: manual, pendingID: label.flatMap { pendingIDs[$0] })
    }

    static func isDetected(label: String?, contactID: String?, manual: Bool, pendingID: String?) -> Bool {
        guard !manual, let label, !label.isEmpty, label != "?" else { return false }
        if let pendingID { return contactID == nil || contactID == pendingID }
        return contactID == nil && Self.isGeneratedLabel(label)
    }

    func identity(label: String?, contactID: String?, manual: Bool = false) -> MeetingSpeakerIdentity {
        let temporary = isDetected(label: label, contactID: contactID, manual: manual)
        return MeetingSpeakerIdentity(label: label, contactID: temporary ? nil : contactID, manual: manual)
    }

    func name(label: String?, contactID: String?, manual: Bool = false) -> String {
        guard let label, !label.isEmpty else { return "?" }
        guard Self.isGeneratedLabel(label), isDetected(label: label, contactID: contactID, manual: manual),
              let number = numbers[label] else { return label }
        return usesEnglish ? "Speaker \(number)" : "发言人 \(number)"
    }

    mutating func update<Rows: Sequence>(_ rows: Rows, pendingIDs: [String: String]) where Rows.Element == Row {
        self.pendingIDs = pendingIDs
        var firstStart: [String: Double] = [:]
        var reserved = Set<Int>()
        for row in rows {
            guard let label = row.label else { continue }
            if Self.isGeneratedLabel(label), isDetected(label: label, contactID: row.contactID, manual: row.manual) {
                firstStart[label] = min(firstStart[label] ?? .infinity, row.start)
            } else {
                // A person may already be named "Speaker 1" or "发言人 1".
                for prefix in ["Speaker ", "发言人 "] where label.hasPrefix(prefix) {
                    if let number = Int(label.dropFirst(prefix.count)) { reserved.insert(number) }
                }
            }
        }
        let newGroups = firstStart.keys.filter { numbers[$0].map(reserved.contains) ?? true }.sorted {
            (firstStart[$0]!, $0) < (firstStart[$1]!, $1)
        }
        for label in newGroups {
            while reserved.contains(nextNumber) { nextNumber += 1 }
            numbers[label] = nextNumber
            nextNumber += 1
        }
    }
}

// MARK: - 会议记录

struct Meeting: Identifiable, Codable, Hashable {
    let id: String
    var parentMeetingId: String?
    var title: String
    var location: String?
    var audioPath: String
    var duration: Int // 秒
    var status: Status
    var summary: String?
    var createdAt: Date
    var updatedAt: Date
    var attendees: String? // 使用 MeetingAttendees 读写，兼容历史记录
    var hotwordCategories: String? // 逗号分隔的分类 ID

    enum Status: String, Codable, CaseIterable {
        case recording
        case pendingDiarization = "pending_diarization"
        case processingLlm = "processing_llm"
        case completed
    }

    /// 便捷初始化：创建新会议
    static func create(
        title: String,
        location: String? = nil,
        parentMeetingId: String? = nil,
        attendees: String? = nil
    ) -> Meeting {
        let now = Date()
        return Meeting(
            id: UUID().uuidString,
            parentMeetingId: parentMeetingId,
            title: title,
            location: location,
            audioPath: "",
            duration: 0,
            status: .recording,
            summary: nil,
            createdAt: now,
            updatedAt: now,
            attendees: attendees
        )
    }
}

extension Meeting {
    var savedSummary: String? {
        guard let summary, summary.contains(where: { !$0.isWhitespace }) else { return nil }
        return summary
    }

    /// 文件级缓存：避免计算属性在 SwiftUI 重绘时反复触发 7 次 FileManager.fileExists
    private static var _audioURLCache: [String: URL] = [:]
    
    /// 获取当前会议音频的最新绝对 URL（适配沙盒重启 UUID 变化，并动态探测后缀）
    var localAudioURL: URL {
        // 缓存命中直接返回，避免重复 I/O
        if let cached = Self._audioURLCache[id], FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        
        let docDir = SettingsManager.shared.dataDirectory
        
        if !audioPath.isEmpty {
            let lastPathComponent = URL(fileURLWithPath: audioPath).lastPathComponent
            let targetURL = docDir.appendingPathComponent(lastPathComponent)
            if FileManager.default.fileExists(atPath: targetURL.path) {
                Self._audioURLCache[id] = targetURL
                return targetURL
            }
        }
        
        let allowedExts = ["wav", "mp3", "m4a", "aac", "flac", "ogg", "caf"]
        for ext in allowedExts {
            let url = docDir.appendingPathComponent("audio_\(id).\(ext)")
            if FileManager.default.fileExists(atPath: url.path) {
                Self._audioURLCache[id] = url
                return url
            }
        }
        
        let fallback = docDir.appendingPathComponent("audio_\(id).wav")
        Self._audioURLCache[id] = fallback
        return fallback
    }

    var audioFileExists: Bool {
        FileManager.default.fileExists(atPath: localAudioURL.path)
    }

    var missingAudioReason: String? {
        if audioFileExists { return nil }
        let url = localAudioURL
        let docDir = SettingsManager.shared.dataDirectory
        let expectedName = "audio_\(id)"
        let files: [String]
        do {
            files = try FileManager.default.contentsOfDirectory(atPath: docDir.path)
        } catch {
            AppLog.warn("Failed to read documents directory path=\(docDir.path): \(error.localizedDescription)")
            files = []
        }
        let matching = files.filter { $0.hasPrefix(expectedName) || $0.contains(id) }
        if matching.isEmpty {
            return String(format: loc("audio_file_not_found_diag"), expectedName)
        }
        return String(format: loc("audio_file_missing_diag"), url.lastPathComponent, matching.joined(separator: ", "))
    }
}

// MARK: - 发言切片

struct SpeechClip: Identifiable, Codable, Hashable {
    let id: String
    let meetingId: String
    var speakerLabel: String       // Speaker_A, Speaker_B ... 或 '?' (尚未声纹提取/占位)
    var contactId: String?         // 绑定后的联系人 ID
    var startTime: Double          // 秒
    var endTime: Double            // 秒
    var originalText: String       // ASR 原始转写
    var cleanedText: String?       // LLM 净化后文本
    var audioClipPath: String?     // 试听音频切片路径
    var isKeyClip: Bool            // 是否为代表该 speaker 的核心切片
    var isManualEdit: Bool? = nil   // 兼容没有此字段的旧版导出记录
}

// MARK: - 联系人（声纹人脉库）

struct Contact: Identifiable, Codable, Hashable {
    let id: String
    var name: String
    var role: String?
    var company: String?
    var avatarUrl: String?
    var createdAt: Date
    var updatedAt: Date

    var displayName: String {
        if let c = company, !c.isEmpty {
            return "\(name) (\(c))"
        }
        return name
    }

    static func create(name: String, role: String? = nil, company: String? = nil) -> Contact {
        let now = Date()
        return Contact(
            id: UUID().uuidString,
            name: name,
            role: role,
            company: company,
            avatarUrl: nil,
            createdAt: now,
            updatedAt: now
        )
    }
}

// MARK: - 私域知识文档

struct KBDocument: Identifiable, Codable, Hashable {
    let id: String
    var filename: String
    var filePath: String
    var textContent: String?
    var createdAt: Date

    static func create(filename: String, filePath: String) -> KBDocument {
        KBDocument(
            id: UUID().uuidString,
            filename: filename,
            filePath: filePath,
            textContent: nil,
            createdAt: Date()
        )
    }
}

// MARK: - 实时转写片段（非持久化，用于 UI 展示）

struct TranscriptSegment: Identifiable, Hashable {
    let id: String
    let startTime: Double
    let endTime: Double
    var text: String {
        didSet {
            if text != oldValue {
                cleanedText = nil
                tokenTimestamps = nil
                lastTokenDuration = 0
            }
        }
    }
    var speakerLabel: String
    var contactId: String?
    var isFinal: Bool       // 是否为最终结果（非中间识别）
    var isManualEdit: Bool = false // 是否为用户手动修改过标签
    var isPlaceholder: Bool = false  // 是否为占位段（等待离线转写回填）
    var cleanedText: String? = nil
    /// 识别引擎返回的词起始时间，与 text 的 Character 一一对应。同一词可以共用起点。
    /// `tokenTimestamps[i]` = text 第 i 个字符对应的音频时间（秒）。
    /// 标点字符（，。！？等）无独立时间戳，取最近非标点字符的时间戳。
    /// nil 表示识别结果未提供可对齐的词时间。
    var tokenTimestamps: [Double]? = nil
    /// 最后一个 token 的时长（秒），用于计算 sub-segment 的精确 endTime。
    /// 仅在 tokenTimestamps 非 nil 时有效。
    var lastTokenDuration: Double = 0.3

    func split(firstText: String, secondText: String) -> (TranscriptSegment, TranscriptSegment)? {
        guard !firstText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !secondText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let ratio = Double(firstText.count) / Double(firstText.count + secondText.count)
        let boundary = startTime + (endTime - startTime) * ratio
        guard boundary.isFinite, startTime < boundary, boundary < endTime else { return nil }
        let first = TranscriptSegment(
            id: id, startTime: startTime, endTime: boundary, text: firstText,
            speakerLabel: speakerLabel, contactId: contactId, isFinal: isFinal, isManualEdit: isManualEdit
        )
        let second = TranscriptSegment(
            id: UUID().uuidString, startTime: boundary, endTime: endTime, text: secondText,
            speakerLabel: speakerLabel, contactId: contactId, isFinal: isFinal, isManualEdit: isManualEdit
        )
        return (first, second)
    }

    var formattedTime: String {
        let mins = Int(startTime) / 60
        let secs = Int(startTime) % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    var formattedEndTime: String {
        let mins = Int(endTime) / 60
        let secs = Int(endTime) % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    /// 起止时间范围，如 "[00:05→00:12]"
    var formattedTimeRange: String {
        "[\(formattedTime)→\(formattedEndTime)]"
    }
}

// MARK: - 音频片段（实时录音时根据静默切割，转写异步回填）

struct AudioChunk: Identifiable, Sendable {
    let id: String
    let meetingId: String
    var startTime: Double
    var endTime: Double
    var audioSamples: [Float]
    var text: String?
    var isTranscribing: Bool
    var speakerLabel: String?
    var contactId: String? = nil
    var isManualEdit: Bool = false
    var isTextEdited: Bool = false
    /// 实时录音阶段提取的声纹向量，供离线分析回退复用
    var embedding: [Float]?

    var formattedTime: String {
        let mins = Int(startTime) / 60
        let secs = Int(startTime) % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    var formattedEndTime: String {
        let mins = Int(endTime) / 60
        let secs = Int(endTime) % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    var formattedDuration: String {
        let dur = Int(endTime - startTime)
        return String(format: "%ds", dur)
    }
}

/// Older rosters may contain automatic speaker labels alongside names entered by the user.
enum MeetingRosterSelection {
    static func visible(_ names: [String], contactNames: Set<String>, manualAliases: Set<String>) -> [String] {
        names.filter { name in
            contactNames.contains(name) || manualAliases.contains(name) ||
                (!name.isEmpty && name != "?" && !MeetingSpeakerNames.isGeneratedLabel(name))
        }
    }

    /// Apply only selections the user actually changed. Background updates and hidden legacy labels survive.
    static func applying(initial: Set<String>, selection: [String], to stored: [String]) -> [String] {
        let removed = initial.subtracting(selection)
        var result = stored.filter { !removed.contains($0) }
        for name in selection where !initial.contains(name) && !result.contains(name) { result.append(name) }
        return result
    }
}
