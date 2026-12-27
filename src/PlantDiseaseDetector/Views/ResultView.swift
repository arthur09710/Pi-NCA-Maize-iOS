import SwiftUI

// MARK: - 结果展示视图

struct ResultView: View {

    let result: SegmentationResult
    let onRetake: () -> Void
    /// 可选：关联的检测任务（用于在结果页直接上传）
    var job: DetectionJob? = nil

    @EnvironmentObject var session: AppSession
    @State private var showUploadSheet = false
    @State private var isUploaded: Bool
    @State private var noteText: String = ""
    @State private var noteSaved: Bool = true
    @State private var exporting = false

    // 当前显示的步骤（默认显示最后一步：识别结果）
    @State private var currentStep: Int
    @State private var overlayOpacity: Double = 0.8
    @State private var dragOffset: CGFloat = 0

    init(result: SegmentationResult, onRetake: @escaping () -> Void, job: DetectionJob? = nil) {
        self.result   = result
        self.onRetake = onRetake
        self.job      = job
        _currentStep  = State(initialValue: max(0, result.steps.count - 1))
        _isUploaded   = State(initialValue: job?.status == .uploaded)
    }

    private var steps: [StepImage] { result.steps }
    private var isLastStep: Bool { currentStep == steps.count - 1 }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {

                // ── 标题栏 ───────────────────────────────────────────
                HStack {
                    Text("检测结果")
                        .font(.headline)
                    Spacer()
                    Text(String(format: "%.1fs", result.processingTime))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                // ── 步骤切换图像区 ────────────────────────────────────
                VStack(spacing: 0) {
                    // 步骤导航栏
                    HStack(spacing: 12) {
                        // 向左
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

                        // 步骤名称 + 页码
                        VStack(spacing: 2) {
                            Text(steps[currentStep].title)
                                .font(.subheadline.bold())
                                .foregroundColor(.white)
                            Text("\(currentStep + 1) / \(steps.count)")
                                .font(.caption2)
                                .foregroundColor(.white.opacity(0.60))
                        }

                        Spacer()

                        // 向右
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
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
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
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.green.opacity(0.8))
                                    .clipShape(Capsule())
                                    .padding(8)
                            }
                        }
                        .frame(width: containerW, height: displayH, alignment: .center)
                        .background(Color.black)
                    }
                    // GeometryReader 没有自身高度，得用 aspectRatio 把外层撑起来
                    .aspectRatio(
                        steps[currentStep].title == "分段预测"
                            ? (3.0 * max(steps[currentStep].image.size.width, 1)
                                  / max(steps[currentStep].image.size.height, 1))
                            : (max(steps[currentStep].image.size.width, 1)
                                  / max(steps[currentStep].image.size.height, 1)),
                        contentMode: .fit
                    )

