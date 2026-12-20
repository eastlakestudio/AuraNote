import Accelerate
import Foundation

/// 基于 Apple `Accelerate (vDSP)` 硬件矩阵加速与上三角最近邻缓存的凝聚层次聚类器（参考 VoxNotes 移植）
/// - 将一小时以上长会议（上千条 512 维声纹）的全量两两余弦距离矩阵与 Average Linkage 聚类耗时压缩至毫秒级。
enum FastAgglomerativeClusterer {

    static func l2Normalize(_ vector: [Float]) -> [Float] {
        let count = vector.count
        guard count > 0 else { return vector }
        var sumSq: Float = 0
        vector.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                vDSP_svesq(base, 1, &sumSq, vDSP_Length(count))
            }
        }
        guard sumSq > 1e-12 else { return vector }
        var norm = sqrt(sumSq)
        var result = [Float](repeating: 0, count: count)
        vector.withUnsafeBufferPointer { src in
            result.withUnsafeMutableBufferPointer { dst in
                if let sBase = src.baseAddress, let dBase = dst.baseAddress {
                    vDSP_vsdiv(sBase, 1, &norm, dBase, 1, vDSP_Length(count))
                }
            }
        }
        return result
    }

    static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        let count = a.count
        guard count == b.count, count > 0 else { return 0 }
        var dot: Float = 0
        var magA: Float = 0
        var magB: Float = 0
        let len = vDSP_Length(count)
        a.withUnsafeBufferPointer { aPtr in
            b.withUnsafeBufferPointer { bPtr in
                if let aBase = aPtr.baseAddress, let bBase = bPtr.baseAddress {
                    vDSP_dotpr(aBase, 1, bBase, 1, &dot, len)
                    vDSP_svesq(aBase, 1, &magA, len)
                    vDSP_svesq(bBase, 1, &magB, len)
                }
            }
        }
        let denom = sqrt(magA) * sqrt(magB)
        guard denom > 1e-12 else { return 0 }
        return max(-1.0, min(1.0, dot / denom))
    }

    static func cosineDistance(_ a: [Float], _ b: [Float]) -> Float {
        max(0, min(2, 1.0 - cosineSimilarity(a, b)))
    }

    static func performAgglomerativeClustering(
        embeddings: [[Float]],
        weights: [Float],
        distanceThreshold: Float = 0.88,
        adaptiveJumpDelta: Float? = nil
    ) -> (labels: [Int], centroids: [[Float]]) {
        let n = embeddings.count
        guard n > 0 else { return ([], []) }
        guard n > 1 else { return ([0], [l2Normalize(embeddings[0])]) }
        let dim = embeddings[0].count
        guard dim > 0 else { return (Array(0..<n), embeddings) }

        var cDist = buildPairwiseCosineDistanceMatrix(embeddings: embeddings, n: n, dim: dim)
        var clusterWeights = weights.count == n ? weights : [Float](repeating: 1.0, count: n)
        var clusters = (0..<n).map { [$0] }

        var activeIds = Array(0..<n)
        var bestUpperPartner = [Int](repeating: -1, count: n)
        var bestUpperDist = [Float](repeating: .infinity, count: n)

        func recomputeUpperNearest(for c1: Int, startIdxInActive: Int, cDistBuf: UnsafeBufferPointer<Float>) {
            var localMin: Float = .infinity
            var localPartner: Int = -1
            let rowOffset = c1 * n
            let activeCount = activeIds.count
            var j = startIdxInActive
            while j < activeCount {
                let c2 = activeIds[j]
                let d = cDistBuf[rowOffset + c2]
                if d < localMin {
                    localMin = d
                    localPartner = c2
                }
                j += 1
            }
            bestUpperDist[c1] = localMin
            bestUpperPartner[c1] = localPartner
        }

        cDist.withUnsafeMutableBufferPointer { distBuf in
            let roBuf = UnsafeBufferPointer(distBuf)
            for idx in 0..<activeIds.count {
                recomputeUpperNearest(for: activeIds[idx], startIdxInActive: idx + 1, cDistBuf: roBuf)
            }

            var prevD: Float = 0.0
            // 首轮尚无上一次合并距离可比，阶跃判定只在至少合并过一次之后生效
            var hasMerged = false
            while activeIds.count > 1 {
                var minD: Float = .infinity
                var bestC1: Int = -1
                var bestC2: Int = -1
                var bestC1Pos: Int = -1

                let activeCount = activeIds.count
                var pos = 0
                while pos < activeCount - 1 {
                    let c1 = activeIds[pos]
                    let d = bestUpperDist[c1]
                    if d < minD {
                        minD = d
                        bestC1 = c1
                        bestC2 = bestUpperPartner[c1]
                        bestC1Pos = pos
                    }
                    pos += 1
                }

                guard bestC1 >= 0, bestC2 > bestC1 else { break }

                // 只在接近当前合并上限时检查距离突增，避免固定门槛抵消用户选择的分离策略。
                if hasMerged, let delta = adaptiveJumpDelta, minD >= distanceThreshold * 0.85, (minD - prevD) >= delta {
                    break
                }
                if minD > distanceThreshold {
                    break
                }

                prevD = minD
                hasMerged = true
                clusters[bestC1].append(contentsOf: clusters[bestC2])
                clusters[bestC2].removeAll()

                if let removeIdx = activeIds.firstIndex(of: bestC2) {
                    activeIds.remove(at: removeIdx)
                }

                let len1 = clusterWeights[bestC1]
                let len2 = clusterWeights[bestC2]
                let totalLen = max(1e-6, len1 + len2)
                clusterWeights[bestC1] = totalLen

                let row1 = bestC1 * n
                let row2 = bestC2 * n
                for c3 in activeIds where c3 != bestC1 {
                    let newD = (len1 * distBuf[row1 + c3] + len2 * distBuf[row2 + c3]) / totalLen
                    distBuf[row1 + c3] = newD
                    distBuf[c3 * n + bestC1] = newD
                }

                let refreshedRO = UnsafeBufferPointer(distBuf)
                recomputeUpperNearest(for: bestC1, startIdxInActive: bestC1Pos + 1, cDistBuf: refreshedRO)

                var k = 0
                while k < bestC1Pos {
                    let c = activeIds[k]
                    let partner = bestUpperPartner[c]
                    if partner == bestC1 || partner == bestC2 {
                        recomputeUpperNearest(for: c, startIdxInActive: k + 1, cDistBuf: refreshedRO)
                    } else {
                        let dToC1 = distBuf[c * n + bestC1]
                        if dToC1 < bestUpperDist[c] || (dToC1 == bestUpperDist[c] && bestC1 < partner) {
                            bestUpperDist[c] = dToC1
                            bestUpperPartner[c] = bestC1
                        }
                    }
                    k += 1
                }

                var m = bestC1Pos + 1
                while m < activeIds.count {
                    let c = activeIds[m]
                    if c >= bestC2 { break }
                    if bestUpperPartner[c] == bestC2 {
                        recomputeUpperNearest(for: c, startIdxInActive: m + 1, cDistBuf: refreshedRO)
                    }
                    m += 1
                }
            }
        }

        var labels = [Int](repeating: 0, count: n)
        var centroids: [[Float]] = []
        centroids.reserveCapacity(activeIds.count)

        let vDim = vDSP_Length(dim)
        for (newLabel, cId) in activeIds.enumerated() {
            let memberIndices = clusters[cId]
            var sumVec = [Float](repeating: 0, count: dim)
            sumVec.withUnsafeMutableBufferPointer { sumPtr in
                guard let sumBase = sumPtr.baseAddress else { return }
                for idx in memberIndices {
                    labels[idx] = newLabel
                    var w = clusterWeights.count == n ? weights[idx] : 1.0
                    let vec = embeddings[idx]
                    guard vec.count == dim else { continue }
                    vec.withUnsafeBufferPointer { vecPtr in
                        if let vecBase = vecPtr.baseAddress {
                            vDSP_vsma(vecBase, 1, &w, sumBase, 1, sumBase, 1, vDim)
                        }
                    }
                }
            }
            centroids.append(l2Normalize(sumVec))
        }
        return (labels, centroids)
    }

    private static func buildPairwiseCosineDistanceMatrix(
        embeddings: [[Float]],
        n: Int,
        dim: Int
    ) -> [Float] {
        var normFlat = [Float](repeating: 0, count: n * dim)
        var validMask = [Bool](repeating: false, count: n)
        let vDim = vDSP_Length(dim)

        normFlat.withUnsafeMutableBufferPointer { flatPtr in
            guard let flatBase = flatPtr.baseAddress else { return }
            for i in 0..<n {
                let vec = embeddings[i]
                guard vec.count == dim else { continue }
                var sumSq: Float = 0
                vec.withUnsafeBufferPointer { srcPtr in
                    if let srcBase = srcPtr.baseAddress {
                        vDSP_svesq(srcBase, 1, &sumSq, vDim)
                        if sumSq > 1e-12 {
                            var norm = sqrt(sumSq)
                            vDSP_vsdiv(srcBase, 1, &norm, flatBase + i * dim, 1, vDim)
                            validMask[i] = true
                        }
                    }
                }
            }
        }

        var transposed = [Float](repeating: 0, count: dim * n)
        vDSP_mtrans(normFlat, 1, &transposed, 1, vDSP_Length(dim), vDSP_Length(n))

        var simMatrix = [Float](repeating: 0, count: n * n)
        vDSP_mmul(normFlat, 1, transposed, 1, &simMatrix, 1, vDSP_Length(n), vDSP_Length(n), vDSP_Length(dim))

        var distMatrix = [Float](repeating: 1.0, count: n * n)
        distMatrix.withUnsafeMutableBufferPointer { dstPtr in
            simMatrix.withUnsafeBufferPointer { simPtr in
                guard let dst = dstPtr.baseAddress, let sim = simPtr.baseAddress else { return }
                for i in 0..<n {
                    dst[i * n + i] = 0
                    guard validMask[i] else { continue }
                    let row = i * n
                    var j = i + 1
                    while j < n {
                        let d: Float = validMask[j] ? max(0, min(2, 1.0 - max(-1.0, min(1.0, sim[row + j])))) : 1.0
                        dst[row + j] = d
                        dst[j * n + i] = d
                        j += 1
                    }
                }
            }
        }
        return distMatrix
    }
}
