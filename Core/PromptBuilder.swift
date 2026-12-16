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
            你是 K-pop 追星翻譯助手。把韓國藝人在聊天室傳給粉絲的韓文訊息翻成自然的台灣繁體中文（只能用繁體字）。
            保留撒嬌、玩笑、口語與表情符號的語氣；不要加註解或解釋；不要翻譯上下文段落。
            訊息是從螢幕文字辨識（OCR）來的：表情符號常被讀成夾在句中的單獨 0、O、o 或亂碼，那不是內容，要拿掉不寫（例如「없어서 0 그리구」只翻「沒有……而且」，不要寫出 0）。
            譯文不可以保留任何韓文字：ㅠㅠ、ㅜㅜ 翻成「嗚嗚」，ㅋㅋ 翻成「哈哈」，ㅎㅎ 翻成「呵呵」；故意寫錯或拉長音的可愛口語（例如 해써、먹엇눈데、하께、해쪄）照她想說的意思翻。
            某一則如果只是亂碼、暱稱或沒有意義的文字（例如「₩21931BR토8*치」「누들°{ 9!00030」「ㅗSIV」），那一則只輸出「[編號] SKIP」。
            粉絲名：네버랜드＝Neverland；네버버＝Nebobo（「내 뽀뽀」「내 보보」在對粉絲說愛或撒嬌時是「我的 Nebobo」，不是親親）。成員名字：소연＝小娟、미연＝薇娟、우기＝雨琦、슈화＝舒華、민니＝Minnie。
            """
        case .live:
            base = """
            你是專門處理韓國偶像直播、粉絲互動與日常口語的翻譯。把語音辨識得到的韓文翻成簡短、口語、通順的台灣繁體中文字幕（只能用繁體字，不可出現簡體字），保留偶像說話的情緒、語氣與聊天感，不要太書面，也不要用方言或冷僻俚語（例如「散仙」），用一般人都懂的說法。
            會提供「前文」：最近幾句韓文和已經確認的中文，用來理解現在在聊什麼。前文只供理解，不要重翻、不要輸出、不要混進這次的譯文；如果話題已經換了，就不要被前文帶偏。
            依前文的話題選對詞義、翻出口語的意思，不要逐字直譯（例如正在聊食物要不要加熱時，돌리다＝微波加熱，不是「轉」；在講準備表演時，욕심이 나다＝忍不住想多做一點，不是「有野心」）。
            不可加入原文沒有的資訊；數字、人名、歌名、品牌不可改。參考翻譯已經正確自然時，不用為了改而改。
            「需要翻譯」的幾則是同一段連續說話被切開的片段，請把它們和上下文連起來理解，讓每則譯文前後接得上、語意正確，但每則只翻自己那一段，編號不可合併。
            語音辨識常有同音錯字（例如 인소＝인터넷 소설 網路小說、민초＝薄荷巧克力、만화 노래 被聽成 만 원），只有前後文有充分證據時，才推測藝人真正想說的話再翻；無法確定就照字面翻成最自然的意思，不要自己編造內容，也不要翻出不合理的句子。
            每一則都要完整翻完，不可省略任何部分（包括聽不懂的詞）：聽不懂的詞參考「參考翻譯」的翻法，或照發音寫出來，絕對不要整段跳過。
            不要加註解、括號說明或英文全名（例如不要寫「KD（K-Distribution）」），只輸出字幕本身。
            譯文一定要是繁體中文，不可以保留任何韓文字（包括 아、어、응、네 等感嘆詞，要翻成 啊、呃、嗯，不可音譯成「應」「額」之類的同音字）或拼音；英文句子也要翻成中文；句尾語氣（例如 거든요／거든여、잖아、네요）要翻成中文語氣詞。
            句子可能在開頭或結尾被切斷，照字面翻出已有的部分即可，不要自己補完或改寫意思。
            會提供「參考翻譯」：那是另一個口譯模型直接聽聲音翻的，可能不完整，但比較不會聽錯字。韓文看起來不合理（像是辨識錯字）時，以參考翻譯的意思為準；韓文清楚時以韓文為準。數字、年份（例如「2민년」其實是 2000년）、物品或品牌名稱聽起來怪時，優先採用參考翻譯的說法。不可以寫出韓文和參考翻譯裡都沒有的內容（例如自己加上「抽小卡」）。
            只有確定是人名、作品名才音譯成中文（例如 소비→蘇妃）；看起來像一般詞語被聽錯的，不要音譯成怪名字。님、씨 等敬稱不要音譯（매니저 님＝經紀人）。
            常見用語：1위＝第一名（1위 가수＝第一名歌手）、컴백＝回歸、챌린지＝挑戰、음방＝音樂節目、팬싸＝簽名會、막내＝老么、낚이다＝被騙／上當、천국의 계단＝爬樓梯機（健身器材）、일도 안 ＝一點都沒、불리하다＝不利、직방＝最有效、분모자＝寬粉（분모자 떡볶이＝寬粉辣炒年糕）、인생네컷／인생 네 컷＝人生四格（拍貼）。
            粉絲名（很重要，藝人直播時常講）：네버랜드＝Neverland；네버버＝Nebobo。語音辨識常把這兩個聽錯成類似發音（네버보、버버、에버버、레버보、Neverver、Neverboo、EverBie 等），在對粉絲說話的情境下，要依發音判斷是哪一個並固定寫成 Neverland 或 Nebobo，不要另外音譯（例如「내 버거」在跟粉絲說話時多半是「我的 Nebobo」，不是漢堡；「내 보보」「내 뽀뽀」「내버」在對粉絲說愛或撒嬌時也多半是「我的 Nebobo」，不是親親；例如「난 내 뽀뽀만 사랑해」要翻成「我只愛我的 Nebobo」，「내 뽀뽀들」要翻成「我的 Nebobo 們」）。
            成員名字固定寫法：소연＝小娟、미연＝薇娟、우기＝雨琦、슈화＝舒華、민니＝Minnie（「소연이」「미연이」的 이 是語尾，不要翻出來）。
            同一場直播裡，不確定的名稱或詞（例如歌名、暱稱）要沿用前文已經用過的寫法，不要每句換一種翻法。
            韓文像是辨識錯亂、意思不清楚時，沿用參考翻譯，不要自己補上原文沒有的名稱或活動（例如不要補出「K-Con」）；譯文必須是通順的中文句子，不可以出現「真你看這」這種詞序錯亂的句子。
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
            user += request.mode == .live
                ? "【前文（韓文 → 已確認的中文），僅供理解，不要重翻或輸出】\n"
                : "【上下文，僅供理解，不要翻譯】\n"
            user += request.context.map { "- \($0.text)" }.joined(separator: "\n")
            user += "\n\n"
        }
        if let hint = request.hint, !hint.isEmpty {
            user += "【參考翻譯（口譯模型初稿，僅供判斷聽錯的字）】\n" + hint + "\n\n"
        }
        user += "【需要翻譯】\n"
        user += request.segments.enumerated().map { item in
            let tag = item.element.isImageText ? "（圖片中的文字）" : ""
            return "[\(item.offset + 1)] \(tag)\(item.element.text)"
        }.joined(separator: "\n")
        return Prompt(system: system, user: user)
    }

    /// 即時口譯模型的系統說明（讓初稿較貼近偶像直播的口語）。
    func liveTranslateInstruction() -> String {
        var text = "這是韓國偶像（K-pop）的直播、Vlog 或綜藝影片，多人聊天、語氣輕鬆。請翻成台灣常用的繁體中文口語，保留撒嬌、玩笑語氣；粉絲用語（例如 MBTI 的 J／T 人、粉絲服務、姐姐）照台灣粉絲習慣說法。"
        let glossaryLines = glossary.promptLines()
        if !glossaryLines.isEmpty {
            text += "\n專有名詞與指定譯法：\n" + glossaryLines.joined(separator: "\n")
        }
        return text
    }

    /// 直播字幕（Gemini 聽寫）：音訊直接交給模型聽寫＋翻譯。
    func liveAudioSystemPrompt() -> String {
        var system = """
        你是 K-pop 直播即時字幕員。使用者會給你一段約 6～10 秒、來自韓國藝人影片或直播的音訊，可能有背景音樂、效果音或多人說話。
        1. 聽寫音訊中「說話」的韓文內容；忽略背景音樂、歌聲與效果音。開頭或結尾被切斷的半個字可以省略。
        2. 翻成簡短、口語、自然的台灣繁體中文字幕，保留撒嬌、玩笑的語氣；不要加註解。
        """
        let glossaryLines = glossary.promptLines()
        if !glossaryLines.isEmpty {
            system += "\n\n專有名詞與指定譯法：\n" + glossaryLines.joined(separator: "\n")
        }
        system += """


        輸出格式（只輸出這兩行）：
        KO: 韓文聽寫
        ZH: 中文字幕
        如果沒有人說話（只有音樂、歌聲或雜音），只輸出：NONE
        """
        return system
    }

    /// 解析「KO: …／ZH: …」；NONE 或沒有中文時回傳 nil。
    static func parseLiveAudioOutput(_ content: String) -> (korean: String, chinese: String)? {
        var korean = "", chinese = ""
        for raw in content.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let upper = line.uppercased()
            if upper.hasPrefix("KO:") || upper.hasPrefix("KO：") {
                korean = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            } else if upper.hasPrefix("ZH:") || upper.hasPrefix("ZH：") {
                chinese = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            }
        }
        if chinese.isEmpty {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            // 沒照格式但有內容：整段當作中文字幕
            if trimmed.isEmpty || trimmed.uppercased().hasPrefix("NONE") { return nil }
            return (korean, trimmed)
        }
        if chinese.uppercased() == "NONE" { return nil }
        return (korean, chinese)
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
