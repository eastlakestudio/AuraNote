import Foundation

/// 声纹特征档案：可用于比对的人员声纹特征（通讯录联系人、或被延续的父会议中已出现的说话人）
struct VoiceprintProfile: Sendable {
    enum SourceType: Sendable {
        case contact
        case priorSession
        /// 父会议（「延续上一次会议」）中的说话人：只继承名字，不代表通讯录联系人
        case parentMeeting
    }
    let id: String
    let name: String
    let embedding: [Float]
    let sourceType: SourceType

    init(id: String, name: String, embedding: [Float], sourceType: SourceType = .contact) {
        self.id = id
        self.name = name
        self.embedding = embedding
        self.sourceType = sourceType
    }
}

/// 声纹匹配结果
struct SpeakerMatchResult: Sendable {
    let highConfidence: [String: (name: String, contactId: String, score: Float)]
    let allMatches: [String: (contactId: String, contactName: String, score: Float)]
    let matchedSpeakerIds: Set<String>
}

/// 声纹人脉库匹配服务（参考 VoxNotes 双侧置信度安全边际与 1:1 全局去重分配优化）
/// - 引入 `minimumConfidenceMargin = 0.08` 双侧第二候选差值校验，防止短句声纹接近时误贴熟人姓名。
enum SpeakerMatcher {

    static let minimumConfidenceMargin: Float = 0.08

    /// 单条声纹向量快速匹配（用于实时录音流）
    static func matchSingle(
        embedding: [Float],
        against profiles: [VoiceprintProfile],
        threshold: Float,
        minimumMargin: Float = minimumConfidenceMargin
    ) -> (contactId: String, contactName: String, score: Float)? {
        guard !embedding.isEmpty, !profiles.isEmpty else { return nil }
        let ranked = profiles
            .map { (profile: $0, score: FastAgglomerativeClusterer.cosineSimilarity(embedding, $0.embedding)) }
            .sorted { $0.score > $1.score }

        guard let best = ranked.first, best.score >= threshold else { return nil }
        if let runnerUp = ranked.first(where: { $0.profile.id != best.profile.id && $0.profile.name != best.profile.name }) {
            guard best.score - runnerUp.score >= minimumMargin else { return nil }
        }
        return (best.profile.id, best.profile.name, best.score)
    }

    /// 整场会议声纹集合与已知人脉库 1:1 贪心最优匹配
    static func match(
        embeddings: [String: [Float]],
        against profiles: [VoiceprintProfile],
        minimumMargin: Float = minimumConfidenceMargin
    ) -> SpeakerMatchResult {
        guard !profiles.isEmpty, !embeddings.isEmpty else {
            return SpeakerMatchResult(highConfidence: [:], allMatches: [:], matchedSpeakerIds: [])
        }

        let threshold = Float(SettingsManager.shared.matchingThreshold)
        let highThreshold = Float(SettingsManager.shared.highConfidenceThreshold)

        var candidates: [(speakerId: String, profile: VoiceprintProfile, score: Float)] = []
        var allScores: [(speakerId: String, profileId: String, profileName: String, score: Float)] = []

        for (speakerId, newEmb) in embeddings {
            for profile in profiles {
                let score = FastAgglomerativeClusterer.cosineSimilarity(newEmb, profile.embedding)
                allScores.append((speakerId, profile.id, profile.name, score))
                if score >= threshold {
                    candidates.append((speakerId, profile, score))
                }
            }
        }

        candidates.sort { $0.score > $1.score }

        var assignedSpeakers = Set<String>()
        var assignedProfiles = Set<String>()
        var assignedNames = Set<String>()
        var allMatches: [String: (contactId: String, contactName: String, score: Float)] = [:]
        var highConfidence: [String: (name: String, contactId: String, score: Float)] = [:]

        for c in candidates {
            guard !assignedSpeakers.contains(c.speakerId),
                  !assignedProfiles.contains(c.profile.id),
                  !assignedNames.contains(c.profile.name) else { continue }

            assignedSpeakers.insert(c.speakerId)
            assignedProfiles.insert(c.profile.id)
            assignedNames.insert(c.profile.name)

            allMatches[c.speakerId] = (contactId: c.profile.id, contactName: c.profile.name, score: c.score)

            let speakerRunnerUp = allScores
                .filter { $0.speakerId == c.speakerId && $0.profileId != c.profile.id && $0.profileName != c.profile.name }
                .map(\.score)
                .max() ?? -1.0
            let profileRunnerUp = allScores
                .filter { ($0.profileId == c.profile.id || $0.profileName == c.profile.name) && $0.speakerId != c.speakerId }
                .map(\.score)
                .max() ?? -1.0

            if c.score >= highThreshold,
               c.score - speakerRunnerUp >= minimumMargin,
               c.score - profileRunnerUp >= minimumMargin {
                highConfidence[c.speakerId] = (name: c.profile.name, contactId: c.profile.id, score: c.score)
                AppLog.info("[SpeakerMatcher] => SAME PERSON CONFIRMED: \(c.speakerId) == '\(c.profile.name)' (score: \(String(format: "%.4f", c.score)))")
            } else {
                AppLog.info("[SpeakerMatcher] => CANDIDATE MATCH: \(c.speakerId) ~ '\(c.profile.name)' (score: \(String(format: "%.4f", c.score)))")
            }
        }

        return SpeakerMatchResult(
            highConfidence: highConfidence,
            allMatches: allMatches,
            matchedSpeakerIds: Set(highConfidence.keys)
        )
    }

    /// 兼容旧版元组接口
    static func match(
        embeddings: [String: [Float]],
        against knownContacts: [(id: String, name: String, embedding: [Float])]
    ) -> SpeakerMatchResult {
        let profiles = knownContacts.map {
            VoiceprintProfile(id: $0.id, name: $0.name, embedding: $0.embedding, sourceType: .contact)
        }
        return match(embeddings: embeddings, against: profiles)
    }
}
