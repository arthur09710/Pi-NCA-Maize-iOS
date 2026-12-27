import Foundation
import UIKit

// MARK: - 检测任务状态

enum JobStatus: Equatable {
    case pending
    case processing(progress: String)
    case done
    case failed(error: String)
    case uploaded

    var label: String {
        switch self {
        case .pending:              return "等待中"
        case .processing(let p):    return p.isEmpty ? "识别中" : p
        case .done:                 return "已完成"
        case .failed:               return "失败"
        case .uploaded:             return "已上传"
        }
    }

    var isTerminal: Bool {
        switch self { case .done, .failed, .uploaded: return true; default: return false }
    }
}

// MARK: - 检测任务
//
// 内存治理：
//   - 原图不再常驻 job 内存；构造时由队列写到 tmp/PlantDiseaseQueue/{uuid}.jpg
//   - 缩略图（80×80 JPEG，约 5–10 KB）常驻 thumbnailData，给队列列表 UI 用
//   - 完整图按需从 diskImageURL 读盘，并通过共享 NSCache（最多 3 张）做命中
//   - 终态（done / uploaded / cancel / removed）由队列显式 cleanupDiskCache 释放磁盘

class DetectionJob: Identifiable, ObservableObject {
    let id:          UUID
    let capturedAt:  Date
    let thumbnailData: Data       // 常驻缩略图，约 5–10 KB
    var diskImageURL:  URL?       // 完整图磁盘缓存（pending/processing/failed）
    let taskId:      String?      // nil = 游客模式
    let plotId:      String?
    let taskName:    String?
    let plotName:    String?
    let longitude:   Double?
    let latitude:    Double?
    let altitude:    Double?

    @Published var status:         JobStatus = .pending
    @Published var result:         SegmentationResult?            // 仅推理瞬间持有；done 后清空，节省 100-200MB/job
    @Published var savedFolderURL: URL?

    // 推理结束后 result 被清空，但 UI 仍需展示百分比与耗时；保留轻量 snapshot
    @Published var statsSnapshot:          [DiseaseStats]?
    @Published var processingTimeSnapshot: TimeInterval?

    // 全局完整图缓存：上限 3 张同时驻留；NSCache 会响应系统内存压力自动驱逐
    private static let imageCache: NSCache<NSUUID, UIImage> = {
        let c = NSCache<NSUUID, UIImage>()
        c.countLimit = 3
        c.name = "DetectionJob.imageCache"
        return c
    }()

    init(image: UIImage,
         taskId: String?, plotId: String?,
         taskName: String? = nil, plotName: String? = nil,
         longitude: Double? = nil, latitude: Double? = nil, altitude: Double? = nil) {
        self.id            = UUID()
        self.capturedAt    = Date()
        self.thumbnailData = Self.makeThumbnailData(image: image)
        self.taskId        = taskId
        self.plotId        = plotId
        self.taskName      = taskName
        self.plotName      = plotName
        self.longitude     = longitude
        self.latitude      = latitude
        self.altitude      = altitude
    }

    // MARK: - 图像访问

    /// 完整图：先查 NSCache（3 张容量上限），未命中则从 diskImageURL 读盘并回填缓存
    var image: UIImage? {
        if let cached = Self.imageCache.object(forKey: id as NSUUID) {
            return cached
        }
        guard let url = diskImageURL,
              let img = UIImage(contentsOfFile: url.path) else { return nil }
        Self.imageCache.setObject(img, forKey: id as NSUUID)
        return img
    }

    var thumbnailImage: UIImage? {
        UIImage(data: thumbnailData)
    }

    // MARK: - 终态清理（队列在 done / uploaded / cancel / remove 时调用）

    func cleanupDiskCache() {
        Self.imageCache.removeObject(forKey: id as NSUUID)
        if let url = diskImageURL {
            try? FileManager.default.removeItem(at: url)
            diskImageURL = nil
        }
    }

    deinit {
        Self.imageCache.removeObject(forKey: id as NSUUID)
        if let url = diskImageURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    var contextLabel: String {
        if let t = taskName, let p = plotName { return "\(t)/\(p)" }
        if let t = taskId,   let p = plotId   { return "\(t)/\(p)" }
        return "游客"
    }

    // MARK: - 持久化所需的元数据快照

    var persistedMeta: PersistedJob {
        PersistedJob(
            id:         id.uuidString,
            capturedAt: capturedAt,
            taskId:     taskId,   plotId:   plotId,
            taskName:   taskName, plotName: plotName,
            longitude:  longitude, latitude: latitude, altitude: altitude
        )
    }

    /// 从持久化条目恢复（崩溃 / 强杀重启后调用）
    init(restored persisted: PersistedJob, thumbnailData: Data, diskImageURL: URL) {
        self.id            = UUID(uuidString: persisted.id) ?? UUID()
        self.capturedAt    = persisted.capturedAt
        self.thumbnailData = thumbnailData
        self.diskImageURL  = diskImageURL
        self.taskId        = persisted.taskId
        self.plotId        = persisted.plotId
        self.taskName      = persisted.taskName
        self.plotName      = persisted.plotName
        self.longitude     = persisted.longitude
        self.latitude      = persisted.latitude
        self.altitude      = persisted.altitude
    }

    // MARK: - 缩略图生成

    private static func makeThumbnailData(image: UIImage) -> Data {
        let targetSize = CGSize(width: 80, height: 80)
        UIGraphicsBeginImageContextWithOptions(targetSize, false, 0)
        image.draw(in: CGRect(origin: .zero, size: targetSize))
        let thumb = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        return thumb?.jpegData(compressionQuality: 0.7) ?? Data()
    }
}
