import Foundation
import SwiftUI

// MARK: - 全局会话状态（登录 + 当前任务 / 地块上下文）

@MainActor
class AppSession: ObservableObject {

    // 认证
    @Published var isLoggedIn: Bool = false
    @Published var isGuest:    Bool = false
    @Published var userInfo:   UserInfo?

    // 当前选中的任务 / 地块（登录模式下）
    @Published var selectedTask: TaskItem?
    @Published var selectedPlot: PlotItem?

    // Token 持久化（UserDefaults，企业内部 App 可接受）
    @AppStorage("pdd-access-token") private var storedToken: String = ""

    var token: String? { storedToken.isEmpty ? nil : storedToken }

    var isActive: Bool { isLoggedIn || isGuest }

    // MARK: - 初始化

    init() {
        // 有 token 则自动恢复登录态（无需重新输入密码）
        if !storedToken.isEmpty {
            isLoggedIn = true
            // 后台刷新用户信息
            Task { await refreshUserInfo() }
        }
    }

    // MARK: - 登录成功后调用

    func didLogin(token: String, user: UserInfo) {
        storedToken = token
        userInfo    = user
        isLoggedIn  = true
        isGuest     = false
        APIClient.shared.setToken(token)
    }

    // MARK: - 游客模式

    func enterGuestMode() {
        isGuest    = true
        isLoggedIn = false
        APIClient.shared.setToken(nil)
    }

    // MARK: - 登出

    func logout() {
        storedToken   = ""
        userInfo      = nil
        isLoggedIn    = false
        isGuest       = false
        selectedTask  = nil
        selectedPlot  = nil
        APIClient.shared.setToken(nil)
    }

    // MARK: - 刷新用户信息

    func refreshUserInfo() async {
        guard let token, !token.isEmpty else { return }
        APIClient.shared.setToken(token)
        do {
            let result: ResponseResult<UserInfo> = try await APIClient.shared.get("api/v1/ios/getCurrentUserInfo")
            if result.isSuccess, let u = result.data {
                userInfo = u
            }
        } catch { }
    }
}
