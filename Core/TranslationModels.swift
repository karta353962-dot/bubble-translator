import Foundation

enum TranslationMode: String, Codable {
    /// 螢幕文字翻譯（含 Bubble 新訊息自動翻譯）
    case screen
    /// 直播語音即時翻譯（預留）
    case live
    /// 中文 → 韓文回覆翻譯（預留）
    case reply
}

/// 一個待翻譯單位。
struct SourceSegment: Identifiable, Codable {
    var id = UUID()
    let text: String
    let speaker: Speaker
    let observedAt: Date
    let mode: TranslationMode
    /// 來自圖片或貼圖裡的文字
    var isImageText = false
}

struct TranslationRequest {
    /// 本次要翻譯的段落（支援批次）
    let segments: [SourceSegment]
    /// 有限的歷史上下文，只供理解語意，不重新翻譯
    let context: [SourceSegment]
    let sourceLanguage: String
    let targetLanguage: String
    let mode: TranslationMode
    let artistProfileID: String?
    /// 即時字幕：同一段話的口譯模型初稿，只用來判斷語音辨識聽錯的字
    var hint: String? = nil
}

struct TranslatedSegment: Identifiable {
    let id: UUID          // 對應 SourceSegment.id
    let source: String
    let translated: String
    /// Apple 機翻（備援）產生的譯文，PiP 上標「［機翻］」
    var isMachine = false
}

enum CostClass: String, Codable {
    /// 完全免費（Mock、裝置端）
    case free
    /// 有免費額度但可能被限流
    case freeTierLimited
    /// 會產生費用，必須由使用者明確選擇
    case paid
}

enum TranslationError: LocalizedError {
    case network(String)
    case rateLimited
    case quotaExceeded
    case notConfigured(String)
    case unavailable(String)
    case badResponse(String)

    var isRetryable: Bool {
        switch self {
        case .network, .rateLimited: return true
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .network(let m): return "連線異常：\(m)"
        case .rateLimited: return "請求過於頻繁"
        case .quotaExceeded: return "額度已達上限"
        case .notConfigured(let m): return "尚未設定：\(m)"
        case .unavailable(let m): return "無法使用：\(m)"
        case .badResponse(let m): return "回應格式錯誤：\(m)"
        }
    }
}
