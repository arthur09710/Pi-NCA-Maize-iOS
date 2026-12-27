import Foundation
import Security

// MARK: - RSA PKCS#1 加密（用于登录密码加密，与旧工程逻辑一致）

enum RSACrypto {

    enum RSAError: LocalizedError {
        case invalidKey
        case encryptionFailed(String)
        var errorDescription: String? {
            switch self {
            case .invalidKey: return "RSA 公钥解析失败"
            case .encryptionFailed(let msg): return "RSA 加密失败: \(msg)"
            }
        }
    }

    /// 将服务器返回的 PEM 公钥加密明文，返回 Base64 密文
    static func encrypt(plainText: String, pemPublicKey: String) throws -> String {
        let secKey = try importPublicKey(pem: pemPublicKey)
        guard let plainData = plainText.data(using: .utf8) else { throw RSAError.invalidKey }
        var error: Unmanaged<CFError>?
        guard let encryptedData = SecKeyCreateEncryptedData(
            secKey,
            .rsaEncryptionPKCS1,
            plainData as CFData,
            &error
        ) else {
            let msg = error?.takeRetainedValue().localizedDescription ?? "unknown"
            throw RSAError.encryptionFailed(msg)
        }
        return (encryptedData as Data).base64EncodedString()
    }

    // MARK: - 私有：解析 PEM → SecKey

    private static func importPublicKey(pem: String) throws -> SecKey {
        // 去除 PEM 头尾及换行
        var base64 = pem
            .replacingOccurrences(of: "-----BEGIN PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----BEGIN RSA PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "-----END RSA PUBLIC KEY-----", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .trimmingCharacters(in: .whitespaces)

        guard let keyData = Data(base64Encoded: base64) else { throw RSAError.invalidKey }

        // 尝试 PKCS#8 SubjectPublicKeyInfo（-----BEGIN PUBLIC KEY-----）
        // SecKeyCreateWithData 需要原始 PKCS#1 RSAPublicKey DER，若是 SPKI 需剥去外层 wrapper
        let derData = stripSPKIHeader(keyData) ?? keyData

        let attrs: [CFString: Any] = [
            kSecAttrKeyType:       kSecAttrKeyTypeRSA,
            kSecAttrKeyClass:      kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits: 2048 as CFNumber,
        ]
        var cfError: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(derData as CFData, attrs as CFDictionary, &cfError) else {
            // 如果剥头失败，尝试原始数据
            if derData != keyData,
               let fallback = SecKeyCreateWithData(keyData as CFData, attrs as CFDictionary, nil) {
                return fallback
            }
            throw RSAError.invalidKey
        }
        return secKey
    }

    /// 剥去 PKCS#8 SubjectPublicKeyInfo DER 外层，返回内层 RSAPublicKey DER
    /// SPKI 结构：SEQUENCE { SEQUENCE { OID, NULL }, BIT STRING { 0x00, RSAPublicKey } }
    private static func stripSPKIHeader(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        // 最小长度检查
        guard bytes.count > 26 else { return nil }
        // 固定前缀：30 xx 30 0d 06 09 2a 86 48 86 f7 0d 01 01 01 05 00 03 ...
        let spkiPrefix: [UInt8] = [0x30, 0x0d, 0x06, 0x09,
                                   0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01,
                                   0x05, 0x00]
        // 找 BIT STRING 标签 0x03 的位置
        var idx = 0
        guard bytes[idx] == 0x30 else { return nil }
        idx += 1
        // 跳过外层长度
        idx += (bytes[idx] & 0x80 != 0) ? Int(bytes[idx] & 0x7f) + 1 : 1
        guard idx < bytes.count, bytes[idx] == 0x30 else { return nil }
        // 跳过算法标识序列
        idx += 1
        let algLen = Int(bytes[idx])
        idx += 1 + algLen
        // 现在应该是 BIT STRING 0x03
        guard idx < bytes.count, bytes[idx] == 0x03 else { return nil }
        idx += 1
        // 跳过 BIT STRING 长度
        idx += (bytes[idx] & 0x80 != 0) ? Int(bytes[idx] & 0x7f) + 1 : 1
        // 跳过前导 0x00 字节
        if idx < bytes.count, bytes[idx] == 0x00 { idx += 1 }
        guard idx < bytes.count else { return nil }
        return Data(bytes[idx...])
    }
}
