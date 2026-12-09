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
}

struct OverlayState: Equatable {
    var status: OverlayStatus = .notStarted
    var entries: [OverlayEntry] = []
    var displayMode: DisplayMode = .chineseOnly
    var maxEntries: Int = 4
    var shape: OverlayShape = .wide
    var fontScale: FontScale = .medium
    /// PiP 視窗實際顯示寬度（pt）；未知時用 shape.assumedDisplayWidth
    var displayWidth: CGFloat?

    mutating func append(_ newEntries: [OverlayEntry]) {
        entries.append(contentsOf: newEntries)
        // 保留稍多於顯示數量，切換設定時仍有內容
        if entries.count > 10 { entries.removeFirst(entries.count - 10) }
    }
}
