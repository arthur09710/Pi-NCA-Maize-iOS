import SwiftUI
import PhotosUI

// MARK: - 病害检测主界面（含任务/地块上下文 + 异步队列）

struct DetectionView: View {
    let taskId:   String?
    let plotId:   String?
    let taskName: String
    let plotName: String?

    @EnvironmentObject var session: AppSession
    @ObservedObject  private var queue   = DetectionQueue.shared
    @StateObject     private var camera  = CameraManager()

    @State private var navState: DetectNavState = .home
    @State private var showPhotoPicker    = false
    @State private var photoPickerItems: [PhotosPickerItem] = []
    @State private var showQueue          = false
    @State private var selectedJob: DetectionJob?   // 查看队列结果

    // ── 前台/后台选择 ─────────────────────────────────────────
    @State private var pendingImage: UIImage?           // 等待用户选择处理方式的图片
    @State private var showProcessingChoice = false     // 弹出选择 Alert
    @State private var pendingForegroundImg: UIImage?   // 等待队列排空后执行的前台图片
    @State private var waitingForQueue      = false     // 正在等待后台任务完成
    @State private var isForegroundRunning  = false     // 前台推理进行中
    @State private var foregroundProgress   = ""        // 前台进度文本
    @State private var navResult: (result: SegmentationResult, job: DetectionJob?)?  // 导航跳转用结果
    @State private var sessionInferenceChoice: InferenceDefaultMode?  // askOncePerSession 会话内缓存

    // 推理模式设置
    @AppStorage(InferenceModeSettingsKeys.promptPolicy)
    private var promptPolicyRaw: String = InferenceModePromptPolicy.askEveryTime.rawValue
    @AppStorage(InferenceModeSettingsKeys.defaultMode)
    private var defaultModeRaw:  String = InferenceDefaultMode.background.rawValue

    private var promptPolicy: InferenceModePromptPolicy {
        InferenceModePromptPolicy(rawValue: promptPolicyRaw) ?? .askEveryTime
    }
    private var defaultMode: InferenceDefaultMode {
        InferenceDefaultMode(rawValue: defaultModeRaw) ?? .background
    }

    var body: some View {
        ZStack {
            switch navState {
            case .home:
                homeView

            case .camera:
                CameraScreen(camera: camera, onBack: {
                    camera.stopSession()
                    navState = .home
                }, onCapture: { img in
                    promptProcessingChoice(img)
                    camera.reset()
                })
                .onChange(of: camera.capturedImage) { img in
                    guard let img else { return }
                    promptProcessingChoice(img)
                    camera.reset()
                }
            }

            // 队列悬浮角标
            if navState == .home || navState == .camera {
                VStack {
                    HStack {
                        Spacer()
                        queueBadge
                            .padding(.top, 56)
                            .padding(.trailing, 16)
                    }
                    Spacer()
                }
            }

            // ── 前台推理进度遮罩 ──────────────────────────────
            if isForegroundRunning || waitingForQueue {
                foregroundOverlay
            }
        }
        .navigationTitle(plotName ?? taskName)
        .navigationBarTitleDisplayMode(.inline)
        .photosPicker(isPresented: $showPhotoPicker,
                      selection: $photoPickerItems,
                      maxSelectionCount: nil,
                      matching: .images)
        .onChange(of: photoPickerItems) { items in
            guard !items.isEmpty else { return }
            let snapshot = items
            photoPickerItems = []
            loadPickerImages(snapshot)
        }
        .sheet(isPresented: $showQueue) {
            QueueStatusView(selectedJob: $selectedJob)
        }
        .navigationDestination(isPresented: showingResult) {
            if let nav = navResult {
                ResultView(result: nav.result, onRetake: { navResult = nil }, job: nav.job)
                    .environmentObject(session)
            }
        }
        .onChange(of: selectedJob?.id) { _ in
            guard let job = selectedJob else { return }
            openResult(for: job)
        }
        // 前台/后台选择 Alert
        .alert("选择处理方式", isPresented: $showProcessingChoice) {
            Button("后台处理") {
                AppLogger.shared.log("选择后台处理 任务:\(taskName) 地块:\(plotName ?? "无")", category: .action)
                if promptPolicy == .askOncePerSession { sessionInferenceChoice = .background }
                if let img = pendingImage {
                    enqueue(img)
                    pendingImage = nil
                }
            }
            Button("前台处理") {
                AppLogger.shared.log("选择前台处理 任务:\(taskName) 地块:\(plotName ?? "无")", category: .action)
                if promptPolicy == .askOncePerSession { sessionInferenceChoice = .foreground }
                if let img = pendingImage {
                    pendingImage = nil
                    startForegroundProcessing(img)
                }
            }
            Button("取消", role: .cancel) {
                AppLogger.shared.log("取消处理方式选择", category: .action)
                pendingImage = nil
            }
        } message: {
            Text("后台处理：加入队列，继续拍摄\n前台处理：当前页面显示推理进度和结果")
        }
        // 监听队列：等当前处理中的任务完成即触发前台推理（不需等待所有 pending 任务）
        .onChange(of: queue.processingCount) { count in
            if waitingForQueue && count == 0, let img = pendingForegroundImg {
                waitingForQueue      = false
                pendingForegroundImg = nil
                runForeground(img)
            }
        }
    }

