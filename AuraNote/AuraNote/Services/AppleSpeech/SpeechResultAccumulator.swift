import CoreMedia
import Foundation
import Speech

/// Apple 原生端侧转写输出（含置信度统计与幻觉过滤状态）
struct SpeechTranscriptionOutput: Sendable {
    static let empty = SpeechTranscriptionOutput(
        text: "",
        rawText: "",
        avgConfidence: nil,
        minConfidence: nil,
        lowConfidenceRatio: nil,
        droppedByConfidence: false
    )

    let text: String
    let rawText: String
    let avgConfidence: Double?
    let minConfidence: Double?
    let lowConfidenceRatio: Double?
    let droppedByConfidence: Bool
    var wordTiming: TranscriptWordTiming? = nil
}

/// Apple Speech 多语段时间轴与词法消费游标聚合器（参考 VoxNotes SpeechResultAccumulator + UtteranceBoundaryStitcher 移植）
/// - 解决流式与长切片识别中：新语段开启覆盖前句、跨包零停顿强补伪句号（如 `管理系。统`）、以及增量提取 `String.Index` 越界吞字问题。
struct SpeechResultAccumulator: Sendable {

    struct UtteranceEntry: Sendable {
        var startSeconds: Double
        var endSeconds: Double
        var isFinal: Bool
        var rawAttributed: AttributedString
        var guardedText: String
        var consumedLexicalCount: Int
        var isDroppedByConfidence: Bool
    }

    static let confidenceFloor: Double = 0.40
    static let segmentConfidenceFloor: Double = 0.25
    static let continuousArticulationMaxGap: Double = 0.18

    private static let leadingSeparatorPunctuation: Set<Character> = [
        "，", "。", "？", "！", "；", "：", "、", ",", ".", "?", "!", ";", ":"
    ]
    private static let syntheticTrailingPeriods: Set<Character> = ["。", "."]

    private(set) var entries: [UtteranceEntry] = []

    /// 摄入一条来自 `SpeechTranscriber` 或 `SFSpeechRecognizer` 的语段结果
    mutating func ingest(
        range: CMTimeRange,
        isFinal: Bool,
        attributed: AttributedString,
        applyConfidenceFilterOnFinal: Bool = true
    ) {
        let startSec = range.start.seconds.isFinite ? max(0.0, range.start.seconds) : 0.0
        let durSec = range.duration.seconds.isFinite ? max(0.0, range.duration.seconds) : 0.0
        let endSec = max(startSec, startSec + durSec)

        var inheritedConsumed = 0
        var indicesToRemove: [Int] = []

        for (idx, existing) in entries.enumerated() {
            if existing.isFinal {
                if !isFinal && endSec <= existing.endSeconds + 0.15 {
                    return
                }
                if abs(existing.startSeconds - startSec) < 0.15 {
                    inheritedConsumed += existing.consumedLexicalCount
                }
                continue
            }

            let overlap = min(existing.endSeconds, endSec) - max(existing.startSeconds, startSec)
            let sameStart = abs(existing.startSeconds - startSec) < 0.12
            let shiftedVolatileTail = existing.consumedLexicalCount == 0
                && existing.startSeconds >= startSec - 0.40
                && startSec <= existing.endSeconds + 0.25

            if overlap > 0.08 || sameStart || shiftedVolatileTail {
                inheritedConsumed += existing.consumedLexicalCount
                indicesToRemove.append(idx)
            }
        }

        for idx in indicesToRemove.reversed() {
            entries.remove(at: idx)
        }

        let rawString = String(attributed.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedText: String
        let dropped: Bool

        if isFinal && applyConfidenceFilterOnFinal && !rawString.isEmpty {
            let guarded = Self.applyConfidenceGuard(attributed)
            dropped = guarded.droppedByConfidence
            resolvedText = (guarded.droppedByConfidence && inheritedConsumed == 0) ? "" : guarded.text
        } else {
            resolvedText = rawString
            dropped = false
        }

        guard !resolvedText.isEmpty || inheritedConsumed > 0 else { return }

        let newEntry = UtteranceEntry(
            startSeconds: startSec,
            endSeconds: endSec,
            isFinal: isFinal,
            rawAttributed: attributed,
            guardedText: resolvedText,
            consumedLexicalCount: inheritedConsumed,
            isDroppedByConfidence: dropped
        )

        let insertIdx = entries.firstIndex(where: { $0.startSeconds > startSec }) ?? entries.endIndex
        entries.insert(newEntry, at: insertIdx)
    }

    /// 离线切片合并：自动剥离 `< 180ms` 连续发音跨包处的伪句号
    func mergedOfflineOutput() -> SpeechTranscriptionOutput {
        guard !entries.isEmpty else { return .empty }
        let hasValidEntry = entries.contains { !$0.isDroppedByConfidence && !$0.guardedText.isEmpty }
        let kept = entries.filter { !hasValidEntry || !$0.isDroppedByConfidence }
        let merged = Self.stitchUtterances(
            kept.map(\.rawAttributed),
            fallbackRanges: kept.map { ($0.startSeconds, $0.endSeconds) }
        )
        var output = Self.applyConfidenceGuard(merged)
        if #available(macOS 26.0, iOS 26.0, *), !output.text.isEmpty {
            let source = String(merged.characters)
            var offset = 0
            var spans: [TranscriptWordTiming.Span] = []
            for (time, range) in merged.runs[\.audioTimeRange] {
                let length = String(merged[range].characters).utf16.count
                if let time {
                    spans.append(.init(range: NSRange(location: offset, length: length),
                                       start: time.start.seconds, end: time.end.seconds))
                }
                offset += length
            }
            output.wordTiming = TranscriptWordTiming(source: source, text: output.text, spans: spans)
        }
        return output
    }

