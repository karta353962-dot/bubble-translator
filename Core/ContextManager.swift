import Foundation

/// 保留最近的訊息作為翻譯上下文（只供理解，不重新翻譯）。
final class ContextManager {
    var limit = 8
    private(set) var recent: [SourceSegment] = []

    func context() -> [SourceSegment] { recent }

    func record(_ segments: [SourceSegment]) {
        recent.append(contentsOf: segments)
        if recent.count > limit { recent.removeFirst(recent.count - limit) }
    }

    func reset() { recent.removeAll() }
}
