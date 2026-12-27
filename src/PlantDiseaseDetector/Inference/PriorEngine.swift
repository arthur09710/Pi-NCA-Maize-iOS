import Foundation
import Accelerate
import CoreML

// MARK: - 双重先验生成器（对应 priors.py）

struct DetectionBox {
    let classIndex: Int
    let cx: Float   // 归一化 [0,1]
    let cy: Float
    let w:  Float
    let h:  Float
    let confidence: Float
}

class PriorEngine {

    private let numClasses: Int
    private let seedRadius: Int = 3   // 强先验种子半径（像素）

    init(numClasses: Int = 4) {
        self.numClasses = numClasses
    }

    // MARK: - 强先验（来自 YOLO 边界框中心）

    /// 返回 strong prior [1, numClasses, H, W]
    func strongPrior(boxes: [DetectionBox], width: Int, height: Int) -> MLMultiArray {
        let n = width * height
        var channels = [[Float]](repeating: [Float](repeating: 0, count: n), count: numClasses)

        for box in boxes {
            guard box.classIndex < numClasses else { continue }
            let cx = Int(box.cx * Float(width))
            let cy = Int(box.cy * Float(height))
            let r  = seedRadius
            for dy in -r...r {
                for dx in -r...r {
                    let nx = cx + dx, ny = cy + dy
                    guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }
                    channels[box.classIndex][ny * width + nx] = 1.0
                }
            }
        }

        let pc = PhysicsComputer()
        return pc.makeMLArray(channels: channels, width: width, height: height)
    }

    // MARK: - 弱先验（HSV 颜色分析，对应 priors.py）

    /// 返回 weak prior [1, 1, H, W]
    func weakPrior(rgbPixels: [Float], leafMask: [Float], width: Int, height: Int) -> MLMultiArray {
        let n = width * height
        var weak = [Float](repeating: 0, count: n)

        for i in 0..<n {
            guard leafMask[i] > 0 else { continue }
            let r = rgbPixels[i * 3]
            let g = rgbPixels[i * 3 + 1]
            let b = rgbPixels[i * 3 + 2]

            let maxVal = max(r, max(g, b))
            let minVal = min(r, min(g, b))
            let sat    = maxVal > 0 ? (maxVal - minVal) / maxVal : 0
            let val    = maxVal

            // 绿色判断：G > R 且 G > B
            let isGreen = max(0, g - r) * max(0, g - b)
            let isGreenClamp = min(isGreen * 5.0, 1.0)

            // 暖色（病斑）：(R+G)/2 > B
            let isWarm = max(0, (r + g) / 2 - b)

            // 叶脉惩罚：低饱和 + 高亮度
            let veinPenaltyRaw = (1.0 - sat) * val
            let veinPenalty = max(0, veinPenaltyRaw - 0.4) * 2.0

            // 组合（对应 priors.py 公式）
            let w = isWarm - veinPenalty * 2.0 - isGreenClamp * 1.0
            weak[i] = min(1, max(0, w) * 3.0)
        }

        let pc = PhysicsComputer()
        return pc.makeMLArray(channels: [weak], width: width, height: height)
    }

    // MARK: - 白斑专用先验（方案 2，仅用于 YOLO box 过滤，不喂给 NCA）

    /// 返回 white prior [1, 1, H, W]
    ///
    /// 公式：`white_raw = (1 - sat) * val`，再 `clamp((white_raw - 0.4) * 3, 0, 1)`
    /// floor 0.4 与 weakPrior 里 vein_penalty 的阈值对齐：
    /// 那里把"低饱和+高亮度"当叶脉惩罚，这里反过来用来识别白斑。
    /// 该字段**不进入 NCA**——只用来给 cls=3 (whiteSpot) 的 YOLO 框做 gate。
    func whitePrior(rgbPixels: [Float], leafMask: [Float], width: Int, height: Int) -> MLMultiArray {
        let n = width * height
        var white = [Float](repeating: 0, count: n)

        for i in 0..<n {
            guard leafMask[i] > 0 else { continue }
            let r = rgbPixels[i * 3]
            let g = rgbPixels[i * 3 + 1]
            let b = rgbPixels[i * 3 + 2]

            let maxVal = max(r, max(g, b))
            let minVal = min(r, min(g, b))
            let sat    = maxVal > 0 ? (maxVal - minVal) / maxVal : 0
            let val    = maxVal

            let whiteRaw = (1.0 - sat) * val
            white[i] = min(1, max(0, (whiteRaw - 0.4) * 3.0))
        }

        let pc = PhysicsComputer()
        return pc.makeMLArray(channels: [white], width: width, height: height)
    }

    // MARK: - 全局门控

    /// global_gate = roi_gate * leaf_mask [1,1,H,W]
    func globalGate(roiGate: [Float]?, leafMask: [Float], width: Int, height: Int) -> MLMultiArray {
        let n = width * height
        var gate = [Float](repeating: 1, count: n)
        if let roi = roiGate {
            vDSP_vmul(roi, 1, leafMask, 1, &gate, 1, vDSP_Length(n))
        } else {
            gate = leafMask
        }
        let pc = PhysicsComputer()
        return pc.makeMLArray(channels: [gate], width: width, height: height)
    }

    /// 从 YOLO 边界框生成 ROI 门控（框内区域为 1，框外为 0）
    func roiGate(boxes: [DetectionBox], leafMask: [Float], width: Int, height: Int) -> [Float] {
        let n = width * height
        guard !boxes.isEmpty else { return leafMask }

        var roi = [Float](repeating: 0, count: n)
        for box in boxes {
            let x1 = max(0, Int((box.cx - box.w / 2) * Float(width)))
            let y1 = max(0, Int((box.cy - box.h / 2) * Float(height)))
            let x2 = min(width - 1,  Int((box.cx + box.w / 2) * Float(width)))
            let y2 = min(height - 1, Int((box.cy + box.h / 2) * Float(height)))
            for y in y1...y2 {
                for x in x1...x2 {
                    roi[y * width + x] = 1.0
                }
            }
        }
        // 与叶片掩膜取交集
        var result = [Float](repeating: 0, count: n)
        vDSP_vmul(roi, 1, leafMask, 1, &result, 1, vDSP_Length(n))
        // 若 ROI 全为零（框全在叶片外），退回叶片掩膜
        var sum: Float = 0
        vDSP_sve(result, 1, &sum, vDSP_Length(n))
        return sum > 0 ? result : leafMask
    }
}
