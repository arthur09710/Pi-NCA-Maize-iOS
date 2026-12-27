import SwiftUI

// MARK: - 根视图：根据会话状态路由到登录页或主功能

struct ContentView: View {
    @EnvironmentObject var session: AppSession

    var body: some View {
        Group {
            if session.isLoggedIn {
                // 已登录：任务列表 → 地块 → 检测
                TaskListView()
            } else if session.isGuest {
                // 游客模式：直接进入检测，无任务/地块绑定
                NavigationStack {
                    DetectionView(taskId: nil, plotId: nil, taskName: "病害检测", plotName: "游客模式")
                        .toolbar {
                            ToolbarItem(placement: .navigationBarLeading) {
                                NavigationLink {
                                    HistoryView()
                                } label: {
                                    Label("历史", systemImage: "clock.arrow.circlepath")
                                        .font(.caption)
                                }
                            }
                            ToolbarItem(placement: .navigationBarTrailing) {
                                Button("退出游客") { session.logout() }
                                    .font(.caption)
                            }
                        }
                }
            } else {
                // 未登录：登录页
                LoginView()
            }
        }
        .animation(.easeInOut(duration: 0.25), value: session.isLoggedIn)
        .animation(.easeInOut(duration: 0.25), value: session.isGuest)
        .onAppear {
            // 确保模型只加载一次
            ModelManager.shared.loadModels()
        }
    }
}

// MARK: - 处理中浮层（供其他需要时复用）

struct ProcessingOverlay: View {
    let progress: String
    @State private var rotation = 0.0

    var body: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle().strokeBorder(Color.green.opacity(0.2), lineWidth: 3).frame(width: 72, height: 72)
                Circle()
                    .trim(from: 0, to: 0.7)
                    .stroke(Color.green, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .frame(width: 72, height: 72)
                    .rotationEffect(.degrees(rotation))
                    .onAppear {
                        withAnimation(.linear(duration: 1.0).repeatForever(autoreverses: false)) { rotation = 360 }
                    }
                Image(systemName: "leaf.fill").font(.title2).foregroundColor(.green)
            }
            Text(progress.isEmpty ? "识别中..." : progress)
                .font(.subheadline).foregroundColor(.secondary)
                .animation(.easeInOut, value: progress)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground).opacity(0.95).ignoresSafeArea())
    }
}
