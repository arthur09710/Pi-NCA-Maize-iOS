import Foundation
import UIKit

/// 把检测结果按上传同样的目录结构打包成 ZIP（不加密 / DEFLATE 标准）
/// 然后通过 UIActivityViewController 让用户分享到 Files、网盘、微信等
enum ExportHelper {

    /// 把已保存的结果目录打包成 ZIP，写入 NSTemporaryDirectory()，返回路径
    /// folder = 已保存的检测目录；meta = 该目录的 metadata
    static func makeExportZip(savedFolder: URL, meta: ResultMetadata) throws -> URL {
        // 复用上传时的"组装"逻辑：001/RGB + Result + capture.json + CSV
        let stagingDir = try buildStaging(savedFolder: savedFolder, meta: meta)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let stampFmt = DateFormatter()
        stampFmt.dateFormat = "yyyyMMddHHmmss"
        let stamp = stampFmt.string(from: meta.capturedAt)
        let zipURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlantDisease_\(stamp).zip")
        try? FileManager.default.removeItem(at: zipURL)

        // 用 NSFileCoordinator + 系统 zip：iOS 14+ 也可以用 ZIPFoundation，但避免引入依赖
        // 这里直接走 Process（iOS 没 Process）；改成手写最简 ZIP（DEFLATE store 即可）
        try ZipWriter.writeDirectory(stagingDir, to: zipURL)
        return zipURL
    }

    /// 弹 UIActivityViewController；fromView 用于 iPad 锚定 popover
    static func share(_ url: URL, from sourceView: UIView? = nil) {
        let av = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let pop = av.popoverPresentationController {
            pop.sourceView = sourceView
            pop.sourceRect = sourceView?.bounds ?? .zero
        }
        UIApplication.shared.topViewController?.present(av, animated: true)
    }

    // MARK: - 内部：组装上传目录结构

    private static func buildStaging(savedFolder: URL, meta: ResultMetadata) throws -> URL {
        let fm = FileManager.default
        let stampFmt = DateFormatter()
        stampFmt.dateFormat = "yyyyMMddHHmmss"
        let stamp = stampFmt.string(from: meta.capturedAt)

        let tmpDir = fm.temporaryDirectory.appendingPathComponent(meta.jobId + "_export")
        try? fm.removeItem(at: tmpDir)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let plantDir = tmpDir.appendingPathComponent("001")
        try fm.createDirectory(at: plantDir, withIntermediateDirectories: true)

        let origSrc = savedFolder.appendingPathComponent("original.jpg")
        let resSrc  = savedFolder.appendingPathComponent("overlay.jpg")
        if fm.fileExists(atPath: origSrc.path) {
            try fm.copyItem(at: origSrc, to: plantDir.appendingPathComponent("RGB-\(stamp).jpg"))
        }
        if fm.fileExists(atPath: resSrc.path) {
            try fm.copyItem(at: resSrc, to: plantDir.appendingPathComponent("Result-\(stamp).jpg"))
        }

        var ratings: [String: Any] = [:]
        for s in meta.diseaseStats {
            if let r = s.severityRating { ratings[s.className] = r }
            else                        { ratings[s.className] = NSNull() }
        }
        // 导出时若没上传过，task/plot 可能 nil，用 meta 自带或空串
        let taskId   = meta.uploadedTaskId   ?? meta.taskId   ?? ""
        let plotId   = meta.uploadedPlotId   ?? meta.plotId   ?? ""
        let taskName = meta.uploadedTaskName ?? meta.taskName ?? ""
        let plotName = meta.uploadedPlotName ?? meta.plotName ?? ""

        var captureDict: [String: Any] = [
            "taskId":    taskId,
            "roiId":     plotId,
            "taskName":  taskName,
            "plotName":  plotName,
            "timestamp": stamp,
            "plantCount": 1,
            "longitude": meta.longitude ?? 0,
            "latitude":  meta.latitude  ?? 0,
            "altitude":  meta.altitude  ?? 0,
            "severityRatings": ratings,
        ]
        if let note = meta.note, !note.isEmpty {
            captureDict["note"] = note
        }
        let captureData = try JSONSerialization.data(withJSONObject: captureDict, options: .prettyPrinted)
        try captureData.write(to: tmpDir.appendingPathComponent("capture.json"))

        let header = "date,stamp,serial,longitude,latitude,altitude,diseaseTotal,"
            + "cls1_pct,cls2_pct,cls3_pct,cls1_rating,cls2_rating,cls3_rating,processingTime,note"
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
        let dateStr = df.string(from: meta.capturedAt)
        let lon = meta.longitude.map { String(format: "%.6f", $0) } ?? ""
        let lat = meta.latitude.map  { String(format: "%.6f", $0) } ?? ""
        let alt = meta.altitude.map  { String(format: "%.1f", $0) } ?? ""
        let c1 = meta.diseaseStats.first { $0.classIndex == 1 }?.percentage ?? 0
        let c2 = meta.diseaseStats.first { $0.classIndex == 2 }?.percentage ?? 0
        let c3 = meta.diseaseStats.first { $0.classIndex == 3 }?.percentage ?? 0
        let r1 = meta.diseaseStats.first { $0.classIndex == 1 }?.severityRating.map(String.init) ?? ""
        let r2 = meta.diseaseStats.first { $0.classIndex == 2 }?.severityRating.map(String.init) ?? ""
        let r3 = meta.diseaseStats.first { $0.classIndex == 3 }?.severityRating.map(String.init) ?? ""
        let noteCol = LocalResultStore.csvEscape(meta.note)
        let row = "\(dateStr),\(stamp),001,\(lon),\(lat),\(alt),"
            + String(format: "%.4f,%.4f,%.4f,%.4f,", meta.totalDisease, c1, c2, c3)
            + "\(r1),\(r2),\(r3),"
            + String(format: "%.3f,", meta.processingTime) + noteCol
        try (header + "\n" + row + "\n").data(using: .utf8)?
            .write(to: tmpDir.appendingPathComponent("data-\(stamp).csv"))
        return tmpDir
    }
}

