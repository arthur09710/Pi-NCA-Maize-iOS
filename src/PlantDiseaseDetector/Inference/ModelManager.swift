import Foundation
import CoreML
import UIKit
import Combine

// MARK: - 推理流水线管理器

class ModelManager: ObservableObject {

    /// 全局共享实例（供 DetectionQueue 使用）
    static let shared = ModelManager()

    @Published var isProcessing = false
    @Published var result: SegmentationResult?
    @Published var progress: String = ""
    @Published var errorMessage: String?

    // 推理模块
    private let processor   = ImageProcessor()
    private let physics     = PhysicsComputer()
    private let priorEngine = PriorEngine(numClasses: 4)
    private let yolo        = YOLORunner()
    private let nca         = NCARunner()
    private let sam         = SAMRunner()
    private let featureExtractor = DiseaseFeatureExtractor()
    private let severity    = SeverityRatingRunner()

    private var modelsLoaded = false
    /// SAM 模型是否加载成功（未加载时降级为绿色检测）
    private var samLoaded    = false

    /// 用于让 pipeline 等待模型加载完成
    private let modelLoadGroup = DispatchGroup()
    private var modelLoadStarted = false

    // MARK: - 模型加载（App 启动时调用一次）

    func loadModels() {
        guard !modelLoadStarted else { return }
        modelLoadStarted = true

        // SAM 和 YOLO/NCA 并发加载：互不阻塞，任意一个挂起时另一个仍可完成
        modelLoadGroup.enter()  // SAM
        modelLoadGroup.enter()  // YOLO + NCA

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { self?.modelLoadGroup.leave(); return }
            defer { self.modelLoadGroup.leave() }
            do {
                try self.sam.load()
                self.samLoaded = true
                print("[SAMRunner] ✅ 加载成功")
            } catch {
                self.samLoaded = false
                print("[SAMRunner] ❌ 加载失败: \(error)")
            }
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { self?.modelLoadGroup.leave(); return }
            defer { self.modelLoadGroup.leave() }
            do {
                try self.yolo.load()
                try self.nca.load()
                self.modelsLoaded = true
                print("[ModelManager] ✅ YOLO/NCA 加载成功")
            } catch {
                // 模型文件不存在时静默降级到颜色分析 demo 模式
                self.modelsLoaded = false
                print("[ModelManager] ❌ YOLO/NCA 加载失败: \(error)")
            }
            // 严重度评分模型（0507方案）：体积小、与上面同一任务串行加载
            self.severity.load()
        }
    }

    // MARK: - 主流水线入口

    /// - Parameter samLeafMask: 已弃用，保留以兼容旧调用。现在统一走 on-device SAMRunner。
    func runPipeline(image: UIImage, samLeafMask: [UInt8]? = nil) {
        guard !isProcessing else { return }
        isProcessing = true
        result = nil
        errorMessage = nil

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let t0 = Date()
            do {
                let r = try self.pipeline(image: image, samLeafMask: samLeafMask)
                let elapsed = Date().timeIntervalSince(t0)
                DispatchQueue.main.async {
                    self.result = SegmentationResult(
                        original: r.original,
                        overlay: r.overlay,
                        stats: r.stats,
                        processingTime: elapsed,
                        steps: r.steps,
                        stepTimings: r.stepTimings
                    )
                    self.isProcessing = false
                    self.progress = ""
                }
            } catch {
                DispatchQueue.main.async {
                    self.errorMessage = error.localizedDescription
                    self.isProcessing = false
                    self.progress = ""
                }
            }
        }
    }

    // MARK: - 完整推理流水线

    private func pipeline(image: UIImage, samLeafMask: [UInt8]?) throws -> SegmentationResult {
        updateProgress("加载模型...")
        let tWait = Date()

        // 首次安装或 iOS 升级后 CoreML 缓存失效，需重新编译模型（可能耗时 60-90s）
        // 独立线程每 3s 刷新进度文字，避免用户以为 App 卡死
        let progressTimer = DispatchSource.makeTimerSource(flags: [], queue: .global())
        progressTimer.schedule(deadline: .now() + 3, repeating: 3)
        progressTimer.setEventHandler { [weak self] in
            let elapsed = Int(Date().timeIntervalSince(tWait))
            self?.updateProgress("编译模型中... \(elapsed)s（首次启动较慢）")
        }
        progressTimer.resume()

        let waitResult = modelLoadGroup.wait(timeout: .now() + 120)
        progressTimer.cancel()

        if waitResult == .timedOut {
            print("[ModelManager] ⚠️ 模型加载超时(120s)，降级到颜色分析模式")
            DispatchQueue.main.async {
                AppLogger.shared.log("模型加载超时120s，降级颜色分析模式", category: .error)
            }
        }
        var timings: [StepTiming] = []
        timings.append(StepTiming(name: "等待模型", duration: Date().timeIntervalSince(tWait)))

        let W = 256, H = 256, n = W * H
        var steps: [StepImage] = []

        // ── Step 1: 预处理（用于 SAM 输入）────────────────────────
        updateProgress("预处理图像...")
        var t = Date()
        let (rgba, _, _) = processor.preprocess(image: image)
        guard !rgba.isEmpty else { throw PipelineError.preprocessFailed }
        steps.append(StepImage(title: "原始图像", image: image))
        timings.append(StepTiming(name: "预处理", duration: Date().timeIntervalSince(t)))

        // ── Step 2: 叶片分割（SAM 或绿色检测）────────────────────
        updateProgress("分割叶片 (SAM)...")
        t = Date()
        let leafMaskUInt8: [UInt8]
        if let precomputed = samLeafMask {
            leafMaskUInt8 = precomputed
        } else if samLoaded {
            do {
                let samMask = try sam.segmentLeaf(image: image)
                let leafPixelCount = samMask.filter { $0 > 0 }.count
                guard leafPixelCount >= 200 else {
                    // SAM 推理完成但叶片像素极少，说明未能识别到叶片
                    throw PipelineError.pipelineFailed("SAM 未能识别到叶片（前景像素 \(leafPixelCount)，请确保叶片清晰居中）")
                }
                leafMaskUInt8 = samMask
                print("[SAMRunner] ✅ 推理成功，叶片像素: \(leafPixelCount)")
            } catch {
                print("[SAMRunner] ❌ 推理失败: \(error)，降级绿色检测")
                leafMaskUInt8 = processor.segmentLeaf(pixels: rgba, width: W, height: H)
            }
        } else {
            print("[SAMRunner] ⚠️ SAM 未加载，使用绿色检测")
            leafMaskUInt8 = processor.segmentLeaf(pixels: rgba, width: W, height: H)
        }
        let maskViz = processor.renderLeafMask(originalImage: image, mask: leafMaskUInt8, width: W, height: H)
        steps.append(StepImage(title: "叶片分割", image: maskViz))
        timings.append(StepTiming(name: "SAM叶片分割", duration: Date().timeIntervalSince(t)))

        // ── Step 3: 计算三分段矩形（与 Python cut_1_to_3.py 一致）─
        //   a) 找叶片 bbox（在 256×256 mask 坐标系）
        //   b) 映射到原图坐标系
        //   c) 沿长轴三等分
        let origW = image.size.width, origH = image.size.height
        let leafRect256 = processor.leafBoundingRect(mask: leafMaskUInt8,
                                                     maskWidth: W, maskHeight: H)
        let segRectsOrig: [CGRect]
        let segRects256: [CGRect]
        if let lr = leafRect256 {
            let scaleX = origW / CGFloat(W), scaleY = origH / CGFloat(H)
            let leafOrig = CGRect(x: lr.minX * scaleX, y: lr.minY * scaleY,
                                  width: lr.width * scaleX, height: lr.height * scaleY)
            let isVertical = leafOrig.height >= leafOrig.width
            if isVertical {
                let sh = leafOrig.height / 3, sh256 = lr.height / 3
                segRectsOrig = (0..<3).map { i -> CGRect in
                    let y = leafOrig.minY + CGFloat(i) * sh
                    let h = i < 2 ? sh : leafOrig.maxY - y
                    return CGRect(x: leafOrig.minX, y: y, width: leafOrig.width, height: h)
                }
                segRects256 = (0..<3).map { i -> CGRect in
                    let y = lr.minY + CGFloat(i) * sh256
                    let h = i < 2 ? sh256 : lr.maxY - y
                    return CGRect(x: lr.minX, y: y, width: lr.width, height: h)
                }
            } else {
                let sw = leafOrig.width / 3, sw256 = lr.width / 3
                segRectsOrig = (0..<3).map { i -> CGRect in
                    let x = leafOrig.minX + CGFloat(i) * sw
                    let w = i < 2 ? sw : leafOrig.maxX - x
                    return CGRect(x: x, y: leafOrig.minY, width: w, height: leafOrig.height)
                }
                segRects256 = (0..<3).map { i -> CGRect in
                    let x = lr.minX + CGFloat(i) * sw256
                    let w = i < 2 ? sw256 : lr.maxX - x
                    return CGRect(x: x, y: lr.minY, width: w, height: lr.height)
                }
            }
        } else {
            segRectsOrig = [CGRect(origin: .zero, size: image.size)]
            segRects256  = [CGRect(x: 0, y: 0, width: W, height: H)]
        }

        // ── Step 4-6: 对每个分段分别执行 Physics + NCA ────────────
        // 每段独立：裁剪原图 → 256×256 → 施加白背景 → Physics → YOLO → NCA
        var segPredictions: [(pred: [UInt8], rect: CGRect)] = []
        var allSegMasks:    [[UInt8]] = []
        var allSegPreds:    [[UInt8]] = []
        var segPredImages:  [UIImage] = []   // 各段预测渲染，用于拼合步骤图
        let numSegs = segRectsOrig.count

        for segIdx in 0..<numSegs {
            updateProgress("分段 \(segIdx + 1)/\(numSegs) 推理中...")
            t = Date()
            let segRectOrig = segRectsOrig[segIdx]
            let segRect256  = segRects256[segIdx]

            // 3a. 裁剪原图到该段（保留原始分辨率）
            let segCrop = processor.cropImage(image, to: segRectOrig)

            // 3b. 获取该段的叶片掩膜（从 256×256 全图掩膜中提取并缩放）
            let segLeafMask = processor.extractAndScaleMask(
                fullMask: leafMaskUInt8, fullMaskSize: W,
                subRect: segRect256, targetSize: W
            )
            let segLeafFloat = segLeafMask.map { Float($0) }
            allSegMasks.append(segLeafMask)

            // 3c. 预处理该段到 256×256，并施加白背景（与 Python 一致）
            let (segRGBA, _, _) = processor.preprocess(image: segCrop)
            guard !segRGBA.isEmpty else { allSegPreds.append([UInt8](repeating: 0, count: n)); continue }
            var maskedRGBA = segRGBA
            for i in 0..<n where segLeafMask[i] == 0 {
                maskedRGBA[i*4]=1; maskedRGBA[i*4+1]=1; maskedRGBA[i*4+2]=1; maskedRGBA[i*4+3]=1
            }
            let segRGB = physics.extractRGB(from: maskedRGBA, count: n)

            // 3d. 构建图像 MLMultiArray
            var imgCh = [[Float]](repeating: [Float](repeating: 0, count: n), count: 3)
            for i in 0..<n { imgCh[0][i]=segRGB[i*3]; imgCh[1][i]=segRGB[i*3+1]; imgCh[2][i]=segRGB[i*3+2] }
            let segImgML = physics.makeMLArray(channels: imgCh, width: W, height: H)

            // 3e. Physics
            let (segPhysML, segFlowML) = physics.compute(
                rgbPixels: segRGB, leafMask: segLeafFloat, width: W, height: H)
            timings.append(StepTiming(name: "Physics(段\(segIdx+1))",
                                      duration: Date().timeIntervalSince(t)))

            // 3f. YOLO + 先验 + NCA（或降级颜色分析）
            let segPred: [UInt8]
            if modelsLoaded {
                // YOLO 在该段的原始分辨率裁剪上运行（与 Python 一致）
                t = Date()
                let boxes = (try? yolo.detect(image: segCrop)) ?? []
                timings.append(StepTiming(name: "YOLO(段\(segIdx+1))", duration: Date().timeIntervalSince(t)))

                t = Date()
                let weakML  = priorEngine.weakPrior (rgbPixels: segRGB, leafMask: segLeafFloat, width: W, height: H)
                // 方案 2：白斑专用 white_score 字段（仅用于 YOLO box gate，不进入 NCA）
                let whiteML = priorEngine.whitePrior(rgbPixels: segRGB, leafMask: segLeafFloat, width: W, height: H)

                let physPtr  = UnsafePointer<Float>(OpaquePointer(segPhysML.dataPointer))
                let weakPtr  = UnsafePointer<Float>(OpaquePointer(weakML.dataPointer))
                let whitePtr = UnsafePointer<Float>(OpaquePointer(whiteML.dataPointer))
                // 方案 2：按类别分桶 gate
                //   cls ∈ {1, 2}  → resist≤0.6 ∧ weak≥0.2   (暖色场，与训练时一致)
                //   cls == 3      → resist≤0.6 ∧ white≥0.2  (低饱和×高亮度，匹配白斑 HSV 特征)
                let filteredBoxes = boxes.filter { box in
                    let cx = min(max(Int(box.cx * Float(W)), 0), W - 1)
                    let cy = min(max(Int(box.cy * Float(H)), 0), H - 1)
                    let idx = cy * W + cx
                    guard physPtr[2 * n + idx] <= 0.6 else { return false }
                    if box.classIndex == DiseaseClass.whiteSpot.rawValue {
                        return whitePtr[idx] >= 0.2
                    } else {
                        return weakPtr[idx] >= 0.2
                    }
                }
                let strongML    = priorEngine.strongPrior(boxes: filteredBoxes, width: W, height: H)
                let globalGateML = priorEngine.globalGate(roiGate: nil, leafMask: segLeafFloat, width: W, height: H)
                let strongSum   = sumClasses(strongML, numClasses: 4, n: n)
                timings.append(StepTiming(name: "先验(段\(segIdx+1))", duration: Date().timeIntervalSince(t)))

                updateProgress("NCA 推理中 (段 \(segIdx + 1)/\(numSegs))...")
                t = Date()
                // 各类别独立 step 控制（来自 NCASettings，可在设置→NCA 调试 修改）。
                // 一次循环跑到 max(三个 steps)，在每个 step 捕获 logits。
                let ncaSettings = NCASettings.shared
                let sDaban = ncaSettings.stepsForDaban
                let sGray  = ncaSettings.stepsForGray
                let sWhite = ncaSettings.stepsForWhite
                let captured = try nca.runMulti(
                    captureSteps: ncaSettings.captureSteps,
                    img: segImgML, physics: segPhysML,
                    strongSum: strongSum, weakIn: weakML,
                    flowGate: segFlowML, globalGate: globalGateML,
                    width: W, height: H
                )
                guard let logitsDaban = captured[sDaban],
                      let logitsGray  = captured[sGray],
                      let logitsWhite = captured[sWhite] else {
                    throw NCARunner.NCAError.outputMissing
                }
                let predDaban = nca.argmax(logits: logitsDaban, width: W, height: H)
                let predGray  = nca.argmax(logits: logitsGray,  width: W, height: H)
                let predWhite = nca.argmax(logits: logitsWhite, width: W, height: H)
                // 合并：每个类用自己 step 的预测。冲突时优先级 大斑 > 白斑 > 灰斑
                // （越大、越严重的病斑覆盖越小、越轻的）。
                let dabanRaw = UInt8(DiseaseClass.cornLeafBlight.rawValue)
                let grayRaw  = UInt8(DiseaseClass.grayLeafSpot.rawValue)
                let whiteRaw = UInt8(DiseaseClass.whiteSpot.rawValue)
                var raw = [UInt8](repeating: 0, count: n)
                for i in 0..<n where predGray[i]  == grayRaw  { raw[i] = grayRaw  }
                for i in 0..<n where predWhite[i] == whiteRaw { raw[i] = whiteRaw }
                for i in 0..<n where predDaban[i] == dabanRaw { raw[i] = dabanRaw }
                for i in 0..<n where segLeafMask[i] == 0 { raw[i] = 0 }
                segPred = raw
                timings.append(StepTiming(name: "NCA(段\(segIdx+1))", duration: Date().timeIntervalSince(t)))
            } else {
                t = Date()
                var raw = processor.analyzeDiseases(pixels: segRGBA, leafMask: segLeafMask, width: W, height: H)
                for i in 0..<n where segLeafMask[i] == 0 { raw[i] = 0 }
                segPred = raw
                timings.append(StepTiming(name: "颜色分析(段\(segIdx+1))", duration: Date().timeIntervalSince(t)))
            }

            let predImg = processor.renderPredictionColormap(prediction: segPred, width: W, height: H)
            segPredImages.append(predImg)
            allSegPreds.append(segPred)
            segPredictions.append((segPred, segRectOrig))
        }

        // ── Step 6: 三段预测拼合图（画布按裁剪叶片真实包围盒比例）─
        if !segPredImages.isEmpty {
            let leafRect = leafRect256.map { lr -> CGRect in
                let sx = origW / CGFloat(W), sy = origH / CGFloat(H)
                return CGRect(x: lr.minX * sx, y: lr.minY * sy,
                              width: lr.width * sx, height: lr.height * sy)
            } ?? CGRect(origin: .zero, size: image.size)
            let stitched = stitchImages(segPredImages, segRects: segRectsOrig, leafRect: leafRect)
            steps.append(StepImage(title: "分段预测", image: stitched))
        }

        // ── Step 7: 合成结果 ──────────────────────────────────────
        updateProgress("生成结果...")
        t = Date()
        let overlay = processor.renderOverlayFromSegments(originalImage: image,
                                                          segPredictions: segPredictions)
        steps.append(StepImage(title: "识别结果", image: overlay))
        timings.append(StepTiming(name: "结果渲染", duration: Date().timeIntervalSince(t)))

        // ── Step 8: 0507 严重度评分（特征 + 三个 CoreML 模型）────────
        updateProgress("计算病害严重度...")
        t = Date()
        let stats = computeStatsFromSegments(preds: allSegPreds, masks: allSegMasks)
        timings.append(StepTiming(name: "严重度评分", duration: Date().timeIntervalSince(t)))

        return SegmentationResult(original: image, overlay: overlay, stats: stats,
                                  processingTime: 0, steps: steps, stepTimings: timings)
    }

    /// 汇总多个分段的预测结果统计 + 0507 严重度评分
    private func computeStatsFromSegments(preds: [[UInt8]], masks: [[UInt8]]) -> [DiseaseStats] {
        var totalLeaf = 0
        var counts = [Int](repeating: 0, count: 4)
        for (pred, mask) in zip(preds, masks) {
            for i in 0..<pred.count {
                if mask[i] > 0 {
                    totalLeaf += 1
                    counts[Int(pred[i])] += 1
                }
            }
        }
        guard totalLeaf > 0 else { return [] }

        // 每段mask尺寸（与 pipeline 中的 W/H 一致）
        let W = 256, H = 256

        return DiseaseClass.allCases.compactMap { cls in
            guard cls != .background else { return nil }
            let count = counts[cls.rawValue]
            let pct = Float(count) / Float(totalLeaf) * 100.0

            // 0507 综合评级：模型 label 0=大斑(百分制 1..100)、1=灰斑(十分制 1..10)、2=白斑(十分制 1..10)
            // 三个模型都从 (disease_ratio, spot_density, fractal_dim) 三个特征预测评级，
            // label 0 评级范围更宽是训练标签范围决定的，不是病斑面积占比。
            // DiseaseClass.rawValue 与模型 label 不同，必须显式映射。
            let modelLabel: Int
            switch cls {
            case .cornLeafBlight: modelLabel = 0
            case .grayLeafSpot:   modelLabel = 1
            case .whiteSpot:      modelLabel = 2
            default:              modelLabel = -1
            }
            let scale = (modelLabel == 0) ? 100 : 10
            var rating: Int? = nil
            if severity.loadedCount > 0 && count > 0 {
                // 抽该类的三段二值mask
                let segDiseaseMasks: [[UInt8]] = preds.map { pred in
                    pred.map { $0 == UInt8(cls.rawValue) ? UInt8(1) : UInt8(0) }
                }
                let feats = featureExtractor.compute(
                    diseaseSegMasks: segDiseaseMasks,
                    leafSegMasks: masks,
                    width: W, height: H
                )
                if feats.hasAnyDisease {
                    rating = severity.predict(label: modelLabel, features: feats)
                }
            }

            return DiseaseStats(classIndex: cls.rawValue, className: cls.name,
                                color: cls.color, pixelCount: count, percentage: pct,
                                severityRating: rating, severityScale: scale)
        }
    }

    // MARK: - 辅助：将 [1,C,H,W] 沿 C 维求和 → [1,1,H,W]

    private func sumClasses(_ arr: MLMultiArray, numClasses: Int, n: Int) -> MLMultiArray {
        let ptr = UnsafePointer<Float>(OpaquePointer(arr.dataPointer))
        var sum = [Float](repeating: 0, count: n)
        for c in 0..<numClasses {
            for i in 0..<n {
                sum[i] += ptr[c * n + i]
            }
        }
        let w = arr.shape[3].intValue
        let h = arr.shape[2].intValue
        return physics.makeMLArray(channels: [sum], width: w, height: h)
    }

    /// 将多张 256×256 预测图按叶片方向拼合成一张
    /// 按裁剪叶片包围盒的真实比例拼合三段预测图。
    /// - Parameters:
    ///   - segRects: 各段在原图坐标系的矩形（与 segRectsOrig 相同）
    ///   - leafRect: 叶片包围盒（原图坐标系），作为画布
    private func stitchImages(_ images: [UIImage], segRects: [CGRect], leafRect: CGRect) -> UIImage {
        guard !images.isEmpty else { return UIImage() }
        // 限制画布长边 ≤ 512，避免高分辨率原图把这张步骤图渲染得过大
        let maxLong: CGFloat = 512
        let longSide = max(leafRect.width, leafRect.height)
        let scale = longSide > maxLong ? maxLong / longSide : 1.0
        let canvasW = max(1, leafRect.width  * scale)
        let canvasH = max(1, leafRect.height * scale)

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: canvasW, height: canvasH))
        return renderer.image { _ in
            for (i, img) in images.enumerated() {
                let r = segRects[i]
                let dst = CGRect(
                    x: (r.minX - leafRect.minX) * scale,
                    y: (r.minY - leafRect.minY) * scale,
                    width:  r.width  * scale,
                    height: r.height * scale
                )
                img.draw(in: dst)
            }
        }
    }

    private func updateProgress(_ msg: String) {
        DispatchQueue.main.async { self.progress = msg }
    }

    func reset() {
        result = nil
        errorMessage = nil
        progress = ""
    }

    // MARK: - Async 接口（供 DetectionQueue 使用，支持进度回调）

    func runPipelineAsync(
        image: UIImage,
        onProgress: @escaping (String) -> Void = { _ in }
    ) async throws -> SegmentationResult {
        // 等待前一个任务完成
        while isProcessing {
            try await Task.sleep(nanoseconds: 100_000_000)  // 100ms
        }

        return try await withCheckedThrowingContinuation { continuation in
            var cancellable: AnyCancellable?
            cancellable = self.$progress
                .filter { !$0.isEmpty }
                .sink { onProgress($0) }

            var resultCancellable: AnyCancellable?
            resultCancellable = self.$isProcessing
                .dropFirst()
                .filter { !$0 }
                .first()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    cancellable?.cancel()
                    resultCancellable?.cancel()
                    if let result = self?.result {
                        continuation.resume(returning: result)
                    } else if let msg = self?.errorMessage {
                        continuation.resume(throwing: PipelineError.pipelineFailed(msg))
                    } else {
                        continuation.resume(throwing: PipelineError.preprocessFailed)
                    }
                }

            self.runPipeline(image: image)
        }
    }

    enum PipelineError: LocalizedError {
        case preprocessFailed
        case pipelineFailed(String)
        var errorDescription: String? {
            switch self {
            case .preprocessFailed:       return "图像预处理失败"
            case .pipelineFailed(let m):  return m
            }
        }
    }
}
