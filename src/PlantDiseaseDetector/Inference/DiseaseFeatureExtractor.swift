import Foundation

// MARK: - 0507病斑指标计算（与 病斑指标计算_三部分叶片_新.py 对齐）

/// 三段叶片上某一病害类别的聚合特征
struct DiseaseSeverityFeatures {
    let diseaseRatioTotal: Double      // Σ病斑像素 / Σ叶片像素
    let spotDensity: Double?           // 三段非nil均值，全nil时为nil
    let fractalDimension: Double       // 三段均值
    let spotCountTotal: Int            // 三段相加（用于"未检出"判定）
    let spotAreaTotal: Int             // 三段相加
    let leafAreaTotal: Int

    /// 对应 Python: spot_count==0 || total_spot_area==0 跳过预测
    var hasAnyDisease: Bool { spotCountTotal > 0 && spotAreaTotal > 0 }
}

/// 给定 N 段「叶片mask」与「该类病斑二值mask」，输出 0507 方案的 3 个特征。
final class DiseaseFeatureExtractor {

    /// - Parameters:
    ///   - diseaseSegMasks: 每段的病斑二值mask（值 0 或 ≥1 视为命中）
    ///   - leafSegMasks: 每段的叶片二值mask（同上）
    ///   - width/height: 每段mask的尺寸（与 ModelManager 一致，256×256）
    func compute(
        diseaseSegMasks: [[UInt8]],
        leafSegMasks: [[UInt8]],
        width: Int,
        height: Int
    ) -> DiseaseSeverityFeatures {
        precondition(diseaseSegMasks.count == leafSegMasks.count, "段数不一致")

        var leafAreaTotal = 0
        var spotAreaTotal = 0
        var spotCountTotal = 0
        var spotDensities: [Double] = []
        var fractalDims: [Double] = []

        for (diseaseMask, leafMask) in zip(diseaseSegMasks, leafSegMasks) {
            let leafArea = leafMask.reduce(0) { $0 + ($1 > 0 ? 1 : 0) }
            let spotArea = diseaseMask.reduce(0) { $0 + ($1 > 0 ? 1 : 0) }
            leafAreaTotal += leafArea
            spotAreaTotal += spotArea

            // 连通块（8连通），与 skimage.measure.label 默认行为一致
            let blobs = connectedComponents(
                mask: diseaseMask, width: width, height: height
            )
            spotCountTotal += blobs.count

            if let d = spotDensity(blobs: blobs) {
                spotDensities.append(d)
            }
            fractalDims.append(
                fractalDimension(mask: diseaseMask, width: width, height: height, area: spotArea)
            )
        }

        let ratio = leafAreaTotal > 0 ? Double(spotAreaTotal) / Double(leafAreaTotal) : 0.0
        let avgDensity: Double? = spotDensities.isEmpty
            ? nil
            : spotDensities.reduce(0, +) / Double(spotDensities.count)
        let avgFractal: Double = fractalDims.isEmpty
            ? 0.0
            : fractalDims.reduce(0, +) / Double(fractalDims.count)

        return DiseaseSeverityFeatures(
            diseaseRatioTotal: ratio,
            spotDensity: avgDensity,
            fractalDimension: avgFractal,
            spotCountTotal: spotCountTotal,
            spotAreaTotal: spotAreaTotal,
            leafAreaTotal: leafAreaTotal
        )
    }

    // MARK: - 连通区域（8连通，BFS）

    /// 返回每个连通块的质心 (x, y) 和面积
    private struct Blob { let cx: Double; let cy: Double; let area: Int }