    // MARK: - 结果导航绑定

    private var showingResult: Binding<Bool> {
        Binding(
            get: { navResult != nil },
            set: { newVal in
                if !newVal {
                    navResult   = nil
                    selectedJob = nil
                }
            }
        )
    }

    // MARK: - 首页卡片

    private var homeView: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.05, green: 0.16, blue: 0.07),
                                     Color(red: 0.10, green: 0.28, blue: 0.13)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // 任务/地块标题
                VStack(spacing: 6) {
                    Image(systemName: "leaf.circle.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(.white, Color.green.opacity(0.55))
                        .padding(.top, 60)
                    Text(taskName).font(.title3.bold()).foregroundColor(.white)
                    if let p = plotName {
                        Text(p).font(.subheadline).foregroundColor(.white.opacity(0.6))
                    }
                    Text("选择识别方式").font(.caption).foregroundColor(.white.opacity(0.45)).padding(.top, 4)
                }

                Spacer()

                VStack(spacing: 14) {
                    ModeCard(icon: "camera.fill", title: "拍照识别",
                             subtitle: "使用相机持续拍摄，后台识别",
                             accentColor: .green) {
                        AppLogger.shared.log("点击拍照识别 任务:\(taskName) 地块:\(plotName ?? "无")", category: .action)
                        camera.requestPermissionAndSetup()
                        LocationManager.shared.requestAndStart()
                        navState = .camera
                    }
                    ModeCard(icon: "photo.on.rectangle", title: "相册选择",
                             subtitle: "从相册选取图片加入队列",
                             accentColor: Color(red: 0.25, green: 0.55, blue: 0.95)) {
                        AppLogger.shared.log("点击相册选择 任务:\(taskName) 地块:\(plotName ?? "无")", category: .action)
                        showPhotoPicker = true
                    }
                }
                .padding(.horizontal, 24)

                Spacer()

                Text("华中农业大学 · 病害智能检测系统")
                    .font(.caption2).foregroundColor(.white.opacity(0.3)).padding(.bottom, 40)
            }
        }
    }

    // MARK: - 队列角标

    private var queueBadge: some View {
        Button { showQueue = true } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "list.bullet.rectangle")
                    .font(.title3)
                    .foregroundColor(.white)
                    .padding(10)
                    .background(Color.black.opacity(0.45))
                    .clipShape(Circle())

                let total = queue.pendingCount + queue.processingCount
                if total > 0 {
                    Text("\(total)")
                        .font(.caption2.bold())
                        .foregroundColor(.white)
                        .padding(4)
                        .background(Color.green)
                        .clipShape(Circle())
                        .offset(x: 6, y: -6)
                }
            }
        }
    }

    // MARK: - 前台推理进度遮罩

    private var foregroundOverlay: some View {
        ZStack {
            Color.black.opacity(0.65).ignoresSafeArea()

            VStack(spacing: 20) {
                if waitingForQueue {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        .scaleEffect(1.4)
                    Text("等待后台任务完成...")
                        .font(.subheadline)
                        .foregroundColor(.white)
                } else {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .green))
                        .scaleEffect(1.4)
                    Text(foregroundProgress.isEmpty ? "推理中..." : foregroundProgress)
                        .font(.subheadline)
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
            }
            .padding(32)
            .background(Color.white.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 20))
        }
    }

    // MARK: - 私有方法

    /// 所有单张图片获取入口统一走此函数；根据设置策略决定是否弹对话框
    private func promptProcessingChoice(_ image: UIImage) {
        AppLogger.shared.log("获取图片 \(Int(image.size.width))×\(Int(image.size.height))，策略=\(promptPolicy.label)", category: .action)
        switch promptPolicy {
        case .askEveryTime:
            pendingImage = image
            showProcessingChoice = true
        case .askOncePerSession:
            if let cached = sessionInferenceChoice {
                applyDefault(mode: cached, image: image)
            } else {
                pendingImage = image
                showProcessingChoice = true
            }
        case .never:
            applyDefault(mode: defaultMode, image: image)
        }
    }

    private func applyDefault(mode: InferenceDefaultMode, image: UIImage) {
        switch mode {
        case .background: enqueue(image)
        case .foreground: startForegroundProcessing(image)
        }
    }

    private func startForegroundProcessing(_ image: UIImage) {
        // 无论是否有任务，先暂停队列，防止 pending 任务在前台推理期间启动
        queue.pause()
        if queue.processingCount > 0 {
            // 有任务正在处理，等它完成后立即执行前台推理
            pendingForegroundImg = image
            waitingForQueue      = true
        } else {
            // 无正在处理的任务，直接前台推理（pending 任务已被暂停）
            runForeground(image)
        }
    }

    private func runForeground(_ image: UIImage) {
        isForegroundRunning = true
        foregroundProgress  = "等待模型..."

        Task {
            do {
                let result = try await ModelManager.shared.runPipelineAsync(image: image) { progress in
                    Task { @MainActor in
                        foregroundProgress = progress
                    }
                }
                await MainActor.run {
                    isForegroundRunning = false
                    queue.resume()   // 前台完成，恢复后台剩余任务
                    let loc = LocationManager.shared.location
                    let job = queue.addCompleted(
                        image:     image,
                        result:    result,
                        taskId:    taskId,    plotId:    plotId,
                        taskName:  taskName,  plotName:  plotName,
                        longitude: loc?.coordinate.longitude,
                        latitude:  loc?.coordinate.latitude,
                        altitude:  loc?.altitude
                    )
                    navResult = (result, job)
                    let elapsed = String(format: "%.2f", result.processingTime)
                    AppLogger.shared.log("前台推理完成 耗时\(elapsed)s 病害\(String(format: "%.1f", result.stats.reduce(0){$0+$1.percentage}))%", category: .inference)
                }
            } catch {
                await MainActor.run {
                    isForegroundRunning = false
                    foregroundProgress  = "推理失败：\(error.localizedDescription)"
                    queue.resume()   // 失败时也恢复后台队列
                }
            }
        }
    }

    /// 从队列条目跳转结果页：done 后 job.result 已被释放，按需从 savedFolderURL 重建
    private func openResult(for job: DetectionJob) {
        if let r = job.result {
            navResult = (r, job)
        } else if let folder = job.savedFolderURL,
                  let r = LocalResultStore.hydrateResult(folder: folder) {
            navResult = (r, job)
        } else {
            AppLogger.shared.log("打开结果失败 id=\(job.id.uuidString.prefix(8))", category: .error)
        }
    }

    private func enqueue(_ image: UIImage) {
        let loc = LocationManager.shared.location
        queue.enqueue(
            image: image,
            taskId:    taskId,   plotId:    plotId,
            taskName:  taskName, plotName:  plotName,
            longitude: loc?.coordinate.longitude,
            latitude:  loc?.coordinate.latitude,
            altitude:  loc?.altitude
        )
    }

    /// 相册一次选 N 张：N>1 时统一走后台（前台逐张询问不合理），N=1 时按设置策略走
    private func loadPickerImages(_ items: [PhotosPickerItem]) {
        let isMulti = items.count > 1
        AppLogger.shared.log("相册选择 \(items.count) 张，模式=\(isMulti ? "多选→后台" : "单张→按策略")", category: .action)
        Task {
            for item in items {
                guard let data = try? await item.loadTransferable(type: Data.self),
                      let img = UIImage(data: data) else { continue }
                await MainActor.run {
                    if isMulti {
                        enqueue(img)
                    } else {
                        promptProcessingChoice(img)
                    }
                }
            }
        }
    }

}

