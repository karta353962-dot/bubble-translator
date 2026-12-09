import Foundation

/// 藝人專屬詞庫：提示詞與（第二階段）Apple Translation 譯後替換共用。
/// 檔案位置（依序）：App 的 Documents/glossary.json（可用「檔案」App →「我的 iPhone」→ 追星翻譯 放入），
/// 其次 App Group 容器 /glossary.json。
struct ArtistGlossary: Codable {
    struct Term: Codable {
        let ko: String
        let zh: String
        var note: String?
    }

    var artistId: String = "default"
    var artistName: String?
    var fanName: String?
    var terms: [Term] = []

    static func load() -> ArtistGlossary {
        let candidates = [
            FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
            AppGroup.containerURL,
        ].compactMap { $0?.appendingPathComponent("glossary.json") }
        for url in candidates {
            guard let data = try? Data(contentsOf: url) else { continue }
            if let glossary = try? JSONDecoder().decode(ArtistGlossary.self, from: data) {
                DebugLog.log("glossary loaded: \(url.lastPathComponent) terms=\(glossary.terms.count)")
                return glossary
            }
            DebugLog.log("glossary decode failed: \(url.path)")
        }
        return ArtistGlossary()
    }

    func promptLines() -> [String] {
        var lines: [String] = []
        if let artistName { lines.append("- 藝人：\(artistName)") }
        if let fanName { lines.append("- 粉絲名：\(fanName)") }
        lines += terms.map { term in
            "- \(term.ko) → \(term.zh)" + (term.note.map { "（\($0)）" } ?? "")
        }
        return lines
    }

    /// 譯後替換（給不支援提示詞的裝置端翻譯使用）。
    func applyReplacements(to text: String) -> String {
        terms.reduce(text) { $0.replacingOccurrences(of: $1.ko, with: $1.zh) }
    }
}
