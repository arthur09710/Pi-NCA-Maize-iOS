import Foundation
import Accelerate
import CoreML

// MARK: - 物理特征计算器（对应 physics3.py）

/// 计算结构张量物理特征和各向异性流门控
/// 输出格式与 Python 完全一致：[1, 4, H, W] 的 physics 和 flow_gate
class PhysicsComputer {

    // ── 超参数（与 inference3_OnlyMask.py 保持一致）──────────────
    private let alpha: Float    = 2.0
    private let minFlow: Float  = 0.1
    private let baseResistance: Float = 0.3
    private let sigma: Float    = 1.0

    // MARK: - 主入口

    /// - Parameters:
    ///   - pixels: RGB float 像素数组 [R,G,B, R,G,B, ...] 归一化 [0,1]，长度 H*W*3（RGBA 时取前3）
    ///   - leafMask: 叶片掩膜 [0,1]，长度 H*W
    /// - Returns: (physics [1,4,H,W], flowGate [1,4,H,W])
    func compute(rgbPixels: [Float], leafMask: [Float], width: Int, height: Int)
        -> (physics: MLMultiArray, flowGate: MLMultiArray)
    {
        let n = width * height

        // 1. RGB → 灰度
        var gray = [Float](repeating: 0, count: n)
        for i in 0..<n {
            gray[i] = 0.299 * rgbPixels[i * 3] + 0.587 * rgbPixels[i * 3 + 1] + 0.114 * rgbPixels[i * 3 + 2]
        }

        // 2. Sobel 梯度
        let (ix, iy) = sobelGradients(gray, width: width, height: height)

        // 3. 结构张量元素
        var ixx = [Float](repeating: 0, count: n)
        var iyy = [Float](repeating: 0, count: n)
        var ixy = [Float](repeating: 0, count: n)
        vDSP_vmul(ix, 1, ix, 1, &ixx, 1, vDSP_Length(n))
        vDSP_vmul(iy, 1, iy, 1, &iyy, 1, vDSP_Length(n))
        vDSP_vmul(ix, 1, iy, 1, &ixy, 1, vDSP_Length(n))

        // 4. 高斯平滑
        let ixx_s = gaussianSmooth(ixx, width: width, height: height, sigma: sigma)
        let iyy_s = gaussianSmooth(iyy, width: width, height: height, sigma: sigma)
        let ixy_s = gaussianSmooth(ixy, width: width, height: height, sigma: sigma)

        // 5. 特征值分解（每像素 2×2 对称矩阵）
        var lambda1 = [Float](repeating: 0, count: n)
        var lambda2 = [Float](repeating: 0, count: n)
        var dirX    = [Float](repeating: 0, count: n)
        var dirY    = [Float](repeating: 0, count: n)

        for i in 0..<n {
            let a = ixx_s[i], b = ixy_s[i], c = iyy_s[i]
            let trace = a + c
            let det   = a * c - b * b
            let disc  = max(0, trace * trace - 4 * det)
            let sqrtD = disc.squareRoot()
            lambda1[i] = (trace + sqrtD) / 2
            lambda2[i] = (trace - sqrtD) / 2
            // 主方向（对应最大特征值）
            dirX[i] = b
            dirY[i] = lambda1[i] - a
        }

        // 6. 方向归一化
        var dirMag = [Float](repeating: 0, count: n)
        for i in 0..<n {
            dirMag[i] = (dirX[i] * dirX[i] + dirY[i] * dirY[i] + 1e-8).squareRoot()
        }
        vDSP_vdiv(dirMag, 1, dirX, 1, &dirX, 1, vDSP_Length(n))
        vDSP_vdiv(dirMag, 1, dirY, 1, &dirY, 1, vDSP_Length(n))

        // 7. 各向异性度
        var anisotropy = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let denom = lambda1[i] + lambda2[i] + 1e-8
            anisotropy[i] = min(1, max(0, (lambda1[i] - lambda2[i]) / denom))
        }

