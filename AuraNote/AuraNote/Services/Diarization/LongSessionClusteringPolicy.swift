import Foundation

/// 长时多方会议声纹聚类自适应抗混响与防吞并策略（参考 VoxNotes LongSessionClusteringPolicy 移植）
/// - 解决 60~120 分钟会议中：单一主讲人拉偏全局均值中心、主干时长门槛无限膨胀吞并少言参会人、以及高混响共模偏置粘连不同远场参会人的问题。
enum LongSessionClusteringPolicy {

    static let longSessionMinSampleCount: Int = 80

    /// 主干说话人最小累计语音时长门槛（短场保持 4% 比例，中长场对数平滑封顶于 45.0s）
    static func effectiveDominantMinDuration(
        totalSpeech: Double,
        baseMinDuration: Double
    ) -> Double {
        guard totalSpeech.isFinite, totalSpeech > 0 else { return baseMinDuration }
        if totalSpeech <= 300.0 {
            return max(baseMinDuration, totalSpeech * 0.04)
        }
        let logScaled = 12.0 + log2(max(1.0, totalSpeech / 300.0)) * 8.2
        return max(baseMinDuration, min(45.0, logScaled))
    }

    /// 长会议粗桶均衡均值中心化：先以粗声纹桶均衡投票估算房间混响共模中心，避免单一主讲人占比过高扭曲原点
    static func balancedMeanCenterAndNormalize(_ vectors: [[Float]]) -> [[Float]] {
        guard vectors.count >= longSessionMinSampleCount,
              let dim = vectors.first?.count, dim > 0 else {
            return IncrementalSpeakerClustering.meanCenterAndNormalize(vectors)
        }

        // 分桶和减去房间均值都在单位向量空间完成，避免声纹模长改变聚类结果。
        let normalized = vectors.map(FastAgglomerativeClusterer.l2Normalize)
        var bucketSums: [[Float]] = []
        var bucketCentroids: [[Float]] = []
        var bucketCounts: [Int] = []
        let coarseRadius: Float = 0.42

        for norm in normalized where norm.count == dim {
            var bestIdx = -1
            var bestDist: Float = 2.0
            for (bIdx, center) in bucketCentroids.enumerated() {
                let d = FastAgglomerativeClusterer.cosineDistance(norm, center)
                if d < bestDist {
                    bestDist = d
                    bestIdx = bIdx
                }
            }
            if bestIdx >= 0 && bestDist < coarseRadius {
                bucketCounts[bestIdx] += 1
                for i in 0..<dim { bucketSums[bestIdx][i] += norm[i] }
                bucketCentroids[bestIdx] = FastAgglomerativeClusterer.l2Normalize(bucketSums[bestIdx])
            } else {
                bucketSums.append(norm)
                bucketCentroids.append(norm)
                bucketCounts.append(1)
            }
        }

        let stableCentroids = zip(bucketCentroids, bucketCounts)
            .filter { $0.1 >= 3 }
            .map(\.0)
        let activeCentroids = stableCentroids.count >= 2 ? stableCentroids : bucketCentroids
        guard !activeCentroids.isEmpty else {
            return IncrementalSpeakerClustering.meanCenterAndNormalize(vectors)
        }

        var balancedMean = [Float](repeating: 0, count: dim)
        let denom = Float(activeCentroids.count)
        for c in activeCentroids {
            for i in 0..<dim { balancedMean[i] += c[i] / denom }
        }

        return normalized.map { vec in
            guard vec.count == dim else { return vec }
            var centered = [Float](repeating: 0, count: dim)
            for i in 0..<dim { centered[i] = vec[i] - balancedMean[i] }
            return FastAgglomerativeClusterer.l2Normalize(centered)
        }
    }

    static func adaptiveCenteredAHCThreshold(sampleCount: Int, baseThreshold: Float) -> Float {
        guard sampleCount >= longSessionMinSampleCount, baseThreshold >= 0.84 else {
            return baseThreshold
        }
        return min(baseThreshold, 0.83)
    }

    static func rawConsolidationThreshold(sampleCount: Int, defaultThreshold: Float = 0.30) -> Float {
        guard sampleCount >= longSessionMinSampleCount else { return defaultThreshold }
        return min(defaultThreshold, 0.23)
    }

    /// 抗单点噪声的次要真实参会人保护：当候选簇内部声纹紧凑且与所有主干簇显著分离时豁免吞并
    static func shouldRetainSecondarySpeaker(
        reliableEmbeddings: [[Float]],
        mainSampleEmbeddings: [[Float]]
    ) -> Bool {
        guard reliableEmbeddings.count >= 2,
              !mainSampleEmbeddings.isEmpty,
              let dim = reliableEmbeddings.first?.count, dim > 0 else {
            return false
        }

        var intraDistances: [Float] = []
        for i in 0..<reliableEmbeddings.count {
            for j in (i + 1)..<reliableEmbeddings.count {
                intraDistances.append(FastAgglomerativeClusterer.cosineDistance(reliableEmbeddings[i], reliableEmbeddings[j]))
            }
        }
        guard !intraDistances.isEmpty else { return false }
        intraDistances.sort()
        let intraMedian = intraDistances[intraDistances.count / 2]
        let intraP90 = intraDistances[min(intraDistances.count - 1, intraDistances.count * 90 / 100)]
        guard intraMedian < 0.42, intraP90 < 0.54 else { return false }

        var sumVec = [Float](repeating: 0, count: dim)
        for emb in reliableEmbeddings where emb.count == dim {
            let norm = FastAgglomerativeClusterer.l2Normalize(emb)
            for d in 0..<dim { sumVec[d] += norm[d] }
        }
        let candidateCentroid = FastAgglomerativeClusterer.l2Normalize(sumVec)

        var crossDistances = mainSampleEmbeddings.map {
            FastAgglomerativeClusterer.cosineDistance(candidateCentroid, $0)
        }
        crossDistances.sort()
        let crossP10 = crossDistances[min(crossDistances.count - 1, max(0, crossDistances.count * 10 / 100))]
        let crossP25 = crossDistances[min(crossDistances.count - 1, max(0, crossDistances.count * 25 / 100))]
        return crossP10 >= 0.38 && crossP25 >= 0.44
    }
}
