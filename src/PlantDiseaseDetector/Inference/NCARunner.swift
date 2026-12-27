import CoreML
import Foundation

// MARK: - NCA 推理器（16步 CoreML 循环，对应 model3.py forward()）

class NCARunner {

    private var model: MLModel?

    // 与训练配置完全一致（来自 model_ep40.pth checkpoint config）
    // 各类别 steps 现由 NCASettings 控制（可在设置页 → NCA 调试 修改）。
    private let channelN:           Int   = 32
    private let strongDecay:       Float  = 0.95
    private let strongInjectSteps: Float  = 20.0
    private let strongInjectW:     Float  = 0.1
    private let weakInjectW:       Float  = 0.05   // 已嵌入单步模型，此处备注用

    // CoreML 将 "state" 重命名为 "state_workaround"（保留关键字冲突）
    private let stateKey = "state_workaround"

    // MARK: - 加载模型

    func load() throws {
        // Xcode 编译 .mlpackage → .mlmodelc；优先取编译产物，回退到原始包（文件夹引用方式）
        guard let url = Bundle.main.url(forResource: "NCA", withExtension: "mlmodelc")
                     ?? Bundle.main.url(forResource: "NCA", withExtension: "mlpackage") else {
            throw NCAError.modelNotFound
        }
        let config = MLModelConfiguration()
        // NCA 转换时 compute_precision=FLOAT32，CPU/ANE 上数值一致；放开走 ANE 提速
        config.computeUnits = .cpuAndNeuralEngine
        model = try MLModel(contentsOf: url, configuration: config)
    }

    // MARK: - 多检查点推理

    /// 跑 NCA 到 max(captureSteps) 步，在每个 captureSteps 中的步数捕获 logits。
    /// NCA 是 Markov 链，48 步循环中第 16 步的 state 等同于独立跑 16 步——
    /// 所以多个类共享一次循环，比为每类独立跑省时。
    ///
    /// - Parameter captureSteps: 1-based 步数集合，必须非空且所有值 >= 1
    /// - Returns: { step -> logits[1,4,H,W] }，每个请求的步数对应一份 logits
    func runMulti(
        captureSteps: Set<Int>,
        img:        MLMultiArray,
        physics:    MLMultiArray,
        strongSum:  MLMultiArray,
        weakIn:     MLMultiArray,
        flowGate:   MLMultiArray,
        globalGate: MLMultiArray,
        width:      Int,
        height:     Int
    ) throws -> [Int: MLMultiArray] {
        guard let model else { throw NCAError.modelNotLoaded }
        precondition(!captureSteps.isEmpty, "captureSteps 不能为空")
        guard let totalSteps = captureSteps.max(), totalSteps >= 1 else {
            throw NCAError.inferenceEmpty
        }

        let n = width * height

        // 初始化状态 [1, 32, H, W]，c1 通道用 strongSum 激活
        var stateData = [Float](repeating: 0, count: channelN * n)
        let strongPtr = UnsafePointer<Float>(OpaquePointer(strongSum.dataPointer))
        for i in 0..<n { stateData[n + i] = strongPtr[i] }
        var state = makeMLArray(stateData, shape: [1, channelN, height, width])

        // 种子缓存（每步衰减）
        var seedBufData = [Float](repeating: 0, count: n)
        for i in 0..<n { seedBufData[i] = strongPtr[i] }
        var seedBuffer = makeMLArray(seedBufData, shape: [1, 1, height, width])

        var captured: [Int: MLMultiArray] = [:]

        for step in 0..<totalSteps {
            for i in 0..<n { seedBufData[i] *= strongDecay }
            seedBuffer = makeMLArray(seedBufData, shape: [1, 1, height, width])

            let injectW = max(0.0, 1.0 - Float(step) / strongInjectSteps)
            let injectArr = makeMLArray([injectW], shape: [1])

            let input = try MLDictionaryFeatureProvider(dictionary: [
                stateKey:      MLFeatureValue(multiArray: state),
                "img":         MLFeatureValue(multiArray: img),
                "physics":     MLFeatureValue(multiArray: physics),
                "strong_sum":  MLFeatureValue(multiArray: strongSum),
                "weak_in":     MLFeatureValue(multiArray: weakIn),
                "seed_buffer": MLFeatureValue(multiArray: seedBuffer),
                "inject_weight": MLFeatureValue(multiArray: injectArr),
                "flow_gate":   MLFeatureValue(multiArray: flowGate),
                "global_gate": MLFeatureValue(multiArray: globalGate),
            ])

            let output = try model.prediction(from: input)
            guard let newState = output.featureValue(for: "new_state")?.multiArrayValue,
                  let logits   = output.featureValue(for: "logits")?.multiArrayValue else {
                throw NCAError.outputMissing
            }
            state = newState

            let curr = step + 1   // 1-based 当前完成的步数
            if captureSteps.contains(curr) { captured[curr] = logits }
        }

        guard !captured.isEmpty else { throw NCAError.inferenceEmpty }
        return captured
    }

    // MARK: - argmax → 类别掩膜

    /// logits [1,4,H,W] → class prediction [H*W] (UInt8)
    func argmax(logits: MLMultiArray, width: Int, height: Int) -> [UInt8] {
        let n = width * height
        let numCls = 4
        let ptr = UnsafePointer<Float>(OpaquePointer(logits.dataPointer))
        var result = [UInt8](repeating: 0, count: n)

        for i in 0..<n {
            var bestCls = 0
            var bestVal = ptr[i]
            for c in 1..<numCls {
                let v = ptr[c * n + i]
                if v > bestVal { bestVal = v; bestCls = c }
            }
            result[i] = UInt8(bestCls)
        }
        return result
    }

    // MARK: - 辅助

    private func makeMLArray(_ data: [Float], shape: [Int]) -> MLMultiArray {
        let arr = try! MLMultiArray(
            shape: shape.map { NSNumber(value: $0) },
            dataType: .float32
        )
        let ptr = UnsafeMutablePointer<Float>(OpaquePointer(arr.dataPointer))
        memcpy(ptr, data, data.count * MemoryLayout<Float>.size)
        return arr
    }

    enum NCAError: LocalizedError {
        case modelNotFound
        case modelNotLoaded
        case outputMissing
        case inferenceEmpty

        var errorDescription: String? {
            switch self {
            case .modelNotFound:   return "NCA.mlpackage 未找到"
            case .modelNotLoaded:  return "NCA 模型未加载"
            case .outputMissing:   return "NCA 输出字段缺失"
            case .inferenceEmpty:  return "NCA 推理无输出"
            }
        }
    }
}

