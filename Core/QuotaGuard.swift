import Foundation

/// 免費額度保護：每日與每分鐘上限。超過即暫停，絕不自動改用付費服務。
final class QuotaGuard {
    struct Limits {
        var perMinute: Int
        var perDay: Int
    }

    private let defaults = UserDefaults.standard
    private var recent: [ProviderID: [Date]] = [:]
    /// AI 引擎的上限，由設定頁調整
    var aiLimits = Limits(perMinute: 10, perDay: 400)

    func limits(for provider: ProviderID) -> Limits? {
        switch provider {
        case .mock, .appleTranslation: return nil       // 不限
        case .openAICompatible: return aiLimits
        }
    }

    /// 檢查並記錄一次請求；超過上限時丟出 .quotaExceeded。
    func consume(_ provider: ProviderID, now: Date = Date()) throws {
        guard let limits = limits(for: provider) else { return }
        let dayKey = "quota.\(provider.rawValue).\(Self.dayString(now))"
        let usedToday = defaults.integer(forKey: dayKey)
        guard usedToday < limits.perDay else { throw TranslationError.quotaExceeded }

        var window = (recent[provider] ?? []).filter { now.timeIntervalSince($0) < 60 }
        guard window.count < limits.perMinute else { throw TranslationError.rateLimited }
        window.append(now)
        recent[provider] = window
        defaults.set(usedToday + 1, forKey: dayKey)
    }

    func isExhaustedToday(_ provider: ProviderID) -> Bool {
        guard let limits = limits(for: provider) else { return false }
        return usedToday(provider) >= limits.perDay
    }

    func usedToday(_ provider: ProviderID) -> Int {
        defaults.integer(forKey: "quota.\(provider.rawValue).\(Self.dayString(Date()))")
    }

    private static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: date)
    }
}
