import Foundation

/// 第一階段預設引擎：不呼叫任何網路服務，用來驗證完整流程。
/// 輸出刻意不含韓文，避免 PiP 中的文字被 OCR 誤當成新訊息。
final class MockProvider: TranslationProvider {
    let id: ProviderID = .mock
    let costClass: CostClass = .free

    /// 測試頁「模擬網路中斷」開關
    var simulateFailure: () -> Bool = { false }
    var latency: TimeInterval = 0.3
    private var counter = 0

    func translate(_ request: TranslationRequest) async throws -> [TranslatedSegment] {
        try await Task.sleep(nanoseconds: UInt64(latency * 1_000_000_000))
        if simulateFailure() {
            throw TranslationError.network("模擬網路中斷")
        }
        let batchNote = request.segments.count > 1 ? "（同批 \(request.segments.count) 則）" : ""
        return request.segments.map { segment in
            counter += 1
            let length = segment.text.filter { !$0.isWhitespace }.count
            return TranslatedSegment(
                id: segment.id,
                source: segment.text,
                translated: "〔模擬譯文 #\(counter)〕原文 \(length) 字\(batchNote)，上下文 \(request.context.count) 則")
        }
    }
}
