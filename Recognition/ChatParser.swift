import CoreGraphics
import Foundation

enum Speaker: String, Codable {
    case artist, user, unknown
}

enum ChatSide: String, Codable, CaseIterable {
    case left, right
}

enum MessageKind: String, Codable {
    /// 一般文字訊息
    case text
    /// 圖片或靜態貼圖裡的文字（字級明顯小於一般訊息）
    case imageText
}

struct ChatBubble {
    var text: String
    var lines: [String]
    var box: CGRect
    var side: ChatSide?
    var speaker: Speaker
    var kind: MessageKind
    /// 最後一行的位置（判斷同一行被表情符號切成兩段用）
    var lastLine: CGRect = .zero
}

struct ParseResult {
    var bubbles: [ChatBubble]
    /// 落在動畫區（動態貼圖、影片）而被略過的行數；這些文字每格都可能不同，不能參與去重
    var animatedLinesDropped: Int
    /// ARTIST 標籤、暱稱、頭像字等被排除的行數
    var headerLinesDropped: Int = 0
    /// 緊貼 PiP 上緣、或有幾行落在動畫區，可能不完整而暫緩輸出的氣泡數
    var occludedBubbles: Int = 0
    /// 貼近 ROI 下緣、但字高完整而保留的行數
    var bottomEdgeKept: Int = 0
    /// 貼近 ROI 下緣、字高不完整（被裁切）而丟棄的行數
    var bottomEdgeDropped: Int = 0
    /// 畫面下半部有鍵盤（在輸入框打字、或捷徑跳出輸入框），這張不是單純的聊天畫面
    var keyboardVisible = false
}

/// 把 OCR 行組合成聊天氣泡，判斷說話者，並分出「圖片文字」。
/// ⚠️ 版面規則需以實際 Bubble 截圖校正（左右對齊、時間戳位置、貼圖大小）。
struct ChatParser {
    var artistSide: ChatSide = .left
    /// 貼近 ROI 上下邊緣的行可能是被裁切的半則訊息，丟棄
    var edgeMargin: Double = 0.012
    /// 字高低於「一般訊息字高」的此比例 → 視為圖片文字
    var imageTextHeightRatio: Double = 0.72
    /// 一般訊息的字高（跨影格平滑）
    private(set) var typicalLineHeight: Double?
    /// 頭像欄：右緣在此之左的短字（頭像上的字）不是訊息
    var avatarColumnMaxX: Double = 0.16
    /// 曾出現在「ARTIST」標籤旁的暱稱（正規化後），之後即使標籤沒被辨識到也能排除
    private(set) var knownNames: [String] = []