// MARK: - 内部导航状态

private enum DetectNavState: Equatable {
    case home
    case camera
}

// MARK: - 相机界面（支持持续拍摄）

struct CameraScreen: View {
    @ObservedObject var camera: CameraManager
    let onBack:    () -> Void
    var onCapture: ((UIImage) -> Void)? = nil   // 如提供，则覆盖默认行为

    @State private var shutterScale: CGFloat = 1.0

    var body: some View {
        ZStack {
            if camera.permissionStatus == .authorized {
                CameraPreview(session: camera.session).ignoresSafeArea()
            } else if camera.permissionStatus == .denied {
                PermissionDeniedView()
            } else {
                Color.black.ignoresSafeArea()
            }

            // 十字星对准标记
            ZStack {
                // 水平线
                Rectangle()
                    .fill(Color.white.opacity(0.75))
                    .frame(width: 48, height: 1.5)
                // 垂直线
                Rectangle()
                    .fill(Color.white.opacity(0.75))
                    .frame(width: 1.5, height: 48)
                // 中心点
                Circle()
                    .fill(Color.white.opacity(0.9))
                    .frame(width: 5, height: 5)
                // 外圈（辅助对齐圆圈）
                Circle()
                    .strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
                    .frame(width: 100, height: 100)
            }

            VStack {
                HStack {
                    Button(action: onBack) {
                        Image(systemName: "chevron.left")
                            .font(.title3.bold()).foregroundColor(.white)
                            .frame(width: 44, height: 44)
                            .background(Color.black.opacity(0.35)).clipShape(Circle())
                    }
                    Spacer()
                    Text("将叶片置于框内，可连续拍摄")
                        .font(.caption).foregroundColor(.white)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(Color.black.opacity(0.45)).clipShape(Capsule())
                    Spacer()
                    Color.clear.frame(width: 44, height: 44)
                }
                .padding(.horizontal, 20).padding(.top, 56)

                Spacer()

                HStack(alignment: .center, spacing: 40) {
                    Button { camera.toggleTorch() } label: {
                        Image(systemName: camera.isTorchOn ? "bolt.fill" : "bolt.slash")
                            .font(.title2)
                            .foregroundColor(camera.isTorchOn ? .yellow : .white)
                            .frame(width: 50, height: 50)
                    }

                    Button {
                        AppLogger.shared.log("按下拍照快门", category: .action)
                        withAnimation(.easeIn(duration: 0.08)) { shutterScale = 0.88 }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            withAnimation(.spring()) { shutterScale = 1.0 }
                            camera.capturePhoto()
                        }
                    } label: {
                        ZStack {
                            Circle().strokeBorder(Color.white, lineWidth: 3).frame(width: 72, height: 72)
                            Circle().fill(Color.white).frame(width: 60, height: 60)
                        }
                        .scaleEffect(shutterScale)
                    }

                    Color.clear.frame(width: 50, height: 50)
                }
                .padding(.bottom, 48)
            }
        }
    }
}

// MARK: - 通用组件（原 ContentView 中的独立 UI 组件）

struct ModeCard: View {
    let icon: String
    let title: String
    let subtitle: String
    let accentColor: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(accentColor.opacity(0.18))
                        .frame(width: 52, height: 52)
                    Image(systemName: icon).font(.title2).foregroundColor(accentColor)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline).foregroundColor(.white)
                    Text(subtitle).font(.caption).foregroundColor(.white.opacity(0.55))
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundColor(.white.opacity(0.35))
            }
            .padding(.horizontal, 18).padding(.vertical, 16)
            .background(Color.white.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        }
        .buttonStyle(ScalePressStyle())
    }
}

struct ScalePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.easeInOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct PermissionDeniedView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.fill").font(.system(size: 48)).foregroundColor(.secondary)
            Text("需要相机权限").font(.headline)
            Text("请在「设置 > 隐私 > 相机」中允许访问")
                .font(.subheadline).foregroundColor(.secondary).multilineTextAlignment(.center)
            Button("前往设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent).tint(.green)
        }
        .padding(32)
    }
}

