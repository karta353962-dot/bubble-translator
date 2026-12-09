import Foundation

/// 只讓 continuation 被 resume 一次（先到先贏）。
private final class ResumeOnce<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?
    init(_ continuation: CheckedContinuation<T, Never>) { self.continuation = continuation }
    func resume(_ value: T) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}

/// 依翻譯策略選擇引擎，套用額度保護、重試與機翻備援（SPEC 2.4.1）。
///
/// AI 為主＋機翻備援：
/// - 尚未設定 AI、額度用完、被限流、重試後仍失敗 → 本批改用 Apple 機翻
/// - 被限流後 1 分鐘內直接用機翻；每日額度用完則當天都用機翻（QuotaGuard 隔天自動恢復）
/// - 網路錯誤：下一批照常先試 AI
/// 備援只會是免費的 Apple 機翻，絕不會改用另一個付費 AI。
final class TranslationRouter {
    private var providers: [ProviderID: TranslationProvider] = [:]
    private let quota: QuotaGuard
    var strategy: TranslationStrategy = .mock
    /// AI 是否已填好設定（由 Controller 提供）
    var aiConfigured: () -> Bool = { false }
    var maxAttempts = 2
    /// 被限流後，這個時間之前直接用機翻
    private var aiPausedUntil: Date?

    /// 最近一批實際使用的引擎（狀態列顯示用）
    private(set) var lastEngine: ProviderID?
    private(set) var lastFallbackReason: String?

    init(quota: QuotaGuard) {
        self.quota = quota
    }

    func register(_ provider: TranslationProvider) {
        providers[provider.id] = provider
    }

    /// AI 超過這麼多秒還沒回應，先回傳 Apple 機翻，AI 到了再透過 onUpgrade 替換（0 = 關閉）
    var hedgeAfter: Double = 3
    /// 最近一批是「AI 太慢先用機翻」，不是 AI 失敗
    private(set) var lastHedged = false

    func translate(_ request: TranslationRequest,
                   onUpgrade: @escaping ([TranslatedSegment]) -> Void = { _ in }) async throws -> [TranslatedSegment] {
        lastHedged = false
        if strategy == .aiWithFallback, hedgeAfter > 0, aiSkipReason() == nil {
            return try await translateHedged(request, onUpgrade: onUpgrade)
        }
        return try await translatePlain(request)
    }

    private func translateHedged(_ request: TranslationRequest,
                                 onUpgrade: @escaping ([TranslatedSegment]) -> Void) async throws -> [TranslatedSegment] {
        let aiTask = Task { try await self.run(.openAICompatible, request, retry: true) }
        let early = await Self.result(of: aiTask, within: hedgeAfter)
        switch early {
        case .success(let segments)?:
            lastEngine = .openAICompatible
            lastFallbackReason = nil
            return segments
        case .failure(let error)?:
            if error is CancellationError { throw error }
            if case TranslationError.rateLimited = error { aiPausedUntil = Date().addingTimeInterval(60) }
            return try await fallback(request, reason: (error as? TranslationError)?.errorDescription
                                      ?? error.localizedDescription)
        case nil:
            // AI 還沒回來：先顯示機翻，AI 之後成功就替換
            DebugLog.log(String(format: "AI slower than %.1fs → show machine translation first", hedgeAfter))
            let machine: [TranslatedSegment]
            do {
                machine = try await run(.appleTranslation, request, retry: false)
            } catch {
                // 機翻也不能用（例如 App 在背景時無法機翻）：改成等 AI
                DebugLog.log("machine translation unavailable (\(error.localizedDescription)) → wait for AI")
                let segments = try await aiTask.value
                lastEngine = .openAICompatible
                return segments
            }
            lastHedged = true
            Task {
                switch await aiTask.result {
                case .success(let segments):
                    DebugLog.log("AI arrived late → replace machine translation")
                    onUpgrade(segments)
                case .failure(let error):
                    if case TranslationError.rateLimited = error { self.aiPausedUntil = Date().addingTimeInterval(60) }
                    DebugLog.log("late AI failed, keep machine translation: \(error.localizedDescription)")
                }
            }
            return machine
        }
    }

    /// 在時限內取得 task 結果；逾時回傳 nil（task 繼續執行）
    private static func result<T>(of task: Task<T, Error>, within seconds: Double) async -> Result<T, Error>? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Result<T, Error>?, Never>) in
            let once = ResumeOnce(continuation)
            Task { once.resume(await task.result) }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                once.resume(nil)
            }
        }
    }

    private func translatePlain(_ request: TranslationRequest) async throws -> [TranslatedSegment] {
        switch strategy {
        case .mock:
            return try await run(.mock, request, retry: true)
        case .appleOnly:
            return try await run(.appleTranslation, request, retry: false)
        case .aiOnly:
            guard aiConfigured() else { throw TranslationError.notConfigured("AI 翻譯（請在設定填入金鑰）") }
            return try await run(.openAICompatible, request, retry: true)
        case .aiWithFallback:
            if let reason = aiSkipReason() {
                return try await fallback(request, reason: reason)
            }
            do {
                let result = try await run(.openAICompatible, request, retry: true)
                lastFallbackReason = nil
                return result
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if case TranslationError.rateLimited = error { aiPausedUntil = Date().addingTimeInterval(60) }
                return try await fallback(request, reason: (error as? TranslationError)?.errorDescription
                                          ?? error.localizedDescription)
            }
        }
    }

    private func aiSkipReason() -> String? {
        if !aiConfigured() { return "尚未設定 AI" }
        if let until = aiPausedUntil, until > Date() { return "AI 被限流，1 分鐘後再試" }
        aiPausedUntil = nil
        if quota.isExhaustedToday(.openAICompatible) { return "AI 今日額度已用完" }
        return nil
    }

    private func fallback(_ request: TranslationRequest, reason: String) async throws -> [TranslatedSegment] {
        if lastFallbackReason != reason { DebugLog.log("fallback → apple translation: \(reason)") }
        lastFallbackReason = reason
        return try await run(.appleTranslation, request, retry: false)
    }

    private func run(_ id: ProviderID, _ request: TranslationRequest, retry: Bool) async throws -> [TranslatedSegment] {
        guard let provider = providers[id] else {
            throw TranslationError.notConfigured(id.displayName)
        }
        lastEngine = id
        var attempt = 0
        while true {
            attempt += 1
            try quota.consume(provider.id)
            do {
                return try await provider.translate(request)
            } catch let error as TranslationError where retry && error.isRetryable && attempt < maxAttempts {
                if case .rateLimited = error { throw error }   // 限流不重試，交給備援
                let delay = 0.5 * pow(2, Double(attempt - 1))
                DebugLog.log("translate retry \(attempt) after \(delay)s: \(error.localizedDescription)")
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                try Task.checkCancellation()
            }
        }
    }
}
