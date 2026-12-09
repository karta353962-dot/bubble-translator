import Foundation

/// 所有翻譯引擎的共同介面。三種模式（screen / live / reply）共用。
protocol TranslationProvider {
    var id: ProviderID { get }
    var costClass: CostClass { get }
    func translate(_ request: TranslationRequest) async throws -> [TranslatedSegment]
}

enum ProviderID: String, Codable, CaseIterable, Identifiable {
    case mock
    case appleTranslation
    case openAICompatible

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mock: return "模擬翻譯（Mock）"
        case .appleTranslation: return "Apple 機翻"
        case .openAICompatible: return "AI 翻譯"
        }
    }
}

/// 翻譯策略（SPEC 2.4.1）。備援只會是免費的 Apple 機翻，絕不會是另一個付費 AI。
enum TranslationStrategy: String, Codable, CaseIterable, Identifiable {
    case aiWithFallback
    case aiOnly
    case appleOnly
    case mock

    var id: String { rawValue }
    var label: String {
        switch self {
        case .aiWithFallback: return "AI 為主＋機翻備援"
        case .aiOnly: return "只用 AI（額度用完時暫停）"
        case .appleOnly: return "只用 Apple 機翻"
        case .mock: return "模擬翻譯（測試用）"
        }
    }
}

/// OpenAI 相容端點預設值（使用者自行填 Key；App 不內建任何 Key）。
/// Gemini 也提供 OpenAI 相容端點，因此不需要獨立實作。
/// 模型名稱會隨服務更新而淘汰，設定頁可以自行修改。
struct ProviderPreset: Identifiable {
    let id: String
    let name: String
    let baseURL: String
    let defaultModel: String
    let costClass: CostClass
    /// 申請金鑰的網址（顯示在設定頁）
    let keyURL: String

    static let all: [ProviderPreset] = [
        .init(id: "gemini", name: "Google Gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
              defaultModel: "gemini-3.5-flash-lite", costClass: .freeTierLimited, keyURL: "https://aistudio.google.com/apikey"),
        .init(id: "groq", name: "Groq", baseURL: "https://api.groq.com/openai/v1",
              defaultModel: "openai/gpt-oss-20b", costClass: .freeTierLimited, keyURL: "https://console.groq.com/keys"),
        .init(id: "openai", name: "OpenAI", baseURL: "https://api.openai.com/v1",
              defaultModel: "", costClass: .paid, keyURL: "https://platform.openai.com/api-keys"),
        .init(id: "openrouter", name: "OpenRouter", baseURL: "https://openrouter.ai/api/v1",
              defaultModel: "", costClass: .freeTierLimited, keyURL: "https://openrouter.ai/keys"),
        .init(id: "ollama", name: "Ollama（區網電腦）", baseURL: "http://192.168.0.10:11434/v1",
              defaultModel: "qwen2.5:7b", costClass: .free, keyURL: ""),
        .init(id: "custom", name: "自訂", baseURL: "", defaultModel: "", costClass: .paid, keyURL: ""),
    ]

    static func find(_ id: String) -> ProviderPreset {
        all.first { $0.id == id } ?? all[0]
    }
}
