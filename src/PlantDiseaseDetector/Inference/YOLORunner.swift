import CoreML
import Vision
import UIKit

// MARK: - YOLO 推理 + NMS 解析器

class YOLORunner {

    private var model: VNCoreMLModel?
    // 与 ultralytics Python 端默认完全一致
    private let confThreshold: Float = 0.30
    private let iouThreshold:  Float = 0.45
    private let numClasses: Int = 4

    // MARK: - 加载模型

    func load() throws {
        // Xcode 编译 .mlpackage → .mlmodelc；优先取编译产物，回退到原始包（文件夹引用方式）
        guard let url = Bundle.main.url(forResource: "YOLO11s", withExtension: "mlmodelc")
                     ?? Bundle.main.url(forResource: "YOLO11s", withExtension: "mlpackage") else {
            throw RunnerError.modelNotFound("YOLO11s.mlmodelc / .mlpackage")
        }
        let config = MLModelConfiguration()
        // YOLO 走 CPU：ANE fp16 让 conf 阈值附近的 anchor 抖动通过，产生 5× 的
        // 低置信度框，方案 2 后续 gate 通过后会让 NCA 在白斑边缘错长出灰斑。
        config.computeUnits = .cpuOnly
        let mlModel = try MLModel(contentsOf: url, configuration: config)
        model = try VNCoreMLModel(for: mlModel)
    }

    // MARK: - 推理

    func detect(image: UIImage) throws -> [DetectionBox] {
        guard let model else { throw RunnerError.modelNotLoaded }

        // ── 关键：手动 letterbox 预处理（与 ultralytics 训练时一致）─────────
        // 原 .scaleFill 把非方形裁切拉成 256×256，aspect 13:1 的细长叶段会被
        // 纵向压扁，白斑变成横条纹 → YOLO 误判为灰斑（4220.JPG seg1: 64 W → 418 G）。
        // letterbox: 保持宽高比缩到 256×256 内，灰 114 填充，跟 ultralytics 一致。
        let modelSize: CGFloat = 256
        let segW = image.size.width
        let segH = image.size.height
        let scale = min(modelSize / segW, modelSize / segH)
        let scaledW = segW * scale
        let scaledH = segH * scale
        let dx = (modelSize - scaledW) / 2
        let dy = (modelSize - scaledH) / 2

        UIGraphicsBeginImageContextWithOptions(CGSize(width: modelSize, height: modelSize), true, 1.0)
        UIColor(red: 114.0/255, green: 114.0/255, blue: 114.0/255, alpha: 1.0).setFill()
        UIRectFill(CGRect(x: 0, y: 0, width: modelSize, height: modelSize))
        image.draw(in: CGRect(x: dx, y: dy, width: scaledW, height: scaledH))
        let letterboxed = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        guard let cgImage = letterboxed?.cgImage else { throw RunnerError.preprocessFailed }

        var rawOutput: [Float]?
        let semaphore = DispatchSemaphore(value: 0)
        let request = VNCoreMLRequest(model: model) { request, error in
            defer { semaphore.signal() }
            guard error == nil,
                  let obs = request.results?.first as? VNCoreMLFeatureValueObservation,
                  let mlArray = obs.featureValue.multiArrayValue else { return }
            rawOutput = mlArray.toFloatArray()
        }
        // 输入图已经是 256×256，scaleFill 等价于直接传给模型
        request.imageCropAndScaleOption = .scaleFill

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        semaphore.wait()

        guard let raw = rawOutput else { return [] }

        // 反投影：letterbox 256×256 → 原 segCrop 归一化坐标
        return decodeAndNMS(raw: raw, imgSize: 256,
                            dx: Float(dx), dy: Float(dy),
                            scaledW: Float(scaledW), scaledH: Float(scaledH))
    }

    // MARK: - 解码 + NMS

