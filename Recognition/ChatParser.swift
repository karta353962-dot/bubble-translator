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
}

struct ParseResult {
    var bubbles: [ChatBubble]
    /// 落在動畫區（動態貼圖、影片）而被略過的行數；這些文字每格都可能不同，不能參與去重
    var animatedLinesDropped: Int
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

    private static let timestampPattern = try! NSRegularExpression(
        pattern: #"^\s*((오전|오후|AM|PM|上午|下午)\s*)?\d{1,2}:\d{2}\s*((오전|오후|AM|PM))?\s*$"#,
        options: [.caseInsensitive])
    private static let dateOrCountPattern = try! NSRegularExpression(
        pattern: #"^\s*[\d\s.,:/\-년월일]+\s*$"#)

    mutating func parse(_ lines: [OCRLine], animated: AnimatedGrid?) -> ParseResult {
        var dropped = 0
        let kept = lines.filter { line in
            if let animated, animated.covers(line.box) { dropped += 1; return false }
            return isMessageLine(line)
        }.sorted { $0.box.minY < $1.box.minY }

        updateTypicalHeight(kept)

        var bubbles: [ChatBubble] = []
        for line in kept {
            let side = Self.side(of: line.box)
            let kind = kind(of: line)
            if var last = bubbles.last, shouldMerge(last, line, side: side, kind: kind) {
                last.text += " " + line.text
                last.lines.append(line.text)
                last.box = last.box.union(line.box)
                if kind == .imageText { last.side = Self.side(of: last.box); last.speaker = speaker(for: last.side) }
                bubbles[bubbles.count - 1] = last
            } else {
                bubbles.append(ChatBubble(text: line.text, lines: [line.text], box: line.box, side: side,
                                          speaker: speaker(for: side), kind: kind))
            }
        }
        return ParseResult(bubbles: bubbles, animatedLinesDropped: dropped)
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
        if line.box.minY < edgeMargin || line.box.maxY > 1 - edgeMargin { return false }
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
