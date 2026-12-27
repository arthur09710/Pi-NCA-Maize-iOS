import Foundation
import UIKit
import Combine

// MARK: - 日志分类

enum LogCategory: String {
    case action   = "操作"
    case inference = "推理"
    case upload   = "上传"
    case memory   = "内存"
    case thermal  = "温度"
    case error    = "错误"
    case system   = "系统"
}

// MARK: - 单条日志

struct LogEntry {
    let timestamp: Date
    let category:  LogCategory
    let message:   String

    var formatted: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return "[\(f.string(from: timestamp))][\(category.rawValue)] \(message)"
    }
}

// MARK: - AppLogger 单例

@MainActor
class AppLogger: ObservableObject {

    static let shared = AppLogger()
    private init() {
        isEnabled = UserDefaults.standard.bool(forKey: "pdd-logging-enabled")
        startThermalMonitor()
        startMemoryMonitor()
    }

    @Published var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: "pdd-logging-enabled") }
    }

    @Published private(set) var entries: [LogEntry] = []

    private let logFileName = "pdd_log.txt"
    private var logURL: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent(logFileName)
    }

    // MARK: - 记录日志

    func log(_ message: String, category: LogCategory = .action) {
        guard isEnabled else { return }
        let entry = LogEntry(timestamp: Date(), category: category, message: message)
        entries.append(entry)
        if entries.count > 2000 { entries.removeFirst(500) }  // 保留最近 2000 条
        appendToFile(entry.formatted)
    }

    // MARK: - 清空

    func clear() {
        entries.removeAll()
        if let url = logURL { try? "".write(to: url, atomically: true, encoding: .utf8) }
    }

    // MARK: - 导出（返回文件 URL）

    func exportURL() -> URL? {
        guard let url = logURL else { return nil }
        // 确保文件最新
        let text = entries.map(\.formatted).joined(separator: "\n")
        try? text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // MARK: - 热量监控

    private var thermalTimer: Timer?

    private func startThermalMonitor() {
        NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.logThermalState() }
        }
    }

    private func logThermalState() {
        let state: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal:  return   // 正常状态不记录
        case .fair:     state = "轻微发热"
        case .serious:  state = "严重发热 ⚠️"
        case .critical: state = "临界过热 🚨"
        @unknown default: state = "未知"
        }
        log("设备热状态: \(state)", category: .thermal)
    }

    // MARK: - 内存监控

    private func startMemoryMonitor() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.log("收到内存警告 ⚠️ 可用内存不足", category: .memory)
            }
        }
    }

    // MARK: - 私有

    private func appendToFile(_ line: String) {
        guard let url = logURL else { return }
        let text = line + "\n"
        if FileManager.default.fileExists(atPath: url.path) {
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                if let data = text.data(using: .utf8) { handle.write(data) }
                handle.closeFile()
            }
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