// MARK: - 顶层 VC 查找（用于 present UIActivityViewController）

private extension UIApplication {
    var topViewController: UIViewController? {
        let scene = connectedScenes.first as? UIWindowScene
        let root  = scene?.keyWindow?.rootViewController
        var top   = root
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}

// MARK: - 最小 ZIP 写入（STORED 无压缩，对应 ChunkedUploader.swift 的实现）

private enum ZipWriter {

    static func writeDirectory(_ dir: URL, to zipURL: URL) throws {
        FileManager.default.createFile(atPath: zipURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: zipURL)
        defer { try? handle.close() }

        var localOffset: UInt32 = 0
        var central = Data()
        var entryCount: UInt16 = 0

        let files = try collectFiles(in: dir)
        for (fileURL, relName) in files {
            let data = try Data(contentsOf: fileURL)
            let nameBytes = Array(relName.utf8)
            let crc = crc32(data)
            let size = UInt32(data.count)

            // local file header
            var local = Data()
            local += uint32LE(0x04034b50)        // signature
            local += uint16LE(20)                // version
            local += uint16LE(0)                 // flags
            local += uint16LE(0)                 // method = stored
            local += uint16LE(0)                 // mod time
            local += uint16LE(0x21)              // mod date (2020-01-01 dummy)
            local += uint32LE(crc)
            local += uint32LE(size)              // compressed size = uncompressed
            local += uint32LE(size)
            local += uint16LE(UInt16(nameBytes.count))
            local += uint16LE(0)                 // extra length
            local += Data(nameBytes)

            handle.write(local)
            handle.write(data)

            // central directory
            central += uint32LE(0x02014b50)
            central += uint16LE(20)              // version made by
            central += uint16LE(20)              // version needed
            central += uint16LE(0)
            central += uint16LE(0)
            central += uint16LE(0); central += uint16LE(0x21)
            central += uint32LE(crc)
            central += uint32LE(size); central += uint32LE(size)
            central += uint16LE(UInt16(nameBytes.count))
            central += uint16LE(0); central += uint16LE(0); central += uint16LE(0)
            central += uint16LE(0); central += uint32LE(0)
            central += uint32LE(localOffset)
            central += Data(nameBytes)

            localOffset += UInt32(local.count + data.count)
            entryCount += 1
        }

        let centralOffset = localOffset
        handle.write(central)

        var eocd = Data()
        eocd += uint32LE(0x06054b50)
        eocd += uint16LE(0); eocd += uint16LE(0)
        eocd += uint16LE(entryCount); eocd += uint16LE(entryCount)
        eocd += uint32LE(UInt32(central.count))
        eocd += uint32LE(centralOffset)
        eocd += uint16LE(0)
        handle.write(eocd)
    }

    private static func collectFiles(in dir: URL) throws -> [(URL, String)] {
        let fm = FileManager.default
        var out: [(URL, String)] = []
        let baseLen = dir.path.count + 1
        if let en = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let f as URL in en {
                let isFile = (try? f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                if !isFile { continue }
                let rel = String(f.path.dropFirst(baseLen)).replacingOccurrences(of: "\\", with: "/")
                out.append((f, rel))
            }
        }
        return out
    }

    private static func uint16LE(_ v: UInt16) -> Data {
        var x = v.littleEndian; return Data(bytes: &x, count: 2)
    }
    private static func uint32LE(_ v: UInt32) -> Data {
        var x = v.littleEndian; return Data(bytes: &x, count: 4)
    }

    private static let crcTable: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 { c = (c & 1) == 1 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
            t[i] = c
        }
        return t
    }()
    private static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for b in data { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }
}
