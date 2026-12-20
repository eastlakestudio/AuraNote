import AVFoundation
import Foundation

/// 紧凑型 16kHz 单声道 AAC (.m4a) 内存/临时文件编码器
/// - 将 16kHz Float32 PCM 压缩为 32kbps M4A，体积仅为无损 WAV 的 ~1/13（30 秒约 120 KB）
/// - 若极短音频或编码器异常，平滑回退至 16-bit PCM WAV，确保云端转写 100% 稳定可用
enum M4AAudioEncoder {

    struct EncodedAudioPayload: Sendable {
        let data: Data
        /// DashScope 参数格式名："m4a" 或 "wav"
        let format: String
        /// 标准 MIME 类型："audio/mp4" 或 "audio/wav"
        let mimeType: String
        let durationSeconds: Double

        var base64String: String {
            data.base64EncodedString()
        }

        var dataURI: String {
            "data:\(mimeType);base64,\(base64String)"
        }
    }

    /// 将 Float32 单声道采样编码为紧凑 M4A（若极短片段 WAV 更小或编码失败，自动择优使用 WAV）
    static func encode(samples: [Float], sampleRate: Int = 16000, bitRate: Int = 32_000) -> EncodedAudioPayload {
        let duration = sampleRate > 0 ? Double(samples.count) / Double(sampleRate) : 0.0
        let estimatedWavBytes = 44 + samples.count * 2
        // MP4 容器固定头开销约 ~22KB，因此仅对 >= 1.0s 的音频尝试 AAC 编码，且仅在比 WAV 更小时采用 M4A
        if samples.count >= sampleRate,
           let m4aData = try? encodeToM4AData(samples: samples, sampleRate: sampleRate, bitRate: bitRate),
           !m4aData.isEmpty,
           m4aData.count < estimatedWavBytes {
            return EncodedAudioPayload(
                data: m4aData,
                format: "m4a",
                mimeType: "audio/mp4",
                durationSeconds: duration
            )
        }

        let wavData = WAVDataEncoder.encodeToWAVData(samples: samples, sampleRate: sampleRate)
        return EncodedAudioPayload(
            data: wavData,
            format: "wav",
            mimeType: "audio/wav",
            durationSeconds: duration
        )
    }

    private static func encodeToM4AData(samples: [Float], sampleRate: Int, bitRate: Int) throws -> Data {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("auranote_aac_\(UUID().uuidString).m4a")
        defer {
            try? FileManager.default.removeItem(at: tempURL)
        }

        guard let pcmFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(sampleRate),
            channels: 1,
            interleaved: false
        ) else {
            throw NSError(domain: "M4AAudioEncoder", code: -1, userInfo: [NSLocalizedDescriptionKey: "PCM 格式创建失败"])
        }

        let frameCount = AVAudioFrameCount(samples.count)
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frameCount),
              let channelData = pcmBuffer.floatChannelData?[0] else {
            throw NSError(domain: "M4AAudioEncoder", code: -2, userInfo: [NSLocalizedDescriptionKey: "PCM 缓冲区分配失败"])
        }

        pcmBuffer.frameLength = frameCount
        samples.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                channelData.update(from: base, count: samples.count)
            }
        }

        let aacSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Double(sampleRate),
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: bitRate,
        ]

        // 使用独立作用域确保 AVAudioFile 关闭并刷盘 moov atom 后再读取二进制数据
        do {
            let outputFile = try AVAudioFile(
                forWriting: tempURL,
                settings: aacSettings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
            try outputFile.write(from: pcmBuffer)
        }

        return try Data(contentsOf: tempURL)
    }
}
