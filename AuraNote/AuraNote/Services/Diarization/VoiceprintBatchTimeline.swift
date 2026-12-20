import Foundation

/// 实时录音声纹批次的时间轴：把若干个 VAD 句段（之间夹 `gap` 秒静音）拼成一段送入分割模型，
/// 并把模型给出的批内相对时间映射回录音全局时间。
/// - 句段之间插入静音，避免两侧不同说话人落入同一个分割滑窗；
/// - 映射回全局时间后再交给增量聚类，跨批次的「连续发言继承」才基于真实时间判断。
struct VoiceprintBatchTimeline {

    struct Chunk {
        let id: String
        /// 句段在录音中的起始时间（秒）
        let globalStart: Double
        let samples: [Float]
    }

    struct Entry: Equatable {
        let chunkId: String
        let globalStart: Double
        /// 句段在拼接音频中的起止（秒）
        let localStart: Double
        let localEnd: Double
    }

    struct Piece: Equatable {
        let chunkId: String
        let start: Double
        let end: Double
    }

    let samples: [Float]
    let entries: [Entry]
    let sampleRate: Int

    init(chunks: [Chunk], gap: Double = 0.4, sampleRate: Int = 16000) {
        self.sampleRate = sampleRate
        let gapSamples = max(0, Int(gap * Double(sampleRate)))
        var combined: [Float] = []
        combined.reserveCapacity(chunks.reduce(0) { $0 + $1.samples.count } + gapSamples * max(0, chunks.count - 1))
        var entries: [Entry] = []
        for chunk in chunks where !chunk.samples.isEmpty {
            if !combined.isEmpty, gapSamples > 0 {
                combined.append(contentsOf: [Float](repeating: 0, count: gapSamples))
            }
            let localStart = Double(combined.count) / Double(sampleRate)
            combined.append(contentsOf: chunk.samples)
            let localEnd = Double(combined.count) / Double(sampleRate)
            entries.append(Entry(chunkId: chunk.id, globalStart: chunk.globalStart, localStart: localStart, localEnd: localEnd))
        }
        self.samples = combined
        self.entries = entries
    }

    /// 把批内区间映射为全局区间。落在静音间隙的端点吸附到相邻句段边界；完全落在间隙内返回 nil。
    func globalInterval(localStart: Double, localEnd: Double) -> (start: Double, end: Double)? {
        guard localEnd > localStart,
              let first = entries.first(where: { $0.localEnd > localStart }),
              let last = entries.last(where: { $0.localStart < localEnd }) else { return nil }
        let start = max(localStart, first.localStart)
        let end = min(localEnd, last.localEnd)
        let globalStart = first.globalStart + (start - first.localStart)
        let globalEnd = last.globalStart + (end - last.localStart)
        guard globalEnd > globalStart else { return nil }
        return (globalStart, globalEnd)
    }

    /// 把批内区间按句段拆开，每片映射为全局时间
    func pieces(localStart: Double, localEnd: Double) -> [Piece] {
        entries.compactMap { entry in
            let start = max(localStart, entry.localStart)
            let end = min(localEnd, entry.localEnd)
            guard end > start else { return nil }
            return Piece(chunkId: entry.chunkId,
                         start: entry.globalStart + (start - entry.localStart),
                         end: entry.globalStart + (end - entry.localStart))
        }
    }
}
