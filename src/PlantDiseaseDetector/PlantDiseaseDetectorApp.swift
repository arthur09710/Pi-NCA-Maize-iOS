import SwiftUI

@main
struct PlantDiseaseDetectorApp: App {
    @StateObject private var session = AppSession()
    @StateObject private var updater = UpdateChecker.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(session)
                .ignoresSafeArea()
                .alert(
                    "发现新版本 \(updater.pending?.version ?? "")",
                    isPresented: Binding(
                        get: { updater.pending != nil },
                        set: { if !$0 { updater.dismiss() } }
                    ),
                    presenting: updater.pending,
                ) { _ in
                    Button("立即更新") { updater.openUpdate() }
                    Button("稍后", role: .cancel) { updater.dismiss() }
                } message: { p in
                    Text(p.notes.isEmpty ? "建议更新到最新版本" : p.notes)
                }
                .task {
                    updater.check()
                }
        }
    }
}
