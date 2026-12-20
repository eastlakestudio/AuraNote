import Foundation

/// 声纹-转写时间轴对齐服务
/// 双模态对齐聚类算法：将声纹分离出的纯时间区间，匹配到带有文字的转写时间区间上
enum SpeakerAlignmentService {

    /// 最终聚类可能重新编号。按发言时间保留人工标注，并把全局改名关联到最终说话人。
    static func restoreSpeakerEdits(
        in aligned: [TranscriptSegment],
        from originals: [TranscriptSegment],
        globalRenames: [String: (newName: String, contactId: String)]
    ) -> [TranscriptSegment] {
        guard !aligned.isEmpty else { return [] }
        let edits = originals.filter {
            $0.isManualEdit && !$0.isPlaceholder && !$0.speakerLabel.isEmpty
        }
        guard !edits.isEmpty else { return aligned }

        var result = aligned
        var namesBySpeaker: [String: Set<String>] = [:]
        var speakersByName: [String: Set<String>] = [:]
        let renamedContacts = Dictionary(globalRenames.values.map { ($0.newName, $0.contactId) },
                                         uniquingKeysWith: { first, _ in first })

        for (index, segment) in aligned.enumerated() {
            var bestOverlap = 0.0
            var bestEdit: TranscriptSegment?
            for edit in edits {
                let overlap = min(segment.endTime, edit.endTime) - max(segment.startTime, edit.startTime)
                let shorter = min(segment.endTime - segment.startTime, edit.endTime - edit.startTime)
                if overlap > bestOverlap, overlap >= shorter / 2 {
                    bestOverlap = overlap
                    bestEdit = edit
                }
            }
            guard let edit = bestEdit else { continue }
            result[index].speakerLabel = edit.speakerLabel
            result[index].contactId = edit.contactId ?? renamedContacts[edit.speakerLabel]
            result[index].isManualEdit = true
            if segment.speakerLabel.hasPrefix("Speaker_") {
                namesBySpeaker[segment.speakerLabel, default: []].insert(edit.speakerLabel)
                speakersByName[edit.speakerLabel, default: []].insert(segment.speakerLabel)
            }
        }

        // 只在人工改名与最终聚类一一对应时推广到同一人的其余发言。
        for index in result.indices where !result[index].isManualEdit {
            guard let names = namesBySpeaker[result[index].speakerLabel], names.count == 1,
                  let name = names.first, speakersByName[name]?.count == 1,
                  let contactId = renamedContacts[name] else { continue }
            result[index].speakerLabel = name
            result[index].contactId = contactId
            result[index].isManualEdit = true
        }
        return result
    }

    /// 将声纹分离的时间区间标注到转写片段上
    /// - Parameters:
    ///   - transcripts: 待标注的转写片段列表
    ///   - diarization: 声纹分离结果（说话人 + 时间区间）
    ///   - isFinal: 整场分人完成后，移除时间轴无法佐证的临时分组。增量结果尚未覆盖全部录音。
    /// - Returns: 标注了 speakerLabel 的转写片段
    static func align(transcripts: [TranscriptSegment], diarization: [DiarizedSegment],
                      turnBoundaries: [SpeakerTurnBoundary] = [], isFinal: Bool = true) -> [TranscriptSegment] {
        guard !diarization.isEmpty else { return transcripts }
        var results = SpeakerTurnSubsplitter.splitSegments(transcripts, boundaries: turnBoundaries)

        for i in results.indices where !results[i].isManualEdit {
            let tSegment = results[i]
            // The row still covers voices on both sides of a pause, but the recognizer
            // did not locate the words reliably. Assigning the longer speaker would hide the other one.
            if isFinal, turnBoundaries.contains(where: {
                $0.hasSpeechOnBothSides(start: tSegment.startTime, end: tSegment.endTime)
            }) {
                results[i].speakerLabel = "?"
                results[i].contactId = nil
                continue
            }
            let bestSpeaker = resolveSpeaker(for: tSegment, in: diarization, isFinal: isFinal)

            if let speaker = bestSpeaker {
                results[i].speakerLabel = speaker
                // Each clustering run has its own identities, even when both use the label "Speaker_A".
                if isFinal || tSegment.speakerLabel != speaker { results[i].contactId = nil }
            } else if isFinal, tSegment.speakerLabel.isEmpty || tSegment.speakerLabel == "?" || MeetingSpeakerNames.isGeneratedLabel(tSegment.speakerLabel) {
                results[i].speakerLabel = "?"
                results[i].contactId = nil
            }
        }

        return results
    }

