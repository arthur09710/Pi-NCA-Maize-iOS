import UIKit
import CoreImage
import Accelerate
import CoreML

// MARK: - 图像处理工具

/// 负责图像预处理、叶片分割、背景去除、像素分析
class ImageProcessor {

    static let targetSize = CGSize(width: 256, height: 256)

    // MARK: - 预处理：缩放 + 归一化到 [0,1]

    /// 返回 RGBA float 数组 [R,G,B,A, R,G,B,A, ...], 尺寸 256×256
    func preprocess(image: UIImage) -> (pixels: [Float], width: Int, height: Int) {
        let w = Int(ImageProcessor.targetSize.width)
        let h = Int(ImageProcessor.targetSize.height)

        guard let cgImage = resize(image: image, to: ImageProcessor.targetSize)?.cgImage else {
            return ([], w, h)
        }

        var rawPixels = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(
            data: &rawPixels,
            width: w, height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let floats = rawPixels.map { Float($0) / 255.0 }
        return (floats, w, h)
    }

    // MARK: - 叶片分割（绿色检测）

    /// 返回 [0/1] 叶片掩膜，1 表示叶片像素
    func segmentLeaf(pixels: [Float], width: Int, height: Int) -> [UInt8] {
        var mask = [UInt8](repeating: 0, count: width * height)

        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                let r = pixels[idx]
                let g = pixels[idx + 1]
                let b = pixels[idx + 2]

                // 绿色主导判断：叶片通常 G > R 且 G > B
                let greenDominance = g - max(r, b)
                // 排除过亮（天空、强反光）和过暗区域
                let brightness = (r + g + b) / 3.0
                let isLeaf = greenDominance > 0.06 && brightness > 0.1 && brightness < 0.92
                mask[y * width + x] = isLeaf ? 1 : 0
            }
        }

