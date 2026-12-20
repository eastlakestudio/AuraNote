import Accelerate
import Foundation

/// 送入语音识别前的整段静态增益。
/// - 录音文件与声纹提取使用原声；只有 ASR 副本做放大，且整段只用一个倍数，不随帧变化，不改变语谱相对分布。
enum AudioLevelNormalizer {

    /// 把整段峰值抬到 `targetPeak`；静音或底噪（峰值不超过 `noiseGate`）不放大，已足够响亮的音频不衰减。
    static func normalizedForASR(
        _ samples: [Float],
        targetPeak: Float = 0.7,
        maxGain: Float = 30,
        noiseGate: Float = 0.002
    ) -> [Float] {
        guard !samples.isEmpty else { return samples }
        let gain = staticGain(for: samples, targetPeak: targetPeak, maxGain: maxGain, noiseGate: noiseGate)
        guard gain > 1.0001 else { return samples }
        var factor = gain
        var output = [Float](repeating: 0, count: samples.count)
        vDSP_vsmul(samples, 1, &factor, &output, 1, vDSP_Length(samples.count))
        return output
    }

    /// 计算整段静态增益倍数
    static func staticGain(for samples: [Float], targetPeak: Float, maxGain: Float, noiseGate: Float) -> Float {
        guard !samples.isEmpty else { return 1 }
        var peak: Float = 0
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(samples.count))
        guard peak > noiseGate else { return 1 }
        return max(1, min(maxGain, targetPeak / peak))
    }

    /// 按系统配置的目标峰值与最大增益归一化
    static func normalizedForASRUsingSettings(_ samples: [Float]) -> [Float] {
        let settings = SettingsManager.shared
        return normalizedForASR(samples, targetPeak: settings.targetPeak,
                                maxGain: settings.maxGain, noiseGate: settings.noiseGate)
    }
}
