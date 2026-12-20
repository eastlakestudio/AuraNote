import Foundation
#if os(macOS) && arch(arm64)
import CoreML
import CommunityDiarizationRuntime
#endif

/// Community-1 supplies an anonymous timeline. Contact embeddings stay in AuraNote's ERes2Net space.
enum CommunityDiarizationEngine {
    static func diarize(
        samples: [Float],
        onProgress: (@Sendable (Float) -> Void)? = nil
    ) async throws -> [DiarizedSegment] {
        try Task.checkCancellation()
        #if os(macOS) && arch(arm64)
        guard !samples.isEmpty else { return [] }
        guard let directory = Bundle.main.url(forResource: "CommunityDiarization", withExtension: nil) else {
            throw CocoaError(.fileNoSuchFile)
        }

        // Supplying all five bundled artifacts avoids FluidAudio's prepareModels / network fallback.
        let manager = CommunityOfflineManager(config: .default)
        manager.initialize(models: try loadModels(from: directory))
        try Task.checkCancellation()
        do {
            let result = try await manager.process(audio: samples) { completed, total in
                // Segmentation runs concurrently with embedding extraction. Reserve the end for clustering.
                onProgress?(0.9 * min(1, Float(completed) / Float(max(total, 1))))
            }
            try Task.checkCancellation()
            let duration = Double(samples.count) / 16_000
            var labels: [String: String] = [:]
            var timeline: [DiarizedSegment] = []
            for turn in result.segments.sorted(by: {
                ($0.startTimeSeconds, $0.speakerId) < ($1.startTimeSeconds, $1.speakerId)
            }) {
                guard turn.startTimeSeconds.isFinite, turn.endTimeSeconds.isFinite,
                      turn.endTimeSeconds > turn.startTimeSeconds, !turn.speakerId.isEmpty else {
                    throw CommunityOfflineError.processingFailed("Invalid Community-1 turn")
                }
                let start = max(0, Double(turn.startTimeSeconds))
                let end = min(duration, Double(turn.endTimeSeconds))
                guard end > start else { continue }  // Drop model padding outside the recording.
                let label = labels[turn.speakerId] ?? IncrementalSpeakerClustering.speakerLabel(labels.count)
                labels[turn.speakerId] = label
                timeline.append(DiarizedSegment(speakerId: label, startTime: start, endTime: end))
            }
            onProgress?(1)
            return timeline
        } catch CommunityOfflineError.noSpeechDetected {
            try Task.checkCancellation()
            onProgress?(1)
            return []
        }
        #else
        throw CocoaError(.featureUnsupported)
        #endif
    }

    #if os(macOS) && arch(arm64)
    private static func loadModels(from directory: URL) throws -> CommunityOfflineModels {
        func load(_ name: String, computeUnits: MLComputeUnits = .all) throws -> MLModel {
            try Task.checkCancellation()
            let config = MLModelConfiguration()
            config.computeUnits = computeUnits
            return try MLModel(contentsOf: directory.appendingPathComponent(name + ".mlmodelc"), configuration: config)
        }

        let data = try Data(contentsOf: directory.appendingPathComponent("plda-parameters.json"))
        let parameters = try JSONDecoder().decode(PLDAParameters.self, from: data)
        let tensor = parameters.tensors.psi
        let dimension = 128  // Output dimension of the bundled PldaRho model.
        guard tensor.shape == [dimension], tensor.dtype == "float32",
              tensor.data_base64.count == dimension * MemoryLayout<UInt32>.size else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let psi = tensor.data_base64.withUnsafeBytes { buffer in
            (0..<dimension).map { index in
                let bits = buffer.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)
                return Double(Float(bitPattern: UInt32(littleEndian: bits)))
            }
        }
        guard psi.allSatisfy({ $0.isFinite && $0 > 0 }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try CommunityOfflineModels(
            segmentationModel: load("Segmentation"),
            fbankModel: load("FBank", computeUnits: .cpuOnly),
            embeddingModel: load("Embedding"),
            pldaRhoModel: load("PldaRho"),
            pldaPsi: psi,
            compilationDuration: 0
        )
    }

    private struct PLDAParameters: Decodable {
        let tensors: Tensors
        struct Tensors: Decodable { let psi: Tensor }
        struct Tensor: Decodable {
            let shape: [Int]
            let dtype: String
            let data_base64: Data
        }
    }
    #endif
}