                    // 步骤指示点
                    HStack(spacing: 6) {
                        ForEach(0..<steps.count, id: \.self) { i in
                            Circle()
                                .fill(i == currentStep ? Color.white : Color.white.opacity(0.30))
                                .frame(width: i == currentStep ? 8 : 5,
                                       height: i == currentStep ? 8 : 5)
                                .animation(.easeInOut(duration: 0.15), value: currentStep)
                        }
                    }
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(Color.black.opacity(0.55))
                }
                .clipShape(RoundedRectangle(cornerRadius: 0))
                // 左右滑动手势
                .gesture(
                    DragGesture(minimumDistance: 30)
                        .onEnded { value in
                            let dx = value.translation.width
                            if dx < -30 && currentStep < steps.count - 1 {
                                withAnimation(.easeInOut(duration: 0.2)) { currentStep += 1 }
                            } else if dx > 30 && currentStep > 0 {
                                withAnimation(.easeInOut(duration: 0.2)) { currentStep -= 1 }
                            }
                        }
                )

                Divider()

                // ── 图例 ─────────────────────────────────────────────
                HStack(spacing: 16) {
                    ForEach(DiseaseClass.allCases.filter { $0 != .background }, id: \.rawValue) { cls in
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color(cls.color.withAlphaComponent(1.0)))
                                .frame(width: 14, height: 14)
                            Text(cls.name)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                Divider()

                // ── 统计数据 ─────────────────────────────────────────
                let visibleStats = DisplayFilter.apply(result.stats)
                if visibleStats.isEmpty || visibleStats.allSatisfy({ $0.pixelCount == 0 }) {
                    HStack {
                        Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                        Text("未检测到明显病害").foregroundColor(.secondary)
                    }
                    .padding()
                } else {
                    VStack(spacing: 0) {
                        ForEach(visibleStats, id: \.classIndex) { stat in
                            if stat.pixelCount > 0 {
                                StatRow(stat: stat)
                                Divider().padding(.leading, 16)
                            }
                        }
                    }
                }

                // ── 严重程度评估 ──────────────────────────────────────
                SeverityCard(stats: visibleStats)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)

                Divider()

                // ── 耗时详情 ─────────────────────────────────────────
                TimingCard(timings: result.stepTimings, total: result.processingTime)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)

                Divider()

                // ── 操作按钮 ─────────────────────────────────────────
                VStack(spacing: 10) {
                    HStack(spacing: 12) {
                        Button {
                            UIImageWriteToSavedPhotosAlbum(steps[currentStep].image, nil, nil, nil)
                        } label: {
                            Label("保存图片", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color(.systemGray5))
                                .foregroundColor(.primary)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }

                        Button { onRetake() } label: {
                            Label("返回首页", systemImage: "house")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color.green)
                                .foregroundColor(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }

                    // 备注 + 上传 + 导出：仅当有关联已保存 job 时显示
                    if let job, let folder = job.savedFolderURL {
                        NoteEditorBlock(
                            text: $noteText,
                            saved: $noteSaved,
                            onSave: {
                                LocalResultStore.updateNote(folder: folder, note: noteText)
                                noteSaved = true
                            }
                        )
                        .onAppear {
                            // 首次出现时读盘
                            if let m = LocalResultStore.loadMetadata(from: folder) {
                                noteText = m.note ?? ""
                                noteSaved = true
                            }
                        }

                        if isUploaded {
                            Label("已上传", systemImage: "checkmark.icloud.fill")
                                .foregroundColor(.green)
                                .font(.subheadline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color(.secondarySystemBackground))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        } else {
                            Button { showUploadSheet = true } label: {
                                Label("上传到服务器", systemImage: "icloud.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(Color.blue.opacity(0.85))
                                    .foregroundColor(.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                        }

                        Button {
                            guard !exporting else { return }
                            exporting = true
                            // 先保存当前备注再导出，确保备注进入 ZIP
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
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color(.systemGray5))
                            .foregroundColor(.primary)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .disabled(exporting)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .sheet(isPresented: $showUploadSheet) {
            if let job, let folder = job.savedFolderURL {
                UploadTargetView(
                    folder: folder,
                    initialTaskId: job.taskId,
                    initialPlotId: job.plotId
                ) {
                    isUploaded = true
                    showUploadSheet = false
                }
                .environmentObject(session)
            }
        }
    }
}

// MARK: - 统计行

private struct StatRow: View {
    let stat: DiseaseStats

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color(stat.color.withAlphaComponent(1.0)))
                .frame(width: 6, height: 44)

            VStack(alignment: .leading, spacing: 3) {
                Text(stat.className).font(.subheadline.bold())
                HStack(spacing: 6) {
                    Text(String(format: "%.1f%%", stat.percentage))
                        .font(.caption.monospacedDigit().bold())
                        .foregroundColor(percentColor(pct: stat.percentage))
                    Text("·")
                        .font(.caption).foregroundColor(.secondary)
                    Text("\(stat.pixelCount) 像素")
                        .font(.caption).foregroundColor(.secondary)
                }
            }

            Spacer()

            // 0507 严重度评级（大斑百分制 1..100，灰斑/白斑 1..10 级，均为模型综合评级）
            VStack(alignment: .trailing, spacing: 2) {
                if let rating = stat.severityRating {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("\(rating)")
                            .font(.title2.bold().monospacedDigit())
                            .foregroundColor(ratingColor(rating: rating, scale: stat.severityScale))
                        Text("/\(stat.severityScale)")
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
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func percentColor(pct: Float) -> Color {
        switch pct {
        case ..<5:  return .green
        case ..<15: return .yellow
        case ..<30: return .orange
        default:    return .red
        }
    }

    /// 评级颜色：按 rating/scale 比例分档
    private func ratingColor(rating: Int, scale: Int) -> Color {
        let ratio = Double(rating) / Double(scale)
        switch ratio {
        case ..<0.20: return .green
        case ..<0.40: return .yellow
        case ..<0.70: return .orange
        default:      return .red
        }
    }
}

// MARK: - 耗时详情卡片

private struct TimingCard: View {
    let timings: [StepTiming]
    let total: TimeInterval

    @State private var expanded = false

    // 最长步骤耗时（用于进度条比例）
    private var maxDuration: TimeInterval {
        timings.map(\.duration).max() ?? 1
    }

    var body: some View {
        VStack(spacing: 0) {
            // 标题行（点击展开/收起）
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack {
                    Image(systemName: "clock")
                        .foregroundColor(.secondary)
                    Text("推理耗时")
                        .font(.subheadline.bold())
                    Spacer()
                    Text(String(format: "总计 %.2fs", total))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.bold())
                        .foregroundColor(.secondary)
                }
            }
            .buttonStyle(.plain)

            if expanded {
                Divider().padding(.top, 8)

                VStack(spacing: 6) {
                    ForEach(timings.filter { $0.duration > 0.001 }, id: \.name) { step in
                        HStack(spacing: 8) {
                            Text(step.name)
                                .font(.caption)
                                .foregroundColor(.primary)
                                .frame(width: 110, alignment: .leading)

                            // 比例进度条
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color(.systemGray5))
                                    Capsule()
                                        .fill(barColor(for: step.duration))
                                        .frame(width: geo.size.width * CGFloat(step.duration / maxDuration))
                                }
                            }
                            .frame(height: 6)

                            Text(String(format: "%.2fs", step.duration))
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.secondary)
                                .frame(width: 46, alignment: .trailing)
                        }
                    }
                }
                .padding(.top, 8)
            }
        }
        .padding(12)
        .background(Color(.systemGray6))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func barColor(for duration: TimeInterval) -> Color {
        switch duration {
        case ..<0.1: return .green
        case ..<0.5: return .yellow
        case ..<2.0: return .orange
        default:     return .red
        }
    }
}

