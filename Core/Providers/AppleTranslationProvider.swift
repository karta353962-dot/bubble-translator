import Foundation

/// 預留：Apple Translation framework（裝置端、免費）。
/// - iOS 18–25：TranslationSession 只能透過 SwiftUI `.translationTask` 取得，需在主 App 的 View 中橋接。
/// - iOS 26+：可直接建立 TranslationSession。
/// - 需實機確認韓文 → 繁體中文語言包是否可下載與品質。
/// 第二階段實作；目前一律回報無法使用。
final class AppleTranslationProvider: TranslationProvider {
    let id: ProviderID = .appleTranslation
    let costClass: CostClass = .free

    func translate(_ request: TranslationRequest) async throws -> [TranslatedSegment] {
        throw TranslationError.unavailable("Apple Translation 將於第二階段實作")
    }
}
