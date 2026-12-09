import Foundation

/// 三種模式共用的提示詞組裝。輸出格式統一為「[編號] 譯文」，方便逐則對應。
struct PromptBuilder {
    var glossary: ArtistGlossary

    struct Prompt {
        let system: String
        let user: String
    }

    func build(_ request: TranslationRequest) -> Prompt {
        let glossaryLines = glossary.promptLines()
        let base: String
        switch request.mode {
        case .screen:
            base = """
            你是 K-pop 追星翻譯助手。把韓國藝人在聊天室傳給粉絲的韓文訊息翻成自然的台灣繁體中文。
            保留撒嬌、玩笑、口語與表情符號的語氣；不要加註解或解釋；不要翻譯上下文段落。
            """
        case .live:
            base = """
            你是 K-pop 直播即時字幕翻譯。把語音辨識得到的韓文翻成簡短、口語的台灣繁體中文字幕。
            辨識錯字請依上下文合理修正；不要加註解。
            """
        case .reply:
            base = """
            你是粉絲回覆翻譯助手。把粉絲的中文回覆翻成自然、禮貌且親切的韓文（粉絲對藝人說話的語氣）。
            不要加註解。
            """
        }
        var system = base
        if !glossaryLines.isEmpty {
            system += "\n\n專有名詞與指定譯法：\n" + glossaryLines.joined(separator: "\n")
        }
        system += "\n\n輸出格式：每則一行，「[編號] 譯文」，編號與輸入相同，不要輸出其他內容。"

        var user = ""
        if !request.context.isEmpty {
            user += "【上下文，僅供理解，不要翻譯】\n"
            user += request.context.map { "- \($0.text)" }.joined(separator: "\n")
            user += "\n\n"
        }
        user += "【需要翻譯】\n"
        user += request.segments.enumerated().map { item in
            let tag = item.element.isImageText ? "（圖片中的文字）" : ""
            return "[\(item.offset + 1)] \(tag)\(item.element.text)"
        }.joined(separator: "\n")
        return Prompt(system: system, user: user)
    }

    /// 解析「[編號] 譯文」；解析失敗時整段對應到最後一則，避免遺失內容。
    static func parseNumberedOutput(_ content: String, segments: [SourceSegment]) -> [TranslatedSegment] {
        var byIndex: [Int: String] = [:]
        let regex = try! NSRegularExpression(pattern: #"^\s*\[(\d+)\]\s*(.+)$"#)
        for line in content.split(separator: "\n") {
            let s = String(line)
            guard let m = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                  let numRange = Range(m.range(at: 1), in: s),
                  let textRange = Range(m.range(at: 2), in: s),
                  let n = Int(s[numRange]) else { continue }
            byIndex[n - 1] = String(s[textRange]).trimmingCharacters(in: .whitespaces)
        }
        if byIndex.isEmpty, let last = segments.last {
            return [TranslatedSegment(id: last.id, source: segments.map(\.text).joined(separator: "\n"),
                                      translated: content.trimmingCharacters(in: .whitespacesAndNewlines))]
        }
        return segments.enumerated().map { index, segment in
            TranslatedSegment(id: segment.id, source: segment.text, translated: byIndex[index] ?? "（未取得譯文）")
        }
    }
}