        // 形态学闭运算（填充小空洞）
        return morphologicalClose(mask: mask, width: width, height: height, radius: 4)
    }

    // MARK: - 背景去除（将非叶片区域设为白色）

    func removeBackground(image: UIImage, mask: [UInt8]) -> UIImage {
        guard let cgImage = resize(image: image, to: ImageProcessor.targetSize)?.cgImage else {
            return image
        }
        let w = Int(ImageProcessor.targetSize.width)
        let h = Int(ImageProcessor.targetSize.height)

        var rawPixels = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(
            data: &rawPixels,
            width: w, height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        for i in 0..<(w * h) {
            if mask[i] == 0 {
                rawPixels[i * 4]     = 255   // R
                rawPixels[i * 4 + 1] = 255   // G
                rawPixels[i * 4 + 2] = 255   // B
                rawPixels[i * 4 + 3] = 255   // A
            }
        }

        guard let newCG = ctx.makeImage() else { return image }
        return UIImage(cgImage: newCG)
    }

    // MARK: - 叶片掩膜可视化（叶片区域正常显示，非叶片区域变暗变灰）

    func renderLeafMask(originalImage: UIImage, mask: [UInt8], width: Int, height: Int) -> UIImage {
        guard let cgImage = resize(image: originalImage, to: CGSize(width: width, height: height))?.cgImage else {
            return originalImage
        }
        var raw = [UInt8](repeating: 0, count: width * height * 4)
        let ctx = CGContext(data: &raw, width: width, height: height,
                            bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var out = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            let r = raw[i * 4], g = raw[i * 4 + 1], b = raw[i * 4 + 2]
            if mask[i] > 0 {
                // 叶片区：叠加半透明绿色高亮
                out[i * 4]     = UInt8(min(255, Int(Float(r) * 0.7)))
                out[i * 4 + 1] = UInt8(min(255, Int(Float(g) * 0.7 + 60)))
                out[i * 4 + 2] = UInt8(min(255, Int(Float(b) * 0.7)))
                out[i * 4 + 3] = 255
            } else {
                // 非叶片：灰化压暗
                let gray = UInt8((Int(r) + Int(g) + Int(b)) / 3 / 2)
                out[i * 4] = gray; out[i * 4 + 1] = gray
                out[i * 4 + 2] = gray; out[i * 4 + 3] = 255
            }
        }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let provider = CGDataProvider(data: Data(out) as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 8,
                               bitsPerPixel: 32, bytesPerRow: width * 4,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: info, provider: provider,
                               decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return originalImage }
        return UIImage(cgImage: cg)
    }

    // MARK: - 病害颜色分析（模拟 NCA + 双重先验）

    /// 返回每个像素的病害类别 [0,1,2,3]，仅在叶片掩膜内有效
    func analyzeDiseases(pixels: [Float], leafMask: [UInt8], width: Int, height: Int) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: width * height)

        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                guard leafMask[i] > 0 else { continue }

                let idx = i * 4
                let r = pixels[idx]
                let g = pixels[idx + 1]
                let b = pixels[idx + 2]

                let maxVal = max(r, g, b)
                let minVal = min(r, g, b)
                let saturation = maxVal > 0 ? (maxVal - minVal) / maxVal : 0
                let brightness = (r + g + b) / 3.0

                // 绿色健康叶片
                let isGreen = max(0, g - r) * max(0, g - b)
                if isGreen > 0.015 { continue }

                // 白斑病：低饱和度 + 高亮度（白色小斑）
                if saturation < 0.20 && brightness > 0.72 {
                    result[i] = 3
                    continue
                }

                // 暖色：R/Y 主导（大斑病、灰斑病共同特征）
                let warmScore = max(0, (r + g) / 2.0 - b)

                // 大斑病：深褐色/棕色，R 明显大于 G，亮度中低
                if warmScore > 0.12 && r > g * 1.15 && brightness < 0.65 {
                    result[i] = 1
                    continue
                }

                // 灰斑病：灰褐色，饱和度中等，暖调但不深
                if warmScore > 0.08 && saturation > 0.12 && saturation < 0.55 {
                    result[i] = 2
                }
            }
        }

        // 形态学开运算：去除噪点（孤立小像素）
        result = morphologicalOpen(mask: result, width: width, height: height, radius: 2)

        return result
    }

    // MARK: - 统计计算

    func computeStats(prediction: [UInt8], leafMask: [UInt8]) -> [DiseaseStats] {
        let leafCount = leafMask.reduce(0) { $0 + Int($1) }
        guard leafCount > 0 else { return [] }

        var counts = [Int](repeating: 0, count: 4)
        for i in 0..<prediction.count {
            if leafMask[i] > 0 {
                counts[Int(prediction[i])] += 1
            }
        }

        return DiseaseClass.allCases.compactMap { cls in
            guard cls != .background else { return nil }
            let count = counts[cls.rawValue]
            let pct = Float(count) / Float(leafCount) * 100.0
            return DiseaseStats(
                classIndex: cls.rawValue,
                className: cls.name,
                color: cls.color,
                pixelCount: count,
                percentage: pct,
                severityRating: nil,
                severityScale: (cls == .cornLeafBlight) ? 100 : 10   // 大斑百分制 1..100，其余十分制 1..10
            )
        }
    }

    // MARK: - 叠加层渲染

    func renderOverlay(originalImage: UIImage, prediction: [UInt8], width: Int, height: Int) -> UIImage {
        // 构建 256×256 彩色掩膜图像
        var overlayPixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            let cls = DiseaseClass(rawValue: Int(prediction[i])) ?? .background
            guard cls != .background else { continue }
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            cls.color.getRed(&r, green: &g, blue: &b, alpha: &a)
            overlayPixels[i * 4]     = UInt8(r * 255)
            overlayPixels[i * 4 + 1] = UInt8(g * 255)
            overlayPixels[i * 4 + 2] = UInt8(b * 255)
            overlayPixels[i * 4 + 3] = UInt8(a * 255)
        }

        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let provider = CGDataProvider(data: Data(overlayPixels) as CFData),
              let overlayCG = CGImage(
                width: width, height: height,
                bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else {
            return originalImage
        }

        // 以原图实际尺寸渲染，掩膜缩放到原图大小（保持原始宽高比）
        let origSize = originalImage.size
        let renderSize = origSize.width > 0 && origSize.height > 0 ? origSize
                                                                    : CGSize(width: width, height: height)
        UIGraphicsBeginImageContextWithOptions(renderSize, false, 1.0)
        defer { UIGraphicsEndImageContext() }

        originalImage.draw(in: CGRect(origin: .zero, size: renderSize))
        UIImage(cgImage: overlayCG).draw(in: CGRect(origin: .zero, size: renderSize),
                                          blendMode: .normal, alpha: 1.0)

        return UIGraphicsGetImageFromCurrentImageContext() ?? originalImage
    }

    // MARK: - 辅助：图像缩放

    func resize(image: UIImage, to size: CGSize) -> UIImage? {
        UIGraphicsBeginImageContextWithOptions(size, false, 1.0)
        image.draw(in: CGRect(origin: .zero, size: size))
        let result = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        return result
    }

    // MARK: - 形态学操作（纯 CPU，使用 vDSP 加速）

    private func morphologicalClose(mask: [UInt8], width: Int, height: Int, radius: Int) -> [UInt8] {
        return morphologicalErode(mask: morphologicalDilate(mask: mask, width: width, height: height, radius: radius),
                                  width: width, height: height, radius: radius)
    }

    private func morphologicalOpen(mask: [UInt8], width: Int, height: Int, radius: Int) -> [UInt8] {
        return morphologicalDilate(mask: morphologicalErode(mask: mask, width: width, height: height, radius: radius),
                                   width: width, height: height, radius: radius)
    }

    private func morphologicalDilate(mask: [UInt8], width: Int, height: Int, radius: Int) -> [UInt8] {
        var result = mask
        for y in 0..<height {
            for x in 0..<width {
                guard mask[y * width + x] == 0 else { continue }
                var hasNeighbor = false
                outer: for dy in -radius...radius {
                    for dx in -radius...radius {
                        let ny = y + dy, nx = x + dx
                        if ny >= 0, ny < height, nx >= 0, nx < width,
                           mask[ny * width + nx] > 0 {
                            hasNeighbor = true
                            break outer
                        }
                    }
                }
                if hasNeighbor { result[y * width + x] = 1 }
            }
        }
        return result
    }

    private func morphologicalErode(mask: [UInt8], width: Int, height: Int, radius: Int) -> [UInt8] {
        var result = mask
        for y in 0..<height {
            for x in 0..<width {
                guard mask[y * width + x] > 0 else { continue }
                var allNeighbors = true
                outer: for dy in -radius...radius {
                    for dx in -radius...radius {
                        let ny = y + dy, nx = x + dx
                        if ny < 0 || ny >= height || nx < 0 || nx >= width ||
                            mask[ny * width + nx] == 0 {
                            allNeighbors = false
                            break outer
                        }
                    }
                }
                if !allNeighbors { result[y * width + x] = 0 }
            }
        }
        return result
    }

    // MARK: - ─────────────────────────────────────────────────────────
    // MARK: - 中间步骤可视化
    // MARK: - ─────────────────────────────────────────────────────────

    // MARK: 热力图（Jet 伪彩色：蓝→青→绿→黄→红）

    /// 将归一化 [0,1] float 数组渲染为 Jet 伪彩色热力图
    func renderHeatmap(data: [Float], width: Int, height: Int,
                       background: UIImage? = nil, alpha: Float = 1.0) -> UIImage {
        let n = width * height
        // 如有背景图先绘制
        var bgRaw = [UInt8](repeating: 0, count: n * 4)
        if let bg = background, let cgBg = resize(image: bg, to: CGSize(width: width, height: height))?.cgImage {
            let ctx = CGContext(data: &bgRaw, width: width, height: height,
                                bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(cgBg, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        var out = [UInt8](repeating: 0, count: n * 4)
        for i in 0..<n {
            let t = min(1, max(0, data[i]))
            let (jr, jg, jb) = jetColor(t)
            if background != nil {
                // 叠加模式：热力 alpha 混合到背景
                let a = min(1, max(0, alpha * t))
                let br = Float(bgRaw[i*4]) / 255
                let bg2 = Float(bgRaw[i*4+1]) / 255
                let bb = Float(bgRaw[i*4+2]) / 255
                out[i*4]   = UInt8((jr * a + br * (1-a)) * 255)
                out[i*4+1] = UInt8((jg * a + bg2 * (1-a)) * 255)
                out[i*4+2] = UInt8((jb * a + bb * (1-a)) * 255)
                out[i*4+3] = 255
            } else {
                out[i*4]   = UInt8(jr * 255)
                out[i*4+1] = UInt8(jg * 255)
                out[i*4+2] = UInt8(jb * 255)
                out[i*4+3] = 255
            }
        }
        return makeUIImage(pixels: out, width: width, height: height)
    }

    /// Jet colormap: t ∈ [0,1] → (r,g,b) ∈ [0,1]
    private func jetColor(_ t: Float) -> (Float, Float, Float) {
        let r = min(1, max(0, 1.5 - abs(4 * t - 3)))
        let g = min(1, max(0, 1.5 - abs(4 * t - 2)))
        let b = min(1, max(0, 1.5 - abs(4 * t - 1)))
        return (r, g, b)
    }

    // MARK: 阻力图（physics channel 2）

    func renderResistanceMap(physics: MLMultiArray, width: Int, height: Int) -> UIImage {
        let n = width * height
        let ptr = UnsafePointer<Float>(OpaquePointer(physics.dataPointer))
        // physics layout [1,4,H,W]：channel 2 = resistance，offset = 2*n
        let data = (0..<n).map { ptr[2 * n + $0] }
        return renderHeatmap(data: data, width: width, height: height)
    }

    // MARK: 各向异性图（physics channel 3）

    func renderAnisotropyMap(physics: MLMultiArray, width: Int, height: Int) -> UIImage {
        let n = width * height
        let ptr = UnsafePointer<Float>(OpaquePointer(physics.dataPointer))
        // channel 3 = anisotropy，offset = 3*n
        let data = (0..<n).map { ptr[3 * n + $0] }
        return renderHeatmap(data: data, width: width, height: height)
    }

    // MARK: 流门控图（flowGate 四通道平均）

    func renderFlowGate(flowGate: MLMultiArray, width: Int, height: Int) -> UIImage {
        let n = width * height
        let ptr = UnsafePointer<Float>(OpaquePointer(flowGate.dataPointer))
        // 四个方向门控均值
        var data = [Float](repeating: 0, count: n)
        for c in 0..<4 {
            for i in 0..<n { data[i] += ptr[c * n + i] }
        }
        for i in 0..<n { data[i] /= 4.0 }
        return renderHeatmap(data: data, width: width, height: height)
    }

    // MARK: 弱先验热力图（叠加在原图上）

    func renderWeakPrior(prior: MLMultiArray, originalImage: UIImage,
                         width: Int, height: Int) -> UIImage {
        let n = width * height
        let ptr = UnsafePointer<Float>(OpaquePointer(prior.dataPointer))
        let data = (0..<n).map { ptr[$0] }
        return renderHeatmap(data: data, width: width, height: height,
                             background: originalImage, alpha: 0.75)
    }

    // MARK: 强先验种子图（叠加在原图上，蓝色圆点标注每个病害类别）

    func renderStrongPrior(prior: MLMultiArray, boxes: [DetectionBox],
                           originalImage: UIImage, width: Int, height: Int) -> UIImage {
        let origSize = originalImage.size
        let renderW = origSize.width > 0 ? origSize.width : CGFloat(width)
        let renderH = origSize.height > 0 ? origSize.height : CGFloat(height)
        let scaleX = renderW / CGFloat(width)
        let scaleY = renderH / CGFloat(height)

        UIGraphicsBeginImageContextWithOptions(CGSize(width: renderW, height: renderH), false, 1.0)
        defer { UIGraphicsEndImageContext() }

        originalImage.draw(in: CGRect(origin: .zero, size: CGSize(width: renderW, height: renderH)))

        guard let ctx = UIGraphicsGetCurrentContext() else { return originalImage }

        // 病害颜色映射（与 DiseaseClass 一致）
        let classColors: [UIColor] = [
            .clear,
            UIColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 0.9),   // 1 大斑病 红
            UIColor(red: 1.0, green: 0.75, blue: 0.0, alpha: 0.9),  // 2 灰斑病 黄
            UIColor(red: 0.4, green: 0.6, blue: 1.0, alpha: 0.9),   // 3 白斑病 蓝
        ]
        let classNames = ["", "大斑病", "灰斑病", "白斑病"]

        for box in boxes {
            guard box.classIndex < classColors.count else { continue }
            let color = classColors[box.classIndex]

            // 绘制边界框
            let bx = CGFloat(box.cx - box.w / 2) * renderW
            let by = CGFloat(box.cy - box.h / 2) * renderH
            let bw = CGFloat(box.w) * renderW
            let bh = CGFloat(box.h) * renderH
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(2.5)
            ctx.stroke(CGRect(x: bx, y: by, width: bw, height: bh))

            // 标签背景
            let label = "\(classNames[box.classIndex]) \(Int(box.confidence * 100))%"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 11),
                .foregroundColor: UIColor.white,
            ]
            let textSize = (label as NSString).size(withAttributes: attrs)
            let labelRect = CGRect(x: bx, y: max(0, by - textSize.height - 4),
                                   width: textSize.width + 8, height: textSize.height + 4)
            color.setFill()
            ctx.fill(labelRect)
            (label as NSString).draw(at: CGPoint(x: labelRect.minX + 4, y: labelRect.minY + 2),
                                     withAttributes: attrs)

            // 中心点圆圈（种子位置）
            let cx2 = CGFloat(box.cx) * renderW
            let cy2 = CGFloat(box.cy) * renderH
            let r: CGFloat = 6
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: CGRect(x: cx2 - r, y: cy2 - r, width: r*2, height: r*2))
        }

        return UIGraphicsGetImageFromCurrentImageContext() ?? originalImage
    }

    // MARK: NCA 各步骤预测图（argmax 伪彩色，无叠加）

    func renderPredictionColormap(prediction: [UInt8], width: Int, height: Int) -> UIImage {
        let palette: [(UInt8, UInt8, UInt8)] = [
            (25, 25, 25),       // 0 背景 深灰
            (230, 50, 50),      // 1 大斑病 红
            (230, 180, 0),      // 2 灰斑病 黄
            (100, 120, 230),    // 3 白斑病 蓝
        ]
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            let cls = min(Int(prediction[i]), palette.count - 1)
            pixels[i*4]   = palette[cls].0
            pixels[i*4+1] = palette[cls].1
            pixels[i*4+2] = palette[cls].2
            pixels[i*4+3] = 255
        }
        return makeUIImage(pixels: pixels, width: width, height: height)
    }

    // MARK: YOLO 检测（无先验时的简单框绘制）

    func renderYOLODetection(originalImage: UIImage, boxes: [DetectionBox]) -> UIImage {
        // 复用 renderStrongPrior 逻辑（它绘制框 + 种子点）
        // 但这里只绘制框，无需 prior MLMultiArray
        let origSize = originalImage.size
        let renderW = origSize.width > 0 ? origSize.width : 256
        let renderH = origSize.height > 0 ? origSize.height : 256

        UIGraphicsBeginImageContextWithOptions(CGSize(width: renderW, height: renderH), false, 1.0)
        defer { UIGraphicsEndImageContext() }

        originalImage.draw(in: CGRect(origin: .zero, size: CGSize(width: renderW, height: renderH)))
        guard let ctx = UIGraphicsGetCurrentContext() else { return originalImage }

        let classColors: [UIColor] = [
            .clear,
            UIColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1.0),
            UIColor(red: 1.0, green: 0.75, blue: 0.0, alpha: 1.0),
            UIColor(red: 0.4, green: 0.6, blue: 1.0, alpha: 1.0),
        ]
        let classNames = ["", "大斑病", "灰斑病", "白斑病"]

        if boxes.isEmpty {
            // 无检测框时显示提示文字
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 14),
                .foregroundColor: UIColor.orange,
            ]
            ("未检测到病斑" as NSString).draw(at: CGPoint(x: 8, y: 8), withAttributes: attrs)
        }

        for box in boxes {
            guard box.classIndex < classColors.count else { continue }
            let color = classColors[box.classIndex]
            let bx = CGFloat(box.cx - box.w / 2) * renderW
            let by = CGFloat(box.cy - box.h / 2) * renderH
            let bw = CGFloat(box.w) * renderW
            let bh = CGFloat(box.h) * renderH

            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(2.5)
            ctx.stroke(CGRect(x: bx, y: by, width: bw, height: bh))

            let label = "\(classNames[box.classIndex]) \(Int(box.confidence * 100))%"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 11),
                .foregroundColor: UIColor.white,
            ]
            let textSize = (label as NSString).size(withAttributes: attrs)
            let labelRect = CGRect(x: bx, y: max(0, by - textSize.height - 4),
                                   width: textSize.width + 8, height: textSize.height + 4)
            color.setFill()
            ctx.fill(labelRect)
            (label as NSString).draw(at: CGPoint(x: labelRect.minX + 4, y: labelRect.minY + 2),
                                     withAttributes: attrs)
        }

        return UIGraphicsGetImageFromCurrentImageContext() ?? originalImage
    }

    // MARK: - 叶片三分辅助

    /// 在 maskWidth×maskHeight 的掩膜中找叶片像素的 bounding rect
    func leafBoundingRect(mask: [UInt8], maskWidth: Int, maskHeight: Int) -> CGRect? {
        var minX = maskWidth, minY = maskHeight, maxX = -1, maxY = -1
        for y in 0..<maskHeight {
            for x in 0..<maskWidth {
                if mask[y * maskWidth + x] > 0 {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        guard maxX >= minX && maxY >= minY else { return nil }
        return CGRect(x: minX, y: minY,
                      width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// 裁剪 UIImage 到指定矩形（rect 使用与 image.size 相同的坐标系）
    func cropImage(_ image: UIImage, to rect: CGRect) -> UIImage {
        let w = max(1, rect.width), h = max(1, rect.height)
        UIGraphicsBeginImageContextWithOptions(CGSize(width: w, height: h), false, 1.0)
        defer { UIGraphicsEndImageContext() }
        image.draw(in: CGRect(x: -rect.origin.x, y: -rect.origin.y,
                              width: image.size.width, height: image.size.height))
        return UIGraphicsGetImageFromCurrentImageContext() ?? image
    }

    /// 从 fullMaskSize×fullMaskSize 的掩膜中提取 subRect 子区域，
    /// 并用最近邻缩放到 targetSize×targetSize
    func extractAndScaleMask(fullMask: [UInt8], fullMaskSize: Int,
                              subRect: CGRect, targetSize: Int) -> [UInt8] {
        let x1 = max(0, Int(subRect.minX)), y1 = max(0, Int(subRect.minY))
        let x2 = min(fullMaskSize, Int(subRect.maxX.rounded(.up)))
        let y2 = min(fullMaskSize, Int(subRect.maxY.rounded(.up)))
        let subW = max(1, x2 - x1), subH = max(1, y2 - y1)
        var scaled = [UInt8](repeating: 0, count: targetSize * targetSize)
        for y in 0..<targetSize {
            let srcY = min(y1 + y * subH / targetSize, fullMaskSize - 1)
            for x in 0..<targetSize {
                let srcX = min(x1 + x * subW / targetSize, fullMaskSize - 1)
                scaled[y * targetSize + x] = fullMask[srcY * fullMaskSize + srcX]
            }
        }
        return scaled
    }

    /// 将每段 256×256 预测结果合成回原图（每段映射到各自在原图中的矩形）
    func renderOverlayFromSegments(originalImage: UIImage,
                                   segPredictions: [(pred: [UInt8], rect: CGRect)]) -> UIImage {
        let renderSize = originalImage.size.width > 0 ? originalImage.size
                        : CGSize(width: 256, height: 256)
        UIGraphicsBeginImageContextWithOptions(renderSize, false, 1.0)
        defer { UIGraphicsEndImageContext() }
        originalImage.draw(in: CGRect(origin: .zero, size: renderSize))

        let W = 256, H = 256
        for (pred, rect) in segPredictions {
            var overlayPixels = [UInt8](repeating: 0, count: W * H * 4)
            for i in 0..<(W * H) {
                let cls = DiseaseClass(rawValue: Int(pred[i])) ?? .background
                guard cls != .background else { continue }
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                cls.color.getRed(&r, green: &g, blue: &b, alpha: &a)
                overlayPixels[i * 4]     = UInt8(r * 255)
                overlayPixels[i * 4 + 1] = UInt8(g * 255)
                overlayPixels[i * 4 + 2] = UInt8(b * 255)
                overlayPixels[i * 4 + 3] = UInt8(a * 255)
            }
            let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
            guard let provider = CGDataProvider(data: Data(overlayPixels) as CFData),
                  let overlayCG = CGImage(
                    width: W, height: H, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: W * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: bitmapInfo, provider: provider,
                    decode: nil, shouldInterpolate: false, intent: .defaultIntent)
            else { continue }
            UIImage(cgImage: overlayCG).draw(in: rect, blendMode: .normal, alpha: 1.0)
        }
        return UIGraphicsGetImageFromCurrentImageContext() ?? originalImage
    }

    // MARK: - 辅助：像素数组 → UIImage

    private func makeUIImage(pixels: [UInt8], width: Int, height: Int) -> UIImage {
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let cg = CGImage(width: width, height: height,
                               bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: width * 4,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: bitmapInfo,
                               provider: provider,
                               decode: nil, shouldInterpolate: false,
                               intent: .defaultIntent)
        else { return UIImage() }
        return UIImage(cgImage: cg)
    }
}