        // 8. 阻力图（梯度幅值归一化）
        var gradMag = [Float](repeating: 0, count: n)
        vDSP_vmul(ix, 1, ix, 1, &gradMag, 1, vDSP_Length(n))
        var tmp = [Float](repeating: 0, count: n)
        vDSP_vmul(iy, 1, iy, 1, &tmp, 1, vDSP_Length(n))
        vDSP_vadd(gradMag, 1, tmp, 1, &gradMag, 1, vDSP_Length(n))
        var sqrtBuf = gradMag
        vvsqrtf(&sqrtBuf, &gradMag, [Int32(n)])
        var maxVal: Float = 0
        vDSP_maxv(sqrtBuf, 1, &maxVal, vDSP_Length(n))
        let scale = 1.0 / (maxVal + 1e-8)
        var resistance = [Float](repeating: 0, count: n)
        vDSP_vsmul(sqrtBuf, 1, [scale], &resistance, 1, vDSP_Length(n))
        // clamp [0,1]
        var one: Float = 1, zero: Float = 0
        vDSP_vclip(resistance, 1, &zero, &one, &resistance, 1, vDSP_Length(n))

        // 9. 应用叶片掩膜
        vDSP_vmul(dirX,       1, leafMask, 1, &dirX,       1, vDSP_Length(n))
        vDSP_vmul(dirY,       1, leafMask, 1, &dirY,       1, vDSP_Length(n))
        vDSP_vmul(resistance, 1, leafMask, 1, &resistance, 1, vDSP_Length(n))
        vDSP_vmul(anisotropy, 1, leafMask, 1, &anisotropy, 1, vDSP_Length(n))

        // 10. 流门控（对应 compute_anisotropy_weights）
        let (gradX_r, gradY_r) = sobelGradients(resistance, width: width, height: height)
        let flowGateChannels = computeFlowGate(
            resistanceMap: resistance,
            gradX: gradX_r, gradY: gradY_r,
            n: n
        )