    /// 无足够重叠时，允许回退到此间距内的最近说话人（秒）
    static let nearestFallbackGap: Double = 0.8

    /// 为单句选择说话人：同一说话人的多段得分累加；最终结果中出现平票时不做判断。
    /// - 评分：核心区（去掉首尾各 15%）重叠 ×2.0 + 中点命中 0.5×句长 + 全区重叠 ×0.5
    /// - 重叠不足 `min(0.15s, 句长 30%)` 时，回退到间距 ≤ `nearestFallbackGap` 的最近说话人
    static func resolveSpeaker(for segment: TranscriptSegment, in diarization: [DiarizedSegment], isFinal: Bool) -> String? {
        let start = segment.startTime
        let end = segment.endTime
        let duration = max(0.1, end - start)
        let trim = duration * 0.15
        let coreStart = start + trim
        let coreEnd = end - trim
        let midPoint = (start + end) / 2.0

        var scores: [String: Double] = [:]
        var overlaps: [String: Double] = [:]
        for turn in diarization {
            let fullOverlap = max(0.0, min(end, turn.endTime) - max(start, turn.startTime))
            guard fullOverlap > 0 else { continue }
            let coreOverlap = max(0.0, min(coreEnd, turn.endTime) - max(coreStart, turn.startTime))
            let midBonus = (midPoint >= turn.startTime && midPoint <= turn.endTime) ? 0.5 * duration : 0.0
            scores[turn.speakerId, default: 0] += coreOverlap * 2.0 + midBonus + fullOverlap * 0.5
            overlaps[turn.speakerId, default: 0] += fullOverlap
        }

        let minimumOverlap = min(0.15, duration * 0.3)
        let ranked = scores
            .filter { (overlaps[$0.key] ?? 0) >= minimumOverlap }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        if let top = ranked.first {
            if isFinal, ranked.count > 1, abs(ranked[1].value - top.value) < 1e-9 { return nil }
            return top.key
        }
        return nearestSpeaker(start: start, end: end, in: diarization, maxGap: nearestFallbackGap)
    }

    private static func nearestSpeaker(start: Double, end: Double, in diarization: [DiarizedSegment], maxGap: Double) -> String? {
        var best: (speaker: String, gap: Double)?
        for turn in diarization {
            let gap: Double
            if turn.endTime < start {
                gap = start - turn.endTime
            } else if turn.startTime > end {
                gap = turn.startTime - end
            } else {
                gap = 0
            }
            guard gap <= maxGap else { continue }
            if best == nil || gap < best!.gap { best = (turn.speakerId, gap) }
        }
        return best?.speaker
    }
}

/// 声纹分离完成判定
enum DiarizationCompletionPolicy {
    /// 声纹分离跑完后即视为完成；个别 `"?"` 句段留给用户手动指定，不阻止会议完成
    static func isComplete(diarizationSucceeded: Bool, hasUntranscribedSpeech: Bool) -> Bool {
        diarizationSucceeded && !hasUntranscribedSpeech
    }

    /// 从数据库加载已完成会议时，仅当所有发言都没有说话人（说明从未完成分离）才需要回退为待分离
    static func needsDiarization(_ segments: [TranscriptSegment]) -> Bool {
        let spoken = segments.filter { $0.isFinal && !$0.isPlaceholder }
        guard !spoken.isEmpty else { return false }
        return spoken.allSatisfy { $0.speakerLabel.isEmpty || $0.speakerLabel == "?" }
    }
}
