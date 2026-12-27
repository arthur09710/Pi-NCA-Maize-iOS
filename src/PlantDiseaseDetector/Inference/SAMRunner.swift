import CoreML
import UIKit
import Darwin

// MARK: - MobileSAM 推理器

class SAMRunner {

    private var encoder: MLModel?
    private var decoder: MLModel?

    private let encSize  = 1024
    private let maskSize = 256

    // MARK: - 加载模型

    func load() throws {
        guard let encURL = Bundle.main.url(forResource: "SAMEncoder", withExtension: "mlmodelc") else {
            throw SAMError.encoderNotFound
        }
        guard let decURL = Bundle.main.url(forResource: "SAMDecoder", withExtension: "mlmodelc") else {
            throw SAMError.decoderNotFound
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = SAMRunner.preferredComputeUnits()
        print("[SAMRunner] computeUnits=\(cfg.computeUnits.rawValue) device=\(SAMRunner.deviceModel())")
        encoder = try MLModel(contentsOf: encURL, configuration: cfg)
        decoder = try MLModel(contentsOf: decURL, configuration: cfg)
    }

    var isLoaded: Bool { encoder != nil && decoder != nil }

    // MARK: - 主入口

    /// 输出：256×256 叶片掩膜，0=背景 1=叶片
    func segmentLeaf(image: UIImage) throws -> [UInt8] {
        guard let enc = encoder, let dec = decoder else { throw SAMError.modelNotLoaded }

        let origW = Int(image.size.width)
        let origH = Int(image.size.height)
        guard origW > 0, origH > 0 else { throw SAMError.preprocessFailed }

        // ── Step 1: ResizeLongestSide(1024) + 零填充到 1024×1024 ──
        let scale   = Double(encSize) / Double(max(origW, origH))
        let scaledW = Int((Double(origW) * scale).rounded())
        let scaledH = Int((Double(origH) * scale).rounded())
        let imgTensor = try makeImageTensor(image: image,
                                            scaledW: scaledW, scaledH: scaledH,
                                            padTo: encSize)

        // ── Step 2: SAM Encoder ────────────────────────────────────
        let encInput = try MLDictionaryFeatureProvider(dictionary: [
            "image": MLFeatureValue(multiArray: imgTensor)
        ])
        let encOutput = try enc.prediction(from: encInput)
        guard let embeddings = encOutput.featureValue(for: "image_embeddings")?.multiArrayValue else {
            throw SAMError.encoderOutputMissing
        }

        // ── Step 3: SAM Decoder（中心点正样本 + padding）────────────
        let ptX = Float(Double(origW) / 2.0 * scale)
        let ptY = Float(Double(origH) / 2.0 * scale)

        let coordsArr = try MLMultiArray(shape: [1, 2, 2], dataType: .float32)
        let labelsArr = try MLMultiArray(shape: [1, 2],    dataType: .int32)
        coordsArr[[0, 0, 0] as [NSNumber]] = NSNumber(value: ptX)
        coordsArr[[0, 0, 1] as [NSNumber]] = NSNumber(value: ptY)
        coordsArr[[0, 1, 0] as [NSNumber]] = NSNumber(value: Float(0))
        coordsArr[[0, 1, 1] as [NSNumber]] = NSNumber(value: Float(0))
        labelsArr[[0, 0] as [NSNumber]] = NSNumber(value: Int32(1))
        labelsArr[[0, 1] as [NSNumber]] = NSNumber(value: Int32(-1))

        let decInput = try MLDictionaryFeatureProvider(dictionary: [
            "image_embeddings": MLFeatureValue(multiArray: embeddings),
            "point_coords":     MLFeatureValue(multiArray: coordsArr),
            "point_labels":     MLFeatureValue(multiArray: labelsArr),
        ])
        let decOutput = try dec.prediction(from: decInput)
        guard let masksML = decOutput.featureValue(for: "masks")?.multiArrayValue,
              let iouML   = decOutput.featureValue(for: "iou_scores")?.multiArrayValue
        else { throw SAMError.decoderOutputMissing }

        // 选最高 IoU 的 mask
        let numMasks = masksML.shape[1].intValue
        let maskH    = masksML.shape[2].intValue
        let maskW    = masksML.shape[3].intValue
        let iouPtr   = UnsafePointer<Float>(OpaquePointer(iouML.dataPointer))
        var bestIdx  = 0
        for i in 1..<numMasks { if iouPtr[i] > iouPtr[bestIdx] { bestIdx = i } }

        // ── Step 4: 二值化 + 保留最大连通域 + crop + resize 256×256 ─
        let raw = selectAndBinarize(masksML, channel: bestIdx, maskW: maskW, maskH: maskH)
        let cleaned = keepLargestComponent(raw, width: maskW, height: maskH)
        return cropAndResize(mask: cleaned,
                             maskW: maskW, maskH: maskH,
                             scaledW: scaledW, scaledH: scaledH,
                             outSize: maskSize)
    }

    // MARK: - 图像预处理

    private func makeImageTensor(image: UIImage,
                                 scaledW: Int, scaledH: Int,
                                 padTo: Int) throws -> MLMultiArray {
        UIGraphicsBeginImageContextWithOptions(CGSize(width: scaledW, height: scaledH), false, 1.0)
        image.draw(in: CGRect(x: 0, y: 0, width: scaledW, height: scaledH))
        let resized = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        guard let cgImg = resized?.cgImage else { throw SAMError.preprocessFailed }

        let nScaled = scaledW * scaledH
        var raw = [UInt8](repeating: 0, count: nScaled * 4)
        let ctx = CGContext(data: &raw, width: scaledW, height: scaledH,
                            bitsPerComponent: 8, bytesPerRow: scaledW * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: scaledW, height: scaledH))

        let N   = padTo * padTo
        let arr = try MLMultiArray(
            shape: [1, 3, NSNumber(value: padTo), NSNumber(value: padTo)],
            dataType: .float32)
        let ptr = UnsafeMutablePointer<Float>(OpaquePointer(arr.dataPointer))
        for i in 0..<(3 * N) { ptr[i] = 0 }
        for y in 0..<scaledH {
            for x in 0..<scaledW {
                let si = (y * scaledW + x) * 4
                let di = y * padTo + x
                ptr[0 * N + di] = Float(raw[si])
                ptr[1 * N + di] = Float(raw[si + 1])
                ptr[2 * N + di] = Float(raw[si + 2])
            }
        }
        return arr
    }