        // ── 打包为 MLMultiArray ────────────────────────────────────
        let physics  = makeMLArray(channels: [dirX, dirY, resistance, anisotropy], width: width, height: height)
        let flowGate = makeMLArray(channels: flowGateChannels, width: width, height: height)
        return (physics, flowGate)
    }

    // MARK: - Sobel 梯度（可分离卷积）

    private func sobelGradients(_ src: [Float], width: Int, height: Int) -> ([Float], [Float]) {
        let n = width * height
        var gx = [Float](repeating: 0, count: n)
        var gy = [Float](repeating: 0, count: n)

        // 对应 Python F.conv2d(padding=1)：对所有像素计算，边界用 zero-padding（等价于 clamp 到有效范围外取 0）
        // 使用 zero-pad 模拟：pad 后坐标 (py, px) = (y+1, x+1)，超出则取 0
        func p(_ y: Int, _ x: Int) -> Float {
            guard y >= 0, y < height, x >= 0, x < width else { return 0 }
            return src[y * width + x]
        }
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                // Gx 核: [[-1,0,1],[-2,0,2],[-1,0,1]]
                gx[i] = -p(y-1,x-1) + p(y-1,x+1)
                       + -2*p(y,x-1) + 2*p(y,x+1)
                       + -p(y+1,x-1) + p(y+1,x+1)
                // Gy 核: [[-1,-2,-1],[0,0,0],[1,2,1]]
                gy[i] = -p(y-1,x-1) - 2*p(y-1,x) - p(y-1,x+1)
                       +  p(y+1,x-1) + 2*p(y+1,x) + p(y+1,x+1)
            }
        }
        return (gx, gy)
    }

    // MARK: - 高斯平滑（可分离）

    private func gaussianSmooth(_ src: [Float], width: Int, height: Int, sigma: Float) -> [Float] {
        // 5-tap 高斯核（sigma=1.0），与 Python exp(-x^2/2) 归一化后完全一致
        let k: [Float] = [0.0545, 0.2442, 0.4026, 0.2442, 0.0545]
        let r = 2
        let n = width * height
        var tmp = [Float](repeating: 0, count: n)
        var dst = [Float](repeating: 0, count: n)

        // 零填充（与 Python F.conv2d(padding=1) 一致：边界外取 0）
        func srcAt(_ row: Int, _ col: Int) -> Float {
            guard row >= 0, row < height, col >= 0, col < width else { return 0 }
            return src[row * width + col]
        }

        // 水平方向（不归一化权重，边界外为零 → 与 PyTorch conv2d zero-pad 一致）
        for y in 0..<height {
            for x in 0..<width {
                var val: Float = 0
                for d in -r...r {
                    val += k[d + r] * srcAt(y, x + d)
                }
                tmp[y * width + x] = val
            }
        }
        // 垂直方向
        for y in 0..<height {
            for x in 0..<width {
                var val: Float = 0
                for d in -r...r {
                    let ny = y + d
                    let tv: Float = (ny >= 0 && ny < height) ? tmp[ny * width + x] : 0
                    val += k[d + r] * tv
                }
                dst[y * width + x] = val
            }
        }
        return dst
    }

    // MARK: - 流门控计算

    private func computeFlowGate(resistanceMap: [Float], gradX: [Float], gradY: [Float], n: Int) -> [[Float]] {
        // 归一化梯度方向
        var nx = [Float](repeating: 0, count: n)
        var ny = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let mag = (gradX[i]*gradX[i] + gradY[i]*gradY[i] + 1e-6).squareRoot()
            nx[i] = gradX[i] / mag
            ny[i] = gradY[i] / mag
        }

        // 各方向投影量
        var up    = [Float](repeating: 0, count: n)
        var down  = [Float](repeating: 0, count: n)
        var left  = [Float](repeating: 0, count: n)
        var right = [Float](repeating: 0, count: n)
        for i in 0..<n {
            up[i]    = abs(-ny[i])
            down[i]  = abs( ny[i])
            left[i]  = abs(-nx[i])
            right[i] = abs( nx[i])
        }

        // gate = exp(-alpha * proj * resistance) * base_gate，再 clamp 到 [minFlow, 1]
        func gateChannel(_ proj: [Float]) -> [Float] {
            var g = [Float](repeating: 0, count: n)
            for i in 0..<n {
                let exponent = -alpha * proj[i] * resistanceMap[i]
                let base = 1.0 - baseResistance * resistanceMap[i]
                g[i] = min(1.0, max(minFlow, exp(exponent) * base))
            }
            return g
        }

        return [gateChannel(up), gateChannel(down), gateChannel(left), gateChannel(right)]
    }

    // MARK: - 辅助：打包成 MLMultiArray [1, C, H, W]

    func makeMLArray(channels: [[Float]], width: Int, height: Int) -> MLMultiArray {
        let c = channels.count
        let n = width * height
        let arr = try! MLMultiArray(shape: [1, c as NSNumber, height as NSNumber, width as NSNumber],
                                    dataType: .float32)
        let ptr = UnsafeMutablePointer<Float>(OpaquePointer(arr.dataPointer))
        for (ci, ch) in channels.enumerated() {
            memcpy(ptr + ci * n, ch, n * MemoryLayout<Float>.size)
        }
        return arr
    }

    /// 从 RGBA float 数组 [R,G,B,A, ...] 提取 RGB 通道列表
    func extractRGB(from rgba: [Float], count: Int) -> [Float] {
        var rgb = [Float](repeating: 0, count: count * 3)
        for i in 0..<count {
            rgb[i * 3]     = rgba[i * 4]
            rgb[i * 3 + 1] = rgba[i * 4 + 1]
            rgb[i * 3 + 2] = rgba[i * 4 + 2]
        }
        return rgb
    }
}
