import Foundation

/// 增量与全局凝聚层次声纹聚类组件（参考 VoxNotes IncrementalSpeakerClustering 深度优化）
/// - 实时阶段：按发言时长加权累积质心（`min(6.0, max(0.3, duration))`）、短句连续性平滑继承与软归入
/// - 收尾阶段：通过 `performGlobalAgglomerativeRefinement` 执行 `vDSP` 硬件加速凝聚层次聚类 + 长会议均衡均值中心化去混响 + 孤立微簇主干吸附
actor IncrementalSpeakerClustering {

    private static let minReliableDuration: Double = 0.9

    private struct Cluster {
        var id: String
        var sum: [Float]
        var centroid: [Float]
        var count: Int

        mutating func absorb(_ otherSum: [Float]) {
            guard sum.count == otherSum.count else { return }
            for i in sum.indices { sum[i] += otherSum[i] }
            centroid = FastAgglomerativeClusterer.l2Normalize(sum)
        }
    }

    private var clusters: [Cluster] = []
    private var embeddingCount = 0
    private var clusterCounter = 0
    private let mergeDistanceThreshold: Float
    private var lastActiveSpeakerId: String? = nil
    private var lastActiveEndTime: Double = -1.0

    var speakerCount: Int { clusters.count }

    init(mergeDistanceThreshold: Float = SettingsManager.shared.incrementalClusteringDistance) {
        self.mergeDistanceThreshold = mergeDistanceThreshold
    }

    private static func durationWeight(_ duration: Double) -> Float {
        Float(duration.isFinite ? min(6.0, max(0.3, duration)) : 1.0)
    }

    private static func weights(count: Int, durations: [Double]?) -> [Float] {
        (0..<count).map { idx in
            guard let durations, durations.indices.contains(idx) else { return 1.0 }
            return durationWeight(durations[idx])
        }
    }

    // MARK: - 向量几何工具 (vDSP 硬件加速)

    static func l2Normalize(_ vector: [Float]) -> [Float] {
        FastAgglomerativeClusterer.l2Normalize(vector)
    }

    static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        FastAgglomerativeClusterer.cosineSimilarity(a, b)
    }

    static func cosineDistance(_ a: [Float], _ b: [Float]) -> Float {
        FastAgglomerativeClusterer.cosineDistance(a, b)
    }

    static func speakerLabel(_ index: Int) -> String {
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        if index < letters.count {
            return "Speaker_\(letters[index])"
        }
        return "Speaker_\(index)"
    }

    // MARK: - 实时增量加入

    func addEmbedding(
        _ embedding: [Float],
        duration: Double = 1.6,
        startTime: Double? = nil,
        endTime: Double? = nil
    ) -> String {
        guard !embedding.isEmpty, embedding.allSatisfy(\.isFinite), embedding.contains(where: { $0 != 0 }),
              clusters.first.map({ $0.centroid.count == embedding.count }) ?? true else { return "?" }

        embeddingCount += 1
        let normalized = Self.l2Normalize(embedding)
        let weighted = normalized.map { $0 * Self.durationWeight(duration) }

        var bestDist: Float = 2.0
        var bestIndex: Int = -1
        for (i, cluster) in clusters.enumerated() {
            let dist = Self.cosineDistance(normalized, cluster.centroid)
            if dist < bestDist {
                bestDist = dist
                bestIndex = i
            }
        }

        if bestDist < mergeDistanceThreshold, bestIndex >= 0 {
            let clusterId = clusters[bestIndex].id
            clusters[bestIndex].count += 1
            if bestDist < mergeDistanceThreshold * 0.85 && duration >= Self.minReliableDuration {
                clusters[bestIndex].absorb(weighted)
            }
            lastActiveSpeakerId = clusterId
            if let e = endTime { lastActiveEndTime = e }
            return clusterId
        }

        // 1. 连续发言平滑继承
        if duration < 1.2,
           let lastSpeaker = lastActiveSpeakerId,
           let start = startTime,
           lastActiveEndTime > 0,
           (start - lastActiveEndTime) <= 1.2,
           (start - lastActiveEndTime) >= -0.2,
           let lastCluster = clusters.first(where: { $0.id == lastSpeaker }) {
            let distToLast = Self.cosineDistance(normalized, lastCluster.centroid)
            if distToLast < mergeDistanceThreshold * 1.25 {
                if let e = endTime { lastActiveEndTime = max(lastActiveEndTime, e) }
                return lastSpeaker
            }
        }

        // 2. 短切片软归入
        if duration < Self.minReliableDuration {
            if bestIndex >= 0 && bestDist < mergeDistanceThreshold * 1.15 {
                let fallbackId = clusters[bestIndex].id
                lastActiveSpeakerId = fallbackId
                if let e = endTime { lastActiveEndTime = e }
                return fallbackId
            }
            return lastActiveSpeakerId ?? "?"
        }

        // 3. 确认为新说话人
        let label = Self.speakerLabel(clusterCounter)
        clusterCounter += 1
        clusters.append(Cluster(id: label, sum: weighted, centroid: normalized, count: 1))
        lastActiveSpeakerId = label
        if let e = endTime { lastActiveEndTime = e }
        return label
    }

    /// 兼容旧版批量聚类接口
    func clusterAll(_ embeddings: [String: [Float]]) -> [String: String] {
        reset()
        var labels: [String: String] = [:]
        for (key, emb) in embeddings {
            labels[key] = addEmbedding(emb)
        }
        return labels
    }

    /// 增量周期性质心合并
    func mergeSimilarClusters(threshold: Float? = nil) -> [String: String] {
        let effectiveThreshold = threshold ?? SettingsManager.shared.clusterMergeDistance
        guard clusters.count > 1 else { return [:] }

        let sorted = clusters.sorted { $0.count > $1.count }
        var remap: [String: String] = [:]
        var used = Set<Int>()
        var merged: [Cluster] = []

        for i in 0..<sorted.count where !used.contains(i) {
            var current = sorted[i]
            used.insert(i)
            for j in (i + 1)..<sorted.count where !used.contains(j) {
                let dist = Self.cosineDistance(current.centroid, sorted[j].centroid)
                if dist < effectiveThreshold {
                    current.absorb(sorted[j].sum)
                    current.count += sorted[j].count
                    used.insert(j)
                    remap[sorted[j].id] = current.id
                }
            }
            merged.append(current)
        }

        clusters = merged.enumerated().map { (idx, c) in
            Cluster(id: Self.speakerLabel(idx), sum: c.sum, centroid: c.centroid, count: c.count)
        }

        var finalRemap: [String: String] = [:]
        let newLabels = clusters.map(\.id)
        for i in 0..<merged.count {
            let oldId = merged[i].id
            let newId = newLabels[i]
            if oldId != newId {
                finalRemap[oldId] = newId
            }
            for (from, to) in remap where to == oldId {
                finalRemap[from] = newId
            }
        }
        if let last = lastActiveSpeakerId {
            lastActiveSpeakerId = finalRemap[last] ?? last
        }
        clusterCounter = merged.count
        return finalRemap
    }

    func reset() {
        clusters = []
        clusterCounter = 0
        embeddingCount = 0
        lastActiveSpeakerId = nil
        lastActiveEndTime = -1.0
    }

    // MARK: - 全局凝聚层次重聚类 (VoxNotes 核心优化)

    static func performGlobalAgglomerativeRefinement(
        embeddings allEmbeddings: [[Float]],
        durations allDurations: [Double]? = nil,
        distanceThreshold: Float = 0.88,
        mergeDistance: Float = 0.45,
        adaptiveJumpDelta: Float? = 0.20,
        enableMicroPruning: Bool = true,
        useMeanCentering: Bool = true
    ) -> (labels: [String], centroids: [String: [Float]]) {
        guard !allEmbeddings.isEmpty else { return ([], [:]) }
        let short = allEmbeddings.indices.filter { i in
            guard let allDurations, allDurations.indices.contains(i) else { return false }
            return allDurations[i] < minReliableDuration
        }
        // 短片段的镜像补齐不会增加真实语音。只有另一条相近的短声纹能佐证时才参与建簇。
        let corroborationDistance = LongSessionClusteringPolicy.rawConsolidationThreshold(sampleCount: allEmbeddings.count)
            * (mergeDistance / 0.45)
        let isolated = Set(short.filter { i in
            !short.contains { j in i != j && cosineDistance(allEmbeddings[i], allEmbeddings[j]) < corroborationDistance }
        })
        let evidence = allEmbeddings.indices.filter { !isolated.contains($0) }
        guard !evidence.isEmpty else { return (Array(repeating: "?", count: allEmbeddings.count), [:]) }
        let embeddings = isolated.isEmpty ? allEmbeddings : evidence.map { allEmbeddings[$0] }
        let durations = isolated.isEmpty ? allDurations : allDurations.map { values in
            evidence.map { values.indices.contains($0) ? values[$0] : 1.0 }
        }

        func restoreShortTurns(_ labels: [String], centroids: [String: [Float]]) -> (labels: [String], centroids: [String: [Float]]) {
            guard !isolated.isEmpty else { return (labels, centroids) }
            var result = Array(repeating: "?", count: allEmbeddings.count)
            for (index, label) in zip(evidence, labels) { result[index] = label }
            let assignmentDistance = min(0.46, mergeDistance * 1.15)
            let speakers = centroids.sorted { $0.key < $1.key }
            for index in isolated {
                var closestDistance = assignmentDistance
                for (label, centroid) in speakers {
                    let distance = cosineDistance(allEmbeddings[index], centroid)
                    if distance < closestDistance {
                        closestDistance = distance
                        result[index] = label
                    }
                }
            }
            return (result, centroids)
        }

        let weights = Self.weights(count: embeddings.count, durations: durations)
        let rawMergeDistance = LongSessionClusteringPolicy.rawConsolidationThreshold(sampleCount: embeddings.count)
            * (mergeDistance / 0.45)
        if useMeanCentering && isSingleSpeaker(embeddings, durations: durations, maxDistance: rawMergeDistance) {
            let indices = Array(repeating: 0, count: embeddings.count)
            let raw = consolidateAndBuildRawCentroids(
                rawEmbeddings: embeddings,
                labels: indices,
                weights: weights,
                mergeSameSpeakerThreshold: nil
            )
            let label = speakerLabel(0)
            return restoreShortTurns(Array(repeating: label, count: embeddings.count),
                                     centroids: raw.centroids.first.map { [label: $0] } ?? [:])
        }

        let workEmbeddings = useMeanCentering
            ? LongSessionClusteringPolicy.balancedMeanCenterAndNormalize(embeddings)
            : embeddings
        // 中心化后距离变大。以默认合并距离 0.45 为基准，保留长短会议各自的校准值。
        let adjustment = mergeDistance - 0.45
        let centeredThreshold = LongSessionClusteringPolicy.adaptiveCenteredAHCThreshold(
            sampleCount: embeddings.count,
            baseThreshold: distanceThreshold
        )
        let effectiveDistanceThreshold = useMeanCentering
            ? max(0, min(1, centeredThreshold + adjustment))
            : distanceThreshold

        // 相近发言聚合后，若下一次合并的距离突然增大，先保留候选人，
        // 再用原始声纹判断是否属于同一人。
        var (numericLabels, clusterCentroids) = FastAgglomerativeClusterer.performAgglomerativeClustering(
            embeddings: workEmbeddings,
            weights: weights,
            distanceThreshold: effectiveDistanceThreshold,
            adaptiveJumpDelta: adaptiveJumpDelta
        )

        if enableMicroPruning && clusterCentroids.count > 2 {
            let (prunedLabels, prunedCentroids) = pruneAndReabsorbMicroClusters(
                embeddings: workEmbeddings,
                rawEmbeddings: embeddings,
                labels: numericLabels,
                durations: durations,
                minCount: 2,
                minDuration: 5.0,
                mergeDistance: rawMergeDistance
            )
            numericLabels = prunedLabels
            clusterCentroids = prunedCentroids
        }

        let rawMergeThreshold: Float? = (useMeanCentering && clusterCentroids.count > 1) ? rawMergeDistance : nil
        let (consolidatedLabels, rawCentroids) = consolidateAndBuildRawCentroids(
            rawEmbeddings: embeddings,
            centeredEmbeddings: useMeanCentering ? workEmbeddings : nil,
            labels: numericLabels,
            weights: weights,
            mergeSameSpeakerThreshold: rawMergeThreshold
        )

        let stringLabels = consolidatedLabels.map { speakerLabel($0) }
        var centroidsMap: [String: [Float]] = [:]
        for (idx, centroid) in rawCentroids.enumerated() {
            centroidsMap[speakerLabel(idx)] = centroid
        }
        return restoreShortTurns(stringLabels, centroids: centroidsMap)
    }

    static func meanCenterAndNormalize(_ vectors: [[Float]]) -> [[Float]] {
        guard !vectors.isEmpty, let dim = vectors.first?.count, dim > 0 else { return vectors }
        let normalized = vectors.map(l2Normalize)
        let validVecs = normalized.filter { $0.count == dim }
        let count = Float(validVecs.count)
        var mean = [Float](repeating: 0, count: dim)
        for vec in validVecs {
            for i in 0..<dim { mean[i] += vec[i] }
        }
        for i in 0..<dim { mean[i] /= count }

        return normalized.map { vec in
            guard vec.count == dim else { return vec }
            var centered = [Float](repeating: 0, count: dim)
            for i in 0..<dim { centered[i] = vec[i] - mean[i] }
            return l2Normalize(centered)
        }
    }

    private static func isSingleSpeaker(_ embeddings: [[Float]], durations: [Double]?, maxDistance: Float = 0.46) -> Bool {
        guard let dimension = embeddings.first?.count, dimension > 0,
              embeddings.allSatisfy({ $0.count == dimension }) else { return false }
        let reliable = embeddings.indices.filter { i in
            guard let durations, durations.indices.contains(i) else { return true }
            return durations[i] >= minReliableDuration
        }
        guard reliable.count >= 2 else { return false }
        var close = 0
        var pairs = 0
        var pairDistances: [Float] = []
        for (offset, i) in reliable.enumerated() {
            for j in reliable.dropFirst(offset + 1) {
                let distance = cosineDistance(embeddings[i], embeddings[j])
                guard distance < maxDistance else { return false }
                if distance < 0.38 { close += 1 }
                pairs += 1
                pairDistances.append(distance)
            }
        }
        guard close >= Int(ceil(0.9 * Double(pairs))) else { return false }
        // 双峰混响防护：若高分位距离显著大于低分位簇内距离（存在两个共模混响耦合的紧凑子簇），不可误判为单人
        if pairDistances.count >= 6 {
            pairDistances.sort()
            let p25 = pairDistances[pairDistances.count / 4]
            let p90 = pairDistances[min(pairDistances.count - 1, pairDistances.count * 90 / 100)]
            if p90 >= 0.14 && p90 > max(0.025, p25) * 2.4 {
                return false
            }
        }
        let reliableSet = Set(reliable)
        return embeddings.indices.filter { !reliableSet.contains($0) }.allSatisfy { i in
            reliable.contains { cosineDistance(embeddings[i], embeddings[$0]) < 0.46 }
        }
    }

    private static func consolidateAndBuildRawCentroids(
        rawEmbeddings: [[Float]],
        centeredEmbeddings: [[Float]]? = nil,
        labels: [Int],
        weights: [Float],
        mergeSameSpeakerThreshold: Float?
    ) -> (labels: [Int], centroids: [[Float]]) {
        guard let dim = rawEmbeddings.first?.count, dim > 0 else { return (labels, []) }
        var workingLabels = labels

        func computeCentroids(_ currentLabels: [Int], source: [[Float]]) -> (ids: [Int], centroids: [[Float]], intraSpreads: [Float]) {
            let ids = Array(Set(currentLabels)).sorted()
            var cents: [[Float]] = []
            var spreads: [Float] = []
            for id in ids {
                var sum = [Float](repeating: 0, count: dim)
                var memberVecs: [[Float]] = []
                for (i, l) in currentLabels.enumerated() where l == id {
                    let v = l2Normalize(source[i])
                    guard v.count == dim else { continue }
                    memberVecs.append(v)
                    for d in 0..<dim { sum[d] += weights[i] * v[d] }
                }
                let cent = l2Normalize(sum)
                cents.append(cent)
                if memberVecs.isEmpty {
                    spreads.append(0)
                } else {
                    let avgSpread = memberVecs.reduce(Float(0)) { $0 + cosineDistance($1, cent) } / Float(memberVecs.count)
                    spreads.append(avgSpread)
                }
            }
            return (ids, cents, spreads)
        }

        if let threshold = mergeSameSpeakerThreshold {
            while true {
                let state = computeCentroids(workingLabels, source: rawEmbeddings)
                guard state.ids.count > 1 else { break }
                let centeredState = centeredEmbeddings.map { computeCentroids(workingLabels, source: $0) }
                var bestPair: (Int, Int)?
                var bestDist: Float = threshold
                for i in 0..<state.ids.count {
                    for j in (i + 1)..<state.ids.count {
                        let d = cosineDistance(state.centroids[i], state.centroids[j])
                        if let cState = centeredState, i < cState.centroids.count, j < cState.centroids.count {
                            let centeredDist = cosineDistance(cState.centroids[i], cState.centroids[j])
                            let maxIntra = max(state.intraSpreads[i], state.intraSpreads[j], 0.02)
                            if centeredDist >= 1.15 && d >= 0.14 && d > maxIntra * 2.5 {
                                continue
                            }
                        }
                        if d < bestDist {
                            bestDist = d
                            bestPair = (state.ids[i], state.ids[j])
                        }
                    }
                }
                guard let (keepId, mergeId) = bestPair else { break }
                for idx in workingLabels.indices where workingLabels[idx] == mergeId {
                    workingLabels[idx] = keepId
                }
            }
        }

        let finalState = computeCentroids(workingLabels, source: rawEmbeddings)
        var idToCompact: [Int: Int] = [:]
        for (newIdx, oldId) in finalState.ids.enumerated() {
            idToCompact[oldId] = newIdx
        }
        let compactLabels = workingLabels.map { idToCompact[$0] ?? 0 }
        return (compactLabels, finalState.centroids)
    }

    static func pruneAndReabsorbMicroClusters(
        embeddings: [[Float]],
        rawEmbeddings: [[Float]]? = nil,
        labels: [Int],
        durations: [Double]? = nil,
        minCount: Int = 2,
        minDuration: Double = 5.0,
        mergeDistance: Float = 0.45
    ) -> (labels: [Int], centroids: [[Float]]) {
        let n = labels.count
        guard n > 1 else {
            return (labels, embeddings.isEmpty ? [] : [embeddings[0]])
        }

        let weights = Self.weights(count: n, durations: durations)
        let uniqueLabels = Array(Set(labels)).sorted()
        guard uniqueLabels.count > 1 else {
            var sum = [Float](repeating: 0, count: embeddings[0].count)
            for i in labels.indices {
                for d in sum.indices { sum[d] += weights[i] * embeddings[i][d] }
            }
            return (labels, [l2Normalize(sum)])
        }

        var counts: [Int: Int] = [:]
        var durMap: [Int: Double] = [:]
        for (i, l) in labels.enumerated() {
            counts[l, default: 0] += 1
            let d = (durations != nil && i < durations!.count) ? durations![i] : 1.0
            durMap[l, default: 0] += d
        }

        let totalSpeech = durMap.values.reduce(0, +)
        let effectiveMinDuration = LongSessionClusteringPolicy.effectiveDominantMinDuration(
            totalSpeech: totalSpeech,
            baseMinDuration: minDuration
        )

        var dominantLabels = uniqueLabels.filter { l in
            counts[l, default: 0] >= minCount && durMap[l, default: 0] >= effectiveMinDuration
        }
        if dominantLabels.count < 2 && uniqueLabels.count >= 2 {
            let sortedByCount = uniqueLabels.sorted {
                let c1 = counts[$0, default: 0]
                let c2 = counts[$1, default: 0]
                if c1 != c2 { return c1 > c2 }
                return durMap[$0, default: 0] > durMap[$1, default: 0]
            }
            dominantLabels = Array(sortedByCount.prefix(max(2, sortedByCount.count / 2)))
        }

        let evidence = rawEmbeddings ?? embeddings
        let mainSamples = labels.indices.filter { dominantLabels.contains(labels[$0]) }
        // 单次长发言也可能是独立参会人。只在有足够时长且原始声纹与各主讲人
        // 都明显分离时保留，避免把短噪声或同一人的波动识别成新说话人。
        let mainCentroids = dominantLabels.map { label in
            var sum = [Float](repeating: 0, count: evidence[0].count)
            for idx in mainSamples where labels[idx] == label {
                let vector = l2Normalize(evidence[idx])
                for d in vector.indices { sum[d] += weights[idx] * vector[d] }
            }
            return l2Normalize(sum)
        }
        for label in uniqueLabels where !dominantLabels.contains(label) {
            let members = labels.indices.filter { labels[$0] == label }
            let reliable = members.filter { i in
                guard let durations, durations.indices.contains(i) else { return true }
                return durations[i] >= minReliableDuration
            }
            let reliableVecs = reliable.map { evidence[$0] }
            let reliableDuration = reliable.reduce(0.0) { sum, idx in
                guard let durations, durations.indices.contains(idx) else { return sum }
                return sum + durations[idx]
            }
            if reliableDuration >= minDuration,
               reliableVecs.allSatisfy({ vector in
                   mainCentroids.allSatisfy { cosineDistance(vector, $0) >= mergeDistance }
               }) {
                dominantLabels.append(label)
                continue
            }
            if reliable.isEmpty && members.count >= minCount &&
                LongSessionClusteringPolicy.shouldRetainSecondarySpeaker(
                    reliableEmbeddings: members.map { evidence[$0] },
                    mainSampleEmbeddings: mainSamples.map { evidence[$0] }
                ) {
                dominantLabels.append(label)
                continue
            }
            guard reliable.count >= minCount else { continue }
            let strictSeparated = isSingleSpeaker(reliableVecs, durations: nil)
                && reliable.allSatisfy({ idx in mainSamples.allSatisfy { cosineDistance(evidence[idx], evidence[$0]) >= 0.46 } })
            let robustSeparated = LongSessionClusteringPolicy.shouldRetainSecondarySpeaker(
                reliableEmbeddings: reliableVecs,
                mainSampleEmbeddings: mainSamples.map { evidence[$0] }
            )
            if strictSeparated || robustSeparated {
                dominantLabels.append(label)
            }
        }

        let microLabels = Set(uniqueLabels.filter { !dominantLabels.contains($0) })
        let dim = embeddings[0].count
        guard !microLabels.isEmpty else {
            var remapped = [Int](repeating: 0, count: n)
            var centroids: [[Float]] = []
            for (newIdx, oldL) in dominantLabels.enumerated() {
                var sumVec = [Float](repeating: 0, count: dim)
                for idx in 0..<n where labels[idx] == oldL {
                    remapped[idx] = newIdx
                    for d in 0..<dim { sumVec[d] += weights[idx] * embeddings[idx][d] }
                }
                centroids.append(l2Normalize(sumVec))
            }
            return (remapped, centroids)
        }

        var domCentroids: [Int: [Float]] = [:]
        for domL in dominantLabels {
            var sumVec = [Float](repeating: 0, count: dim)
            for idx in 0..<n where labels[idx] == domL {
                for d in 0..<dim { sumVec[d] += weights[idx] * embeddings[idx][d] }
            }
            domCentroids[domL] = l2Normalize(sumVec)
        }

        var remapped = labels
        for idx in 0..<n where microLabels.contains(labels[idx]) {
            let emb = embeddings[idx]
            var bestDom = dominantLabels[0]
            var bestSim: Float = -2.0
            for domL in dominantLabels {
                if let c = domCentroids[domL] {
                    let sim = cosineSimilarity(emb, c)
                    if sim > bestSim {
                        bestSim = sim
                        bestDom = domL
                    }
                }
            }
            remapped[idx] = bestDom
        }

        var finalLabels = [Int](repeating: 0, count: n)
        var finalCentroids: [[Float]] = []
        for (newIdx, oldL) in dominantLabels.enumerated() {
            var sumVec = [Float](repeating: 0, count: dim)
            for idx in 0..<n where remapped[idx] == oldL {
                finalLabels[idx] = newIdx
                for d in 0..<dim { sumVec[d] += weights[idx] * embeddings[idx][d] }
            }
            finalCentroids.append(l2Normalize(sumVec))
        }
        return (finalLabels, finalCentroids)
    }

}
