import SwiftUI

// MARK: - 上传目标选择（历史记录上传 / 游客上传）

struct UploadTargetView: View {
    let folder:         URL
    let initialTaskId:  String?   // 拍摄时绑定的任务 ID（用于预选）
    let initialPlotId:  String?   // 拍摄时绑定的地块 ID（用于预选）
    let onDone:         () -> Void

    init(folder: URL, initialTaskId: String? = nil, initialPlotId: String? = nil, onDone: @escaping () -> Void) {
        self.folder        = folder
        self.initialTaskId = initialTaskId
        self.initialPlotId = initialPlotId
        self.onDone        = onDone
    }

    @EnvironmentObject var session: AppSession
    @Environment(\.dismiss) private var dismiss

    @State private var tasks:         [TaskItem] = []
    @State private var selectedTask:  TaskItem?
    @State private var selectedPlot:  PlotItem?
    @State private var isLoading      = false
    @State private var isUploading    = false
    @State private var errorMsg:      String?
    @State private var uploadProgress = 0.0
    @State private var showLogin      = false
    @State private var showAddPlot    = false

    /// 本地登录态：从 sheet 内登录时不影响全局 session，避免 ContentView 导航跳转
    @State private var localToken:    String?
    @State private var localUserInfo: UserInfo?

    private var effectiveIsLoggedIn: Bool { session.isLoggedIn || localToken != nil }

