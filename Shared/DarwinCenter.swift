import Foundation

/// 跨程序通知（不帶資料，資料放在 App Group 容器）。
enum DarwinNotification: String, CaseIterable {
    case frameReady
    case broadcastStarted
    case broadcastFinished
    /// 直播模式：有新的音訊片段（AudioChunkStore）
    case audioReady

    var name: String { "\(AppGroup.identifier).\(rawValue)" }
}

final class DarwinCenter {
    static let shared = DarwinCenter()

    private let lock = NSLock()
    private var handlers: [String: () -> Void] = [:]

    func post(_ note: DarwinNotification) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(note.name as CFString), nil, nil, true)
    }

    /// handler 會在任意執行緒被呼叫。
    func observe(_ note: DarwinNotification, handler: @escaping () -> Void) {
        lock.lock(); handlers[note.name] = handler; lock.unlock()

        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            observer,
            { _, observer, name, _, _ in
                guard let observer, let name else { return }
                let center = Unmanaged<DarwinCenter>.fromOpaque(observer).takeUnretainedValue()
                center.fire(name.rawValue as String)
            },
            note.name as CFString,
            nil,
            .deliverImmediately)
    }

    private func fire(_ name: String) {
        lock.lock(); let handler = handlers[name]; lock.unlock()
        handler?()
    }
}
