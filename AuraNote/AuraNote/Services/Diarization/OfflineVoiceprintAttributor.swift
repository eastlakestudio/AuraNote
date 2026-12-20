import Foundation

/// 离线收尾的统一声纹归属：时间轴对齐 → 身份匹配（通讯录 + 父会议）→ 改名 → 生成按最终姓名存储的会议声纹。
/// - 官方云端、BYOK 云端、本地 Apple 原生、单独补跑声纹分离四条路径共用这一套规则。
/// - 纯函数：不读写数据库，由调用方提供档案与已存会议声纹，便于单测。
enum OfflineVoiceprintAttributor {

    struct Result {
        /// 已标注说话人的句段
        var segments: [TranscriptSegment]
        /// 最终显示名 → 声纹（保存为会议声纹，供延续会议与通讯录学习使用）
        var embeddings: [String: [Float]]
        /// 匹配到真实姓名的说话人（通讯录联系人或父会议命名过的人），用于登记参会人
        var matchedNames: [String]
        /// 仍为匿名编号（`Speaker_X`）的说话人，用于创建待确认的临时联系人
        var anonymousLabels: Set<String>
    }

    static func attribute(
        segments: [TranscriptSegment],
        diarization: DiarizationOutput,
        profiles: [VoiceprintProfile],
        existingEmbeddings: [String: [Float]] = [:]
    ) -> Result {
        var aligned = SpeakerAlignmentService.align(transcripts: segments, diarization: diarization.segments,
                                                    turnBoundaries: diarization.turnBoundaries)
        let identities = SpeakerIdentityResolver.represented(
            alignedSegments: aligned,
            embeddings: diarization.embeddings,
            profiles: profiles
        )

        for index in aligned.indices where !aligned[index].isManualEdit {
            guard let identity = identities.labels[aligned[index].speakerLabel] else { continue }
            aligned[index].speakerLabel = identity.name
            aligned[index].contactId = identity.contactId
        }

        // 用户手动指定过的说话人保留其已存声纹；本次重新计算的声纹覆盖旧值
        let retained = Set(aligned.filter(\.isManualEdit).map(\.speakerLabel))
        var embeddings = existingEmbeddings.filter { retained.contains($0.key) }
        embeddings.merge(identities.embeddings) { _, fresh in fresh }

        let matchedNames = Set(identities.labels.values.map(\.name))
            .filter { !MeetingSpeakerNames.isGeneratedLabel($0) && $0 != "?" }
            .sorted()
        let anonymous = Set(aligned.filter {
            !$0.isManualEdit && $0.contactId == nil && MeetingSpeakerNames.isGeneratedLabel($0.speakerLabel)
        }.map(\.speakerLabel))

        return Result(segments: aligned, embeddings: embeddings, matchedNames: matchedNames, anonymousLabels: anonymous)
    }
}
