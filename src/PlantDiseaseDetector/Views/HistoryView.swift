import SwiftUI

// MARK: - 检测历史列表

// sheet(item:) 需要 Identifiable 包装
private struct UploadFolderItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct HistoryView: View {
    @EnvironmentObject var session: AppSession
    @State private var entries: [(folder: URL, meta: ResultMetadata)] = []
    @State private var uploadTarget: UploadFolderItem?   // 用 sheet(item:) 避免空白弹窗

    var body: some View {
        Group {
            if entries.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "tray").font(.system(size: 44)).foregroundColor(.secondary)
                    Text("暂无检测记录").foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(entries, id: \.folder) { entry in
                        NavigationLink {
                            HistoryDetailView(folder: entry.folder, meta: entry.meta)
                                .environmentObject(session)
                        } label: {
                            HistoryRow(folder: entry.folder, meta: entry.meta)
                        }
                    }
                    .onDelete(perform: deleteEntries)
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("检测历史")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .onAppear { loadEntries() }
        .sheet(item: $uploadTarget) { item in
            UploadTargetView(folder: item.url) {
                uploadTarget = nil
                loadEntries()
            }
            .environmentObject(session)
        }
    }

    private func loadEntries() { entries = LocalResultStore.listAll() }

    private func deleteEntries(at offsets: IndexSet) {
        for i in offsets { try? LocalResultStore.delete(folder: entries[i].folder) }
        entries.remove(atOffsets: offsets)
    }
}

// MARK: - 历史记录行

private struct HistoryRow: View {
    let folder: URL
    let meta:   ResultMetadata

    var body: some View {
        HStack(spacing: 12) {
            // 缩略图
            thumbnailView
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
                Text(contextLabel).font(.subheadline.bold()).lineLimit(1)
                Text(dateLabel).font(.caption).foregroundColor(.secondary)
                HStack(spacing: 8) {
                    DiseaseLabel(pct: meta.totalDisease)
                    Spacer()
                    StatusBadge(isUploaded: meta.isUploaded)
                }
                if let dest = uploadedDestination {
                    Text(dest)
                        .font(.caption2)
                        .foregroundColor(.blue)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var thumbnailView: some View {
        let overlayURL = folder.appendingPathComponent("overlay.jpg")
        if let img = UIImage(contentsOfFile: overlayURL.path) {
            return AnyView(Image(uiImage: img).resizable().scaledToFill())
        } else {
            return AnyView(Color.gray.opacity(0.3).overlay(Image(systemName: "photo").foregroundColor(.secondary)))
        }
    }

    private var contextLabel: String {
        if let t = meta.taskName, let p = meta.plotName { return "\(t) · \(p)" }
        if let t = meta.taskId,   let p = meta.plotId   { return "\(t) · \(p)" }
        // taskName 有值但 plotName 为 nil（快速拍摄情况）
        if let t = meta.taskName { return t }
        return "游客拍摄"
    }

    private var uploadedDestination: String? {
        guard meta.isUploaded else { return nil }
        let t = meta.uploadedTaskName ?? meta.uploadedTaskId
        let p = meta.uploadedPlotName ?? meta.uploadedPlotId
        if let t, let p { return "→ \(t) · \(p)" }
        if let t { return "→ \(t)" }
        return nil
    }

    private var dateLabel: String {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: meta.capturedAt)
    }
}

// MARK: - 历史详情页

struct HistoryDetailView: View {
    let folder: URL
    let meta:   ResultMetadata

    @EnvironmentObject var session: AppSession
    @State private var steps: [StepImage] = []
    @State private var currentStep = 0
    @State private var showShareSheet  = false
    @State private var shareItems: [Any] = []
    @State private var showUploadSheet = false
    @State private var isUploaded:     Bool   // 本地跟踪已上传状态
    @State private var noteText: String = ""
    @State private var noteSaved: Bool = true
    @State private var exporting = false

    init(folder: URL, meta: ResultMetadata) {
        self.folder = folder
        self.meta   = meta
        _isUploaded = State(initialValue: meta.isUploaded)
    }

    private var isLastStep: Bool { currentStep == steps.count - 1 }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {

                // ── 步骤图图库 ────────────────────────────────────────
                if !steps.isEmpty {
                    VStack(spacing: 0) {
                        // 导航栏
                        HStack(spacing: 12) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    currentStep = max(0, currentStep - 1)
                                }
                            } label: {
                                Image(systemName: "chevron.left.circle.fill")
                                    .font(.title2)
                                    .foregroundColor(currentStep > 0 ? .white : .white.opacity(0.25))
                            }
                            .disabled(currentStep == 0)

                            Spacer()
                            VStack(spacing: 2) {
                                Text(steps[currentStep].title)
                                    .font(.subheadline.bold())
                                    .foregroundColor(.white)
                                Text("\(currentStep + 1) / \(steps.count)")
                                    .font(.caption2)
                                    .foregroundColor(.white.opacity(0.6))
                            }
                            Spacer()

                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    currentStep = min(steps.count - 1, currentStep + 1)
                                }
                            } label: {
                                Image(systemName: "chevron.right.circle.fill")
                                    .font(.title2)
                                    .foregroundColor(currentStep < steps.count - 1 ? .white : .white.opacity(0.25))
                            }
                            .disabled(currentStep == steps.count - 1)
                        }
                        .padding(.horizontal, 20).padding(.vertical, 10)
                        .background(Color.black.opacity(0.55))

