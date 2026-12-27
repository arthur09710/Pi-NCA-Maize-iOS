import SwiftUI

// MARK: - 检测队列状态视图

struct QueueStatusView: View {
    @ObservedObject private var queue = DetectionQueue.shared
    @EnvironmentObject var session: AppSession
    @Binding var selectedJob: DetectionJob?
    @Environment(\.dismiss) private var dismiss
    @State private var showClearConfirm = false

    private var pendingJobs: [DetectionJob] { queue.pendingJobs }
    private var otherJobs:   [DetectionJob] { Array(queue.nonPendingJobs.reversed()) }

    var body: some View {
        NavigationStack {
            Group {
                if queue.jobs.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "tray").font(.system(size: 48)).foregroundColor(.secondary)
                        Text("暂无检测任务").foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        if !pendingJobs.isEmpty {
                            Section {
                                ForEach(pendingJobs) { job in
                                    JobRow(job: job, session: session) {
                                        selectedJob = job
                                        dismiss()
                                    }
                                }
                                .onMove { from, to in
                                    queue.movePending(fromOffsets: from, toOffset: to)
                                }
                                .onDelete { indices in
                                    let ids = indices.map { pendingJobs[$0].id }
                                    queue.cancelPending(ids: ids)
                                }
                            } header: {
                                Text("等待中（编辑模式可拖动调整顺序）")
                            }
                        }

                        if !otherJobs.isEmpty {
                            Section {
                                ForEach(otherJobs) { job in
                                    JobRow(job: job, session: session) {
                                        selectedJob = job
                                        dismiss()
                                    }
                                }
                                .onDelete { indices in
                                    for i in indices {
                                        queue.remove(jobId: otherJobs[i].id)
                                    }
                                }
                            } header: {
                                Text("已完成 / 失败")
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("检测队列")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarLeading) {
                    if !queue.jobs.isEmpty {
                        EditButton()
                        Button(role: .destructive) {
                            showClearConfirm = true
                        } label: {
                            Image(systemName: "trash")
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .confirmationDialog("确认清空全部任务？", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("清空（包括正在处理）", role: .destructive) {
                    queue.clearAll()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("等待中和正在处理的任务都会被取消并删除；已完成的结果不会从历史记录中删除。")
            }
        }
    }
}

// MARK: - 单个任务行

private struct JobRow: View {
    @ObservedObject var job: DetectionJob
    let session: AppSession
    let onViewResult: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            // 缩略图
            if let thumb = job.thumbnailImage {
                Image(uiImage: thumb)
                    .resizable().scaledToFill()
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(.systemGray5))
                    .frame(width: 56, height: 56)
                    .overlay(Image(systemName: "photo").foregroundColor(.secondary))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(job.capturedAt, style: .time).font(.subheadline.bold())
                Text(job.status.label)
                    .font(.caption)
                    .foregroundColor(statusColor(job.status))

                if case .processing(let p) = job.status, p.contains("%") {
                    let pct = Double(p.filter("0123456789".contains)) ?? 0
                    ProgressView(value: pct / 100).tint(.green).frame(width: 120)
                }

                // 已完成时显示病害统计（result 已释放，用 snapshot）
                if case .done = job.status, let stats = job.statsSnapshot {
                    let totalPct = stats.reduce(0) { $0 + $1.percentage }
                    let totalPx  = stats.reduce(0) { $0 + $1.pixelCount }
                    HStack(spacing: 4) {
                        Text(String(format: "病害 %.1f%%", totalPct))
                            .font(.caption2.bold())
                            .foregroundColor(totalPct > 20 ? .red : .green)
                        Text("·")
                            .font(.caption2).foregroundColor(.secondary)
                        Text("\(totalPx) px")
                            .font(.caption2).foregroundColor(.secondary)
                    }
                }
            }

            Spacer()

            // 操作按钮
            VStack(spacing: 6) {
                switch job.status {
                case .done:
                    Button {
                        AppLogger.shared.log("查看队列结果 \(job.contextLabel) id=\(job.id.uuidString.prefix(8))", category: .action)
                        onViewResult()
                    } label: {
                        Label("查看", systemImage: "eye.fill").font(.caption)
                    }
                    .buttonStyle(.borderedProminent).tint(.green).controlSize(.mini)

                    if let tid = job.taskId, let pid = job.plotId, session.isLoggedIn {
                        Button {
                            AppLogger.shared.log("点击队列上传 \(job.contextLabel) id=\(job.id.uuidString.prefix(8))", category: .action)
                            DetectionQueue.shared.upload(jobId: job.id, taskId: tid, plotId: pid)
                        } label: {
                            Label("上传", systemImage: "arrow.up.circle").font(.caption)
                        }
                        .buttonStyle(.borderedProminent).tint(.blue).controlSize(.mini)
                    }

                case .failed:
                    Button {
                        AppLogger.shared.log("点击重试 \(job.contextLabel) id=\(job.id.uuidString.prefix(8))", category: .action)
                        DetectionQueue.shared.retry(jobId: job.id)
                    } label: {
                        Label("重试", systemImage: "arrow.clockwise").font(.caption)
                    }
                    .buttonStyle(.borderedProminent).tint(.orange).controlSize(.mini)

                case .uploaded:
                    Label("已上传", systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundColor(.green)

                case .processing:
                    ProgressView().controlSize(.mini)

                default:
                    EmptyView()
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func statusColor(_ status: JobStatus) -> Color {
        switch status {
        case .pending:    return .secondary
        case .processing: return .orange
        case .done:       return .green
        case .failed:     return .red
        case .uploaded:   return .blue
        }
    }
}
