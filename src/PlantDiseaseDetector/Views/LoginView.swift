import SwiftUI

// MARK: - 登录视图

struct LoginView: View {
    @EnvironmentObject var session: AppSession

    /// 当此闭包不为 nil 时，登录成功后调用它而非修改全局 session（避免触发 ContentView 导航切换）
    var onLoginSuccess: ((String, UserInfo) -> Void)? = nil

    @State private var showSettings = false

    @State private var username      = ""
    @State private var password      = ""
    @State private var captchaInput  = ""
    @State private var captchaImage: UIImage?
    @State private var captchaKey    = ""
    @State private var isLoading     = false
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.05, green: 0.16, blue: 0.07),
                                     Color(red: 0.10, green: 0.28, blue: 0.13)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 28) {
                    // Logo
                    VStack(spacing: 10) {
                        Image(systemName: "leaf.circle.fill")
                            .font(.system(size: 64))
                            .foregroundStyle(.white, Color.green.opacity(0.55))
                        Text("玉米病害检测系统")
                            .font(.title2.bold())
                            .foregroundColor(.white)
                        Text("")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.55))
                    }
                    .padding(.top, 60)

                    // 登录表单
                    VStack(spacing: 14) {
                        LoginField(icon: "person", placeholder: "用户名", text: $username)
                        LoginField(icon: "lock", placeholder: "密码", text: $password, isSecure: true)

                        // 验证码
                        HStack(spacing: 10) {
                            LoginField(icon: "shield", placeholder: "验证码", text: $captchaInput,
                                       keyboardType: .asciiCapable)

                            Button { Task { await loadCaptcha() } } label: {
                                if let img = captchaImage {
                                    Image(uiImage: img)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 110, height: 44)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                } else {
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(Color.white.opacity(0.15))
                                        .frame(width: 110, height: 44)
                                        .overlay(Text("点击获取").font(.caption).foregroundColor(.white.opacity(0.6)))
                                }
                            }
                        }

                        if let err = errorMessage {
                            Text(err)
                                .font(.caption)
                                .foregroundColor(.red.opacity(0.9))
                                .multilineTextAlignment(.center)
                        }

                        // 登录按钮
                        Button { Task { await login() } } label: {
                            Group {
                                if isLoading {
                                    ProgressView().tint(.black)
                                } else {
                                    Text("登录")
                                        .font(.headline)
                                        .foregroundColor(.black)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 50)
                            .background(Color.green)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .disabled(isLoading || username.isEmpty || password.isEmpty)

                        // 游客模式
                        Button { session.enterGuestMode() } label: {
                            Text("游客模式（无需登录）")
                                .font(.subheadline)
                                .foregroundColor(.white.opacity(0.65))
                        }
                    }
                    .padding(.horizontal, 28)
                }
                .padding(.bottom, 40)
            }
            // 设置按钮（右上角，位于状态栏下方）
            VStack {
                HStack {
                    Spacer()
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                            .foregroundColor(.white.opacity(0.55))
                            .font(.title3)
                            .padding(12)
                    }
                }
                .padding(.top, 52)
                Spacer()
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .task { await loadCaptcha() }
    }

    // MARK: - 逻辑

    private func loadCaptcha() async {
        do {
            let (img, key) = try await APIClient.shared.fetchCaptcha()
            captchaImage = img
            captchaKey   = key
            captchaInput = ""
        } catch {
            errorMessage = "验证码加载失败"
        }
    }

    private func login() async {
        guard !username.isEmpty, !password.isEmpty, !captchaInput.isEmpty else {
            errorMessage = "请填写完整信息"; return
        }
        isLoading    = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let pubKey     = try await APIClient.shared.fetchPublicKey()
            let encrypted  = try RSACrypto.encrypt(plainText: password, pemPublicKey: pubKey)
            let loginResult = try await APIClient.shared.login(
                username: username, encryptedPassword: encrypted,
                captchaCode: captchaInput, captchaKey: captchaKey
            )
            // 立即注入 token，fetchUserInfo 才能带上 Authorization 头
            APIClient.shared.setToken(loginResult.accessToken)
            let userInfo = try await APIClient.shared.fetchUserInfo()
            await MainActor.run {
                if let cb = onLoginSuccess {
                    // 由调用方处理登录结果，不改变全局 session（避免 ContentView 导航跳转）
                    cb(loginResult.accessToken, userInfo)
                } else {
                    session.didLogin(token: loginResult.accessToken, user: userInfo)
                }
            }
        } catch let err as APIError {
            errorMessage = err.localizedDescription
            await loadCaptcha()
        } catch {
            errorMessage = error.localizedDescription
            await loadCaptcha()
        }
    }
}

// MARK: - 登录输入框

private struct LoginField: View {
    let icon: String
    let placeholder: String
    @Binding var text: String
    var isSecure      = false
    var keyboardType: UIKeyboardType = .default

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundColor(.white.opacity(0.5))
                .frame(width: 20)
            if isSecure {
                SecureField(placeholder, text: $text)
                    .foregroundColor(.white)
            } else {
                TextField(placeholder, text: $text)
                    .foregroundColor(.white)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .keyboardType(keyboardType)
                    .onChange(of: text) { newVal in
                        // asciiCapable 键盘时只保留字母和数字（验证码）
                        if keyboardType == .asciiCapable {
                            let filtered = newVal.filter { $0.isLetter || $0.isNumber }
                            if filtered != newVal { text = filtered }
                        }
                    }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
        .background(Color.white.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.15), lineWidth: 1))
    }
}
