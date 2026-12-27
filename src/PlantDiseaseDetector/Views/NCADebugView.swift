import SwiftUI
import Foundation

// MARK: - NCA 调试设置（持久化）

final class NCASettings: ObservableObject {
    static let shared = NCASettings()

    static let defaultDaban: Int = 48
    static let defaultGray:  Int = 16
    static let defaultWhite: Int = 16
    static let minSteps: Int = 4
    static let maxSteps: Int = 96

    @Published var stepsForDaban: Int {
        didSet { UserDefaults.standard.set(stepsForDaban, forKey: "nca.steps.daban") }
    }
    @Published var stepsForGray: Int {
        didSet { UserDefaults.standard.set(stepsForGray, forKey: "nca.steps.gray") }
    }
    @Published var stepsForWhite: Int {
        didSet { UserDefaults.standard.set(stepsForWhite, forKey: "nca.steps.white") }
    }

    private init() {
        let d = UserDefaults.standard
        let vD = d.integer(forKey: "nca.steps.daban")
        let vG = d.integer(forKey: "nca.steps.gray")
        let vW = d.integer(forKey: "nca.steps.white")
        self.stepsForDaban = vD >= NCASettings.minSteps ? vD : NCASettings.defaultDaban
        self.stepsForGray  = vG >= NCASettings.minSteps ? vG : NCASettings.defaultGray
        self.stepsForWhite = vW >= NCASettings.minSteps ? vW : NCASettings.defaultWhite
    }

    func resetToDefaults() {
        stepsForDaban = NCASettings.defaultDaban
        stepsForGray  = NCASettings.defaultGray
        stepsForWhite = NCASettings.defaultWhite
    }

    /// runMulti 需要的检查点集合（去重后）
    var captureSteps: Set<Int> {
        Set([stepsForDaban, stepsForGray, stepsForWhite])
    }
}

// MARK: - NCA 调试页面

struct NCADebugView: View {
    @ObservedObject private var settings = NCASettings.shared
    @State private var showResetConfirm = false

    var body: some View {
        Form {
            Section {
                stepperRow(title: "大斑 (cornLeafBlight)",
                           icon: "square.fill",
                           color: Color(red: 0.9, green: 0.15, blue: 0.15),
                           binding: $settings.stepsForDaban,
                           defaultValue: NCASettings.defaultDaban)
                stepperRow(title: "灰斑 (grayLeafSpot)",
                           icon: "square.fill",
                           color: Color(red: 1.0, green: 0.75, blue: 0.0),
                           binding: $settings.stepsForGray,
                           defaultValue: NCASettings.defaultGray)
                stepperRow(title: "白斑 (whiteSpot)",
                           icon: "square.fill",
                           color: Color(red: 0.34, green: 0.11, blue: 0.53),
                           binding: $settings.stepsForWhite,
                           defaultValue: NCASettings.defaultWhite)
            } header: {
                Text("各病害类别 NCA 演化步数")
            } footer: {
                Text("调高某类的 steps 让 NCA 演化更充分，病斑覆盖更广（更容易扩散到边缘像素）；调低则演化更保守，覆盖更小、更精确。范围 \(NCASettings.minSteps) ~ \(NCASettings.maxSteps)，每段 NCA 实际跑到 max(三个 steps) 步。")
            }

            Section {
                let total = max(settings.stepsForDaban, max(settings.stepsForGray, settings.stepsForWhite))
                LabeledContent("实际 NCA 跑到") {
                    Text("\(total) 步").monospacedDigit()
                }
                LabeledContent("捕获检查点数") {
                    Text("\(settings.captureSteps.count)").monospacedDigit()
                }
            } header: {
                Text("实际推理开销")
            } footer: {
                Text("NCA 是 Markov 链，48 步循环中的第 16 步等同于独立跑 16 步。所以三个类共用一次循环（跑到最大值），只是在不同步数捕获 logits。")
            }

            Section {
                Button(role: .destructive) {
                    showResetConfirm = true
                } label: {
                    Label("恢复默认值 (\(NCASettings.defaultDaban) / \(NCASettings.defaultGray) / \(NCASettings.defaultWhite))",
                          systemImage: "arrow.counterclockwise")
                }
            }
        }
        .navigationTitle("NCA 调试")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("恢复默认值？", isPresented: $showResetConfirm, titleVisibility: .visible) {
            Button("恢复", role: .destructive) { settings.resetToDefaults() }
            Button("取消", role: .cancel) {}
        }
    }

    @ViewBuilder
    private func stepperRow(title: String, icon: String, color: Color,
                             binding: Binding<Int>, defaultValue: Int) -> some View {
        Stepper(value: binding, in: NCASettings.minSteps...NCASettings.maxSteps, step: 1) {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundColor(color).font(.caption)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline)
                    Text("\(binding.wrappedValue) 步\(binding.wrappedValue == defaultValue ? "（默认）" : "")")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.secondary)
                }
            }
        }
    }
}