                        // 图像（"分段预测"步骤等比缩到 1/3 显示，画布同步缩小）
                        GeometryReader { geo in
                            let isSeg = steps[currentStep].title == "分段预测"
                            let img   = steps[currentStep].image
                            let containerW = geo.size.width
                            let imageAspect = max(img.size.height, 1) / max(img.size.width, 1)
                            let displayW = isSeg ? containerW / 3.0 : containerW
                            let displayH = displayW * imageAspect

                            ZStack(alignment: .bottomTrailing) {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: displayW, height: displayH)
                                    .id(currentStep)
                                    .transition(.opacity)
                                    .animation(.easeInOut(duration: 0.2), value: currentStep)

                                if isLastStep {
                                    Text("识别结果")
                                        .font(.caption2.bold())
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 8).padding(.vertical, 4)
                                        .background(Color.green.opacity(0.8))
                                        .clipShape(Capsule())
                                        .padding(8)
                                }
                            }
                            .frame(width: containerW, height: displayH, alignment: .center)
                            .background(Color.black)
                        }
                        .aspectRatio(
                            steps[currentStep].title == "分段预测"
                                ? (3.0 * max(steps[currentStep].image.size.width, 1)
                                      / max(steps[currentStep].image.size.height, 1))
                                : (max(steps[currentStep].image.size.width, 1)
                                      / max(steps[currentStep].image.size.height, 1)),
                            contentMode: .fit
                        )

                        // 指示点
                        HStack(spacing: 6) {
                            ForEach(0..<steps.count, id: \.self) { i in
                                Circle()
                                    .fill(i == currentStep ? Color.white : Color.white.opacity(0.3))
                                    .frame(width: i == currentStep ? 8 : 5,
                                           height: i == currentStep ? 8 : 5)
                                    .animation(.easeInOut(duration: 0.15), value: currentStep)
                            }
                        }
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(Color.black.opacity(0.55))
                    }
                    .gesture(DragGesture(minimumDistance: 30).onEnded { value in
                        if value.translation.width < -30, currentStep < steps.count - 1 {
                            withAnimation(.easeInOut(duration: 0.2)) { currentStep += 1 }
                        } else if value.translation.width > 30, currentStep > 0 {
                            withAnimation(.easeInOut(duration: 0.2)) { currentStep -= 1 }
                        }
                    })
                }

                Divider()

                // ── 图例 ─────────────────────────────────────────────
                HStack(spacing: 16) {
                    ForEach(DiseaseClass.allCases.filter { $0 != .background }, id: \.rawValue) { cls in
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color(cls.color.withAlphaComponent(1.0)))
                                .frame(width: 14, height: 14)
                            Text(cls.name).font(.caption2).foregroundColor(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)

                Divider()

                // ── 病害统计行（按设置过滤）─────────────────────────
                let visibleStats = DisplayFilter.apply(meta.diseaseStats)
                if visibleStats.isEmpty || visibleStats.allSatisfy({ $0.percentage == 0 }) {
                    HStack {
                        Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                        Text("未检测到明显病害").foregroundColor(.secondary)
                    }
                    .padding()
                } else {
                    VStack(spacing: 0) {
                        ForEach(visibleStats.filter { $0.pixelCount > 0 }, id: \.classIndex) { s in
                            HistoryStatRow(stat: s)
                            Divider().padding(.leading, 16)
                        }
                    }
                }

                // ── 严重程度评估 ──────────────────────────────────────
                HistorySeverityCard(totalDisease: meta.totalDisease)
                    .padding(.horizontal, 16).padding(.vertical, 12)

                Divider()

                // ── 元数据信息 ────────────────────────────────────────
                VStack(alignment: .leading, spacing: 10) {
                    infoRow(icon: "leaf.fill",        label: "地块", value: contextLabel)
                    infoRow(icon: "clock",            label: "时间", value: fullDateLabel)
                    infoRow(icon: "waveform.path.ecg",label: "耗时", value: String(format: "%.2f 秒", meta.processingTime))
                    infoRow(icon: "chart.pie.fill",   label: "总病害", value: String(format: "%.1f%%", meta.totalDisease))
                    if let lon = meta.longitude, let lat = meta.latitude {
                        infoRow(icon: "location.fill", label: "坐标",
                                value: String(format: "%.5f, %.5f", lat, lon))
                    }
                    if let uploadLabel = uploadedLabel {
                        infoRow(icon: "icloud.fill", label: "已上传至", value: uploadLabel)
                            .foregroundColor(.blue)
                    }
                }
                .padding()
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal).padding(.top, 8)

                // ── 操作按钮 ─────────────────────────────────────────
                VStack(spacing: 10) {
                    // 备注（历史详情也能编辑）
                    NoteEditorBlock(
                        text: $noteText,
                        saved: $noteSaved,
                        onSave: {
                            LocalResultStore.updateNote(folder: folder, note: noteText)
                            noteSaved = true
                        }
                    )

                    // 上传
                    if !isUploaded {
                        Button {
                            AppLogger.shared.log("点击上传到服务器（历史详情）\(contextLabel)", category: .action)
                            showUploadSheet = true
                        } label: {
                            Label("上传到服务器", systemImage: "icloud.and.arrow.up")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding()
                                .background(Color.green)
                                .foregroundColor(.black)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                    } else {
                        Label("已上传", systemImage: "checkmark.icloud.fill")
                            .foregroundColor(.green).font(.subheadline)
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }

                    // 导出（含图像+CSV+capture.json，不加密 ZIP）
                    Button {
                        guard !exporting else { return }
                        exporting = true
                        if !noteSaved {
                            LocalResultStore.updateNote(folder: folder, note: noteText)
                            noteSaved = true
                        }
                        DispatchQueue.global(qos: .userInitiated).async {
                            guard let m = LocalResultStore.loadMetadata(from: folder) else {
                                DispatchQueue.main.async { exporting = false }; return
                            }
                            do {
                                let zip = try ExportHelper.makeExportZip(savedFolder: folder, meta: m)
                                DispatchQueue.main.async {
                                    ExportHelper.share(zip)
                                    exporting = false
                                }
                            } catch {
                                DispatchQueue.main.async { exporting = false }
                            }
                        }
                    } label: {
                        HStack {
                            if exporting {
                                ProgressView().scaleEffect(0.7)
                                Text("正在打包…")
                            } else {
                                Label("导出（含图像+CSV+capture.json）", systemImage: "square.and.arrow.up")
                            }
                        }
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color(.systemGray5))
                        .foregroundColor(.primary)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .disabled(exporting)

                    // 保存当前图片到相册
                    Button {
                        if !steps.isEmpty {
                            UIImageWriteToSavedPhotosAlbum(steps[currentStep].image, nil, nil, nil)
                        }
                    } label: {
                        Label("保存当前图片", systemImage: "square.and.arrow.down")
                            .font(.subheadline)
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color(.systemGray5))
                            .foregroundColor(.primary)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .disabled(steps.isEmpty)
                }
                .padding(.horizontal).padding(.vertical, 12)
                .onAppear {
                    if let m = LocalResultStore.loadMetadata(from: folder) {
                        noteText = m.note ?? ""
                        noteSaved = true
                    }
                }

                Spacer(minLength: 40)
            }
        }
        .navigationTitle("检测详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    shareItems = buildShareItems()
                    showShareSheet = true
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        }
        .sheet(isPresented: $showShareSheet) {
            ShareSheet(items: shareItems)
        }
        .sheet(isPresented: $showUploadSheet) {
            UploadTargetView(
                folder: folder,
                initialTaskId: meta.taskId,
                initialPlotId: meta.plotId
            ) {
                isUploaded = true
                showUploadSheet = false
            }
            .environmentObject(session)
        }
        .onAppear {
            steps = LocalResultStore.loadStepImages(from: folder)
            currentStep = max(0, steps.count - 1)
        }
    }

    // MARK: - 构建分享内容

    private func buildShareItems() -> [Any] {
        var items: [Any] = []

        // 结果叠加图（优先分享）
        if let overlay = UIImage(contentsOfFile: folder.appendingPathComponent("overlay.jpg").path) {
            items.append(overlay)
        }

        // 原图
        if let original = UIImage(contentsOfFile: folder.appendingPathComponent("original.jpg").path) {
            items.append(original)
        }

        // 文字摘要
        items.append(buildSummaryText())

        // CSV 文件
        if let csvURL = LocalResultStore.csvURL(from: folder) {
            items.append(csvURL)
        }

        return items
    }

    private func buildSummaryText() -> String {
        var lines: [String] = ["【病株检测报告】"]
        lines.append("检测时间：\(fullDateLabel)")
        lines.append("地块信息：\(contextLabel)")
        lines.append(String(format: "总病害面积：%.1f%%", meta.totalDisease))
        if !meta.diseaseStats.isEmpty {
            lines.append("──────────────")
            for s in meta.diseaseStats where s.pixelCount > 0 {
                let ratingPart: String = {
                    guard let r = s.severityRating else { return "" }
                    return "  评级 \(r)/\(s.resolvedScale)"
                }()
                lines.append(String(format: "  %@：%.2f%%%@", s.className, s.percentage, ratingPart))
            }
        }
        if let lon = meta.longitude, let lat = meta.latitude {
            lines.append(String(format: "坐标：%.5f, %.5f", lat, lon))
        }
        lines.append(String(format: "推理耗时：%.2f 秒", meta.processingTime))
        return lines.joined(separator: "\n")
    }

    // MARK: - 辅助

    private func infoRow(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundColor(.green).frame(width: 20)
            Text(label).foregroundColor(.secondary).font(.subheadline)
            Spacer()
            Text(value).font(.subheadline).multilineTextAlignment(.trailing)
        }
    }

    private var contextLabel: String {
        if let t = meta.taskName, let p = meta.plotName { return "\(t) · \(p)" }
        if let t = meta.taskId,   let p = meta.plotId   { return "\(t) · \(p)" }
        if let t = meta.taskName { return t }
        return "游客拍摄"
    }

    private var uploadedLabel: String? {
        guard meta.isUploaded else { return nil }
        let t = meta.uploadedTaskName ?? meta.uploadedTaskId
        let p = meta.uploadedPlotName ?? meta.uploadedPlotId
        if let t, let p { return "\(t) · \(p)" }
        if let t { return t }
        return "已上传"
    }

    private var fullDateLabel: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: meta.capturedAt)
    }
}