    private static let timestampPattern = try! NSRegularExpression(
        pattern: #"^\s*((오전|오후|AM|PM|上午|下午)\s*)?\d{1,2}:\d{2}\s*((오전|오후|AM|PM))?\s*$"#,
        options: [.caseInsensitive])
    private static let dateOrCountPattern = try! NSRegularExpression(
        pattern: #"^\s*[\d\s.,:/\-년월일]+\s*$"#)

    /// - occluder: PiP 懸浮視窗在畫面中的位置。緊貼在它上緣的氣泡可能還有幾行被它蓋住，
    ///   先不輸出，等訊息往上捲、完整露出後再翻，避免只翻到半則。
    mutating func parse(_ lines: [OCRLine], animated: AnimatedGrid?, occluder: CGRect? = nil) -> ParseResult {
        // 鍵盤打開時（在泡泡輸入框打字、或用動作按鈕跑中翻韓捷徑），按鍵和選字列會被讀成一堆一兩個字的短行。
        // 這種畫面整張略過：不翻，也不拿來更新歷史，否則關掉鍵盤後畫面一直對不上、後面的新訊息會漏翻。
        let keyLike = lines.filter { $0.box.minY > 0.55 && MessageDeduplicator.normalize($0.text).count <= 2 }.count
        if keyLike >= 6 {
            return ParseResult(bubbles: [], animatedLinesDropped: 0, keyboardVisible: true)
        }
        var dropped = 0, edgeKept = 0, edgeDropped = 0
        /// 被動畫區略過、但看起來是訊息文字的行：它所屬的氣泡此刻不完整
        var droppedTextBoxes: [CGRect] = []
        let candidates = lines.filter { line in
            if let animated, animated.covers(line.box) {
                dropped += 1
                if isMessageLine(line) { droppedTextBoxes.append(line.box) }
                return false
            }
            guard isMessageLine(line) else { return false }
            // 貼近下緣：最新一則常落在這裡（輸入列高度變動、網址列縮放）。
            // 字高完整就是整行都看得到，照常保留；字高不足才是被裁掉一半的行。
            if line.box.maxY > 1 - edgeMargin {
                if isCompleteBottomLine(line) { edgeKept += 1; return true }
                edgeDropped += 1
                return false
            }
            return true
        }.sorted { $0.box.minY < $1.box.minY }
        let (headerless, headerCount) = removeHeaders(candidates)
        let kept = Self.orderRows(headerless)

        updateTypicalHeight(kept)

        var bubbles: [ChatBubble] = []
        for line in kept {
            let side = Self.side(of: line.box)
            let kind = kind(of: line)
            // 同一行被表情符號切成兩段（例如「…없어서🥺 그리구」）：後半段在右邊，
            // 不能因為位置偏右就當成粉絲的訊息另起一則，要接回同一則
            if var last = bubbles.last, last.kind == .text, kind == .text,
               Self.sameRow(last.lastLine, line.box),
               line.box.minX >= last.lastLine.maxX - 0.01, line.box.minX - last.lastLine.maxX < 0.15 {
                last.text += " " + line.text
                last.lines[last.lines.count - 1] += " " + line.text
                last.box = last.box.union(line.box)
                last.lastLine = last.lastLine.union(line.box)
                bubbles[bubbles.count - 1] = last
                continue
            }
            if var last = bubbles.last, shouldMerge(last, line, side: side, kind: kind) {
                last.text += " " + line.text
                last.lines.append(line.text)
                last.box = last.box.union(line.box)
                last.lastLine = line.box
                if kind == .imageText { last.side = Self.side(of: last.box); last.speaker = speaker(for: last.side) }
                bubbles[bubbles.count - 1] = last
            } else {
                bubbles.append(ChatBubble(text: line.text, lines: [line.text], box: line.box, side: side,
                                          speaker: speaker(for: side), kind: kind, lastLine: line.box))
            }
        }
        // 打開鍵盤時，按鍵上的字會被讀成一堆單一字元的「訊息」（니、다、구…），整批丟掉
        let isTiny: (ChatBubble) -> Bool = { MessageDeduplicator.normalize($0.text).count <= 1 }
        if bubbles.filter(isTiny).count >= 3 { bubbles.removeAll(where: isTiny) }
        var occluded = 0
        // 長訊息有幾行落在動畫區（例如旁邊的動態貼圖、捲動中）被略過時，剩下的行只是半則：
        // 先不輸出，等動畫區清除、整則完整後再翻，避免先翻半則、再翻整則。
        if !droppedTextBoxes.isEmpty, let typical = typicalLineHeight {
            bubbles.removeAll { b in
                let partial = droppedTextBoxes.contains { d in
                    let horizontal = d.maxX > b.box.minX && d.minX < b.box.maxX
                    let gap = max(d.minY - b.box.maxY, b.box.minY - d.maxY)
                    return horizontal && gap < typical * 1.0
                }
                if partial { occluded += 1 }
                return partial
            }
        }
        if let occluder, let typical = typicalLineHeight {
            bubbles.removeAll { b in
                let horizontal = b.box.maxX > occluder.minX && b.box.minX < occluder.maxX
                let touches = b.box.maxY > occluder.minY - typical * 1.5 && b.box.minY < occluder.maxY
                if horizontal && touches { occluded += 1; return true }
                return false
            }
        }
        return ParseResult(bubbles: bubbles, animatedLinesDropped: dropped, headerLinesDropped: headerCount,
                           occludedBubbles: occluded, bottomEdgeKept: edgeKept, bottomEdgeDropped: edgeDropped)
    }

    /// 貼近下緣的行是否完整：字高達到一般訊息字高的 85%，且沒有直接頂到影像邊界。
    /// 被裁切的行字高會明顯變矮；還不知道一般字高時保守丟棄。
    private func isCompleteBottomLine(_ line: OCRLine) -> Bool {
        guard let typical = typicalLineHeight else { return false }
        return Double(line.box.height) >= typical * 0.85 && line.box.maxY < 0.998
    }

    // MARK: - 標頭（ARTIST 標籤、暱稱、頭像字）

    /// 藝人訊息上方的「ARTIST 標籤 + 暱稱」與頭像上的字每則都會重複出現，
    /// 而且暱稱常含特殊符號、OCR 結果不穩定，留著會被當成訊息翻譯，也會干擾去重對齊。
    private mutating func removeHeaders(_ lines: [OCRLine]) -> ([OCRLine], Int) {
        let badges = lines.filter { Self.isBadge($0.text) }
        var drop = Set<Int>()
        for (index, line) in lines.enumerated() {
            if Self.isBadge(line.text) || Self.startsWithBadge(line.text) { drop.insert(index); continue }
            // 與標籤同一列、在標籤右側 → 暱稱
            if badges.contains(where: { Self.sameRow($0.box, line.box) && line.box.minX >= $0.box.midX }) {
                rememberName(line.text)
                drop.insert(index); continue
            }
            if isKnownName(line.text) { drop.insert(index); continue }
            // 頭像上的字（例如頭像是文字圖）
            if line.box.maxX < avatarColumnMaxX && line.text.trimmingCharacters(in: .whitespaces).count <= 2 {
                drop.insert(index)
            }
        }
        let kept = lines.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
        return (kept, drop.count)
    }

    private static func latinOnly(_ text: String) -> String {
        String(text.uppercased().unicodeScalars.filter { (0x41...0x5A).contains($0.value) }.map(Character.init))
    }

    /// 「ARTIST」標籤（容許 1 個字元的 OCR 誤差，例如 ARTlST）
    static func isBadge(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 10 else { return false }
        let letters = latinOnly(trimmed)
        guard letters.count >= 5, letters.count <= 7 else { return false }
        return MessageDeduplicator.levenshtein(letters, "ARTIST") <= 1
    }

    /// OCR 把標籤和暱稱讀成同一行：「ARTIST 하루 ✿」
    static func startsWithBadge(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.count <= 30, let first = trimmed.split(separator: " ").first else { return false }
        return isBadge(String(first)) && trimmed.count > first.count
    }

    /// 同一列（被表情符號切開）的片段依左到右排列；只交換相鄰的兩行，其餘維持由上到下
    static func orderRows(_ lines: [OCRLine]) -> [OCRLine] {
        var result = lines
        guard result.count > 1 else { return result }
        for i in 1..<result.count where sameRow(result[i - 1].box, result[i].box)
            && result[i].box.minX < result[i - 1].box.minX {
            result.swapAt(i - 1, i)
        }
        return result
    }

    static func sameRow(_ a: CGRect, _ b: CGRect) -> Bool {
        let overlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        return overlap > min(a.height, b.height) * 0.4
    }

    private mutating func rememberName(_ text: String) {
        let key = MessageDeduplicator.normalize(text)
        guard !key.isEmpty, !isKnownName(text) else { return }
        knownNames.append(key)
        if knownNames.count > 20 { knownNames.removeFirst() }
    }

    private func isKnownName(_ text: String) -> Bool {
        let key = MessageDeduplicator.normalize(text)
        guard !key.isEmpty, key.count <= 20 else { return false }
        return knownNames.contains { name in
            let longest = max(name.count, key.count)
            return Double(MessageDeduplicator.levenshtein(name, key)) / Double(longest) <= 0.34
        }
    }

    private func kind(of line: OCRLine) -> MessageKind {
        guard let typical = typicalLineHeight else { return .text }
        return line.box.height < typical * imageTextHeightRatio ? .imageText : .text
    }

    /// 以本影格字高的中位數更新「一般訊息字高」。
    /// 只在行數足夠、且與既有值差距不大時更新，避免整張截圖的小字拉低基準。
    private mutating func updateTypicalHeight(_ lines: [OCRLine]) {
        guard lines.count >= 3 else { return }
        let heights = lines.map { Double($0.box.height) }.sorted()
        let median = heights[heights.count / 2]
        guard let current = typicalLineHeight else { typicalLineHeight = median; return }
        guard median > current * 0.6, median < current * 1.6 else { return }
        typicalLineHeight = current * 0.8 + median * 0.2
    }

    private func isMessageLine(_ line: OCRLine) -> Bool {
        // 上緣：捲出畫面的舊訊息，一律丟棄（下緣另外判斷，見 parse）
        if line.box.minY < edgeMargin { return false }
        let text = line.text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return false }
        let range = NSRange(text.startIndex..., in: text)
        if Self.timestampPattern.firstMatch(in: text, range: range) != nil { return false }
        if Self.dateOrCountPattern.firstMatch(in: text, range: range) != nil { return false }

        let stats = TextStats(text)
        // 以中文為主的行（例如 PiP 自己的譯文）不是韓文訊息
        if stats.han > 0 && stats.han >= stats.hangul { return false }
        // 只有表情符號、貼圖、照片（沒有文字）→ 不是需要翻譯的訊息
        return stats.hangul >= 1 || stats.latin >= 3
    }

