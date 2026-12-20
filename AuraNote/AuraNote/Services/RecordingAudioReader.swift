import AVFoundation

/// The same mono 16 kHz PCM feeds diarization and cloud usage estimates.
enum RecordingAudioReader {
    /// Maps the original file so saving a long meeting can replace the destination atomically.
    static func exportOriginal(from source: URL, to destination: URL) throws {
        let original = try Data(contentsOf: source, options: .alwaysMapped)
        if source.standardizedFileURL.resolvingSymlinksInPath() != destination.standardizedFileURL.resolvingSymlinksInPath() {
            try original.write(to: destination, options: .atomic)
        }
    }

    static func read(_ url: URL, reserve: (Int) -> Void = { _ in },
                     consume: (UnsafeBufferPointer<Float>) -> Void) async throws {
        let asset = AVAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else {
            throw SherpaError.audioLoadFailed("无音频轨道: \(url.lastPathComponent)")
        }

        let descs = try await track.load(.formatDescriptions)
        guard let desc = descs.first,
              CMAudioFormatDescriptionGetStreamBasicDescription(desc) != nil else {
            throw SherpaError.audioLoadFailed("无法获取音频格式")
        }

        let reader = try AVAssetReader(asset: asset)

        // 由系统直接输出 16kHz float32 mono（内置抗混叠低通滤波），避免先解码原始采样率再线性插值
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 16000
        ]

        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw SherpaError.audioLoadFailed("无法解码音轨") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? SherpaError.audioLoadFailed("无法读取音轨") }

        defer { if reader.status == .reading { reader.cancelReading() } }
        let duration = try await asset.load(.duration)
        if duration.seconds.isFinite, duration.seconds > 0 {
            reserve(Int(duration.seconds * 16000) + 16000)
        }
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            var contiguous = 0
            var pointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &contiguous,
                                                     totalLengthOut: nil, dataPointerOut: &pointer)
            if status == kCMBlockBufferNoErr, let pointer, contiguous >= count * MemoryLayout<Float>.size {
                pointer.withMemoryRebound(to: Float.self, capacity: count) {
                    consume(UnsafeBufferPointer(start: $0, count: count))
                }
            } else {
                var samples = [Float](repeating: 0, count: count)
                let status = samples.withUnsafeMutableBytes { bytes in
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: bytes.baseAddress!)
                }
                guard status == kCMBlockBufferNoErr else { throw SherpaError.audioLoadFailed("Invalid PCM buffer") }
                samples.withUnsafeBufferPointer(consume)
            }
        }
        guard reader.status == .completed else { throw reader.error ?? SherpaError.audioLoadFailed("读取音频失败") }
    }
}
