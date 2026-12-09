import Foundation

struct ChatMessage: Identifiable {
    let id = UUID()
    let text: String
    let lines: [String]
    let normalized: String
    let speaker: Speaker
    let kind: MessageKind
    let firstSeen: Date
}

/// 以「序列對齊」找出真正的新訊息：
/// - 畫面序列完全落在歷史內 → 只是捲動，不翻譯
/// - 畫面尾端超出歷史最後一則 → 超出部分才是新訊息
/// - 相同文字連續出現且數量增加 → 也視為新訊息
/// - 完全對不上（切換聊天室）→ 重設基準，不翻譯既有內容
final class MessageDeduplicator {
    enum Outcome {
        case empty
        case baseline(count: Int)
        case unchanged
        case scrolled
        case appended([ChatMessage])
        case reset(count: Int)
    }

    private(set) var history: [ChatMessage] = []
    var capacity = 200
    /// 正規化編輯距離 ≤ 此值視為同一則（容忍 OCR 誤差）
    var maxDistance = 0.15

    func reset() { history.removeAll() }

    func ingest(_ bubbles: [ChatBubble], now: Date = Date()) -> Outcome {
        let screen = bubbles.map {
            ChatMessage(text: $0.text, lines: $0.lines, normalized: Self.normalize($0.text),
                        speaker: $0.speaker, kind: $0.kind, firstSeen: now)
        }
        guard !screen.isEmpty else { return .empty }

        if history.isEmpty {
            history = screen
            return .baseline(count: screen.count)
        }

        // 找出最佳對齊：(畫面索引 i, 歷史索引 h, 往前連續相符長度 run)
        var best: (i: Int, h: Int, run: Int)?
        for i in screen.indices {
            for h in history.indices where similar(screen[i], history[h]) {
                var run = 1
                while i - run >= 0, h - run >= 0, similar(screen[i - run], history[h - run]) { run += 1 }
                if let b = best {
                    let better = run > b.run
                        || (run == b.run && h > b.h)
                        || (run == b.run && h == b.h && i > b.i)
                    if better { best = (i, h, run) }
                } else {
                    best = (i, h, run)
                }
            }
        }

        guard let match = best else {
            history = screen
            return .reset(count: screen.count)
        }

        let tail = Array(screen[(match.i + 1)...])
        if match.h == history.count - 1 {
            guard !tail.isEmpty else { return .unchanged }
            history.append(contentsOf: tail)
            if history.count > capacity { history.removeFirst(history.count - capacity) }
            return .appended(tail)
        }
        // 對齊到歷史中段 → 使用者往上捲動（或 OCR 不穩定）。保守處理：不翻譯。
        return .scrolled
    }

    private func similar(_ a: ChatMessage, _ b: ChatMessage) -> Bool {
        if a.kind != b.kind { return false }
        if a.speaker != b.speaker && a.speaker != .unknown && b.speaker != .unknown { return false }
        if a.normalized == b.normalized { return true }
        let longest = max(a.normalized.count, b.normalized.count)
        guard longest > 0 else { return false }
        // 長度差距過大就不必計算編輯距離
        if Double(abs(a.normalized.count - b.normalized.count)) / Double(longest) > maxDistance { return false }
        return Double(Self.levenshtein(a.normalized, b.normalized)) / Double(longest) <= maxDistance
    }

    /// 去除空白、標點與符號；只剩表情符號時保留原文。
    static func normalize(_ text: String) -> String {
        let kept = text.lowercased().unicodeScalars.filter {
            CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
        }
        let result = String(String.UnicodeScalarView(kept))
        return result.isEmpty ? text.trimmingCharacters(in: .whitespacesAndNewlines) : result
    }

    static func levenshtein(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var prev = Array(0...y.count)
        var curr = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            curr[0] = i
            for j in 1...y.count {
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&prev, &curr)
        }
        return prev[y.count]
    }
}
