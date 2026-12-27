import Foundation
import UIKit

// MARK: - 本地结果元数据

struct ResultMetadata: Codable {
    let jobId:          String
    let capturedAt:     Date
    let taskId:         String?
    let plotId:         String?
    let taskName:       String?
    let plotName:       String?
    let longitude:      Double?
    let latitude:       Double?
    let altitude:       Double?
    let processingTime: Double
    let totalDisease:   Float       // 总病害面积百分比
    let diseaseStats:   [StatEntry]
    var isUploaded:       Bool
    var uploadedTaskId:   String?    // 实际上传到的任务 ID
    var uploadedTaskName: String?    // 实际上传到的任务名称
    var uploadedPlotId:   String?    // 实际上传到的地块 ID
    var uploadedPlotName: String?    // 实际上传到的地块名称
    var note:             String?    // 用户备注；上传时写入 capture.json + CSV note 列

    struct StatEntry: Codable {
        let classIndex: Int
        let className:  String
        let pixelCount: Int
        let percentage: Float
        let severityRating: Int?   // 0507 综合评级；未检出或老记录为 nil
        let severityScale: Int?    // 满分（大斑=100 百分制，灰斑/白斑=10 十分制）；老记录为 nil 时按 classIndex 推断

        /// 取实际显示用满分：缺失时按 classIndex 兜底（1=大斑→100，其余=10）
        var resolvedScale: Int { severityScale ?? (classIndex == 1 ? 100 : 10) }

        enum CodingKeys: String, CodingKey {
            case classIndex, className, pixelCount, percentage, severityRating, severityScale
        }

        init(classIndex: Int, className: String, pixelCount: Int, percentage: Float,
             severityRating: Int?, severityScale: Int?) {
            self.classIndex = classIndex
            self.className = className
            self.pixelCount = pixelCount
            self.percentage = percentage
            self.severityRating = severityRating
            self.severityScale = severityScale
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            classIndex     = try c.decode(Int.self,    forKey: .classIndex)
            className      = try c.decode(String.self, forKey: .className)
            pixelCount     = try c.decode(Int.self,    forKey: .pixelCount)
            percentage     = try c.decode(Float.self,  forKey: .percentage)
            severityRating = try c.decodeIfPresent(Int.self, forKey: .severityRating)
            severityScale  = try c.decodeIfPresent(Int.self, forKey: .severityScale)
        }
    }
}

// MARK: - 本地结果存储

struct LocalResultStore {

    // Documents/PlantDisease/[taskId|guest]/[plotId|guest]/[uuid]/
    private static let rootFolder = "PlantDisease"

    // MARK: - 保存结果

    @discardableResult
    static func save(result: SegmentationResult, job: DetectionJob) throws -> URL {
        let folder = try makeFolder(taskId: job.taskId, plotId: job.plotId, jobId: job.id)

        // 原图
        if let origData = result.original.jpegData(compressionQuality: 0.92) {
            try origData.write(to: folder.appendingPathComponent("original.jpg"))
        }
        // 叠加结果图
        if let overlayData = result.overlay.jpegData(compressionQuality: 0.92) {
            try overlayData.write(to: folder.appendingPathComponent("overlay.jpg"))
        }
        // 步骤过程图
        var stepTitles: [String] = []
        for (i, step) in result.steps.enumerated() {
            if let data = step.image.jpegData(compressionQuality: 0.85) {
                try? data.write(to: folder.appendingPathComponent("step_\(i).jpg"))
            }
            stepTitles.append(step.title)
        }
        if let manifestData = try? JSONSerialization.data(withJSONObject: stepTitles, options: .prettyPrinted) {
            try? manifestData.write(to: folder.appendingPathComponent("steps_manifest.json"))
        }
        // 元数据 JSON
        let meta = ResultMetadata(
            jobId:          job.id.uuidString,
            capturedAt:     job.capturedAt,
            taskId:         job.taskId,
            plotId:         job.plotId,
            taskName:       job.taskName,
            plotName:       job.plotName,
            longitude:      job.longitude,
            latitude:       job.latitude,
            altitude:       job.altitude,
            processingTime: result.processingTime,
            totalDisease:   result.stats.reduce(0) { $0 + $1.percentage },
            diseaseStats:   result.stats.map {
                ResultMetadata.StatEntry(classIndex: $0.classIndex,
                                         className:  $0.className,
                                         pixelCount: $0.pixelCount,
                                         percentage: $0.percentage,
                                         severityRating: $0.severityRating,
                                         severityScale:  $0.severityScale)
            },
            isUploaded:       false,
            uploadedTaskId:   nil,
            uploadedTaskName: nil,
            uploadedPlotId:   nil,
            uploadedPlotName: nil,
            note:             nil
        )
        try writeMetadata(meta, to: folder)
        return folder
    }

    // MARK: - 标记已上传

