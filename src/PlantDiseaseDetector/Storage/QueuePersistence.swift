import Foundation

// MARK: - 队列持久化
//
// 目录布局（均在 Documents 下，与系统清理隔离）：
//   _QueueState/{uuid}.json   — job 元数据（capturedAt / 任务地块 / GPS）
//   _QueueState/{uuid}.thumb  — 80×80 JPEG 缩略图
//   _QueueCache/{uuid}.jpg    — 完整图 JPEG（推理输入）
//
// 只持久化 pending / processing 状态的 job；done 之后由 LocalResultStore 接管，
// 持久化条目立刻删除，避免与历史记录双份占用磁盘。

struct PersistedJob: Codable {
    let id:         String
    let capturedAt: Date
    let taskId:     String?
    let plotId:     String?
    let taskName:   String?
    let plotName:   String?
    let longitude:  Double?
    let latitude:   Double?
    let altitude:   Double?
}

enum QueuePersistence {

    static let stateDir: URL = {
        let url = documentsURL.appendingPathComponent("_QueueState", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static let cacheDir: URL = {
        let url = documentsURL.appendingPathComponent("_QueueCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    }

    static func metadataURL(for id: UUID)  -> URL { stateDir.appendingPathComponent("\(id.uuidString).json") }
    static func thumbnailURL(for id: UUID) -> URL { stateDir.appendingPathComponent("\(id.uuidString).thumb") }
    static func fullImageURL(for id: UUID) -> URL { cacheDir.appendingPathComponent("\(id.uuidString).jpg") }

    // MARK: - 写入

    static func write(meta: PersistedJob, thumbnailData: Data) throws {
        guard let id = UUID(uuidString: meta.id) else { return }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(meta)
        try data.write(to: metadataURL(for: id))
        try thumbnailData.write(to: thumbnailURL(for: id))
    }

    // MARK: - 删除（清理一条 job 在磁盘上的所有痕迹）

    static func remove(id: UUID) {
        let fm = FileManager.default
        try? fm.removeItem(at: metadataURL(for: id))
        try? fm.removeItem(at: thumbnailURL(for: id))
        try? fm.removeItem(at: fullImageURL(for: id))
    }

    // MARK: - 启动时全量加载

    struct Restored {
        let meta:          PersistedJob
        let thumbnailData: Data
        let fullImageURL:  URL
    }

    static func loadAll() -> [Restored] {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: stateDir, includingPropertiesForKeys: nil) else { return [] }
        var out: [Restored] = []
        for f in files where f.pathExtension == "json" {
            guard let data = try? Data(contentsOf: f),
                  let meta = try? dec.decode(PersistedJob.self, from: data),
                  let id   = UUID(uuidString: meta.id) else {
                try? fm.removeItem(at: f)
                continue
            }
            // 缩略图 + 完整图都在场才算有效；缺一就是孤儿，整条清掉
            guard let thumb = try? Data(contentsOf: thumbnailURL(for: id)) else {
                remove(id: id); continue
            }
            let fullURL = fullImageURL(for: id)
            guard fm.fileExists(atPath: fullURL.path) else {
                remove(id: id); continue
            }
            out.append(Restored(meta: meta, thumbnailData: thumb, fullImageURL: fullURL))
        }
        return out.sorted { $0.meta.capturedAt < $1.meta.capturedAt }
    }

    // MARK: - 全量清除（用于"全部清空"和"清理磁盘"）

    static func purgeAll() {
        let fm = FileManager.default
        try? fm.removeItem(at: stateDir)
        try? fm.removeItem(at: cacheDir)
        // 重新创建空目录，让后续静态属性继续可用
        try? fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    // MARK: - 旧 tmp 缓存清理（老版本残留）

    static func purgeLegacyTmpCache() {
        let oldDir = FileManager.default.temporaryDirectory.appendingPathComponent("PlantDiseaseQueue")
        try? FileManager.default.removeItem(at: oldDir)
    }

    // MARK: - 占用统计（字节）

    static func totalDiskBytes() -> Int64 {
        directorySize(stateDir) + directorySize(cacheDir)
    }

    static func directorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: url,
                                             includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  vals.isRegularFile == true else { continue }
            total += Int64(vals.fileSize ?? 0)
        }
        return total
    }
}