// MARK: - 严重程度评估卡片

private struct SeverityCard: View {
    let stats: [DiseaseStats]

    private var totalDisease: Float { stats.reduce(0) { $0 + $1.percentage } }

    private var severityLevel: (text: String, color: Color, icon: String) {
        switch totalDisease {
        case ..<3:  return ("健康", .green, "leaf.fill")
        case ..<10: return ("轻度感染", .yellow, "exclamationmark.circle")
        case ..<25: return ("中度感染", .orange, "exclamationmark.triangle")
        default:    return ("重度感染", .red, "xmark.octagon")
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: severityLevel.icon)
                .font(.title2).foregroundColor(severityLevel.color)

            VStack(alignment: .leading, spacing: 2) {
                Text(severityLevel.text).font(.headline).foregroundColor(severityLevel.color)
                Text("总病害面积占比 \(String(format: "%.1f", totalDisease))%")
                    .font(.caption).foregroundColor(.secondary)
            }

            Spacer()

            ZStack(alignment: .leading) {
                Capsule().fill(Color(.systemGray5)).frame(width: 80, height: 8)
                Capsule()
                    .fill(severityLevel.color)
                    .frame(width: min(80, CGFloat(totalDisease / 100) * 80 * 3), height: 8)
                    .animation(.easeOut, value: totalDisease)
            }
        }
        .padding(12)
        .background(Color(.systemGray6))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - 备注编辑组件

struct NoteEditorBlock: View {
    @Binding var text: String
    @Binding var saved: Bool
    var onSave: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "square.and.pencil").font(.caption).foregroundColor(.secondary)
                Text("备注（上传时一并写入 CSV）")
                    .font(.caption).bold().foregroundColor(.secondary)
                Spacer()
                if !saved {
                    Button("保存") {
                        onSave()
                        focused = false   // 收起键盘
                    }
                    .font(.caption)
                }
            }
            TextField("可选:补充观察 / 拍摄条件…", text: $text, axis: .vertical)
                .focused($focused)
                .lineLimit(2...4)
                .font(.subheadline)
                .padding(8)
                .background(Color(.systemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(.systemGray4)))
                .onChange(of: text) { _ in saved = false }
                .toolbar {
                    // 键盘上方加"完成"按钮兜底
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("完成") {
                            if !saved { onSave() }
                            focused = false
                        }
                    }
                }
        }
        .padding(12)
        .background(Color(.systemGray6))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}
