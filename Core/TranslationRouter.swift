import Foundation

/// 依設定選擇引擎，套用額度保護與重試。
final class TranslationRouter {
    private var providers: [ProviderID: TranslationProvider] = [:]
    private let quota: QuotaGuard
    var selected: ProviderID = .mock
    var maxAttempts = 3

    init(quota: QuotaGuard) {
        self.quota = quota
    }

    func register(_ provider: TranslationProvider) {
        providers[provider.id] = provider
    }

    func translate(_ request: TranslationRequest) async throws -> [TranslatedSegment] {
        guard let provider = providers[selected] else {
            throw TranslationError.notConfigured(selected.displayName)
        }
        var attempt = 0
        while true {
            attempt += 1
            try quota.consume(provider.id)
            do {
                return try await provider.translate(request)
            } catch let error as TranslationError where error.isRetryable && attempt < maxAttempts {
                let delay = 0.5 * pow(2, Double(attempt - 1))   // 0.5s、1s
                DebugLog.log("translate retry \(attempt) after \(delay)s: \(error.localizedDescription)")
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                try Task.checkCancellation()
            }
        }
    }
}
