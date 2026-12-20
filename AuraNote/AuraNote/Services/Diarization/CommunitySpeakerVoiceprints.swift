import Foundation

/// Community-1 groups speech with WeSpeaker. Contact profiles use ERes2Net,
/// so each group's contact vector must be extracted from its original audio.
enum CommunitySpeakerVoiceprints {
    private static let rate = 16_000

    private struct TurnEdge {
        let sample: Int
        let speaker: String
        let delta: Int
    }

    /// The intervals where exactly one speaker is active. Same-speaker
    /// overlapping turns count as one voice until the last one ends.
    private static func exclusiveIntervals(_ turns: [DiarizedSegment], sampleCount: Int) -> [(String, Range<Int>)] {
        let duration = Double(sampleCount) / Double(rate)
        var edges: [TurnEdge] = []
        for turn in turns {
            guard turn.startTime.isFinite, turn.endTime.isFinite else { continue }
            let lower = Int((min(duration, max(0, turn.startTime)) * Double(rate)).rounded())
            let upper = Int((min(duration, max(0, turn.endTime)) * Double(rate)).rounded())
            guard lower < upper else { continue }
            edges.append(TurnEdge(sample: lower, speaker: turn.speakerId, delta: 1))
            edges.append(TurnEdge(sample: upper, speaker: turn.speakerId, delta: -1))
        }
        edges.sort { $0.sample < $1.sample }
        var active: [String: Int] = [:]
        var previous = 0
        var intervals: [(String, Range<Int>)] = []
        for edge in edges {
            if previous < edge.sample, active.count == 1, let speaker = active.keys.first,
               speaker != "?", !speaker.isEmpty {
                if let last = intervals.last, last.0 == speaker, last.1.upperBound == previous {
                    intervals[intervals.count - 1].1 = last.1.lowerBound..<edge.sample
                } else {
                    intervals.append((speaker, previous..<edge.sample))
                }
            }
            active[edge.speaker, default: 0] += edge.delta
            if active[edge.speaker] == 0 { active.removeValue(forKey: edge.speaker) }
            previous = edge.sample
        }
        return intervals
    }

    /// One central sample per exclusive turn, trimmed at each boundary. Use
    /// up to six windows spread across the meeting, as in the replay evaluation.
    static func windows(turns: [DiarizedSegment], samples: [Float]) throws -> [String: [Range<Int>]] {
        var candidates: [String: [Range<Int>]] = [:]
        let edgeTrim = 1_920 // 120 ms at 16 kHz
        for (speaker, span) in exclusiveIntervals(turns, sampleCount: samples.count) {
            try Task.checkCancellation()
            let count = min(4 * rate, span.count - 2 * edgeTrim)
            guard count >= 25_600 else { continue } // 1.6 seconds of single-speaker audio
            let start = span.lowerBound + (span.count - count) / 2
            let range = start..<(start + count)
            if let previous = candidates[speaker]?.last, start - previous.upperBound < rate { continue }
            var energy: Float = 0
            var clipped = 0
            for value in samples[range] {
                energy += value * value
                if abs(value) >= 0.995 { clipped += 1 }
            }
            guard energy.isFinite, energy >= Float(count) * 1e-8, clipped * 100 <= count else { continue }
            candidates[speaker, default: []].append(range)
        }
        return candidates.mapValues { spans in
            guard spans.count > 6 else { return spans }
            return (0..<6).map { spans[Int((Double($0 * (spans.count - 1)) / 5).rounded())] }
        }
    }

    static func centroids(
        turns: [DiarizedSegment], samples: [Float], extract: ([Float]) throws -> [Float]
    ) throws -> [String: [Float]] {
        var result: [String: [Float]] = [:]
        for (speaker, ranges) in try windows(turns: turns, samples: samples) {
            var sum = [Float](repeating: 0, count: 512)
            for range in ranges {
                try Task.checkCancellation()
                let vector: [Float]
                do {
                    vector = try extract(Array(samples[range]))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    AppLog.warn("[DiarService] ERes2Net skipped a Community-1 window: \(error.localizedDescription)")
                    continue
                }
                guard vector.count == sum.count, vector.allSatisfy(\.isFinite) else { continue }
                let normalized = FastAgglomerativeClusterer.l2Normalize(vector)
                let weight = Float(range.count) / Float(rate)
                for index in sum.indices { sum[index] += normalized[index] * weight }
            }
            let centroid = FastAgglomerativeClusterer.l2Normalize(sum)
            if centroid.contains(where: { abs($0) > 1e-6 }) { result[speaker] = centroid }
        }
        return result
    }
}
