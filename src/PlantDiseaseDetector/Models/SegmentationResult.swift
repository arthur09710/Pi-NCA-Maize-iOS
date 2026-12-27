import UIKit

// MARK: - 分割结果数据模型

struct StepImage {
    let title: String       // 步骤名称
    let image: UIImage
}

struct StepTiming {
    let name: String
    let duration: TimeInterval  // 秒
}

struct SegmentationResult {
    let original: UIImage
    let overlay: UIImage        // 原图 + 彩色病害掩膜叠加
    let stats: [DiseaseStats]
    let processingTime: TimeInterval
    let steps: [StepImage]      // 各阶段过程图
    let stepTimings: [StepTiming]
}

struct DiseaseStats {
    let classIndex: Int
    let className: String
    let color: UIColor
    let pixelCount: Int
    let percentage: Float       // 占叶片面积百分比
    let severityRating: Int?    // 0507 综合评级：classIndex 1(大斑) → 1..100（百分制）；2(灰斑)/3(白斑) → 1..10；未检出/未加载 nil
    let severityScale: Int      // 1..severityScale 的满分；大斑 100、其余 10。注意：不是病斑面积占比，是模型回归输出
}

// MARK: - 病害类别定义

enum DiseaseClass: Int, CaseIterable {
    case background = 0
    case cornLeafBlight = 1     // 大斑病
    case grayLeafSpot = 2       // 灰斑病
    case whiteSpot = 3          // 白斑病

    var name: String {
        switch self {
        case .background:    return "健康/背景"
        case .cornLeafBlight: return "大斑病"
        case .grayLeafSpot:  return "灰斑病"
        case .whiteSpot:     return "白斑病"
        }
    }

    var color: UIColor {
        switch self {
        case .background:    return .clear
        case .cornLeafBlight: return UIColor(red: 0.9, green: 0.15, blue: 0.15, alpha: 0.65)
        case .grayLeafSpot:  return UIColor(red: 1.0, green: 0.75, blue: 0.0, alpha: 0.65)
        case .whiteSpot:     return UIColor(red: 0.34, green: 0.11, blue: 0.53, alpha: 0.65)
        }
    }

    var colorDescription: String {
        switch self {
        case .background:    return ""
        case .cornLeafBlight: return "红色标注"
        case .grayLeafSpot:  return "黄色标注"
        case .whiteSpot:     return "深紫标注"
        }
    }
}
