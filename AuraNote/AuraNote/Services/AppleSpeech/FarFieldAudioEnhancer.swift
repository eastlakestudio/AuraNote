import AVFoundation
import Accelerate
import Foundation

/// 远场会议收音增强与 PCM 格式转换工具（参考 VoxNotes FarFieldSpeechPreEmphasis 移植）
/// - 仅作用于送入端侧 Apple Speech 识别器的临时内存采样，绝不改动落盘 `.wav` 原声与声纹提取输入。
enum FarFieldAudioEnhancer {

    /// 高频差分能量占比阈值：低于此值说明远场会议室低频混响压制了 2~6kHz 清辅音，激活轻度高架预加重
    static let muffledHighFrequencyRatioThreshold: Float = 0.38
    static let defaultPreEmphasisAlpha: Float = 0.52

    /// 使用 vDSP 计算音频均方根能量 (RMS)
    static func computeRMS(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var rms: Float = 0
        samples.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                vDSP_rmsqv(base, 1, &rms, vDSP_Length(samples.count))
            }
        }
        return rms.isFinite ? rms : 0
    }

    /// 预处理送入端侧 ASR 的 16kHz 音频切片（去桌面敲击尖峰 + 远场闷音预加重 + 弱音温和增益）
    static func prepareForASR(
        _ samples: [Float],
        isFarField: Bool = true,
        boostQuietSpeech: Bool = true
    ) -> [Float] {
        guard samples.count > 4 else { return samples }

        var processed = suppressIsolatedImpulseSpikes(samples)
        let rms = computeRMS(processed)
        guard rms >= 0.0015 else { return processed }

        if isFarField {
            let hfRatio = highFrequencyEnergyRatio(processed, totalRMS: rms)
            if hfRatio < muffledHighFrequencyRatioThreshold {
                let alpha = defaultPreEmphasisAlpha
                var emphasized = [Float](repeating: 0, count: processed.count)
                emphasized[0] = processed[0] * (1.0 - alpha)
                for i in 1..<processed.count {
                    emphasized[i] = processed[i] - alpha * processed[i - 1]
                }
                processed = suppressIsolatedImpulseSpikes(emphasized)
            }
        }

        if boostQuietSpeech {
            processed = applyGentleGainIfQuiet(processed, targetRMS: 0.055, maxGain: 5.5)
        }
        return processed
    }

    /// 对远场低音量人声施加带软膝限幅的温和增益，避免端侧识别器漏识轻声发言
    static func applyGentleGainIfQuiet(
        _ samples: [Float],
        targetRMS: Float = 0.055,
        maxGain: Float = 5.5
    ) -> [Float] {
        let currentRMS = computeRMS(samples)
        guard currentRMS >= 0.0015, currentRMS < targetRMS else { return samples }
        let gain = min(maxGain, targetRMS / currentRMS)
        guard gain > 1.08 else { return samples }

        var out = [Float](repeating: 0, count: samples.count)
        let knee: Float = 0.82
        let headroom: Float = 0.14
        for (i, s) in samples.enumerated() {
            let v = s.isFinite ? s * gain : 0
            let absV = abs(v)
            if absV <= knee {
                out[i] = v
            } else {
                let compressed = knee + headroom * tanhf((absV - knee) / (headroom * 2.0))
                out[i] = v >= 0 ? compressed : -compressed
            }
        }
        return out
    }

    /// 一阶差分高频能量占比
    static func highFrequencyEnergyRatio(_ samples: [Float], totalRMS: Float? = nil) -> Float {
        guard samples.count > 2 else { return 1.0 }
        let baseRMS = totalRMS ?? computeRMS(samples)
        guard baseRMS > 1e-6 else { return 1.0 }

        var diffSqSum: Float = 0
        for i in 1..<samples.count {
            let d = samples[i] - samples[i - 1]
            diffSqSum += d * d
        }
        let diffRMS = sqrtf(diffSqSum / Float(samples.count - 1))
        return diffRMS / baseRMS
    }

    /// 抑制桌面敲击产生的孤立微秒级尖峰，释放同段远场人声的增益净空
    static func suppressIsolatedImpulseSpikes(_ samples: [Float]) -> [Float] {
        guard !samples.isEmpty else { return samples }

        var maxPeak: Float = 0
        var hasNonFinite = false
        for s in samples {
            if !s.isFinite {
                hasNonFinite = true
            } else {
                let a = abs(s)
                if a > maxPeak { maxPeak = a }
            }
        }

        let step = max(1, samples.count / 2000)
        var absSubset: [Float] = []
        absSubset.reserveCapacity(min(samples.count, 2048))
        for idx in stride(from: 0, to: samples.count, by: step) {
            let v = samples[idx]
            if v.isFinite { absSubset.append(abs(v)) }
        }
        absSubset.sort()
        let p995 = absSubset.isEmpty
            ? maxPeak
            : absSubset[min(absSubset.count - 1, max(0, absSubset.count * 995 / 1000))]

        let hasIsolatedImpulse = p995 > 1e-4 && maxPeak > max(0.035, p995 * 3.0)
        guard hasNonFinite || maxPeak > 0.98 || hasIsolatedImpulse else {
            return samples
        }

        let knee: Float = hasIsolatedImpulse ? min(0.85, max(0.015, p995 * 1.4)) : 0.85
        let ceiling: Float = hasIsolatedImpulse ? min(0.96, max(knee + 0.015, p995 * 2.2)) : 0.96
        let headroom = max(0.015, ceiling - knee)

        var output = [Float](repeating: 0, count: samples.count)
        for (i, raw) in samples.enumerated() {
            guard raw.isFinite else {
                output[i] = 0
                continue
            }
            let absVal = abs(raw)
            if absVal > knee {
                let compressed = knee + headroom * tanhf((absVal - knee) / max(0.10, headroom * 2.0))
                output[i] = raw >= 0 ? compressed : -compressed
            } else {
                output[i] = raw
            }
        }
        return output
    }

    /// 构建单声道 Float32 PCM Buffer
    static func makePCMBuffer(from samples: [Float], sampleRate: Double) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty, sampleRate > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let dst = buffer.floatChannelData?[0] else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { ptr in
            if let src = ptr.baseAddress {
                dst.update(from: src, count: samples.count)
            }
        }
        return buffer
    }

    /// 转换为 SpeechAnalyzer / SFSpeechRecognizer 要求的精确音频格式
    static func convertToFormat(_ samples: [Float], from sampleRate: Int, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let srcBuffer = makePCMBuffer(from: samples, sampleRate: Double(sampleRate)) else {
            return nil
        }
        if srcBuffer.format.isEqual(format) {
            return srcBuffer
        }
        guard let converter = AVAudioConverter(from: srcBuffer.format, to: format),
              let out = AVAudioPCMBuffer(
                  pcmFormat: format,
                  frameCapacity: AVAudioFrameCount(Double(srcBuffer.frameLength) * format.sampleRate / srcBuffer.format.sampleRate + 64)
              ) else {
            return nil
        }
        var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: out, error: &conversionError) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return srcBuffer
        }
        guard status != .error, conversionError == nil, out.frameLength > 0 else { return nil }
        return out
    }
}
