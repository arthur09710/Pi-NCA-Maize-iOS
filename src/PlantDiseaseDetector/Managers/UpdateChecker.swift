import Foundation
import SwiftUI
import UIKit

/// 自动检查服务器有无新版本，启动时调用 `check()`，命中后通过 `pending` 触发 UI 弹窗
@MainActor
final class UpdateChecker: ObservableObject {

    static let shared = UpdateChecker()

    /// 服务器侧 manifest（每次发版手动维护）
    static let manifestURL: URL? = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "UpdateManifestURL") as? String,
              let url = URL(string: value),
              ["https", "http"].contains(url.scheme ?? ""), url.host != nil else { return nil }
        return url
    }()
    /// 已忽略过的版本号（用户点了"稍后"）；同版本不再弹
    private static let dismissedKey = "pdd-update-dismissed-version"

    struct Pending: Identifiable {
        let id = UUID()
        let version: String
        let url: URL
        let notes: String
    }

    @Published var pending: Pending?

    func check() {
        guard let manifestURL = Self.manifestURL else { return }
        Task.detached(priority: .background) { [weak self] in
            do {
                let (data, _) = try await URLSession.shared.data(from: manifestURL)
                struct Manifest: Decodable { let ios: IOSInfo }
                struct IOSInfo: Decodable {
                    let latestVersion: String
                    let url: String
                    let notes: String?
                }
                let m = try JSONDecoder().decode(Manifest.self, from: data)
                let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
                guard Self.isNewer(remote: m.ios.latestVersion, local: current) else { return }
                let dismissed = UserDefaults.standard.string(forKey: Self.dismissedKey)
                if dismissed == m.ios.latestVersion { return }
                guard let url = URL(string: m.ios.url) else { return }
                await MainActor.run {
                    self?.pending = Pending(
                        version: m.ios.latestVersion,
                        url: url,
                        notes: m.ios.notes ?? "",
                    )
                }
            } catch {
                // 静默失败：网络或解析问题不打扰用户
            }
        }
    }

    func dismiss() {
        if let v = pending?.version {
            UserDefaults.standard.set(v, forKey: Self.dismissedKey)
        }
        pending = nil
    }

    func openUpdate() {
        if let url = pending?.url {
            UIApplication.shared.open(url)
        }
        pending = nil
    }

    /// 简化版本比较：按 . 拆数字逐段比，缺位补 0
    nonisolated static func isNewer(remote: String, local: String) -> Bool {
        let r = remote.split(separator: ".").map { Int($0) ?? 0 }
        let l = local.split(separator: ".").map  { Int($0) ?? 0 }
        let n = max(r.count, l.count)
        for i in 0..<n {
            let a = i < r.count ? r[i] : 0
            let b = i < l.count ? l[i] : 0
            if a > b { return true }
            if a < b { return false }
        }
        return false
    }
}
