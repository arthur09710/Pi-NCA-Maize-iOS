import Foundation
import CoreML

// MARK: - 0507病害严重度评分（三个CoreML模型）

/// 加载 SeverityLabel0/1/2.mlmodel，按特征向量预测综合评级。
/// 三个模型架构一致（随机森林等回归器），训练标签范围不同：
/// label 0(大斑) → 1..100（百分制评级）；label 1(灰斑)、2(白斑) → 1..10（十分制评级）。
/// 评级本身是模型从 disease_ratio_total/spot_density/fractal_dimension 三个特征学到的综合分，
/// 不是病斑面积占比。
final class SeverityRatingRunner {

    /// 与 0507 模型的 feature_names_in_ 顺序一致
    static let featureNames = [
        "disease_ratio_total",
        "spot_density",
        "fractal_dimension",
    ]

    private var models: [Int: MLModel] = [:]

    // MARK: - 加载

    /// 主线程外调用。任一模型缺失则其他仍可工作。
    func load() {
        for label in 0...2 {
            let name = "SeverityLabel\(label)"
            guard let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc")
                         ?? Bundle.main.url(forResource: name, withExtension: "mlmodel") else {
                print("[SeverityRating] ❌ \(name).mlmodel(c) 未找到")
                continue
            }
            do {
                let config = MLModelConfiguration()
                config.computeUnits = .cpuOnly   // 决策树用 CPU 最高效
                models[label] = try MLModel(contentsOf: url, configuration: config)
                print("[SeverityRating] ✅ 加载 \(name)")
            } catch {
                print("[SeverityRating] ❌ 加载 \(name) 失败: \(error)")
            }
        }
    }

    /// 已加载的标签数
    var loadedCount: Int { models.count }

    // MARK: - 推理

    /// 返回评级。模型未加载或预测失败时返回 nil。
    /// - Note: `spotDensity == nil` 时按 0.0 喂入（与训练时缺失行为一致：StandardScaler 后趋向 0）。
    func predict(label: Int, features: DiseaseSeverityFeatures) -> Int? {
        guard let model = models[label] else { return nil }

        let inputs: [String: Any] = [
            Self.featureNames[0]: features.diseaseRatioTotal,
            Self.featureNames[1]: features.spotDensity ?? 0.0,
            Self.featureNames[2]: features.fractalDimension,
        ]
        do {
            let provider = try MLDictionaryFeatureProvider(dictionary: inputs)
            let out = try model.prediction(from: provider)
            guard let raw = out.featureValue(for: "rating")?.doubleValue else { return nil }
            // Python: label 0 → clip 1..100；label 1/2 → clip 1..10
            let upper: Double = (label == 0) ? 100 : 10
            let clipped = min(max(raw, 1.0), upper)
            return Int(clipped.rounded())
        } catch {
            print("[SeverityRating] ❌ label=\(label) 推理失败: \(error)")
            return nil
        }
    }
}
