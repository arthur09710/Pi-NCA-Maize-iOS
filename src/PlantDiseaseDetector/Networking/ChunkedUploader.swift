import Foundation
import CommonCrypto

// MARK: - 分片 ZIP 上传器

actor ChunkedUploader {

    static let shared = ChunkedUploader()
    private let chunkSize = 10 * 1024 * 1024   // 10 MB

    // MARK: - 主入口：压缩结果文件夹并上传

    func upload(
        folder: URL,
        taskId: String,
        plotId: String,
        onProgress: @escaping (Double) -> Void
    ) async throws {
        // 1. 生成 ZIP
        let zipURL = try buildZip(from: folder)
        defer { try? FileManager.default.removeItem(at: zipURL) }

        let zipData   = try Data(contentsOf: zipURL)
        let identifier = md5(zipData)
        let filename   = zipURL.lastPathComponent
        let relativePath = filename
        let batchId    = "\(taskId)_\(plotId)_\(Int(Date().timeIntervalSince1970))"

        // 2. 检查已上传分片
        let checkResult = try await APIClient.shared.checkUpload(
            identifier: identifier,
            filename: filename,
            relativePath: relativePath,
            batchId: batchId
        )
        if checkResult.uploaded == true { return }   // 已完整上传

        let uploadedChunks = Set(checkResult.uploadedChunks ?? [])
        let totalChunks    = (zipData.count + chunkSize - 1) / chunkSize
        let totalSize      = zipData.count

        // bizParam JSON
        let bizParamStr: String = {
            let dict: [String: String] = ["taskId": taskId, "roiId": plotId]
            let data = try? JSONSerialization.data(withJSONObject: dict)
            return (data.flatMap { String(data: $0, encoding: .utf8) }) ?? "{}"
        }()

        // 3. 逐片上传
        for i in 0..<totalChunks {
            if uploadedChunks.contains(i + 1) {
                await MainActor.run { onProgress(Double(i + 1) / Double(totalChunks)) }
                continue
            }
            let start = i * chunkSize
            let end   = min(start + chunkSize, zipData.count)
            let chunk = zipData[start..<end]

            let params = ChunkUploadParams(
                chunkNumber:  i + 1,
                chunkSize:    chunkSize,
                totalChunks:  totalChunks,
                totalSize:    totalSize,
                identifier:   identifier,
                filename:     filename,
                relativePath: relativePath
            )
            try await APIClient.shared.uploadChunk(data: chunk, params: params, bizParam: bizParamStr)
            let progress = Double(i + 1) / Double(totalChunks)
            await MainActor.run { onProgress(progress) }
        }
    }

    // MARK: - 构建 ZIP（Stored 模式，无压缩，支持子目录）

    private func buildZip(from folder: URL) throws -> URL {
        let fm = FileManager.default
        let zipURL = folder.deletingLastPathComponent()
            .appendingPathComponent(folder.lastPathComponent + ".zip")

        // 递归枚举所有文件，保留相对路径作为 ZIP 条目名
        guard let enumerator = fm.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { throw NSError(domain: "ChunkedUploader", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法枚举目录"]) }

        var fileEntries: [(url: URL, entryName: String)] = []
        for case let fileURL as URL in enumerator {
            let vals = try fileURL.resourceValues(forKeys: [.isRegularFileKey])
            guard vals.isRegularFile == true else { continue }
            let rel = String(fileURL.path.dropFirst(folder.path.count + 1))
            fileEntries.append((fileURL, rel))
        }

        var localHeaders  = Data()
        var centralDir    = Data()
        var localOffset: UInt32 = 0

        for entry in fileEntries {
            let fileURL  = entry.url
            let name     = entry.entryName
            let fileData = try Data(contentsOf: fileURL)
            let nameBytes = name.data(using: .utf8)!
            let crc = crc32(fileData)
            let size = UInt32(fileData.count)
            let time = dosDateTime()

            // 本地文件头
            var local = Data()
            local += uint32LE(0x04034b50)     // local file header signature
            local += uint16LE(20)             // version needed
            local += uint16LE(0)              // general purpose bit flag
            local += uint16LE(0)              // compression method: stored
            local += uint16LE(time.time)
            local += uint16LE(time.date)
            local += uint32LE(crc)
            local += uint32LE(size)           // compressed
            local += uint32LE(size)           // uncompressed
            local += uint16LE(UInt16(nameBytes.count))
            local += uint16LE(0)              // extra field length
            local += nameBytes
            local += fileData

            // 中央目录条目
            var central = Data()
            central += uint32LE(0x02014b50)   // central directory signature
            central += uint16LE(20)           // version made by
            central += uint16LE(20)           // version needed
            central += uint16LE(0)
            central += uint16LE(0)            // stored
            central += uint16LE(time.time)
            central += uint16LE(time.date)
            central += uint32LE(crc)
            central += uint32LE(size)
            central += uint32LE(size)
            central += uint16LE(UInt16(nameBytes.count))
            central += uint16LE(0)            // extra
            central += uint16LE(0)            // comment
            central += uint16LE(0)            // disk start
            central += uint16LE(0)            // internal attr
            central += uint32LE(0)            // external attr
            central += uint32LE(localOffset)  // local header offset
            central += nameBytes

            localOffset += UInt32(local.count)
            localHeaders += local
            centralDir   += central
        }

        // EOCD
        var eocd = Data()
        eocd += uint32LE(0x06054b50)
        eocd += uint16LE(0)                   // disk number
        eocd += uint16LE(0)                   // start disk
        eocd += uint16LE(UInt16(fileEntries.count))
        eocd += uint16LE(UInt16(fileEntries.count))
        eocd += uint32LE(UInt32(centralDir.count))
        eocd += uint32LE(localOffset)
        eocd += uint16LE(0)                   // comment length

        var zip = localHeaders; zip += centralDir; zip += eocd
        try zip.write(to: zipURL)
        return zipURL
    }

    // MARK: - MD5

    private func md5(_ data: Data) -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        data.withUnsafeBytes { _ = CC_MD5($0.baseAddress, CC_LONG(data.count), &digest) }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - CRC32

    private func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in data {
            crc = (crc >> 8) ^ crc32Table[Int((crc ^ UInt32(byte)) & 0xff)]
        }
        return crc ^ 0xffffffff
    }

    // MARK: - ZIP 辅助

    private func uint16LE(_ v: UInt16) -> Data {
        Data([UInt8(v & 0xff), UInt8(v >> 8)])
    }
    private func uint32LE(_ v: UInt32) -> Data {
        Data([UInt8(v & 0xff), UInt8((v >> 8) & 0xff),
              UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)])
    }
    private func dosDateTime() -> (time: UInt16, date: UInt16) {
        let now = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        let h = now.hour ?? 0; let m = now.minute ?? 0; let s = (now.second ?? 0) / 2
        let y = (now.year ?? 1980) - 1980; let mo = now.month ?? 1; let d = now.day ?? 1
        let dosTime = UInt16((h << 11) | (m << 5) | s)
        let dosDate = UInt16((y << 9) | (mo << 5) | d)
        return (dosTime, dosDate)
    }
}

// MARK: - CRC32 查找表（标准 ZIP CRC32）

private let crc32Table: [UInt32] = {
    (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1 != 0) ? 0xedb88320 ^ (c >> 1) : c >> 1 }
        return c
    }
}()
