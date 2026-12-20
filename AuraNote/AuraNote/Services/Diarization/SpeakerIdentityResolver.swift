import Foundation

/// 会议说话人身份解析（移植自 VoxNotes `SpeakerMatcher.representedIdentities / resolvedLabels`）
/// - 只有被分配到可见发言的声纹簇才参与身份匹配，咳嗽、关门等无文字的短簇不能抢占联系人名额；
/// - 父会议说话人只继承名字，`contactId` 为空；
/// - 本场未匹配的匿名簇若与父会议已用的名字（如父会议的 `Speaker_A`）同名，则改用未占用的编号，
///   避免两个不同的人被当成同一人。
enum SpeakerIdentityResolver {

    typealias Identity = (name: String, contactId: String?)

    /// - Parameters:
    ///   - alignedSegments: 已按声纹聚类标签对齐的句段（`speakerLabel` 为聚类号）
    ///   - embeddings: 聚类号 → 声纹中心
    ///   - profiles: 通讯录与父会议声纹档案
    /// - Returns: 聚类号 → 最终身份；最终显示名 → 声纹（用于保存会议声纹）
    static func represented(
        alignedSegments: [TranscriptSegment],
        embeddings: [String: [Float]],
        profiles: [VoiceprintProfile]
    ) -> (labels: [String: Identity], embeddings: [String: [Float]]) {
        // A brief reply can have a valid group but no clean ERes2Net window.
        // Reserve its anonymous name as well when inheriting parent-meeting labels.
        let ids = Set(alignedSegments.filter { !$0.isManualEdit && !$0.isPlaceholder }.map(\.speakerLabel))
            .filter { embeddings[$0] != nil || MeetingSpeakerNames.isGeneratedLabel($0) }
        let represented = embeddings.filter { ids.contains($0.key) }
        let matches = SpeakerMatcher.match(embeddings: represented, against: profiles)
        let labels = resolvedLabels(speakerIDs: ids, matches: matches, profiles: profiles)
        var named: [String: [Float]] = [:]
        for (id, vector) in represented {
            named[labels[id]?.name ?? id] = vector
        }
        return (labels, named)
    }

    /// 先保留匹配得到的名字与父会议名字，再给与之同名的本场匿名簇重新编号
    static func resolvedLabels(
        speakerIDs: Set<String>,
        matches: SpeakerMatchResult,
        profiles: [VoiceprintProfile]
    ) -> [String: Identity] {
        let parentIDs = Set(profiles.filter { $0.sourceType == .parentMeeting }.map(\.id))
        var updates: [String: Identity] = matches.highConfidence
            .filter { speakerIDs.contains($0.key) }
            .mapValues { ($0.name, parentIDs.contains($0.contactId) ? nil : $0.contactId) }
        var reserved = Set(updates.values.map(\.name))
        reserved.formUnion(profiles.filter { $0.sourceType == .parentMeeting }.map(\.name))
        let unmatched = speakerIDs.subtracting(updates.keys)
        let collisions = unmatched.intersection(reserved).sorted()
        reserved.formUnion(unmatched)
        var nextIndex = 0
        for localID in collisions {
            var name: String
            repeat {
                name = IncrementalSpeakerClustering.speakerLabel(nextIndex)
                nextIndex += 1
            } while reserved.contains(name)
            updates[localID] = (name, nil)
            reserved.insert(name)
        }
        return updates
    }

    /// 由父会议声纹构建档案（父会议标签只用于继承名字）
    static func parentProfiles(from parentEmbeddings: [String: [Float]]) -> [VoiceprintProfile] {
        parentEmbeddings.compactMap { name, vector in
            guard !vector.isEmpty, name != "?" else { return nil }
            return VoiceprintProfile(id: "parent_\(name)", name: name, embedding: vector, sourceType: .parentMeeting)
        }
        .sorted { $0.name < $1.name }
    }
}