    /// 当前整场累计拼接文本
    var fullTranscriptText: String {
        Self.joinSegments(entries.map(\.guardedText))
    }

    /// 当前尚未被消费的实时未定稿草稿文本
    var unconsumedDraftText: String {
        let parts = entries.compactMap { entry -> String? in
            if entry.isFinal { return nil }
            let rem = Self.dropConsumedLexicalPrefix(
                from: entry.guardedText,
                consumedLexicalCount: entry.consumedLexicalCount
            )
            return rem.isEmpty ? nil : rem
        }
        return Self.joinSegments(parts)
    }

    /// 原子取出尚未消费的全部增量文本并推进词法游标（彻底杜绝重复吐字与 `String.Index` 崩溃）
    mutating func takeUnconsumedText() -> String {
        var parts: [String] = []
        for idx in entries.indices {
            let text = entries[idx].guardedText
            let rem = Self.dropConsumedLexicalPrefix(
                from: text,
                consumedLexicalCount: entries[idx].consumedLexicalCount
            )
            if !rem.isEmpty {
                parts.append(rem)
            }
            let currentLexical = Self.countLexicalCharacters(in: text)
            if currentLexical > entries[idx].consumedLexicalCount {
                entries[idx].consumedLexicalCount = currentLexical
            }
        }
        return Self.joinSegments(parts)
    }

    /// 按声学物理时间窗口提取增量文本并推进游标
    mutating func takeText(inTimeRange range: ClosedRange<Double>) -> String {
        var parts: [String] = []
        let chunkStart = range.lowerBound
        let chunkEnd = range.upperBound

        for idx in entries.indices {
            let entry = entries[idx]
            if entry.endSeconds <= chunkStart + 0.10 { continue }
            if entry.startSeconds >= chunkEnd - 0.10 { continue }
            if entry.startSeconds < chunkStart - 1.0 && entry.endSeconds <= chunkStart + 0.20 {
                continue
            }

            let text = entry.guardedText
            let rem = Self.dropConsumedLexicalPrefix(
                from: text,
                consumedLexicalCount: entry.consumedLexicalCount
            )
            if !rem.isEmpty {
                parts.append(rem)
            }
            let currentLexical = Self.countLexicalCharacters(in: text)
            if currentLexical > entries[idx].consumedLexicalCount {
                entries[idx].consumedLexicalCount = currentLexical
            }
        }
        return Self.joinSegments(parts)
    }

    mutating func reset() {
        entries.removeAll()
    }

    // MARK: - 幻觉防线与词法辅助

    static func applyConfidenceGuard(_ attributed: AttributedString) -> SpeechTranscriptionOutput {
        var weightedSum = 0.0
        var totalChars = 0
        var minConf: Double?
        var lowChars = 0

        if #available(macOS 26.0, iOS 26.0, *) {
            for run in attributed.runs {
                let substring = attributed[run.range]
                if let c = run.transcriptionConfidence {
                    let chars = substring.characters.count
                    weightedSum += c * Double(chars)
                    totalChars += chars
                    minConf = minConf.map { Swift.min($0, c) } ?? c
                    if c < confidenceFloor { lowChars += chars }
                }
            }
        }

        let rawText = String(attributed.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        let avg = totalChars > 0 ? weightedSum / Double(totalChars) : nil
        let lowRatio = totalChars > 0 ? Double(lowChars) / Double(totalChars) : nil

        if !rawText.isEmpty && !hasLexicalContent(rawText) {
            return SpeechTranscriptionOutput(
                text: "",
                rawText: rawText,
                avgConfidence: avg,
                minConfidence: minConf,
                lowConfidenceRatio: lowRatio,
                droppedByConfidence: true
            )
        }

        if let avg, avg < segmentConfidenceFloor, isShortFillerHallucination(rawText) {
            return SpeechTranscriptionOutput(
                text: "",
                rawText: rawText,
                avgConfidence: avg,
                minConfidence: minConf,
                lowConfidenceRatio: lowRatio,
                droppedByConfidence: true
            )
        }

        return SpeechTranscriptionOutput(
            text: rawText,
            rawText: rawText,
            avgConfidence: avg,
            minConfidence: minConf,
            lowConfidenceRatio: lowRatio,
            droppedByConfidence: false
        )
    }

