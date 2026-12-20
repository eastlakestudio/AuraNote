import Foundation

/// Maps acoustically confirmed speaker changes to recognized word starts.
enum SpeakerTurnSubsplitter {
    static func splitSegments(_ segments: [TranscriptSegment], boundaries: [SpeakerTurnBoundary]) -> [TranscriptSegment] {
        guard !boundaries.isEmpty else { return segments }
        return segments.flatMap { split($0, boundaries: boundaries) }
    }

    private static func split(_ segment: TranscriptSegment, boundaries: [SpeakerTurnBoundary]) -> [TranscriptSegment] {
        guard segment.isFinal, !segment.isManualEdit, !segment.isPlaceholder,
              let times = segment.tokenTimestamps, times.count == segment.text.count, times.count > 1,
              times.allSatisfy(\.isFinite), zip(times, times.dropFirst()).allSatisfy({ $0 <= $1 }),
              let firstTime = times.first, let lastTime = times.last,
              firstTime >= segment.startTime - 0.25, lastTime <= segment.endTime + 0.25 else { return [segment] }
        let characters = Array(segment.text)
        // All characters belonging to a single recognized word share its onset. Formatting
        // stays with the surrounding words and contributes no candidate split times.
        var starts: [Int] = []
        for index in characters.indices where characters[index].isLetter || characters[index].isNumber {
            if let previous = starts.last, times[index] == times[previous] { continue }
            starts.append(index)
        }
        guard starts.count > 1 else { return [segment] }

        var pieces: [TranscriptSegment] = []
        var first = 0
        var startTime = segment.startTime
        var lastSpeaker = segment.speakerLabel
        func append(until end: Int, endTime: Double, speaker: String) {
            var range = first..<end
            while let index = range.first, characters[index].isWhitespace { range = (index + 1)..<range.upperBound }
            while let index = range.last, characters[index].isWhitespace { range = range.lowerBound..<index }
            let onsets = times[range].map { max(startTime, min(endTime, $0)) }
            let tokenEnd = end == times.count ? min(endTime, lastTime + segment.lastTokenDuration) : endTime
            pieces.append(TranscriptSegment(id: pieces.isEmpty ? segment.id : UUID().uuidString,
                                            startTime: startTime, endTime: endTime, text: String(characters[range]),
                                            speakerLabel: speaker, isFinal: true, tokenTimestamps: onsets,
                                            lastTokenDuration: max(0, tokenEnd - (onsets.last ?? endTime))))
            first = end
            startTime = endTime
        }

        for boundary in boundaries {
            let time = boundary.time
            guard boundary.hasSpeechOnBothSides(start: startTime, end: segment.endTime) else { continue }
            // Recognizer and VAD clocks may differ slightly. Require a nearby measured word
            // onset and spoken text on each side; never infer a character index from duration.
            let candidates = starts.indices.dropFirst().filter { position in
                let index = starts[position]
                return starts[position - 1] >= first && times[starts[position - 1]] < boundary.pause.lowerBound
                    && times[index] >= boundary.pause.lowerBound - 0.08 && times[index] <= boundary.pause.upperBound + 0.16
            }
            let restart = boundary.pause.upperBound
            guard let position = candidates.min(by: { abs(times[starts[$0]] - restart) < abs(times[starts[$1]] - restart) }) else { continue }
            append(until: starts[position], endTime: time, speaker: boundary.left.speakerId)
            lastSpeaker = boundary.right.speakerId
        }
        guard !pieces.isEmpty else { return [segment] }
        append(until: characters.count, endTime: segment.endTime, speaker: lastSpeaker)
        return pieces
    }
}
