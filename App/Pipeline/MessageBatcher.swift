import Foundation

/// 藝人連續傳送多則短訊息時合併成一批：
/// 最後一則後靜候 quietWindow 秒；從第一則起最多等待 maxWait 秒。
@MainActor
final class MessageBatcher {
    var quietWindow: TimeInterval = 1.2
    var maxWait: TimeInterval = 3.0
    var onFlush: (([SourceSegment]) -> Void)?

    private var pending: [SourceSegment] = []
    private var firstAt: Date?
    private var timer: Task<Void, Never>?

    func add(_ segments: [SourceSegment]) {
        guard !segments.isEmpty else { return }
        pending.append(contentsOf: segments)
        if firstAt == nil { firstAt = Date() }
        schedule()
    }

    func cancel() {
        timer?.cancel()
        timer = nil
        pending.removeAll()
        firstAt = nil
    }

    private func schedule() {
        timer?.cancel()
        let elapsed = Date().timeIntervalSince(firstAt ?? Date())
        let delay = max(0, min(quietWindow, maxWait - elapsed))
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func flush() {
        guard !pending.isEmpty else { return }
        let batch = pending
        pending.removeAll()
        firstAt = nil
        timer = nil
        onFlush?(batch)
    }
}
