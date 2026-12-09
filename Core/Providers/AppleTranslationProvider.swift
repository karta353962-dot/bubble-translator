import Foundation

/// Apple 裝置端機翻（免費、可離線）。第二階段的備援引擎。
/// 實際翻譯交給主 App 的 `AppleTranslationBridge`（TranslationSession 只能從 SwiftUI 取得）。
/// 逐則翻譯、不使用上下文；詞庫在翻譯後替換字詞（SPEC 2.4.1）。
final class AppleTranslationProvider: TranslationProvider {
    let id: ProviderID = .appleTranslation
    let costClass: CostClass = .free

    private let engine: ([String]) async throws -> [String]
    private let glossary: ArtistGlossary

    init(glossary: ArtistGlossary, engine: @escaping ([String]) async throws -> [String]) {
        self.glossary = glossary
        self.engine = engine
    }

    func translate(_ request: TranslationRequest) async throws -> [TranslatedSegment] {
        let outputs = try await engine(request.segments.map(\.text))
        return request.segments.enumerated().map { index, segment in
            let text = index < outputs.count ? glossary.applyReplacements(to: outputs[index]) : "（未取得譯文）"
            return TranslatedSegment(id: segment.id, source: segment.text, translated: text, isMachine: true)
        }
    }
}
