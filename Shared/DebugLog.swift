import Foundation
import os

/// 寫入 App Group 共用日誌檔（主 App 與擴充程式同一份），可從測試頁匯出。
enum DebugLog {
    static var process = "app"

    private static let queue = DispatchQueue(label: "debuglog", qos: .utility)
    private static let logger = Logger(subsystem: "bubbletranslator", category: "debug")
    private static let maxBytes: UInt64 = 1_000_000
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static var fileURL: URL? {
        AppGroup.containerURL?.appendingPathComponent("logs/debug.log")
    }

    static func log(_ message: String) {
        let line = "\(formatter.string(from: Date())) [\(process)] \(message)\n"
        logger.info("\(line, privacy: .public)")
        queue.async { append(line) }
    }

    static func tail(lines: Int) -> [String] {
        guard let url = fileURL, let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return Array(text.split(separator: "\n").suffix(lines).map(String.init))
    }

    static func clear() {
        queue.async {
            guard let url = fileURL else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func append(_ line: String) {
        guard let url = fileURL else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? UInt64, size > maxBytes {
            let rotated = url.deletingLastPathComponent().appendingPathComponent("debug.1.log")
            try? fm.removeItem(at: rotated)
            try? fm.moveItem(at: url, to: rotated)
        }
        guard let data = line.data(using: .utf8) else { return }
        if fm.fileExists(atPath: url.path), let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}
