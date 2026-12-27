import Foundation
import UIKit

// MARK: - API 错误

enum APIError: LocalizedError {
    case httpError(Int)
    case serverError(String)
    case decodeFailed(String)
    case unauthorized

    var errorDescription: String? {
        switch self {
        case .httpError(let code):    return "HTTP \(code)"
        case .serverError(let msg):   return msg
        case .decodeFailed(let msg):  return "解析失败: \(msg)"
        case .unauthorized:           return "登录已过期，请重新登录"
        }
    }
}

// MARK: - APIClient（纯 URLSession，无 Alamofire）

class APIClient {

    static let shared = APIClient()
    private init() {}

    private let baseURL: URL = {
        if let value = Bundle.main.object(forInfoDictionaryKey: "APIBaseURL") as? String,
           let url = URL(string: value),
           ["https", "http"].contains(url.scheme ?? ""), url.host != nil {
            return url
        }
        return URL(string: "https://example.invalid")!
    }()
    private var token: String?
    private let session = URLSession.shared

    func setToken(_ t: String?) { token = t }

    // MARK: - GET

    func get<T: Decodable>(_ path: String, params: [String: String] = [:]) async throws -> T {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !params.isEmpty {
            components.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var request = URLRequest(url: components.url!)
        request.httpMethod = "GET"
        injectHeaders(&request)
        return try await perform(request)
    }

    // MARK: - POST (JSON body)

    func post<T: Decodable>(_ path: String, body: Encodable) async throws -> T {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        injectHeaders(&request)
        return try await perform(request)
    }

    // MARK: - POST (URL-encoded form)

    func postForm<T: Decodable>(_ path: String, params: [String: String], skipAuth: Bool = false) async throws -> T {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        // 使用严格字符集：Base64 中的 +、/、= 均需编码（否则服务端解码密码时 + 会被当作空格）
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = params
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
            .data(using: .utf8)
        if !skipAuth { injectHeaders(&request) }
        return try await perform(request)
    }

    // MARK: - 特定业务接口

    /// 获取验证码图片和 key
    func fetchCaptcha() async throws -> (image: UIImage, key: String) {
        let url = baseURL.appendingPathComponent("api/v1/auth/captcha")
        let (data, _) = try await session.data(from: url)
        struct CaptchaResp: Decodable {
            struct D: Decodable { let captchaKey: String; let captchaBase64: String }
            let code: String; let data: D?
        }
        let resp = try JSONDecoder().decode(CaptchaResp.self, from: data)
        guard let d = resp.data else { throw APIError.serverError("验证码获取失败") }
        // captchaBase64 形如 "data:image/png;base64,XXXXX"
        let b64 = d.captchaBase64.components(separatedBy: ",").last ?? d.captchaBase64
        guard let imgData = Data(base64Encoded: b64), let img = UIImage(data: imgData) else {
            throw APIError.decodeFailed("验证码图片解析失败")
        }
        return (img, d.captchaKey)
    }

    /// 获取 RSA 公钥
    func fetchPublicKey() async throws -> String {
        struct PKResp: Decodable { let code: String; let data: String? }
        let resp: PKResp = try await get("api/v1/auth/publicKey")
        guard let key = resp.data else { throw APIError.serverError("公钥获取失败") }
        return key
    }

    /// 登录：返回 accessToken
    func login(username: String, encryptedPassword: String,
               captchaCode: String, captchaKey: String) async throws -> LoginResult {
        let result: ResponseResult<LoginResult> = try await postForm(
            "api/v1/auth/login",
            params: [
                "username":    username,
                "password":    encryptedPassword,
                "captchaCode": captchaCode,
                "captchaKey":  captchaKey,
            ],
            skipAuth: true
        )
        guard result.isSuccess, let login = result.data else {
            throw APIError.serverError(result.msg)
        }
        return login
    }

    /// 获取当前用户信息
    func fetchUserInfo() async throws -> UserInfo {
        let result: ResponseResult<UserInfo> = try await get("api/v1/ios/getCurrentUserInfo")
        guard result.isSuccess, let u = result.data else {
            throw APIError.serverError(result.msg)
        }
        return u
    }

    /// 获取任务列表
    func fetchTaskList() async throws -> [TaskItem] {
        let result: ResponseResult<[TaskItem]> = try await get("api/v1/ios/getCurrentUserAssignTaskList")
        guard result.isSuccess, let tasks = result.data else {
            throw APIError.serverError(result.msg)
        }
        return tasks
    }

    // MARK: - 地块管理

    /// 新增地块（ROI 小区）
    func addPlot(taskId: String, name: String, row: Int?, column: Int?, material: String?) async throws -> PlotItem {
        struct Body: Encodable {
            let assignTaskId: String
            let name: String
            let row: Int?
            let column: Int?
            let material: String?
        }
        struct Resp: Decodable { let code: String; let msg: String; let data: PlotItem? }
        let body = Body(assignTaskId: taskId, name: name, row: row, column: column, material: material)
        var request = URLRequest(url: baseURL.appendingPathComponent("api/v1/ios/saveRoiPolygon"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        injectHeaders(&request)
        let resp: Resp = try await perform(request)
        guard resp.code == "00000", let plot = resp.data else {
            throw APIError.serverError(resp.msg)
        }
        return plot
    }

    // MARK: - 上传

    /// 检查文件分片上传状态（上传接口用 Int code）
    func checkUpload(identifier: String, filename: String,
                     relativePath: String, batchId: String) async throws -> UploadCheckResult {
        let params: [String: String] = [
            "identifier":    identifier,
            "filename":      filename,
            "relativePath":  relativePath,
            "batchId":       batchId,
        ]
        let result: ResponseResult2<UploadCheckResult> = try await get(
            "api/v1/cacheShardUpload/upload/chunk", params: params
        )
        return result.data ?? UploadCheckResult(uploaded: false, uploadedChunks: [])
    }

    /// 上传单个分片
    func uploadChunk(data: Data, params: ChunkUploadParams, bizParam: String) async throws {
        var components = URLComponents(url: baseURL.appendingPathComponent("api/v1/shardUpload/upload/chunk"),
                                       resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "chunkNumber",        value: "\(params.chunkNumber)"),
            URLQueryItem(name: "chunkSize",          value: "\(params.chunkSize)"),
            URLQueryItem(name: "currentChunkSize",   value: "\(data.count)"),
            URLQueryItem(name: "totalChunks",        value: "\(params.totalChunks)"),
            URLQueryItem(name: "totalSize",          value: "\(params.totalSize)"),
            URLQueryItem(name: "identifier",         value: params.identifier),
            URLQueryItem(name: "filename",           value: params.filename),
            URLQueryItem(name: "relativePath",       value: params.relativePath),
            URLQueryItem(name: "type",               value: "3"),
            URLQueryItem(name: "bizParam",           value: bizParam),
        ]

        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        let crlf = "\r\n"
        body.append("--\(boundary)\(crlf)".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(params.filename)\"\(crlf)".data(using: .utf8)!)
        body.append("Content-Type: application/octet-stream\(crlf)\(crlf)".data(using: .utf8)!)
        body.append(data)
        body.append("\(crlf)--\(boundary)--\(crlf)".data(using: .utf8)!)

        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        injectHeaders(&request)

        let (_, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw APIError.httpError(http.statusCode)
        }
    }

    // MARK: - 私有

    private func injectHeaders(_ request: inout URLRequest) {
        if let t = token {
            request.setValue(t, forHTTPHeaderField: "Authorization")
            request.setValue(t, forHTTPHeaderField: "X-AUTH-TOKEN")
        }
    }

    private func perform<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 { throw APIError.unauthorized }
            if http.statusCode != 200 {
                // 打印服务器原始错误体，方便调试
                let body = String(data: data, encoding: .utf8) ?? "(非文本)"
                print("[APIClient] HTTP \(http.statusCode) \(request.url?.path ?? "") → \(body)")
                // 优先用服务器返回的 msg 字段
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let msg = json["msg"] as? String, !msg.isEmpty {
                    throw APIError.serverError(msg)
                }
                throw APIError.httpError(http.statusCode)
            }
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            let body = String(data: data, encoding: .utf8) ?? ""
            print("[APIClient] decode error: \(error)\nbody: \(body)")
            throw APIError.decodeFailed(error.localizedDescription)
        }
    }
}

// MARK: - 分片上传参数

struct ChunkUploadParams {
    let chunkNumber:  Int
    let chunkSize:    Int
    let totalChunks:  Int
    let totalSize:    Int
    let identifier:   String    // 文件 MD5
    let filename:     String
    let relativePath: String
}
