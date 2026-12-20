import Accelerate
import Foundation

/// A change between two identified speakers with a quiet interval in the original audio.
struct SpeakerTurnBoundary {
    let left: DiarizedSegment
    let right: DiarizedSegment
    let pause: Range<Double>

    var time: Double { (pause.lowerBound + pause.upperBound) / 2 }

    func hasSpeechOnBothSides(start: Double, end: Double) -> Bool {
        min(end, left.endTime, pause.lowerBound) - max(start, left.startTime) >= 0.3
            && min(end, right.endTime) - max(start, right.startTime, pause.upperBound) >= 0.3
    }

    /// Divide existing ASR requests without dropping or sending any sample twice.
    static func partition(_ ranges: [Range<Int>], at boundaries: [Self], sampleRate: Int) -> [Range<Int>] {
        guard sampleRate > 0, !boundaries.isEmpty else { return ranges }
        let cuts = boundaries.map { Int(($0.time * Double(sampleRate)).rounded()) }.sorted()
        let minimum = max(1, sampleRate / 5)
        var result: [Range<Int>] = []
        var index = 0
        for range in ranges {
            var start = range.lowerBound
            while index < cuts.count, cuts[index] < range.upperBound {
                let cut = cuts[index]
                index += 1
                guard cut - start >= minimum, range.upperBound - cut >= minimum else { continue }
                result.append(start..<cut)
                start = cut
            }
            result.append(start..<range.upperBound)
        }
        return result
    }

    static func detect(in samples: [Float], sampleRate: Int, turns: [DiarizedSegment]) -> [Self] {
        guard sampleRate > 0, !samples.isEmpty, turns.count > 1 else { return [] }
        let duration = Double(samples.count) / Double(sampleRate)
        let sorted = turns.filter {
            $0.startTime.isFinite && $0.endTime.isFinite && $0.endTime > $0.startTime
                && $0.startTime < duration && $0.endTime > 0
        }.sorted { $0.startTime < $1.startTime }
        var result: [Self] = []
        var previousEnd = 0.0
        for index in sorted.indices.dropFirst() {
            let left = sorted[index - 1]
            let right = sorted[index]
            defer { previousEnd = max(previousEnd, left.endTime) }
            guard left.speakerId != right.speakerId,
                  ![left.speakerId, right.speakerId].contains(where: { $0.isEmpty || $0 == "?" }),
                  previousEnd <= right.startTime + 0.15, left.endTime <= right.startTime + 0.15,
                  min(left.endTime - left.startTime, right.endTime - right.startTime) >= 0.4 else { continue }
            if index + 1 < sorted.count, sorted[index + 1].startTime < right.startTime + 0.3,
               sorted[index + 1].speakerId != right.speakerId { continue }
            let expected = (left.endTime + right.startTime) / 2
            let start = max(0, left.startTime, min(expected, left.endTime) - 0.75)
            let end = min(duration, right.endTime, max(expected, right.startTime) + 0.75)
            guard start < end, let pause = quietInterval(in: samples, sampleRate: sampleRate, start: start,
                                                         end: end, near: expected) else { continue }
            result.append(Self(left: left, right: right, pause: pause))
        }
        return result
    }

    // A 100 ms run of low-energy frames, relative to the surrounding voices. Only inspect
    // the gap and a short neighborhood on either side of the turn.
    private static func quietInterval(in samples: [Float], sampleRate: Int, start: Double,
                                      end: Double, near target: Double) -> Range<Double>? {
        let rate = Double(sampleRate)
        let lower = Int(start * rate)
        let upper = min(samples.count, Int(end * rate))
        let frame = max(1, sampleRate / 100)
        guard upper - lower >= frame * 10 else { return nil }
        let levels = samples.withUnsafeBufferPointer { buffer in
            stride(from: lower, through: upper - frame, by: frame).map { offset -> Float in
                var level: Float = 0
                vDSP_rmsqv(buffer.baseAddress! + offset, 1, &level, vDSP_Length(frame))
                return level
            }
        }
        let edges = (levels.prefix(60) + levels.suffix(60)).sorted()
        let reference = edges[edges.count * 3 / 4]
        let threshold = max(0.0001, min(0.018, reference * 0.14))
        var closest: Range<Double>?
        var bestDistance = Double.infinity
        var runStart = 0
        for index in 0...levels.count {
            if index < levels.count, levels[index] <= threshold { continue }
            let from = Double(lower + runStart * frame) / rate
            let to = Double(lower + index * frame) / rate
            if runStart > 0, index < levels.count, index - runStart >= 10 {
                let distance = max(0, from - target, target - to)
                if distance <= 0.32, distance < bestDistance {
                    closest = from..<to
                    bestDistance = distance
                }
            }
            runStart = index + 1
        }
        return closest
    }
}
