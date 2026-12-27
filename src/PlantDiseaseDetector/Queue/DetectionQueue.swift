import Foundation
import UIKit
import Combine

// MARK: - 异步检测队列（拍摄与推理完全解耦）
//
// 持久化策略：
//   - 仅 pending / processing 状态的 job 写入 Documents/_QueueState/ + _QueueCache/
//   - done / uploaded：由 LocalResultStore 接管到 Documents/PlantDisease/，
//     持久化条目立刻删除（避免双份占用磁盘）
//   - failed：本次会话内可 retry；持久化条目同步删除，重启后 failed 任务不再出现
//   - app 启动时：清理孤儿缓存文件 → 把残留 pending/processing 全部恢复为 .pending

@MainActor
class DetectionQueue: ObservableObject {

    static let shared = DetectionQueue()

    private init() {
        QueuePersistence.purgeLegacyTmpCache()
        Self.cleanCacheOrphans()
        restoreFromDisk()
    }

    @Published private(set) var jobs: [DetectionJob] = []
    @Published private(set) var isPaused = false

    private var processingTask: Task<Void, Never>?

    // MARK: - 入队（拍照后立即返回，不阻塞相机）

    func enqueue(image: UIImage,
                 taskId: String? = nil, plotId: String? = nil,
                 taskName: String? = nil, plotName: String? = nil,
                 longitude: Double? = nil, latitude: Double? = nil, altitude: Double? = nil) {
        let job = DetectionJob(
            image: image,
            taskId: taskId, plotId: plotId,
            taskName: taskName, plotName: plotName,
            longitude: longitude, latitude: latitude, altitude: altitude
        )
        do {
            let fullURL = QueuePersistence.fullImageURL(for: job.id)
            guard let data = image.jpegData(compressionQuality: 0.92) else {
                throw NSError(domain: "DetectionQueue", code: -1,
                              userInfo: [NSLocalizedDescriptionKey: "JPEG 编码失败"])
            }
            try data.write(to: fullURL)
            job.diskImageURL = fullURL
            try QueuePersistence.write(meta: job.persistedMeta, thumbnailData: job.thumbnailData)
        } catch {
            // 任何一步失败：回滚已写入的部分，整条丢弃
            QueuePersistence.remove(id: job.id)
            AppLogger.shared.log("入队落盘失败：\(error.localizedDescription)", category: .error)
            return
        }
        jobs.append(job)
        startIfNeeded()
    }

    // MARK: - 暂停 / 恢复

    func pause()  { isPaused = true }
    func resume() { isPaused = false; startIfNeeded() }

    // MARK: - 取消单个（仅限 pending）