    var body: some View {
        NavigationStack {
            Form {
                if !effectiveIsLoggedIn {
                    Section {
                        Button { showLogin = true } label: {
                            Label("请先登录后再上传数据，点击此处登录",
                                  systemImage: "person.crop.circle.badge.exclamationmark")
                                .foregroundColor(.orange)
                        }
                    }
                } else {
                    Section("选择任务") {
                        if isLoading {
                            ProgressView("加载任务列表...")
                        } else if tasks.isEmpty {
                            Button("加载任务列表") { Task { await loadTasks() } }
                        } else {
                            Picker("任务", selection: $selectedTask) {
                                Text("请选择").tag(Optional<TaskItem>.none)
                                ForEach(tasks) { t in
                                    Text(t.name).tag(Optional(t))
                                }
                            }
                            .pickerStyle(.menu)
                        }
                    }

                    if let task = selectedTask {
                        Section {
                            let plots = task.roiPolygonList ?? []
                            if plots.isEmpty {
                                Text("该任务暂无地块").foregroundColor(.secondary).font(.caption)
                            } else {
                                Picker("地块", selection: $selectedPlot) {
                                    Text("请选择").tag(Optional<PlotItem>.none)
                                    ForEach(plots) { p in
                                        Text(p.displayName).tag(Optional(p))
                                    }
                                }
                                .pickerStyle(.menu)
                            }

//                            Button {
//                                showAddPlot = true
//                            } label: {
//                                Label("新增地块", systemImage: "plus.circle")
//                                    .foregroundColor(.green)
//                            }
                        } header: {
                            Text("选择地块")
                        }
                    }

                    if let err = errorMsg {
                        Section {
                            Label(err, systemImage: "exclamationmark.circle")
                                .foregroundColor(.red)
                        }
                    }

                    Section {
                        Button {
                            Task { await startUpload() }
                        } label: {
                            if isUploading {
                                HStack {
                                    ProgressView()
                                    Text(String(format: "上传中 %.0f%%", uploadProgress * 100))
                                }
                            } else {
                                Label("开始上传", systemImage: "icloud.and.arrow.up")
                            }
                        }
                        .disabled(isUploading || selectedTask == nil || selectedPlot == nil)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .navigationTitle("上传到服务器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .task { await loadTasks() }
            .sheet(isPresented: $showLogin) {
                // 传入 callback，登录成功后仅更新本地 token，不触发全局 ContentView 跳转
                LoginView(onLoginSuccess: { token, userInfo in
                    localToken    = token
                    localUserInfo = userInfo
                    APIClient.shared.setToken(token)
                    showLogin = false
                    Task { await loadTasks() }
                })
                .environmentObject(session)
            }
            .sheet(isPresented: $showAddPlot) {
                if let task = selectedTask {
                    AddPlotView(task: task) { newPlot in
                        // 新增成功后刷新任务列表并自动选中新地块
                        Task {
                            await loadTasks()
                            if let updated = tasks.first(where: { $0.id == task.id }),
                               let found = updated.roiPolygonList?.first(where: { $0.id == newPlot.id }) {
                                selectedTask = updated
                                selectedPlot = found
                            }
                        }
                    }
                    .environmentObject(session)
                }
            }
        }
    }

    private func loadTasks() async {
        guard effectiveIsLoggedIn else { return }
        if let t = localToken, !session.isLoggedIn { APIClient.shared.setToken(t) }
        isLoading = true
        defer { isLoading = false }
        do {
            tasks = try await APIClient.shared.fetchTaskList()
            // 预选拍摄时绑定的任务 / 地块
            if selectedTask == nil, let tid = initialTaskId {
                selectedTask = tasks.first { $0.id == tid }
            }
            if selectedPlot == nil, let pid = initialPlotId, let task = selectedTask {
                selectedPlot = task.roiPolygonList?.first { $0.id == pid }
            }
        } catch {
            errorMsg = error.localizedDescription
        }
    }

    private func startUpload() async {
        guard let task = selectedTask, let plot = selectedPlot else { return }

        isUploading = true
        errorMsg    = nil
        defer { isUploading = false }

        if let t = localToken, !session.isLoggedIn { APIClient.shared.setToken(t) }

        guard let meta = LocalResultStore.loadMetadata(from: folder) else {
            errorMsg = "无法读取本地数据"; return
        }

        do {
            let uploadFolder = try buildUploadFolderFromSaved(
                folder: folder, meta: meta,
                taskId: task.id, plotId: plot.id,
                taskName: task.name, plotName: plot.displayName)
            defer { try? FileManager.default.removeItem(at: uploadFolder) }
            try await ChunkedUploader.shared.upload(
                folder: uploadFolder, taskId: task.id, plotId: plot.id
            ) { p in Task { @MainActor in uploadProgress = p } }

            LocalResultStore.markUploaded(folder: folder,
                taskId: task.id, taskName: task.name,
                plotId: plot.id, plotName: plot.displayName)

            AppLogger.shared.log("上传成功 任务:\(task.name) 地块:\(plot.displayName)", category: .upload)

            // 问题7：如果是从游客 sheet 内登录后上传成功，现在同步到全局 session（此时再导航是预期行为）
            if let t = localToken, let u = localUserInfo, !session.isLoggedIn {
                await MainActor.run { session.didLogin(token: t, user: u) }
            }

            onDone()
            dismiss()
        } catch {
            errorMsg = error.localizedDescription
            AppLogger.shared.log("上传失败：\(error.localizedDescription)", category: .error)
        }
    }

    // 从已保存的 folder 重新构建 ZIP 目标目录
    private func buildUploadFolderFromSaved(folder: URL, meta: ResultMetadata,
                                             taskId: String, plotId: String,
                                             taskName: String, plotName: String) throws -> URL {
        let f  = DateFormatter(); f.dateFormat = "yyyyMMddHHmmss"
        let stamp = f.string(from: meta.capturedAt)

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(meta.jobId + "_upload2")
        let fm = FileManager.default
        try? fm.removeItem(at: tmpDir)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let plantDir = tmpDir.appendingPathComponent("001")
        try fm.createDirectory(at: plantDir, withIntermediateDirectories: true)

        let origSrc = folder.appendingPathComponent("original.jpg")
        let resSrc  = folder.appendingPathComponent("overlay.jpg")
        if fm.fileExists(atPath: origSrc.path) {
            try fm.copyItem(at: origSrc, to: plantDir.appendingPathComponent("RGB-\(stamp).jpg"))
        }
        if fm.fileExists(atPath: resSrc.path) {
            try fm.copyItem(at: resSrc, to: plantDir.appendingPathComponent("Result-\(stamp).jpg"))
        }

        // 严重度评级（按 className 命名；未检出写 null）
        var ratings: [String: Any] = [:]
        for s in meta.diseaseStats {
            if let r = s.severityRating {
                ratings[s.className] = r
            } else {
                ratings[s.className] = NSNull()
            }
        }
        var captureDict: [String: Any] = [
            "taskId":    taskId,
            "roiId":     plotId,
            "taskName":  taskName,
            "plotName":  plotName,
            "timestamp": stamp,
            "plantCount": 1,
            "longitude": meta.longitude ?? 0,
            "latitude":  meta.latitude  ?? 0,
            "altitude":  meta.altitude  ?? 0,
            "severityRatings": ratings,
        ]
        if let note = meta.note, !note.isEmpty {
            captureDict["note"] = note
        }
        let captureData = try JSONSerialization.data(withJSONObject: captureDict, options: .prettyPrinted)
        try captureData.write(to: tmpDir.appendingPathComponent("capture.json"))

        // CSV 与 LocalResultStore.buildCSV 保持同列结构
        let header = "date,stamp,serial,longitude,latitude,altitude,diseaseTotal,"
            + "cls1_pct,cls2_pct,cls3_pct,cls1_rating,cls2_rating,cls3_rating,processingTime,note"
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
        let dateStr = df.string(from: meta.capturedAt)
        let lon  = meta.longitude.map { String(format: "%.6f", $0) } ?? ""
        let lat  = meta.latitude.map  { String(format: "%.6f", $0) } ?? ""
        let alt  = meta.altitude.map  { String(format: "%.1f", $0) } ?? ""
        let cls1 = meta.diseaseStats.first { $0.classIndex == 1 }?.percentage ?? 0
        let cls2 = meta.diseaseStats.first { $0.classIndex == 2 }?.percentage ?? 0
        let cls3 = meta.diseaseStats.first { $0.classIndex == 3 }?.percentage ?? 0
        let r1 = meta.diseaseStats.first { $0.classIndex == 1 }?.severityRating.map(String.init) ?? ""
        let r2 = meta.diseaseStats.first { $0.classIndex == 2 }?.severityRating.map(String.init) ?? ""
        let r3 = meta.diseaseStats.first { $0.classIndex == 3 }?.severityRating.map(String.init) ?? ""
        let noteCol = LocalResultStore.csvEscape(meta.note)
        let row = "\(dateStr),\(stamp),001,\(lon),\(lat),\(alt),"
            + String(format: "%.4f,%.4f,%.4f,%.4f,", meta.totalDisease, cls1, cls2, cls3)
            + "\(r1),\(r2),\(r3),"
            + String(format: "%.3f,", meta.processingTime) + noteCol
        if let csvData = (header + "\n" + row + "\n").data(using: .utf8) {
            try csvData.write(to: tmpDir.appendingPathComponent("data-\(stamp).csv"))
        }

        return tmpDir
    }
}

// MARK: - 新增地块视图

struct AddPlotView: View {
    let task: TaskItem
    let onAdded: (PlotItem) -> Void

    @EnvironmentObject var session: AppSession
    @Environment(\.dismiss) private var dismiss

    @State private var name     = ""
    @State private var rowStr   = ""
    @State private var colStr   = ""
    @State private var material = ""
    @State private var isAdding = false
    @State private var errorMsg: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("地块信息") {
                    TextField("地块名称（必填）", text: $name)
                    TextField("行号（可选）", text: $rowStr)
                        .keyboardType(.numberPad)
                    TextField("列号（可选）", text: $colStr)
                        .keyboardType(.numberPad)
                    TextField("材料号（可选）", text: $material)
                }

                if let err = errorMsg {
                    Section {
                        Label(err, systemImage: "exclamationmark.circle")
                            .foregroundColor(.red)
                    }
                }

                Section {
                    Button {
                        Task { await addPlot() }
                    } label: {
                        if isAdding {
                            HStack { ProgressView(); Text("新增中...") }
                        } else {
                            Label("确认新增", systemImage: "plus.circle.fill")
                        }
                    }
                    .disabled(isAdding || name.trimmingCharacters(in: .whitespaces).isEmpty)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
            }
//            .navigationTitle("新增地块")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func addPlot() async {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        guard !trimmedName.isEmpty else { return }
        isAdding = true
        errorMsg = nil
        defer { isAdding = false }
        do {
            let newPlot = try await APIClient.shared.addPlot(
                taskId:   task.id,
                name:     trimmedName,
                row:      Int(rowStr),
                column:   Int(colStr),
                material: material.isEmpty ? nil : material
            )
            AppLogger.shared.log("新增地块成功：\(trimmedName) taskId=\(task.id)", category: .action)
            onAdded(newPlot)
            dismiss()
        } catch {
            errorMsg = error.localizedDescription
        }
    }
}