    // MARK: - 掩膜后处理

    private func selectAndBinarize(_ arr: MLMultiArray, channel: Int,
                                   maskW: Int, maskH: Int) -> [UInt8] {
        let n   = maskW * maskH
        let ptr = UnsafePointer<Float>(OpaquePointer(arr.dataPointer))
        return (0..<n).map { ptr[channel * n + $0] > 0 ? UInt8(1) : UInt8(0) }
    }

    // MARK: - 最大连通域过滤（去除叶片以外的孤立噪点）

    private func keepLargestComponent(_ mask: [UInt8], width: Int, height: Int) -> [UInt8] {
        var labeled = [Int](repeating: -1, count: width * height)
        var componentSizes: [Int: Int] = [:]
        var currentLabel = 0

        for start in 0..<(width * height) {
            guard mask[start] == 1, labeled[start] == -1 else { continue }
            // BFS
            var queue = [start]
            labeled[start] = currentLabel
            var head = 0
            while head < queue.count {
                let idx = queue[head]; head += 1
                let x = idx % width; let y = idx / width
                for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                    let nx = x + dx; let ny = y + dy
                    guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }
                    let ni = ny * width + nx
                    if mask[ni] == 1, labeled[ni] == -1 {
                        labeled[ni] = currentLabel
                        queue.append(ni)
                    }
                }
            }
            componentSizes[currentLabel] = head   // head == queue.count == component size
            currentLabel += 1
        }

        guard let largestLabel = componentSizes.max(by: { $0.value < $1.value })?.key else {
            return mask
        }
        return (0..<(width * height)).map { labeled[$0] == largestLabel ? UInt8(1) : UInt8(0) }
    }

    private func cropAndResize(mask: [UInt8],
                               maskW: Int, maskH: Int,
                               scaledW: Int, scaledH: Int,
                               outSize: Int) -> [UInt8] {
        let cropW = max(1, min(scaledW * maskW / encSize, maskW))
        let cropH = max(1, min(scaledH * maskH / encSize, maskH))
        var cropped = [UInt8](repeating: 0, count: cropW * cropH)
        for y in 0..<cropH {
            for x in 0..<cropW { cropped[y * cropW + x] = mask[y * maskW + x] }
        }
        var out = [UInt8](repeating: 0, count: outSize * outSize)
        for oy in 0..<outSize {
            for ox in 0..<outSize {
                out[oy * outSize + ox] = cropped[(oy * cropH / outSize) * cropW + (ox * cropW / outSize)]
            }
        }
        return out
    }

    // MARK: - 设备芯片适配

    /// 读取 hw.machine（如 "iPhone13,4" = iPhone 12 Pro Max / A14）
    static func deviceModel() -> String {
        var size: Int = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        var machine = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.machine", &machine, &size, nil, 0)
        return String(cString: machine)
    }

    /// A14（iPhone13,x）及更早：Neural Engine 的 MPS Graph 路径对 fp16 cast 层兼容性差，
    /// 改用 Metal GPU（.cpuAndGPU）可得到一致的 fp16 精度且不挂起。
    /// A15+（iPhone14,x 起）：神经网络引擎完整支持，使用 .cpuAndNeuralEngine 获得最佳性能。
    static func preferredComputeUnits() -> MLComputeUnits {
        let model = deviceModel()
        if model.hasPrefix("iPhone") {
            // "iPhoneX,Y" 中 X 是型号大类：
            //   iPhone10,x = A11   iPhone11,x = A12   iPhone12,x = A13
            //   iPhone13,x = A14   ← 有兼容问题，用 GPU
            //   iPhone14,x = A15   iPhone15,x = A16   iPhone16,x = A17 → 正常
            let digits = model.dropFirst("iPhone".count)
            if let major = Int(digits.prefix(while: { $0.isNumber })), major <= 13 {
                return .cpuAndGPU
            }
        }
        // iPad Air 4th gen (A14): iPad13,1 / iPad13,2
        if model == "iPad13,1" || model == "iPad13,2" {
            return .cpuAndGPU
        }
        // 其余设备（A15+ iPhone / iPad Pro M系列 / 模拟器）使用神经网络引擎
        return .cpuAndNeuralEngine
    }

    // MARK: - 错误定义

    enum SAMError: LocalizedError {
        case encoderNotFound, decoderNotFound, modelNotLoaded
        case preprocessFailed, encoderOutputMissing, decoderOutputMissing
        var errorDescription: String? {
            switch self {
            case .encoderNotFound:      return "SAMEncoder.mlpackage 未找到"
            case .decoderNotFound:      return "SAMDecoder.mlpackage 未找到"
            case .modelNotLoaded:       return "SAM 模型未加载"
            case .preprocessFailed:     return "SAM 图像预处理失败"
            case .encoderOutputMissing: return "SAM Encoder 输出缺失"
            case .decoderOutputMissing: return "SAM Decoder 输出缺失"
            }
        }
    }
}
