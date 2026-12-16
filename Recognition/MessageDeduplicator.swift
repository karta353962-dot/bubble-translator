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

/// 以「序列對齊」（容錯的局部對齊，見 align）找出真正的新訊息：
/// - 畫面對齊到歷史中段 → 只是捲動，不翻譯
/// - 畫面對齊到歷史最後一則 → 之後的部分才是新訊息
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

    /// 畫面只有局部變化、卻完全對不上歷史時，最多把幾則當新訊息
    var maxContinuation = 8

    /// - localChange: 擴充程式回報這張與上一張只有局部變化（不是切換聊天室或整頁跳動）。
    ///   例如畫面上方有一張大貼圖、只剩一兩則文字，一次來好幾則就把舊的全擠出畫面，
    ///   這時對不上歷史並不是換了聊天室，而是全部都是新訊息。
    /// - pageChange: 整頁幾乎都變了（切換聊天室）。
    func ingest(_ bubbles: [ChatBubble], localChange: Bool = false, pageChange: Bool = true,
                now: Date = Date()) -> Outcome {
        let screen = bubbles.map {
            ChatMessage(text: $0.text, lines: $0.lines, normalized: Self.normalize($0.text),
                        speaker: $0.speaker, kind: $0.kind, firstSeen: now)
        }
        guard !screen.isEmpty else { return .empty }

        if history.isEmpty {
            history = screen
            return .baseline(count: screen.count)
        }

        switch align(screen) {
        case .none where localChange && screen.count <= maxContinuation:
            history.append(contentsOf: screen)
            if history.count > capacity { history.removeFirst(history.count - capacity) }
            return .appended(screen)
        case .none where !pageChange:
            // 大貼圖或長訊息一次把舊訊息擠出畫面（差異約 0.15～0.25），對不上歷史，
            // 但還是同一個聊天室：歷史裡找不到的最後幾則就是新訊息，不能整批當基準丟掉。
            // 只看一般文字：圖片文字每次 OCR 都略有不同，重讀不代表是新的；單一字元多半是鍵盤或雜訊
            let unseen = screen.filter { s in
                s.kind == .text && s.normalized.count >= 2 && !history.contains { similar(s, $0) }
            }
            let fresh = Array(unseen.suffix(3))
            history.append(contentsOf: screen)
            if history.count > capacity { history.removeFirst(history.count - capacity) }
            return fresh.isEmpty ? .reset(count: screen.count) : .appended(fresh)
        case .none:
            history = screen
            return .reset(count: screen.count)
        case .scrolled:
            // 畫面對齊到歷史中段 → 使用者往上捲動。保守處理：不翻譯。
            return .scrolled
        case .atEnd(let consumed):
            let tail = Array(screen[consumed...])
            guard !tail.isEmpty else { return .unchanged }
            history.append(contentsOf: tail)
            if history.count > capacity { history.removeFirst(history.count - capacity) }
            return .appended(tail)
        }
    }

    enum Alignment: Equatable {
        /// 畫面與歷史完全對不上
        case none
        /// 畫面落在歷史中段
        case scrolled
        /// 畫面前 consumed 則對齊到歷史尾端，之後的是新訊息
        case atEnd(consumed: Int)
    }

    /// 局部序列對齊（Smith-Waterman）：容許中間有一兩則 OCR 誤讀、漏讀或多讀，
    /// 不會因為單一則不穩定就誤判成捲動。
    /// - 相符 +2、不符 -2、跳過一則 -1；分數歸零即重新起算（兩端都可自由開始）
    /// - 「結束在歷史最後一則」的最佳分數 ≥「畫面全部用完」的最佳分數 → 畫面在最底端
    func align(_ screen: [ChatMessage]) -> Alignment {
        let n = screen.count, m = history.count
        guard n > 0, m > 0 else { return .none }
        var dp = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        var best = 0
        for i in 1...n {
            for h in 1...m {
                let diag = dp[i - 1][h - 1] + matchScore(screen[i - 1], history[h - 1])
                let v = max(0, diag, dp[i - 1][h] - 1, dp[i][h - 1] - 1)
                dp[i][h] = v
                best = max(best, v)
            }
        }
        guard best >= 2 else { return .none }

        // 對齊到歷史尾端：取分數最高者；同分取較大的 i（新訊息較少，較保守）
        var endScore = 0, consumed = 0
        for i in 1...n where dp[i][m] >= endScore {
            endScore = dp[i][m]; consumed = i
        }
        let fullScore = (1...m).map { dp[n][$0] }.max() ?? 0
        // endScore 1 = 對到一則後，歷史最後一則在畫面上找不到（例如基準影格把 PiP 底下的字也讀進去了）。
        // 只有一兩則訊息的短畫面靠這個才不會被誤判成捲動、卡住後面的新訊息。
        if endScore >= 1 && endScore >= fullScore { return .atEnd(consumed: consumed) }
        return .scrolled
    }

    /// 相同 +2；OCR 讀錯一兩個字的「大概相同」+1；不同 -2
    private func matchScore(_ a: ChatMessage, _ b: ChatMessage) -> Int {
        if similar(a, b) { return 2 }
        if a.speaker != b.speaker && a.speaker != .unknown && b.speaker != .unknown { return -2 }
        let x = a.normalized, y = b.normalized
        guard min(x.count, y.count) >= 3 else { return -2 }
        let longest = max(x.count, y.count)
        return Double(Self.levenshtein(x, y)) / Double(longest) <= 0.4 ? 1 : -2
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
