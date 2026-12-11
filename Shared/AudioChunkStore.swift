import Foundation

/// 直播模式的音訊交換：擴充程式把 App 音訊轉成 16 kHz 單聲道 Int16 PCM，
/// 每 0.25 秒寫成一個檔案（chunk-序號.pcm），主 App 依序讀取後刪除。
/// 擴充程式記憶體上限約 50 MB，所以語音辨識放在主 App 做。
enum AudioChunkStore {
    static let sampleRate: Double = 16_000
    /// 每個片段的樣本數（0.25 秒；即時口譯需要低延遲）
    static let chunkSamples = 4_000
    /// 主 App 沒在讀時最多保留幾個片段（約 20 秒）
    private static let keep = 80

    static var directory: URL? {
        AppGroup.containerURL?.appendingPathComponent("audio", isDirectory: true)
    }

    private static func fileName(_ seq: Int) -> String { String(format: "chunk-%08d.pcm", seq) }

    private static func seq(of name: String) -> Int? {
        guard name.hasPrefix("chunk-"), name.hasSuffix(".pcm") else { return nil }
        return Int(name.dropFirst(6).dropLast(4))
    }

    /// 擴充程式開始廣播時清空舊片段。
    static func reset() {
        guard let dir = directory else { return }
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    static func write(_ samples: [Int16], seq: Int) throws {
        guard let dir = directory else { throw CocoaError(.fileNoSuchFile) }
        let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        try data.write(to: dir.appendingPathComponent(fileName(seq)), options: .atomic)
        if seq >= keep {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(fileName(seq - keep)))
        }
    }

    /// 讀出序號大於 after 的所有片段（依序），讀完即刪除。
    /// 擴充程式重新開始廣播時序號會從 0 重算：若最新序號比 after 還小，視為重新開始。
    static func readNew(after: Int) -> [(seq: Int, samples: [Int16])] {
        guard let dir = directory,
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        let seqs = names.compactMap(seq(of:)).sorted()
        guard let newest = seqs.last else { return [] }
        let threshold = newest < after ? -1 : after
        var result: [(Int, [Int16])] = []
        for s in seqs {
            let url = dir.appendingPathComponent(fileName(s))
            defer { try? FileManager.default.removeItem(at: url) }
            guard s > threshold, let data = try? Data(contentsOf: url) else { continue }
            var samples = [Int16](repeating: 0, count: data.count / 2)
            _ = samples.withUnsafeMutableBytes { data.copyBytes(to: $0) }
            result.append((s, samples))
        }
        return result
    }
}