    /// raw: flat array, 逻辑形状 [1, 8, 1344]
    /// 格式: rows = [cx, cy, w, h, cls0_score, cls1_score, cls2_score, cls3_score]
    /// 输出 cx/cy/w/h 是 letterbox 256×256 像素空间，需要反投影到原 segCrop。
    private func decodeAndNMS(raw: [Float], imgSize: Int,
                               dx: Float, dy: Float,
                               scaledW: Float, scaledH: Float) -> [DetectionBox] {
        let numAnchors = 1344
        let numFields  = 8   // 4 coords + 4 class scores

        guard raw.count >= numAnchors * numFields else { return [] }

        var candidates: [(box: DetectionBox, x1: Float, y1: Float, x2: Float, y2: Float)] = []

        for a in 0..<numAnchors {
            let cx = raw[0 * numAnchors + a]
            let cy = raw[1 * numAnchors + a]
            let w  = raw[2 * numAnchors + a]
            let h  = raw[3 * numAnchors + a]

            // CoreML 转出的 YOLO11s 已经在模型图里烤了 sigmoid，输出值就是 [0,1]
            // 概率。不能再套一次 sigmoid——否则所有 anchor 被推到 0.5+ 区间，
            // conf 阈值完全失效，1344 个 anchor 全部通过（4220 seg1 = 658 W）。
            let scores = (0..<numClasses).map { c -> Float in
                raw[(4 + c) * numAnchors + a]
            }

            let maxScore = scores.max() ?? 0
            guard maxScore >= confThreshold else { continue }
            let rawClassIdx = scores.firstIndex(of: maxScore) ?? 0
            let classIdx = rawClassIdx + 1

            // 反投影：letterbox 像素空间 → segCrop 归一化坐标
            // 中心 cx 在 letterbox 中是 [0, 256] 像素；落在 padding 上的框丢弃。
            let cxImg = cx - dx     // 在 scaled image 区域内的像素 x
            let cyImg = cy - dy
            guard cxImg >= 0, cxImg <= scaledW, cyImg >= 0, cyImg <= scaledH else { continue }
            let cxN = cxImg / scaledW    // segCrop 归一化 [0,1]
            let cyN = cyImg / scaledH
            let wN  = w / scaledW
            let hN  = h / scaledH

            // NMS 用像素尺度（比例计算，单位不影响）
            let x1 = (cx - w / 2); let y1 = (cy - h / 2)
            let x2 = (cx + w / 2); let y2 = (cy + h / 2)

            let box = DetectionBox(classIndex: classIdx,
                                   cx: cxN, cy: cyN, w: wN, h: hN,
                                   confidence: maxScore)
            candidates.append((box, x1, y1, x2, y2))
        }

        return nms(candidates: candidates)
    }

    private func nms(candidates: [(box: DetectionBox, x1: Float, y1: Float, x2: Float, y2: Float)])
        -> [DetectionBox]
    {
        let sorted = candidates.sorted { $0.box.confidence > $1.box.confidence }
        var keep = [Bool](repeating: true, count: sorted.count)
        var result: [DetectionBox] = []

        for i in 0..<sorted.count {
            guard keep[i] else { continue }
            result.append(sorted[i].box)
            for j in (i+1)..<sorted.count {
                guard keep[j] else { continue }
                if iou(sorted[i], sorted[j]) >= iouThreshold {
                    keep[j] = false
                }
            }
        }
        return result
    }

    private func iou(
        _ a: (box: DetectionBox, x1: Float, y1: Float, x2: Float, y2: Float),
        _ b: (box: DetectionBox, x1: Float, y1: Float, x2: Float, y2: Float)
    ) -> Float {
        let ix1 = max(a.x1, b.x1), iy1 = max(a.y1, b.y1)
        let ix2 = min(a.x2, b.x2), iy2 = min(a.y2, b.y2)
        let inter = max(0, ix2 - ix1) * max(0, iy2 - iy1)
        let areaA = (a.x2 - a.x1) * (a.y2 - a.y1)
        let areaB = (b.x2 - b.x1) * (b.y2 - b.y1)
        return inter / (areaA + areaB - inter + 1e-6)
    }

    // MARK: - 辅助

    private func resize(image: UIImage, to size: CGSize) -> UIImage? {
        UIGraphicsBeginImageContextWithOptions(size, false, 1.0)
        image.draw(in: CGRect(origin: .zero, size: size))
        let r = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        return r
    }

    enum RunnerError: Error {
        case modelNotFound(String)
        case modelNotLoaded
        case preprocessFailed
    }
}

// MARK: - MLMultiArray → [Float]

extension MLMultiArray {
    func toFloatArray() -> [Float] {
        let count = self.count
        var result = [Float](repeating: 0, count: count)
        let ptr = UnsafePointer<Float>(OpaquePointer(self.dataPointer))
        memcpy(&result, ptr, count * MemoryLayout<Float>.size)
        return result
    }
}
