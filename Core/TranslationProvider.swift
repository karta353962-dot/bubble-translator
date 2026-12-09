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
        case .appleTranslation: return "Apple 裝置端翻譯（第二階段）"
        case .openAICompatible: return "OpenAI 相容 API（第二階段）"
        }
    }

    /// 第一階段只開放 Mock
    static let phaseOneEnabled: [ProviderID] = [.mock]
}

/// OpenAI 相容端點預設值（使用者自行填 Key；App 不內建任何 Key）。
/// Gemini 也提供 OpenAI 相容端點，因此不需要獨立實作。
struct ProviderPreset: Identifiable {
    let id: String
    let name: String
    let baseURL: String
    let defaultModel: String
    let costClass: CostClass

    static let all: [ProviderPreset] = [
        .init(id: "openai", name: "OpenAI GPT", baseURL: "https://api.openai.com/v1", defaultModel: "gpt-4o-mini", costClass: .paid),
        .init(id: "gemini", name: "Google Gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai", defaultModel: "gemini-2.0-flash", costClass: .freeTierLimited),
        .init(id: "groq", name: "Groq", baseURL: "https://api.groq.com/openai/v1", defaultModel: "llama-3.3-70b-versatile", costClass: .freeTierLimited),
        .init(id: "openrouter", name: "OpenRouter", baseURL: "https://openrouter.ai/api/v1", defaultModel: "", costClass: .freeTierLimited),
        .init(id: "ollama", name: "Ollama（區網電腦）", baseURL: "http://192.168.0.10:11434/v1", defaultModel: "qwen2.5:7b", costClass: .free),
        .init(id: "custom", name: "自訂", baseURL: "", defaultModel: "", costClass: .paid),
    ]
}
