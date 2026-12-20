import Accelerate
import Foundation

/// 按能量 VAD 把整段音频切成适合送入语音识别的切片。
/// - 只在静音处切分；超过上限的长段在末尾一段时间内的能量谷底切开，避免在词中硬切。
/// - 相邻切片间隔不超过 `mergeGap` 且合并后不超过上限时打包为一片，减少云端请求次数。
enum SpeechSliceCutter {

    struct Options: Equatable {
        /// 单片最长时长（秒）
        var maxDuration: Double
        /// 静音持续多久视为语音段结束（秒）
        var pauseWindow: Double = 0.5
        /// 平均振幅阈值，高于此值视为语音
        var threshold: Float = 0.002
        /// 短于此时长的语音段视为噪声（秒）
        var minSpeech: Double = 0.3
        /// 每片两侧保留的静音（秒），不会越过相邻切片的中点
        var padding: Double = 0.15
        /// 相邻语音段间隔不超过此值时合并（秒）；0 表示不合并
        var mergeGap: Double = 0
        /// 超长段切分时，在上限前多长范围内寻找能量谷底（秒）
        var valleySearch: Double = 3.0

        /// BYOK 云端大模型离线窗口：最长 45 秒，3 秒内的停顿打包到同一窗口
        static let cloudWindow = Options(maxDuration: 45, pauseWindow: 0.5, padding: 0.15, mergeGap: 3.0)
        /// Apple 端侧识别：最长 15 秒，按自然停顿成句
        static let localSentence = Options(maxDuration: 15, pauseWindow: 0.5, padding: 0.15, mergeGap: 0.8)

        /// 官方云端：保持原有计费口径（不加静音衬垫、不合并）
        static func official(maxDuration: Double) -> Options {
            Options(maxDuration: maxDuration, pauseWindow: 0.5, padding: 0, mergeGap: 0)
        }
    }

    private static let frameDuration = 0.016

    /// 返回采样下标区间
    static func slices(samples: [Float], sampleRate: Int, options: Options) -> [Range<Int>] {
        guard sampleRate > 0, !samples.isEmpty, options.maxDuration > 0 else { return [] }
        var frames = FrameEnergies(sampleRate: sampleRate)
        samples.withUnsafeBufferPointer { frames.append($0) }
        return frames.slices(options: options)
    }

    /// Keeps one amplitude per 16 ms. Decoder buffers may end partway through a frame.
    struct FrameEnergies {
        private let sampleRate: Int
        private let frameSize: Int
        private var amplitudes: [Float] = []
        private var pending: [Float] = []
        private var sampleCount = 0

        init(sampleRate: Int) {
            precondition(sampleRate > 0)
            self.sampleRate = sampleRate
            frameSize = max(1, Int(Double(sampleRate) * frameDuration))
        }

        mutating func append(_ buffer: UnsafeBufferPointer<Float>) {
            guard let base = buffer.baseAddress, !buffer.isEmpty else { return }
            sampleCount += buffer.count
            var offset = 0
            if !pending.isEmpty {
                offset = min(buffer.count, frameSize - pending.count)
                pending.append(contentsOf: buffer.prefix(offset))
                guard pending.count == frameSize else { return }
                amplitudes.append(vDSP.meanMagnitude(pending))
                pending.removeAll(keepingCapacity: true)
            }
            while buffer.count - offset >= frameSize {
                var mean: Float = 0
                vDSP_meamgv(base + offset, 1, &mean, vDSP_Length(frameSize))
                amplitudes.append(mean)
                offset += frameSize
            }
            pending.append(contentsOf: buffer.dropFirst(offset))
        }

        func slices(options: Options) -> [Range<Int>] {
            guard sampleCount > 0, options.maxDuration > 0 else { return [] }
            var levels = amplitudes
            if !pending.isEmpty { levels.append(vDSP.meanMagnitude(pending)) }
            return SpeechSliceCutter.slices(amplitudes: levels, frameSize: frameSize, sampleRate: sampleRate,
                                            sampleCount: sampleCount, options: options)
        }
    }

    private static func slices(amplitudes: [Float], frameSize: Int, sampleRate: Int,
                               sampleCount: Int, options: Options) -> [Range<Int>] {
        let speech = detectSpeech(amplitudes: amplitudes, frameSize: frameSize, sampleRate: sampleRate,
                                  sampleCount: sampleCount, options: options)
        let merged = merge(speech, sampleRate: sampleRate, options: options)
        let padded = pad(merged, sampleRate: sampleRate, sampleCount: sampleCount, padding: options.padding)
        let maxSamples = max(frameSize, Int(options.maxDuration * Double(sampleRate)))
        let searchSamples = max(frameSize, Int(options.valleySearch * Double(sampleRate)))
        return padded.flatMap {
            splitLong($0, maxSamples: maxSamples, searchSamples: searchSamples,
                      amplitudes: amplitudes, frameSize: frameSize)
        }
    }