// MARK: - 分享 Sheet（UIActivityViewController 包装）

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - 历史详情用统计行

private struct HistoryStatRow: View {
    let stat: ResultMetadata.StatEntry

    private var color: Color {
        switch stat.classIndex {
        case 1: return Color(red: 0.9, green: 0.15, blue: 0.15)
        case 2: return Color(red: 1.0, green: 0.75, blue: 0.0)
        case 3: return Color(red: 0.85, green: 0.85, blue: 1.0)
        default: return .gray
        }
    }

    private func percentColor(pct: Float) -> Color {
        switch pct {
        case ..<5:  return .green
        case ..<15: return .yellow
        case ..<30: return .orange
        default:    return .red
        }
    }

    private func ratingColor(rating: Int, scale: Int) -> Color {
        let ratio = Double(rating) / Double(scale)
        switch ratio {
        case ..<0.20: return .green
        case ..<0.40: return .yellow
        case ..<0.70: return .orange
        default:      return .red
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 4)
                .fill(color)
                .frame(width: 6, height: 44)

            VStack(alignment: .leading, spacing: 3) {
                Text(stat.className).font(.subheadline.bold())
                HStack(spacing: 6) {
                    Text(String(format: "%.1f%%", stat.percentage))
                        .font(.caption.monospacedDigit().bold())
                        .foregroundColor(percentColor(pct: stat.percentage))
                    Text("·").font(.caption).foregroundColor(.secondary)
                    Text("\(stat.pixelCount) 像素")
                        .font(.caption).foregroundColor(.secondary)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                if let rating = stat.severityRating {
                    let scale = stat.resolvedScale
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("\(rating)")
                            .font(.title2.bold().monospacedDigit())
                            .foregroundColor(ratingColor(rating: rating, scale: scale))
                        Text("/\(scale)")
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                    }
                    Text("严重度评级")
                        .font(.caption2).foregroundColor(.secondary)
                } else {
                    Text("未检出")
                        .font(.subheadline.bold())
                        .foregroundColor(.secondary)
                    Text("严重度评级")
                        .font(.caption2).foregroundColor(.secondary)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }
}

// MARK: - 历史详情用严重程度卡片

private struct HistorySeverityCard: View {
    let totalDisease: Float

    private var level: (text: String, color: Color, icon: String) {
        switch totalDisease {
        case ..<3:  return ("健康", .green, "leaf.fill")
        case ..<10: return ("轻度感染", .yellow, "exclamationmark.circle")
        case ..<25: return ("中度感染", .orange, "exclamationmark.triangle")
        default:    return ("重度感染", .red, "xmark.octagon")
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: level.icon).font(.title2).foregroundColor(level.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(level.text).font(.headline).foregroundColor(level.color)
                Text("总病害面积占比 \(String(format: "%.1f", totalDisease))%")
                    .font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            ZStack(alignment: .leading) {
                Capsule().fill(Color(.systemGray5)).frame(width: 80, height: 8)
                Capsule()
                    .fill(level.color)
                    .frame(width: min(80, CGFloat(totalDisease / 100) * 80 * 3), height: 8)
                    .animation(.easeOut, value: totalDisease)
            }
        }
        .padding(12)
        .background(Color(.systemGray6))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - 辅助组件

private struct DiseaseLabel: View {
    let pct: Float
    var body: some View {
        Text(String(format: "病害 %.1f%%", pct))
            .font(.caption2.bold())
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(pct > 20 ? Color.red.opacity(0.15) : Color.green.opacity(0.15))
            .foregroundColor(pct > 20 ? .red : .green)
            .clipShape(Capsule())
    }
}

private struct StatusBadge: View {
    let isUploaded: Bool
    var body: some View {
        Label(isUploaded ? "已上传" : "未上传",
              systemImage: isUploaded ? "icloud.fill" : "icloud.slash")
            .font(.caption2)
            .foregroundColor(isUploaded ? .blue : .secondary)
    }
}
