import Foundation
import UIKit

// MARK: - 通用响应包装

/// 登录 / 任务接口：code 为字符串 "00000"
struct ResponseResult<T: Decodable>: Decodable {
    let code: String
    let msg: String
    let data: T?

    var isSuccess: Bool { code == "00000" }
}

/// 上传接口：code 为整数 200
struct ResponseResult2<T: Decodable>: Decodable {
    let code: Int
    let msg: String
    let data: T?

    var isSuccess: Bool { code == 200 }
}

// MARK: - 认证

struct CaptchaData: Decodable {
    let captchaKey: String
    let captchaBase64: String   // "data:image/png;base64,..."
}

struct LoginRequest: Encodable {
    let username: String
    let password: String        // RSA 加密后的 base64
    let captchaCode: String
    let captchaKey: String
}

struct LoginResult: Codable {
    let accessToken: String
    let tokenType: String?
    let refreshToken: String?
    let expires: String?
}

struct UserInfo: Codable, Equatable {
    let userId: String
    let username: String
    let nickname: String?
    let avatar: String?
    let deptId: Int?
    let deptName: String?
    let mobile: String?

    var displayName: String { nickname ?? username }
}

// MARK: - 任务 / 地块

struct TaskItem: Codable, Identifiable {
    let id: String
    let name: String
    let deptName: String?
    let expRegionName: String?
    let expFieldName: String?
    let roiPolygonList: [PlotItem]?

    enum CodingKeys: String, CodingKey {
        case id, name, deptName, expRegionName, expFieldName, roiPolygonList
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        deptName = try? c.decode(String.self, forKey: .deptName)
        expRegionName = try? c.decode(String.self, forKey: .expRegionName)
        expFieldName = try? c.decode(String.self, forKey: .expFieldName)
        roiPolygonList = try? c.decode([PlotItem].self, forKey: .roiPolygonList)
    }
}

struct PlotItem: Codable, Identifiable {
    let id: String
    let name: String?
    let row: Int?
    let column: Int?
    let material: String?
    let status: Int?

    var displayName: String { name ?? id }
    var subtitle: String {
        var parts: [String] = []
        if let r = row { parts.append("行\(r)") }
        if let c = column { parts.append("列\(c)") }
        if let m = material, !m.isEmpty { parts.append(m) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 上传

struct UploadCheckResult: Decodable {
    let uploaded: Bool?
    let uploadedChunks: [Int]?
}
