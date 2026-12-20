import Foundation

/// All characters of a recognized word share its observed onset. Only the recognizer's
/// word boundaries are available for splitting the transcript.
struct TranscriptWordTiming: Sendable {
    struct Span: Sendable {
        let range: NSRange // UTF-16 offsets in the recognizer's formatted string
        let start: Double
        let end: Double
    }

    let starts: [Double]
    let lastDuration: Double

    init?(source: String, text: String, spans: [Span]) {
        guard !text.isEmpty, !spans.isEmpty, let textRange = source.range(of: text, options: .literal) else { return nil }
        var offset = NSRange(textRange, in: source).location
        var spanIndex = 0
        var starts = [Double]()
        var lastOnset: Double?
        var lastEnd: Double = 0

        for character in text {
            let nextOffset = offset + character.utf16.count
            defer { offset = nextOffset }
            guard !character.isWhitespace, !character.isPunctuation else {
                starts.append(lastOnset ?? 0)
                continue
            }
            while spanIndex < spans.count && NSMaxRange(spans[spanIndex].range) <= offset { spanIndex += 1 }
            guard spanIndex < spans.count else { return nil }
            let span = spans[spanIndex]
            guard span.range.location <= offset, nextOffset <= NSMaxRange(span.range),
                  span.start.isFinite, span.end.isFinite, span.start >= 0, span.end > span.start,
                  span.start >= (lastOnset ?? 0) else { return nil }
            if lastOnset == nil {
                starts = Array(repeating: span.start, count: starts.count)
            }
            starts.append(span.start)
            lastOnset = span.start
            lastEnd = span.end
        }
        guard let lastOnset else { return nil }
        self.starts = starts
        self.lastDuration = lastEnd - lastOnset
    }

    private init(starts: [Double], lastDuration: Double) {
        self.starts = starts
        self.lastDuration = lastDuration
    }

    /// Convert a padded ASR input's timestamps onto the original recording timeline.
    func placed(in slice: ClosedRange<Double>, leadingPadding: Double) -> Self? {
        guard let last = starts.last else { return nil }
        func sourceTime(_ time: Double) -> Double {
            min(slice.upperBound, max(slice.lowerBound, slice.lowerBound + (time - leadingPadding)))
        }
        let duration = sourceTime(last + lastDuration) - sourceTime(last)
        guard duration > 0 else { return nil }
        return Self(starts: starts.map(sourceTime), lastDuration: duration)
    }
}
