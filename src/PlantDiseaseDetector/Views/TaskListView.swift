import SwiftUI

// MARK: - 任务列表（登录后首页）

struct TaskListView: View {
    @EnvironmentObject var session: AppSession
    @State private var tasks:    [TaskItem] = []
    @State private var isLoading = false
    @State private var errorMsg: String?
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                Color(.systemGroupedBackground).ignoresSafeArea()

                if isLoading {
                    ProgressView("加载任务...").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let err = errorMsg {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundColor(.orange)
                        Text(err).foregroundColor(.secondary).multilineTextAlignment(.center)
                        Button("重试") { Task { await loadTasks() } }.buttonStyle(.borderedProminent).tint(.green)
                    }.padding()
                } else if tasks.isEmpty {
                    Text("暂无分配任务").foregroundColor(.secondary)
                } else {
                    List(tasks) { task in
                        NavigationLink(value: task) {
                            TaskRow(task: task)
                        }
                        .simultaneousGesture(TapGesture().onEnded {
                            AppLogger.shared.log("点击任务: \(task.name)（\(task.roiPolygonList?.count ?? 0) 个地块）", category: .action)
                        })
                    }
                    .listStyle(.insetGrouped)
                    .refreshable { await loadTasks() }
                }
            }
            .navigationTitle("玉米病害检测")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    HStack(spacing: 12) {
                        NavigationLink(value: "guest") {
                            Label("快速检测", systemImage: "camera.viewfinder")
                                .font(.caption)
                        }
                        NavigationLink(value: "history") {
                            Label("历史", systemImage: "clock.arrow.circlepath")
                                .font(.caption)
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Label(session.userInfo?.displayName ?? "用户", systemImage: "person.circle")
                        Divider()
                        Button(role: .destructive, action: { session.logout() }) {
                            Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    } label: {
                        Image(systemName: "person.circle")
                    }
                }
            }
            .navigationDestination(for: TaskItem.self) { task in
                PlotListView(task: task, path: $path)
            }
            .navigationDestination(for: String.self) { value in
                if value == "history" {
                    HistoryView()
                } else {
                    // "guest" → 快速拍摄（taskName 标注为"快速拍摄"，历史记录中不显示"游客拍摄"）
                    DetectionView(taskId: nil, plotId: nil, taskName: "快速拍摄", plotName: nil)
                }
            }
        }
        .task { await loadTasks() }
    }

    private func loadTasks() async {
        isLoading = true; errorMsg = nil
        defer { isLoading = false }
        do {
            tasks = try await APIClient.shared.fetchTaskList()
        } catch {
            errorMsg = error.localizedDescription
        }
    }
}

// MARK: - 任务行

private struct TaskRow: View {
    let task: TaskItem
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(task.name).font(.headline)
            HStack(spacing: 8) {
                if let dept = task.deptName {
                    Label(dept, systemImage: "building.2").font(.caption).foregroundColor(.secondary)
                }
                if let field = task.expFieldName {
                    Label(field, systemImage: "map").font(.caption).foregroundColor(.secondary)
                }
            }
            if let plots = task.roiPolygonList {
                Text("\(plots.count) 个地块").font(.caption2).foregroundColor(.green)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 地块列表

struct PlotListView: View {
    let task: TaskItem
    @Binding var path: NavigationPath
    @EnvironmentObject var session: AppSession

    var plots: [PlotItem] { task.roiPolygonList ?? [] }

    var body: some View {
        List(plots) { plot in
            NavigationLink(value: PlotNavValue(task: task, plot: plot)) {
                PlotRow(plot: plot)
            }
            .simultaneousGesture(TapGesture().onEnded {
                AppLogger.shared.log("点击地块: \(plot.displayName)（任务: \(task.name)）", category: .action)
            })
        }
        .listStyle(.insetGrouped)
        .navigationTitle(task.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: PlotNavValue.self) { nav in
            DetectionView(taskId: nav.task.id, plotId: nav.plot.id,
                          taskName: nav.task.name, plotName: nav.plot.displayName)
        }
        .overlay {
            if plots.isEmpty {
                Text("该任务暂无地块").foregroundColor(.secondary)
            }
        }
    }
}

struct PlotNavValue: Hashable {
    let task: TaskItem
    let plot: PlotItem
}

extension TaskItem: Hashable {
    static func == (lhs: TaskItem, rhs: TaskItem) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
extension PlotItem: Hashable {
    static func == (lhs: PlotItem, rhs: PlotItem) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - 地块行

private struct PlotRow: View {
    let plot: PlotItem
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(plot.displayName).font(.headline)
            if !plot.subtitle.isEmpty {
                Text(plot.subtitle).font(.caption).foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}