    static func markUploaded(folder: URL,
                              taskId: String? = nil, taskName: String? = nil,
                              plotId: String? = nil, plotName: String? = nil) {
        guard var meta = loadMetadata(from: folder) else { return }
        meta.isUploaded       = true
        meta.uploadedTaskId   = taskId   ?? meta.taskId
        meta.uploadedTaskName = taskName ?? meta.taskName
        meta.uploadedPlotId   = plotId   ?? meta.plotId
        meta.uploadedPlotName = plotName ?? meta.plotName
        try? writeMetadata(meta, to: folder)
    }

    /// 更新备注（结果页 / 历史详情都能调）；空白会被清成 nil
    static func updateNote(folder: URL, note: String?) {
        guard var meta = loadMetadata(from: folder) else { return }
        let cleaned = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        meta.note = (cleaned?.isEmpty == false) ? cleaned : nil
        try? writeMetadata(meta, to: folder)
    }

    // MARK: - 构建上传用临时文件夹（含 capture.json + 001/ + CSV）

    static func makeUploadFolder(result: SegmentationResult, job: DetectionJob) throws -> URL {
        let stamp = stampFormatter.string(from: job.capturedAt)
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(job.id.uuidString + "_upload")

        let fm = FileManager.default
        // 清理旧临时目录（防重复）
        try? fm.removeItem(at: tmpDir)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        // 001/ 植株子目录
        let plantDir = tmpDir.appendingPathComponent("001")
        try fm.createDirectory(at: plantDir, withIntermediateDirectories: true)

        if let data = result.original.jpegData(compressionQuality: 0.92) {
            try data.write(to: plantDir.appendingPathComponent("RGB-\(stamp).jpg"))
        }
        if let data = result.overlay.jpegData(compressionQuality: 0.92) {
            try data.write(to: plantDir.appendingPathComponent("Result-\(stamp).jpg"))
        }

        // capture.json
        // 严重度评级（按 className 命名；未检出写 null）
        var ratings: [String: Any] = [:]
        for s in result.stats {
            if let r = s.severityRating {
                ratings[s.className] = r
            } else {
                ratings[s.className] = NSNull()
            }
        }
        let captureDict: [String: Any] = [
            "taskId":      job.taskId  ?? "",
            "roiId":       job.plotId  ?? "",
            "taskName":    job.taskName ?? "",
            "plotName":    job.plotName ?? "",
            "timestamp":   stamp,
            "plantCount":  1,
            "longitude":   job.longitude ?? 0,
            "latitude":    job.latitude  ?? 0,
            "altitude":    job.altitude  ?? 0,
            "severityRatings": ratings,
        ]
        let captureData = try JSONSerialization.data(withJSONObject: captureDict, options: .prettyPrinted)
        try captureData.write(to: tmpDir.appendingPathComponent("capture.json"))

        // CSV
        let csv = buildCSV(result: result, job: job, stamp: stamp)
        if let csvData = csv.data(using: .utf8) {
            try csvData.write(to: tmpDir.appendingPathComponent("data-\(stamp).csv"))
        }

        return tmpDir
    }

    // MARK: - 列出所有本地记录（按时间倒序）

    static func listAll() -> [(folder: URL, meta: ResultMetadata)] {
        guard let root = rootURL else { return [] }
        let fm = FileManager.default
        guard let taskDirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        var results: [(folder: URL, meta: ResultMetadata)] = []
        for taskDir in taskDirs {
            guard let plotDirs = try? fm.contentsOfDirectory(at: taskDir, includingPropertiesForKeys: nil) else { continue }
            for plotDir in plotDirs {
                guard let jobDirs = try? fm.contentsOfDirectory(at: plotDir, includingPropertiesForKeys: nil) else { continue }
                for jobDir in jobDirs {
                    if let meta = loadMetadata(from: jobDir) {
                        results.append((jobDir, meta))
                    }
                }
            }
        }
        return results.sorted { $0.meta.capturedAt > $1.meta.capturedAt }
    }

    // MARK: - 从已保存的结果文件夹重建完整 SegmentationResult
    //
    // 用途：DetectionJob.result 在推理完成后被释放；上传 / 查看结果时按需重建
    // 注意：stepTimings 未持久化，重建后为空数组——结果页 TimingCard 会优雅降级

    static func hydrateResult(folder: URL) -> SegmentationResult? {
        guard let meta = loadMetadata(from: folder),
              let original = UIImage(contentsOfFile: folder.appendingPathComponent("original.jpg").path),
              let overlay  = UIImage(contentsOfFile: folder.appendingPathComponent("overlay.jpg").path)
        else { return nil }

        let stats = meta.diseaseStats.map { entry -> DiseaseStats in
            let cls = DiseaseClass(rawValue: entry.classIndex) ?? .background
            return DiseaseStats(
                classIndex:    entry.classIndex,
                className:     entry.className,
                color:         cls.color,
                pixelCount:    entry.pixelCount,
                percentage:    entry.percentage,
                severityRating: entry.severityRating,
                severityScale: entry.severityScale ?? (entry.classIndex == 1 ? 100 : 10))
        }
        let steps = loadStepImages(from: folder)
        return SegmentationResult(
            original:       original,
            overlay:        overlay,
            stats:          stats,
            processingTime: meta.processingTime,
            steps:          steps,
            stepTimings:    [])
    }