    static func hasLexicalContent(_ text: String) -> Bool {
        text.contains { isLexicalCharacter($0) }
    }

    static func isShortFillerHallucination(_ text: String) -> Bool {
        let fillerCharacters = Set("嗯啊呃哦额唔哎诶欸哈哼呣")
        let englishFillers: Set<String> = ["uh", "um", "hmm", "ah", "eh", "er", "mm", "mhm"]
        let lexical = text.filter { isLexicalCharacter($0) }
        guard !lexical.isEmpty, lexical.count <= 8 else { return false }
        if englishFillers.contains(String(lexical).lowercased()) {
            return true
        }
        return lexical.allSatisfy { fillerCharacters.contains($0) }
    }

    static func isLexicalCharacter(_ ch: Character) -> Bool {
        !ch.isWhitespace && !ch.isNewline && !ch.isPunctuation
    }

    static func countLexicalCharacters(in text: String) -> Int {
        var count = 0
        for ch in text where isLexicalCharacter(ch) { count += 1 }
        return count
    }

    static func dropConsumedLexicalPrefix(from text: String, consumedLexicalCount: Int) -> String {
        guard consumedLexicalCount > 0 else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var seenLexical = 0
        var cutIndex = text.startIndex
        var reachedTarget = false

        for idx in text.indices {
            if isLexicalCharacter(text[idx]) {
                seenLexical += 1
                if seenLexical == consumedLexicalCount {
                    cutIndex = text.index(after: idx)
                    reachedTarget = true
                    break
                }
            }
        }
        guard reachedTarget else { return "" }

        var remainder = Substring(text[cutIndex...])
        while let first = remainder.first,
              first.isWhitespace || first.isNewline || leadingSeparatorPunctuation.contains(first) {
            remainder = remainder.dropFirst()
        }
        guard remainder.contains(where: { isLexicalCharacter($0) }) else { return "" }
        return String(remainder).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func stitchUtterances(
        _ utterances: [AttributedString],
        fallbackRanges: [(start: Double, end: Double)]? = nil
    ) -> AttributedString {
        guard !utterances.isEmpty else { return AttributedString() }
        var valid: [(text: AttributedString, start: Double?, end: Double?)] = []
        for (i, u) in utterances.enumerated() {
            let trimmed = String(u.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let fb = (fallbackRanges != nil && i < fallbackRanges!.count) ? fallbackRanges![i] : nil
            let start = fb.flatMap { $0.start.isFinite && $0.end > $0.start ? $0.start : nil }
            let end = fb.flatMap { $0.end.isFinite && $0.end > $0.start ? $0.end : nil }
            valid.append((u, start, end))
        }
        guard !valid.isEmpty else { return AttributedString() }

        var combined = AttributedString()
        var prevChar: Character?
        for idx in valid.indices {
            var current = valid[idx].text
            if idx + 1 < valid.count,
               let curEnd = valid[idx].end,
               let nextStart = valid[idx + 1].start,
               (nextStart - curEnd) < continuousArticulationMaxGap,
               valid[idx + 1].text.characters.contains(where: isLexicalCharacter) {
                current = stripSyntheticTrailingPeriod(from: current)
            }
            guard !current.characters.isEmpty else { continue }
            if let prev = prevChar, let first = current.characters.first, needsSpaceBetween(prev, first) {
                combined.append(AttributedString(" "))
            }
            combined.append(current)
            prevChar = current.characters.last
        }
        return combined
    }

    private static func stripSyntheticTrailingPeriod(from attributed: AttributedString) -> AttributedString {
        var result = attributed
        while let lastIdx = result.characters.indices.last,
              result.characters[lastIdx].isWhitespace || result.characters[lastIdx].isNewline {
            result.removeSubrange(lastIdx..<result.endIndex)
        }
        guard let periodIdx = result.characters.indices.last else { return attributed }
        let lastChar = result.characters[periodIdx]
        guard syntheticTrailingPeriods.contains(lastChar) else { return attributed }
        if lastChar == ".", periodIdx > result.startIndex {
            let prevIdx = result.characters.index(before: periodIdx)
            if result.characters[prevIdx].isNumber { return attributed }
        }
        var trimmed = result
        trimmed.removeSubrange(periodIdx..<trimmed.endIndex)
        return trimmed.characters.contains(where: isLexicalCharacter) ? trimmed : attributed
    }

    private static func needsSpaceBetween(_ left: Character, _ right: Character) -> Bool {
        left.isASCII && (left.isLetter || left.isNumber)
            && right.isASCII && (right.isLetter || right.isNumber)
    }

    static func joinSegments(_ segments: [String]) -> String {
        var output = ""
        for raw in segments {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let last = output.last, let first = trimmed.first, needsSpaceBetween(last, first) {
                output.append(" ")
            }
            output.append(trimmed)
        }
        return output
    }
}