    func cancel(jobId: UUID) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobId }) else { return }
        if case .pending = jobs[idx].status {
            QueuePersistence.remove(id: jobId)
            jobs[idx].cleanupDiskCache()
            jobs.remove(at: idx)
        }
    }

    // MARK: - 批量取消（仅 pending 项；非 pending 项忽略）

    func cancelPending(ids: [UUID]) {
        let idSet = Set(ids)
        for job in jobs where idSet.contains(job.id) && Self.isPending(job) {
            QueuePersistence.remove(id: job.id)
            job.cleanupDiskCache()
        }
        jobs.removeAll { idSet.contains($0.id) && Self.isPending($0) }
    }

    // MARK: - pending 段内重排序
    //
    // fromOffsets / toOffset 是相对 pendingJobs 数组的下标（SwiftUI .onMove 直接传入）。
    // 非 pending 项位置不动；持久化无需变更（顺序由内存数组保持，下次启动按 capturedAt 排序）。

    func movePending(fromOffsets: IndexSet, toOffset: Int) {
        var pending = jobs.filter(Self.isPending)
        guard !pending.isEmpty else { return }
        pending.move(fromOffsets: fromOffsets, toOffset: toOffset)
        var iter = pending.makeIterator()
        jobs = jobs.map { Self.isPending($0) ? (iter.next() ?? $0) : $0 }
    }

    // MARK: - 全部清空（包括正在处理的；已完成结果保留在历史）

    func clearAll() {
        processingTask?.cancel()
        processingTask = nil
        isPaused = false
        for job in jobs {
            QueuePersistence.remove(id: job.id)
            job.cleanupDiskCache()
        }
        jobs.removeAll()
        AppLogger.shared.log("清空检测队列", category: .action)
    }

    // MARK: - 分段查询（供 UI 拆段展示）

    var pendingJobs:    [DetectionJob] { jobs.filter(Self.isPending) }
    var nonPendingJobs: [DetectionJob] { jobs.filter { !Self.isPending($0) } }

    private static func isPending(_ job: DetectionJob) -> Bool {
        if case .pending = job.status { return true }
        return false
    }

    // MARK: - 重试失败任务（重新写持久化，下次启动可恢复）

    func retry(jobId: UUID) {
        guard let job = jobs.first(where: { $0.id == jobId }) else { return }
        if case .failed = job.status {
            try? QueuePersistence.write(meta: job.persistedMeta, thumbnailData: job.thumbnailData)
            job.status = .pending
            startIfNeeded()
        }
    }

    // MARK: - 删除已完成 / 失败任务

    func remove(jobId: UUID) {
        if let job = jobs.first(where: { $0.id == jobId }) {
            QueuePersistence.remove(id: jobId)
            job.cleanupDiskCache()
        }
        jobs.removeAll { $0.id == jobId }
    }

    // MARK: - 触发上传（支持覆盖 taskId/plotId，用于游客上传到指定地块）

    func upload(jobId: UUID, taskId: String, plotId: String) {
        guard let job = jobs.first(where: { $0.id == jobId }),
              case .done = job.status,
              let savedFolder = job.savedFolderURL else { return }
        // result 在 done 后已被释放，按需从 savedFolder 重建（本地变量，用完即释放）
        guard let result = job.result ?? LocalResultStore.hydrateResult(folder: savedFolder) else { return }
        Task {
            do {
                await MainActor.run { job.status = .processing(progress: "准备上传...") }
                let uploadFolder = try LocalResultStore.makeUploadFolder(result: result, job: job)
                defer { try? FileManager.default.removeItem(at: uploadFolder) }
                try await ChunkedUploader.shared.upload(
                    folder: uploadFolder, taskId: taskId, plotId: plotId
                ) { p in
                    Task { @MainActor in
                        job.status = .processing(progress: String(format: "上传 %.0f%%", p * 100))
                    }
                }
                LocalResultStore.markUploaded(folder: savedFolder,
                    taskId: taskId, taskName: job.taskName,
                    plotId: plotId, plotName: job.plotName)
                await MainActor.run { job.status = .uploaded }
            } catch {
                await MainActor.run { job.status = .done }   // 恢复 done，允许重试
            }
        }
    }

    // MARK: - 前台推理完成后直接注入结果（不持久化，由 LocalResultStore 接管）

    @discardableResult
    func addCompleted(image: UIImage,
                      result: SegmentationResult,
                      taskId: String?, plotId: String?,
                      taskName: String?, plotName: String?,
                      longitude: Double?, latitude: Double?, altitude: Double?) -> DetectionJob {
        let job = DetectionJob(
            image: image,
            taskId: taskId, plotId: plotId,
            taskName: taskName, plotName: plotName,
            longitude: longitude, latitude: latitude, altitude: altitude
        )
        // 前台路径无需队列缓存：原图由 LocalResultStore.save 写到 Documents/PlantDisease
        if let folder = try? LocalResultStore.save(result: result, job: job) {
            job.savedFolderURL = folder
        }
        job.statsSnapshot          = result.stats
        job.processingTimeSnapshot = result.processingTime
        // 不设 job.result —— 调用方（DetectionView）已持有 result 值类型副本传给 navResult；
        // 这样从队列页二次查看时统一走 hydrate 路径，不残留 UIImage 在 jobs 数组里
        job.status = .done
        jobs.append(job)
        return job
    }

    // MARK: - 统计

    var pendingCount: Int    { jobs.filter { if case .pending    = $0.status { return true }; return false }.count }
    var processingCount: Int { jobs.filter { if case .processing = $0.status { return true }; return false }.count }

    // MARK: - 启动恢复

    private func restoreFromDisk() {
        let restored = QueuePersistence.loadAll()
        guard !restored.isEmpty else { return }
        for item in restored {
            let job = DetectionJob(
                restored:      item.meta,
                thumbnailData: item.thumbnailData,
                diskImageURL:  item.fullImageURL
            )
            jobs.append(job)
        }
        AppLogger.shared.log("队列恢复 \(restored.count) 项 pending 任务", category: .inference)
        startIfNeeded()
    }

    /// 清理 _QueueCache 里没有对应 _QueueState 元数据的孤儿文件（failed 任务删持久化后留下的）
    private static func cleanCacheOrphans() {
        let fm = FileManager.default
        guard let cacheFiles = try? fm.contentsOfDirectory(at: QueuePersistence.cacheDir, includingPropertiesForKeys: nil) else { return }
        for f in cacheFiles {
            let stem = f.deletingPathExtension().lastPathComponent
            let metaURL = QueuePersistence.stateDir.appendingPathComponent("\(stem).json")
            if !fm.fileExists(atPath: metaURL.path) {
                try? fm.removeItem(at: f)
            }
        }
    }

    // MARK: - 私有：串行处理循环

    private func startIfNeeded() {
        guard !isPaused else { return }
        guard processingTask == nil || processingTask?.isCancelled == true else { return }
        processingTask = Task { [weak self] in
            guard let self else { return }
            while true {
                // 检查暂停标志（每次取下一个任务前检查）
                let paused = await MainActor.run { self.isPaused }
                if paused { break }

                let nextJob = await MainActor.run {
                    self.jobs.first { if case .pending = $0.status { return true }; return false }
                }
                guard let job = nextJob else { break }
                await self.process(job: job)
            }
            await MainActor.run { self.processingTask = nil }
        }
    }

    private func process(job: DetectionJob) async {
        // objectWillChange.send() 确保 processingCount 等计算属性触发 SwiftUI onChange
        await MainActor.run {
            job.status = .processing(progress: "等待模型...")
            objectWillChange.send()
            AppLogger.shared.log("后台推理开始 job=\(job.id.uuidString.prefix(8))", category: .inference)
        }

        guard let image = job.image else {
            await MainActor.run {
                QueuePersistence.remove(id: job.id)     // 图损坏，没必要再恢复
                job.status = .failed(error: "图像数据无效")
                objectWillChange.send()
                AppLogger.shared.log("后台推理失败：图像数据无效", category: .error)
            }
            return
        }

        let t0 = Date()
        do {
            let result = try await ModelManager.shared.runPipelineAsync(image: image) { [weak job, weak self] progress in
                Task { @MainActor in
                    job?.status = .processing(progress: progress)
                    self?.objectWillChange.send()
                    AppLogger.shared.log("推理进度：\(progress)", category: .inference)
                }
            }
            let folder = try LocalResultStore.save(result: result, job: job)
            await MainActor.run {
                QueuePersistence.remove(id: job.id)     // done 后由 LocalResultStore 接管
                job.savedFolderURL          = folder
                job.statsSnapshot           = result.stats
                job.processingTimeSnapshot  = result.processingTime
                job.result                  = nil       // 释放约 100-200MB UIImage（已写盘）
                job.status                  = .done
                job.cleanupDiskCache()                  // 队列缓存也释放
                objectWillChange.send()
                let elapsed = String(format: "%.2f", Date().timeIntervalSince(t0))
                AppLogger.shared.log("后台推理完成 耗时\(elapsed)s 病害\(String(format: "%.1f", result.stats.reduce(0){$0+$1.percentage}))%", category: .inference)
            }
        } catch {
            await MainActor.run {
                QueuePersistence.remove(id: job.id)     // failed 不恢复；本次 session 可 retry 时会重新写入
                job.status = .failed(error: error.localizedDescription)
                objectWillChange.send()
                AppLogger.shared.log("后台推理失败：\(error.localizedDescription)", category: .error)
            }
        }
    }
}
