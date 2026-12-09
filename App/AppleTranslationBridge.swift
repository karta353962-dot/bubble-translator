import SwiftUI
#if canImport(Translation)
import Translation
#endif

/// Apple 機翻（Translation framework）的橋接。
///
/// iOS 18–25 只能透過 SwiftUI 的 `.translationTask` 取得 `TranslationSession`，
/// 所以由一個常駐在畫面裡的隱形 View（`AppleTranslationHost`）取得 session，
/// 在它的工作迴圈裡依序處理 `translate(_:)` 送來的請求。
/// ⚠️ App 在背景（只剩 PiP）時能否繼續機翻，需實機確認。
@MainActor
final class AppleTranslationBridge: ObservableObject {
    static let shared = AppleTranslationBridge()

    enum Availability: Equatable {
        case unknown, installed, needsDownload, unsupported, osTooOld
        var label: String {
            switch self {
            case .unknown: return "檢查中…"
            case .installed: return "✓ 已安裝韓文→繁中語言包"
            case .needsDownload: return "需要下載語言包"
            case .unsupported: return "⚠ 這台裝置不支援韓文→繁中"
            case .osTooOld: return "⚠ 需要 iOS 18 以上"
            }
        }
    }

    @Published private(set) var availability: Availability = .unknown
    /// 遞增時讓 host 重建 session（用來觸發下載語言包）
    @Published private(set) var restartToken = 0
    private(set) var wantsPrepare = false

    final class Job {
        let texts: [String]
        let continuation: CheckedContinuation<[String], Error>
        init(texts: [String], continuation: CheckedContinuation<[String], Error>) {
            self.texts = texts
            self.continuation = continuation
        }
    }

    private var inbox: AsyncStream<Job>.Continuation?
    private var waiting: [ObjectIdentifier: Job] = [:]
    private var sessionCounter = 0

    var isReady: Bool { inbox != nil }

    func translate(_ texts: [String]) async throws -> [String] {
        guard let inbox else { throw TranslationError.unavailable("Apple 機翻尚未就緒（請先開啟 App 一次）") }
        return try await withCheckedThrowingContinuation { continuation in
            let job = Job(texts: texts, continuation: continuation)
            waiting[ObjectIdentifier(job)] = job
            if case .terminated = inbox.yield(job) {
                finish(job, .failure(TranslationError.unavailable("Apple 機翻已停止")))
                return
            }
            // 保底：session 卡住或被重建時，不讓呼叫端無限等待
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                self?.finish(job, .failure(TranslationError.unavailable("Apple 機翻逾時")))
            }
        }
    }

    /// 按「下載語言包」：重建 session，並在 session 裡呼叫 prepareTranslation（會跳出系統下載畫面）。
    func requestDownload() {
        wantsPrepare = true
        restartToken += 1
    }

    func setAvailability(_ value: Availability) {
        if availability != value { DebugLog.log("apple translation availability → \(value)") }
        availability = value
    }

    fileprivate func finish(_ job: Job, _ result: Result<[String], Error>) {
        guard waiting.removeValue(forKey: ObjectIdentifier(job)) != nil else { return }
        job.continuation.resume(with: result)
    }

    #if canImport(Translation)
    @available(iOS 18.0, *)
    func run(_ session: TranslationSession) async {
        let (stream, continuation) = AsyncStream.makeStream(of: Job.self)
        inbox?.finish()
        inbox = continuation
        sessionCounter += 1
        let mySession = sessionCounter
        DebugLog.log("apple translation session ready")

        if wantsPrepare {
            wantsPrepare = false
            do {
                try await session.prepareTranslation()
                DebugLog.log("apple translation language pack prepared")
            } catch {
                DebugLog.log("apple translation prepare failed: \(error.localizedDescription)")
            }
            await Self.refreshAvailability()
        }

        for await job in stream {
            do {
                let requests = job.texts.map { TranslationSession.Request(sourceText: $0) }
                let responses = try await session.translations(from: requests)
                finish(job, .success(responses.map(\.targetText)))
            } catch {
                finish(job, .failure(TranslationError.unavailable(error.localizedDescription)))
            }
        }

        // session 結束（View 消失或重建）：還沒處理的請求一律回報失敗，避免呼叫端一直等
        if sessionCounter == mySession {
            inbox = nil
            for job in Array(waiting.values) {
                finish(job, .failure(TranslationError.unavailable("Apple 機翻 session 已結束")))
            }
        }
        DebugLog.log("apple translation session ended")
    }

    static let source = Locale.Language(identifier: "ko")
    static let target = Locale.Language(identifier: "zh-Hant")

    @available(iOS 18.0, *)
    static func refreshAvailability() async {
        let status = await LanguageAvailability().status(from: source, to: target)
        let value: Availability
        switch status {
        case .installed: value = .installed
        case .supported: value = .needsDownload
        case .unsupported: value = .unsupported
        @unknown default: value = .unknown
        }
        shared.setAvailability(value)
    }

    @available(iOS 18.0, *)
    static func logSupportedLanguages() async {
        let langs = await LanguageAvailability().supportedLanguages
        let ids = langs.map { $0.maximalIdentifier }.filter { $0.hasPrefix("zh") || $0.hasPrefix("ko") }
        DebugLog.log("apple translation supported (zh/ko): \(ids.joined(separator: ", "))")
    }
    #endif
}

/// 常駐在畫面背景的隱形 View，負責取得 TranslationSession。
struct AppleTranslationHost: View {
    @ObservedObject var bridge = AppleTranslationBridge.shared

    var body: some View {
        #if canImport(Translation)
        if #available(iOS 18.0, *) {
            SessionView(bridge: bridge)
        } else {
            Color.clear.frame(width: 0, height: 0)
                .onAppear { bridge.setAvailability(.osTooOld) }
        }
        #else
        Color.clear.frame(width: 0, height: 0)
            .onAppear { bridge.setAvailability(.osTooOld) }
        #endif
    }
}

#if canImport(Translation)
@available(iOS 18.0, *)
private struct SessionView: View {
    @ObservedObject var bridge: AppleTranslationBridge
    @State private var configuration: TranslationSession.Configuration?

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .translationTask(configuration) { session in
                await bridge.run(session)
            }
            .task {
                await AppleTranslationBridge.logSupportedLanguages()
                await AppleTranslationBridge.refreshAvailability()
                configuration = TranslationSession.Configuration(source: AppleTranslationBridge.source,
                                                                 target: AppleTranslationBridge.target)
            }
            .onChange(of: bridge.restartToken) { _ in
                configuration?.invalidate()
            }
    }
}
#endif
