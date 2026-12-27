import Foundation

// MARK: - 推理处理方式设置
//
// 用户在"拍照/选图 → 推理"链路上的两个偏好：
//   1. 何时弹"前台/后台"选择对话框
//   2. 不弹时默认走哪种模式

enum InferenceModePromptPolicy: String, CaseIterable, Identifiable {
    case askEveryTime
    case askOncePerSession
    case never

    var id: String { rawValue }

    var label: String {
        switch self {
        case .askEveryTime:      return "每次都询问"
        case .askOncePerSession: return "每次开始推理询问一次"
        case .never:             return "不再询问"
        }
    }
}

enum InferenceDefaultMode: String, CaseIterable, Identifiable {
    case foreground
    case background

    var id: String { rawValue }

    var label: String {
        switch self {
        case .foreground: return "前台处理"
        case .background: return "后台处理"
        }
    }
}

enum InferenceModeSettingsKeys {
    static let promptPolicy = "pdd-inference-prompt-policy"
    static let defaultMode  = "pdd-inference-default-mode"
}