    /// 返回秒级区间
    static func intervals(samples: [Float], sampleRate: Int, options: Options) -> [(start: Double, end: Double)] {
        let rate = Double(sampleRate)
        return slices(samples: samples, sampleRate: sampleRate, options: options).map {
            (start: Double($0.lowerBound) / rate, end: Double($0.upperBound) / rate)
        }
    }

    // MARK: - 内部步骤

    private static func detectSpeech(
        amplitudes: [Float], frameSize: Int, sampleRate: Int, sampleCount: Int, options: Options
    ) -> [Range<Int>] {
        let pauseFrames = max(1, Int((options.pauseWindow / frameDuration).rounded()))
        let minSamples = Int(options.minSpeech * Double(sampleRate))
        var segments: [Range<Int>] = []
        var speechStart: Int?
        var lastSpeechFrame = 0
        var silentFrames = 0

        func close() {
            guard let start = speechStart else { return }
            let lower = start * frameSize
            let upper = min(sampleCount, (lastSpeechFrame + 1) * frameSize)
            if upper - lower >= minSamples { segments.append(lower..<upper) }
            speechStart = nil
        }

        for (frame, amplitude) in amplitudes.enumerated() {
            if amplitude > options.threshold {
                if speechStart == nil { speechStart = frame }
                lastSpeechFrame = frame
                silentFrames = 0
            } else if speechStart != nil {
                silentFrames += 1
                if silentFrames >= pauseFrames { close() }
            }
        }
        close()
        return segments
    }

    private static func merge(_ segments: [Range<Int>], sampleRate: Int, options: Options) -> [Range<Int>] {
        guard options.mergeGap > 0, var current = segments.first else { return segments }
        let gapLimit = Int(options.mergeGap * Double(sampleRate))
        let maxSamples = Int(options.maxDuration * Double(sampleRate))
        var result: [Range<Int>] = []
        for segment in segments.dropFirst() {
            let gap = segment.lowerBound - current.upperBound
            if gap <= gapLimit, segment.upperBound - current.lowerBound <= maxSamples {
                current = current.lowerBound..<segment.upperBound
            } else {
                result.append(current)
                current = segment
            }
        }
        result.append(current)
        return result
    }

    private static func pad(_ segments: [Range<Int>], sampleRate: Int, sampleCount: Int, padding: Double) -> [Range<Int>] {
        let padSamples = Int(padding * Double(sampleRate))
        guard padSamples > 0 else { return segments }
        return segments.enumerated().map { index, segment in
            let previousEnd = index > 0 ? segments[index - 1].upperBound : 0
            let nextStart = index + 1 < segments.count ? segments[index + 1].lowerBound : sampleCount
            let leftLimit = index > 0 ? (previousEnd + segment.lowerBound) / 2 : 0
            let rightLimit = index + 1 < segments.count ? (segment.upperBound + nextStart) / 2 : sampleCount
            let lower = max(leftLimit, segment.lowerBound - padSamples)
            let upper = min(rightLimit, segment.upperBound + padSamples)
            return lower..<upper
        }
    }

    /// 超长段在每个上限位置之前的 `searchSamples` 范围内取能量最低的帧作为切点；
    /// 搜索范围内没有比上限处更安静的帧时（如持续平稳的声音），直接在上限处切开
    private static func splitLong(
        _ segment: Range<Int>, maxSamples: Int, searchSamples: Int, amplitudes: [Float], frameSize: Int
    ) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var cursor = segment.lowerBound
        let minimumPiece = maxSamples / 2
        while segment.upperBound - cursor > maxSamples {
            let limit = cursor + maxSamples
            let searchStart = max(cursor + minimumPiece, limit - searchSamples)
            let limitFrame = limit / frameSize
            var cut = limit
            var lowest = limitFrame < amplitudes.count ? amplitudes[limitFrame] : Float.infinity
            var frame = searchStart / frameSize
            while frame * frameSize < limit, frame < amplitudes.count {
                if amplitudes[frame] < lowest {
                    lowest = amplitudes[frame]
                    cut = min(limit, frame * frameSize + frameSize / 2)
                }
                frame += 1
            }
            cut = max(cut, cursor + 1)
            result.append(cursor..<cut)
            cursor = cut
        }
        if cursor < segment.upperBound { result.append(cursor..<segment.upperBound) }
        return result
    }
}