    // MARK: - 读取步骤图

    static func loadStepImages(from folder: URL) -> [StepImage] {
        let manifestURL = folder.appendingPathComponent("steps_manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let titles = try? JSONSerialization.jsonObject(with: data) as? [String]
        else {
            // 兼容旧记录（只有 overlay.jpg，没有步骤图）
            if let img = UIImage(contentsOfFile: folder.appendingPathComponent("overlay.jpg").path) {
                return [StepImage(title: "识别结果", image: img)]
            }
            return []
        }
        return titles.enumerated().compactMap { (i, title) in
            let url = folder.appendingPathComponent("step_\(i).jpg")
            guard let img = UIImage(contentsOfFile: url.path) else { return nil }
            return StepImage(title: title, image: img)
        }
    }

    // MARK: - 读取 CSV 内容（用于分享）

    static func csvURL(from folder: URL) -> URL? {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil)
        else { return nil }
        return files.first { $0.pathExtension == "csv" }
    }

    // MARK: - 读取元数据

    static func loadMetadata(from folder: URL) -> ResultMetadata? {
        let file = folder.appendingPathComponent("metadata.json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(ResultMetadata.self, from: data)
    }

    // MARK: - 删除

    static func delete(folder: URL) throws {
        try FileManager.default.removeItem(at: folder)
    }

    // MARK: - 磁盘占用统计 / 全量清理（"存储管理"用）

    static func historyDiskBytes() -> Int64 {
        guard let url = rootURL else { return 0 }
        return QueuePersistence.directorySize(url)
    }

    static func purgeAllHistory() {
        guard let url = rootURL else { return }
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    // MARK: - 私有

    private static var rootURL: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent(rootFolder)
    }

    private static func makeFolder(taskId: String?, plotId: String?, jobId: UUID) throws -> URL {
        let tid = taskId ?? "guest"
        let pid = plotId ?? "guest"
        let path = rootURL!
            .appendingPathComponent(tid)
            .appendingPathComponent(pid)
            .appendingPathComponent(jobId.uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }

    private static func writeMetadata(_ meta: ResultMetadata, to folder: URL) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = .prettyPrinted
        try enc.encode(meta).write(to: folder.appendingPathComponent("metadata.json"))
    }

    // MARK: - CSV 构建

    private static func buildCSV(result: SegmentationResult, job: DetectionJob, stamp: String) -> String {
        // cls1=大斑(1..100, 百分制综合评级), cls2=灰斑(1..10), cls3=白斑(1..10)
        let header = "date,stamp,serial,longitude,latitude,altitude,diseaseTotal,"
            + "cls1_pct,cls2_pct,cls3_pct,cls1_rating,cls2_rating,cls3_rating,processingTime,note"

        let dateStr = dateFormatter.string(from: job.capturedAt)
        let lon = job.longitude.map { String(format: "%.6f", $0) } ?? ""
        let lat = job.latitude.map  { String(format: "%.6f", $0) } ?? ""
        let alt = job.altitude.map  { String(format: "%.1f", $0) } ?? ""

        let total = result.stats.reduce(0) { $0 + $1.percentage }
        let cls1 = result.stats.first { $0.classIndex == 1 }?.percentage ?? 0
        let cls2 = result.stats.first { $0.classIndex == 2 }?.percentage ?? 0
        let cls3 = result.stats.first { $0.classIndex == 3 }?.percentage ?? 0
        let r1 = result.stats.first { $0.classIndex == 1 }?.severityRating.map(String.init) ?? ""
        let r2 = result.stats.first { $0.classIndex == 2 }?.severityRating.map(String.init) ?? ""
        let r3 = result.stats.first { $0.classIndex == 3 }?.severityRating.map(String.init) ?? ""

        let row = "\(dateStr),\(stamp),001,\(lon),\(lat),\(alt),"
            + String(format: "%.4f,%.4f,%.4f,%.4f,", total, cls1, cls2, cls3)
            + "\(r1),\(r2),\(r3),"
            + String(format: "%.3f,", result.processingTime)
            // note 列：save 时 job 无备注，保持 schema 一致；上传/导出走 makeUploadFolderFromSaved 路径才有

        return header + "\n" + row + "\n"
    }

    /// CSV 字段转义：含逗号/引号/换行的用双引号包，内部 " 转 ""
    static func csvEscape(_ s: String?) -> String {
        guard let s = s, !s.isEmpty else { return "" }
        let special = s.contains(",") || s.contains("\"") || s.contains("\n") || s.contains("\r")
        if special {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }

    // MARK: - 日期格式化器

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMddHHmmss"
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}
