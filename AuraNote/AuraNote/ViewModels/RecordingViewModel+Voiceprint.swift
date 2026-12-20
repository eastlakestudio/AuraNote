import Foundation

/// 录音 ViewModel 的声纹归属收尾：四条离线路径（补跑声纹、官方云端、BYOK 云端、本地 Apple 原生）共用。
extension RecordingViewModel {

    /// 声纹匹配档案：通讯录声纹 + 当前会议所延续的父会议说话人
    func voiceprintProfiles(for meeting: Meeting?) -> [VoiceprintProfile] {
        databaseManager.fetchVoiceprintProfiles(parentMeetingId: meeting?.parentMeetingId)
    }

    /// 对齐声纹分离结果、匹配身份、保存会议声纹、登记参会人，并为匿名说话人建立待确认的临时联系人。
    /// - Returns: 已标注说话人的句段；当前会议已切换或分离结果为空时原样返回
    func applyVoiceprintAttribution(
        to segments: [TranscriptSegment],
        diarization: DiarizationOutput,
        meetingId: String
    ) -> [TranscriptSegment] {
        guard currentMeeting?.id == meetingId, !diarization.segments.isEmpty else { return segments }
        let result = OfflineVoiceprintAttributor.attribute(
            segments: segments,
            diarization: diarization,
            profiles: voiceprintProfiles(for: currentMeeting),
            existingEmbeddings: databaseManager.fetchMeetingEmbeddings(meetingId: meetingId)
        )

        lastDiarEmbeddings = result.embeddings
        do {
            try databaseManager.saveMeetingEmbeddings(meetingId: meetingId, embeddings: result.embeddings)
        } catch {
            AppLog.error("Failed to save voiceprint vectors meeting=\(meetingId): \(error.localizedDescription)")
        }
        for name in result.matchedNames { addAttendee(name) }

        var aligned = result.segments
        for label in result.anonymousLabels {
            let contact = getOrCreateMemoryContact(for: label, embedding: result.embeddings[label])
            for index in aligned.indices where aligned[index].speakerLabel == label && !aligned[index].isManualEdit {
                aligned[index].contactId = contact.id
            }
        }
        // 已匹配到联系人、或已不再出现的匿名说话人不再提示保存
        let stale = pendingNewContacts.keys.filter {
            MeetingSpeakerNames.isGeneratedLabel($0) && !result.anonymousLabels.contains($0)
        }
        for key in stale {
            pendingNewContacts.removeValue(forKey: key)
            pendingNewEmbeddings.removeValue(forKey: key)
        }
        AppLog.info("[Voiceprint] attribution: \(Set(aligned.map(\.speakerLabel)).count) speakers, matched=\(result.matchedNames), anonymous=\(result.anonymousLabels.sorted())")
        return aligned
    }

    /// 分析完成提示：已知 / 未知发言人统计
    func speakerSummaryMessage(for segments: [TranscriptSegment]) -> String {
        var known: [String: Int] = [:]
        var unknown: [String: Int] = [:]
        for segment in segments where segment.isFinal {
            if segment.speakerLabel.hasPrefix("Speaker_") {
                unknown[segment.speakerLabel, default: 0] += 1
            } else if segment.speakerLabel != "?" {
                known[segment.speakerLabel, default: 0] += 1
            }
        }
        var lines: [String] = []
        if !known.isEmpty {
            let details = known.sorted { $0.value > $1.value }
                .map { "\($0.key)(\($0.value)句)" }
                .joined(separator: "，")
            lines.append("已知发言人 \(known.count) 位：\(details)")
        }
        if !unknown.isEmpty {
            lines.append("未知发言人 \(unknown.count) 位，总计发言 \(unknown.values.reduce(0, +)) 句")
        }
        if known.isEmpty && unknown.isEmpty {
            lines.append("已生成 \(segments.count) 句转写文本。")
        }
        return lines.joined(separator: "\n")
    }
}