    private func connectedComponents(
        mask: [UInt8], width: Int, height: Int
    ) -> [Blob] {
        let n = width * height
        var visited = [Bool](repeating: false, count: n)
        var blobs: [Blob] = []
        var queue = [Int]()
        queue.reserveCapacity(256)

        for startIdx in 0..<n {
            guard mask[startIdx] > 0, !visited[startIdx] else { continue }
            visited[startIdx] = true
            queue.removeAll(keepingCapacity: true)
            queue.append(startIdx)
            var head = 0
            var sumX = 0, sumY = 0, area = 0

            while head < queue.count {
                let i = queue[head]; head += 1
                let x = i % width, y = i / width
                sumX += x; sumY += y; area += 1

                // 8 邻居
                let xMin = max(0, x - 1), xMax = min(width - 1, x + 1)
                let yMin = max(0, y - 1), yMax = min(height - 1, y + 1)
                for ny in yMin...yMax {
                    for nx in xMin...xMax where !(nx == x && ny == y) {
                        let ni = ny * width + nx
                        if mask[ni] > 0, !visited[ni] {
                            visited[ni] = true
                            queue.append(ni)
                        }
                    }
                }
            }

            blobs.append(Blob(
                cx: Double(sumX) / Double(area),
                cy: Double(sumY) / Double(area),
                area: area
            ))
        }
        return blobs
    }

    // MARK: - 斑块密度

    /// 对齐 Python: N<5 → None；avg_distance==0 → 0；否则 ln(1+N)/d̄
    private func spotDensity(blobs: [Blob]) -> Double? {
        let n = blobs.count
        guard n >= 5 else { return nil }

        // 每个质心到最近邻质心的距离的均值
        var nearestSum = 0.0
        for i in 0..<n {
            var best = Double.infinity
            for j in 0..<n where i != j {
                let dx = blobs[i].cx - blobs[j].cx
                let dy = blobs[i].cy - blobs[j].cy
                let d = (dx * dx + dy * dy).squareRoot()
                if d < best { best = d }
            }
            nearestSum += best
        }
        let avgDistance = nearestSum / Double(n)
        if avgDistance == 0 { return 0.0 }
        return log(1.0 + Double(n)) * (1.0 / avgDistance)
    }

    // MARK: - 分形维度（盒计数法）

    /// 对齐 Python: area<100→0；scales=np.geomspace(2,min(H,W)//4,10,dtype=int)
    private func fractalDimension(
        mask: [UInt8], width: Int, height: Int, area: Int
    ) -> Double {
        if area < 100 { return 0.0 }
        let minScale = 2
        let maxScale = min(width, height) / 4
        if maxScale < minScale { return 0.0 }

        // np.geomspace(2, maxScale, num=10).astype(int)
        // 保留重复值，与 Python 一致
        var scales = [Int]()
        scales.reserveCapacity(10)
        let logMin = log(Double(minScale))
        let logMax = log(Double(maxScale))
        for k in 0..<10 {
            let t = Double(k) / 9.0
            let v = exp(logMin + (logMax - logMin) * t)
            scales.append(Int(v))   // np.astype(int) 截断
        }

        var counts = [Int]()
        counts.reserveCapacity(scales.count)
        for scale in scales {
            var c = 0
            var i = 0
            while i < height {
                var j = 0
                while j < width {
                    let yEnd = min(i + scale, height)
                    let xEnd = min(j + scale, width)
                    var hit = false
                    yLoop: for y in i..<yEnd {
                        let row = y * width
                        for x in j..<xEnd {
                            if mask[row + x] > 0 { hit = true; break yLoop }
                        }
                    }
                    if hit { c += 1 }
                    j += scale
                }
                i += scale
            }
            counts.append(c)
        }

        // 线性回归 (log scales, log counts)，返回 -slope
        var xs = [Double](); var ys = [Double]()
        xs.reserveCapacity(scales.count); ys.reserveCapacity(scales.count)
        for k in 0..<scales.count {
            let s = scales[k]; let c = counts[k]
            guard s > 0, c > 0 else { continue }    // 排除无效值（log 不可用）
            xs.append(log(Double(s))); ys.append(log(Double(c)))
        }
        guard xs.count >= 2 else { return 0.0 }
        let n = Double(xs.count)
        let sumX = xs.reduce(0, +); let sumY = ys.reduce(0, +)
        var sumXY = 0.0, sumXX = 0.0
        for k in 0..<xs.count { sumXY += xs[k] * ys[k]; sumXX += xs[k] * xs[k] }
        let denom = n * sumXX - sumX * sumX
        if denom == 0 { return 0.0 }
        let slope = (n * sumXY - sumX * sumY) / denom
        return -slope
    }
}
