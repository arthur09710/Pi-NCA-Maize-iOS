import Foundation

/// 结果展示过滤设置（对应 Android `DisplaySettings`）
///
/// 三种病害类别都可独立开关：
/// - 大斑 (classIndex=1)：占比 < 1% 或 评级 < 10 → 过滤
/// - 灰斑 (classIndex=2)：占比 < 0.5% → 过滤
/// - 白斑 (classIndex=3)：占比 < 0.5% → 过滤
enum DisplayFilter {

    static let filterLowDabanKey = "pdd-filter-low-daban"
    static let filterLowGrayKey  = "pdd-filter-low-gray"
    static let filterLowWhiteKey = "pdd-filter-low-white"

    private static let classDaban = 1
    private static let classGray  = 2
    private static let classWhite = 3
    private static let dabanMinPercent: Float = 1.0
    private static let dabanMinRating = 10
    private static let grayWhiteMinPercent: Float = 0.5

    /// 各开关默认 true
    static var filterLowDaban: Bool {
        get { boolDefaultTrue(filterLowDabanKey) }
        set { UserDefaults.standard.set(newValue, forKey: filterLowDabanKey) }
    }
    static var filterLowGray: Bool {
        get { boolDefaultTrue(filterLowGrayKey) }
        set { UserDefaults.standard.set(newValue, forKey: filterLowGrayKey) }
    }
    static var filterLowWhite: Bool {
        get { boolDefaultTrue(filterLowWhiteKey) }
        set { UserDefaults.standard.set(newValue, forKey: filterLowWhiteKey) }
    }
    private static func boolDefaultTrue(_ key: String) -> Bool {
        if UserDefaults.standard.object(forKey: key) == nil { return true }
        return UserDefaults.standard.bool(forKey: key)
    }

    static func apply(_ stats: [DiseaseStats]) -> [DiseaseStats] {
        stats.filter { !shouldHide(classIndex: $0.classIndex,
                                   percentage: $0.percentage,
                                   severityRating: $0.severityRating) }
    }

    /// 历史详情读出来的 StatEntry，同样过滤
    static func apply(_ stats: [ResultMetadata.StatEntry]) -> [ResultMetadata.StatEntry] {
        stats.filter { !shouldHide(classIndex: $0.classIndex,
                                   percentage: $0.percentage,
                                   severityRating: $0.severityRating) }
    }

    private static func shouldHide(classIndex: Int, percentage: Float,
                                   severityRating: Int?) -> Bool {
        switch classIndex {
        case classDaban:
            guard filterLowDaban else { return false }
            let lowPercent = percentage < dabanMinPercent
            let lowRating  = (severityRating ?? 0) < dabanMinRating
            return lowPercent || lowRating
        case classGray:
            return filterLowGray && percentage < grayWhiteMinPercent
        case classWhite:
            return filterLowWhite && percentage < grayWhiteMinPercent
        default:
            return false
        }
    }
}