    private func shouldMerge(_ bubble: ChatBubble, _ line: OCRLine, side: ChatSide?, kind: MessageKind) -> Bool {
        guard bubble.kind == kind else { return false }
        let lineHeight = line.box.height
        let gap = line.box.minY - bubble.box.maxY

        if kind == .imageText {
            // 同一張圖片裡的文字：行距較寬、對齊方式不固定，整塊合併
            return gap < lineHeight * 2.0
                && line.box.minX < bubble.box.maxX && line.box.maxX > bubble.box.minX
        }

        guard gap < lineHeight * 0.8 else { return false }
        guard side == bubble.side else { return false }
        // 同一氣泡的行左緣（靠左訊息）或右緣（靠右訊息）大致對齊
        switch side {
        case .left?: return abs(line.box.minX - bubble.box.minX) < 0.05
        case .right?: return abs(line.box.maxX - bubble.box.maxX) < 0.05
        case nil: return true
        }
    }

    static func side(of box: CGRect) -> ChatSide? {
        if box.minX < 0.3 && box.maxX < 0.85 { return .left }
        if box.maxX > 0.7 && box.minX > 0.15 { return .right }
        return box.midX < 0.5 ? .left : .right
    }

    private func speaker(for side: ChatSide?) -> Speaker {
        guard let side else { return .unknown }
        return side == artistSide ? .artist : .user
    }
}

struct TextStats {
    var hangul = 0, han = 0, latin = 0

    init(_ text: String) {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0xAC00...0xD7A3, 0x1100...0x11FF, 0x3130...0x318F: hangul += 1
            case 0x4E00...0x9FFF, 0x3400...0x4DBF: han += 1
            case 0x41...0x5A, 0x61...0x7A: latin += 1
            default: break
            }
        }
    }
}
