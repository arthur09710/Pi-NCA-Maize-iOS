import SwiftUI

// MARK: - 设置页面

struct SettingsView: View {
    @ObservedObject private var logger = AppLogger.shared
    @Environment(\.dismiss) private var dismiss
    @State private var showExport    = false
    @State private var exportItems: [Any] = []
    @State private var showClearConfirm = false

    @AppStorage(DisplayFilter.filterLowDabanKey) private var filterLowDaban: Bool = true
    @AppStorage(DisplayFilter.filterLowGrayKey)  private var filterLowGray:  Bool = true
    @AppStorage(DisplayFilter.filterLowWhiteKey) private var filterLowWhite: Bool = true

    @AppStorage(InferenceModeSettingsKeys.promptPolicy)
    private var promptPolicyRaw: String = InferenceModePromptPolicy.askEveryTime.rawValue
    @AppStorage(InferenceModeSettingsKeys.defaultMode)
    private var defaultModeRaw:  String = InferenceDefaultMode.background.rawValue

    // 存储管理
    @State private var historyBytes:  Int64 = 0
    @State private var queueBytes:    Int64 = 0
    @State private var usageLoading:  Bool  = false
    @State private var showClearQueueConfirm   = false
    @State private var showClearHistoryConfirm = false

    var body: some View {
        NavigationStack {
            Form {

                // ── 推理处理方式 ────────────────────────────────────
                Section {
                    Picker(selection: $promptPolicyRaw) {
                        ForEach(InferenceModePromptPolicy.allCases) { p in
                            Text(p.label).tag(p.rawValue)
                        }
                    } label: {
                        Label("询问处理方式", systemImage: "questionmark.bubble")
                    }

                    Picker(selection: $defaultModeRaw) {
                        ForEach(InferenceDefaultMode.allCases) { m in
                            Text(m.label).tag(m.rawValue)
                        }
                    } label: {
                        Label("默认处理方式", systemImage: "tray.full")
                    }
                } header: {
                    Text("推理处理方式")
                } footer: {
                    Text("「每次都询问」每张图片获取后都弹出选择。\n「每次开始推理询问一次」首次选择后，本次进入检测页期间不再询问。\n「不再询问」始终使用上面设置的默认方式。\n相册多选时一律使用后台处理。")
                }

                // ── 显示过滤 ────────────────────────────────────────
                Section {
                    Toggle(isOn: $filterLowDaban) {
                        Label("过滤大斑病低占比/低评级", systemImage: "line.3.horizontal.decrease.circle")
                    }
                    .tint(.green)
                    Toggle(isOn: $filterLowGray) {
                        Label("过滤灰斑病低占比", systemImage: "line.3.horizontal.decrease.circle")
                    }
                    .tint(.green)
                    Toggle(isOn: $filterLowWhite) {
                        Label("过滤白斑病低占比", systemImage: "line.3.horizontal.decrease.circle")
                    }
                    .tint(.green)
                } header: {
                    Text("显示过滤")
                } footer: {
                    Text("大斑：占比 < 1% 或评级 < 10 时不显示。\n灰斑 / 白斑：占比 < 0.5% 时不显示。\n避免低置信度误报污染结果页。")
                }

                // ── 调试 ────────────────────────────────────────────
                Section {
                    NavigationLink {
                        NCADebugView()
                    } label: {
                        Label("NCA 调试（各病害类别 steps）", systemImage: "slider.horizontal.3")
                    }
                } header: {
                    Text("调试")
                } footer: {
                    Text("调整 NCA 演化步数会改变病斑识别覆盖范围。修改后立即生效，下次推理使用新值。")
                }
                
                // ── 存储管理 ────────────────────────────────────────
                Section {
                    if usageLoading {
                        HStack {
                            Text("正在计算...").foregroundColor(.secondary)
                            Spacer()
                            ProgressView()
                        }
                    } else {
                        LabeledContent("检测历史") { Text(formatBytes(historyBytes)) }
                        LabeledContent("队列缓存") { Text(formatBytes(queueBytes)) }
                        LabeledContent("合计")     { Text(formatBytes(historyBytes + queueBytes)).bold() }
                    }
                    Button(role: .destructive) {
                        showClearQueueConfirm = true
                    } label: {
                        Label("清空队列缓存", systemImage: "tray")
                    }
                    .disabled(usageLoading)
                    Button(role: .destructive) {
                        showClearHistoryConfirm = true
                    } label: {
                        Label("清空所有检测历史", systemImage: "clock.badge.xmark")
                    }
                    .disabled(usageLoading)
                } header: {
                    HStack {
                        Text("存储管理")
                        Spacer()
                        Button { refreshDiskUsage() } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(usageLoading)
                    }
                } footer: {
                    Text("「队列缓存」是排队等待识别的图片占用。「检测历史」是已完成识别后保存在本地的结果（包括原图、叠加图、过程图）。")
                }

                // ── 关于 ────────────────────────────────────────────
                Section {
                    LabeledContent("当前版本",
                                   value: "\(AppVersionInfo.current) (Build \(AppVersionInfo.build))")
                    NavigationLink {
                        VersionHistoryView()
                    } label: {
                        Label("版本历史与更新说明", systemImage: "clock.arrow.circlepath")
                    }
                } header: {
                    Text("关于")
                }


                // ── 日志设置 ────────────────────────────────────────
                Section {
                    Toggle(isOn: $logger.isEnabled) {
                        Label("记录运行日志", systemImage: "doc.text.magnifyingglass")
                    }
                    .tint(.green)
                } header: {
                    Text("日志记录")
                } footer: {
                    Text("记录操作步骤、推理进度、内存警告及设备发热信息，用于问题排查。")
                }

                if logger.isEnabled {
                    Section("日志统计") {
                        LabeledContent("记录条数", value: "\(logger.entries.count) 条")
                        if let last = logger.entries.last {
                            LabeledContent("最新记录", value: last.formatted)
                                .font(.caption)
                        }
                    }

                    Section {
                        Button {
                            if let url = logger.exportURL() {
                                exportItems = [url]
                                showExport = true
                            }
                        } label: {
                            Label("导出日志文件", systemImage: "square.and.arrow.up")
                        }
                        .disabled(logger.entries.isEmpty)

                        Button(role: .destructive) {
                            showClearConfirm = true
                        } label: {
                            Label("清空日志", systemImage: "trash")
                        }
                        .disabled(logger.entries.isEmpty)
                    } header: {
                        Text("日志管理")
                    }

                    if !logger.entries.isEmpty {
                        Section("最近日志") {
                            ForEach(logger.entries.suffix(50).reversed(), id: \.timestamp) { entry in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.formatted)
                                        .font(.caption2.monospaced())
                                        .foregroundColor(entryColor(entry.category))
                                        .lineLimit(3)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showExport) {
                ShareSheet(items: exportItems)
            }
            .confirmationDialog("确认清空所有日志？", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("清空", role: .destructive) { logger.clear() }
                Button("取消", role: .cancel) {}
            }
            .confirmationDialog("确认清空队列缓存？", isPresented: $showClearQueueConfirm, titleVisibility: .visible) {
                Button("清空（包括正在处理）", role: .destructive) {
                    DetectionQueue.shared.clearAll()
                    QueuePersistence.purgeAll()
                    refreshDiskUsage()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("等待中与正在处理的任务都会被取消并删除")
            }
            .confirmationDialog("确认清空所有检测历史？", isPresented: $showClearHistoryConfirm, titleVisibility: .visible) {
                Button("清空（不可恢复）", role: .destructive) {
                    LocalResultStore.purgeAllHistory()
                    refreshDiskUsage()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("所有本地保存的检测结果（包括未上传的）会被永久删除。")
            }
            .onAppear { refreshDiskUsage() }
        }
    }

    private func refreshDiskUsage() {
        usageLoading = true
        Task.detached(priority: .userInitiated) {
            let h = LocalResultStore.historyDiskBytes()
            let q = QueuePersistence.totalDiskBytes()
            await MainActor.run {
                historyBytes = h
                queueBytes   = q
                usageLoading = false
            }
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func entryColor(_ category: LogCategory) -> Color {
        switch category {
        case .error:   return .red
        case .memory:  return .orange
        case .thermal: return .orange
        case .inference: return .blue
        case .upload:  return .green
        default:       return .primary
        }
    }
}

// ShareSheet reuse (if not already defined elsewhere)
private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
