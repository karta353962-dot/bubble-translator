import UIKit

enum OverlayStatus: Equatable {
    case notStarted
    case waiting
    /// AI 無法使用，目前用 Apple 機翻備援
    case waitingFallback
    case translating
    case error(String)
    case stopped
    case quotaExceeded

    /// 直播語音模式的狀態文字
    func label(live: Bool) -> String {
        guard live else { return label }
        switch self {
        case .waiting: return "● 聆聽中（直播語音）"
        case .waitingFallback: return "● 聆聽中（備援：機翻）"
        case .notStarted: return "○ 尚未開始廣播（直播語音）"
        default: return label
        }
    }

    var label: String {
        switch self {
        case .notStarted: return "○ 尚未開始廣播"
        case .waiting: return "● 等待新訊息"
        case .waitingFallback: return "● 等待新訊息（備援：機翻）"
        case .translating: return "◐ 翻譯中…"
        case .error(let m): return "⚠ 連線異常（重試中）\(m.isEmpty ? "" : "：\(m)")"
        case .stopped: return "⏸ 即時翻譯已停止"
        case .quotaExceeded: return "⛔ 額度已達上限"
        }
    }

    var color: UIColor {
        switch self {
        case .waiting: return UIColor(red: 0.45, green: 0.9, blue: 0.55, alpha: 1)
        case .waitingFallback: return UIColor(red: 0.95, green: 0.85, blue: 0.4, alpha: 1)
        case .translating: return UIColor(red: 0.45, green: 0.75, blue: 1, alpha: 1)
        case .error, .quotaExceeded: return UIColor(red: 1, green: 0.6, blue: 0.35, alpha: 1)
        case .notStarted, .stopped: return UIColor(white: 0.7, alpha: 1)
        }
    }
}

struct OverlayEntry: Identifiable, Equatable {
    let id: UUID
    let source: String
    let translated: String
    let time: Date
    /// 即時口譯的初稿（之後會被 AI 精譯取代）
    var isDraft = false
}

struct OverlayState: Equatable {
    var status: OverlayStatus = .notStarted
    var entries: [OverlayEntry] = []
    var displayMode: DisplayMode = .chineseOnly
    var maxEntries: Int = 4
    /// 直播語音模式（狀態列與提示文字不同）
    var isLive = false
    var shape: OverlayShape = .wide
    var heightScale: Double = 1
    var fontScale: FontScale = .medium
    /// PiP 視窗實際顯示寬度（pt）；未知時用 shape.assumedDisplayWidth
    var displayWidth: CGFloat?

    mutating func append(_ newEntries: [OverlayEntry]) {
        entries.append(contentsOf: newEntries)
        // 保留稍多於顯示數量，切換設定時仍有內容
        if entries.count > 10 { entries.removeFirst(entries.count - 10) }
    }

    /// 相同 id 就更新內容（即時口譯：同一行字幕持續長出來），否則新增。
    mutating func upsert(_ entry: OverlayEntry) {
        if let i = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[i] = OverlayEntry(id: entry.id, source: entry.source, translated: entry.translated,
                                      time: entries[i].time, isDraft: entry.isDraft)
        } else {
            append([entry])
        }
    }

    /// 加入一則精譯，並移除在 cutoff 之前建立的初稿；精譯放在剩下的初稿前面。
    mutating func insertFinal(_ entry: OverlayEntry, removingDraftsBefore cutoff: Date, keeping keep: UUID? = nil) {
        entries.removeAll { $0.isDraft && $0.time <= cutoff && $0.id != keep }
        let index = entries.firstIndex(where: \.isDraft) ?? entries.count
        entries.insert(entry, at: index)
        if entries.count > 10 { entries.removeFirst(entries.count - 10) }
    }

    /// 把同一則（相同 id）的譯文換掉，例如先顯示的機翻換成較晚到的 AI 譯文。回傳換了幾則。
    @discardableResult
    mutating func replace(id: UUID, translated: String) -> Bool {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return false }
        let old = entries[i]
        entries[i] = OverlayEntry(id: old.id, source: old.source, translated: translated, time: old.time)
        return true
    }
}
