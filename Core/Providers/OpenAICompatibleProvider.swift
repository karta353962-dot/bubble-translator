import Foundation

/// 一套實作涵蓋 OpenAI、Gemini（OpenAI 相容端點）、Groq、OpenRouter、Ollama、自訂端點。
final class OpenAICompatibleProvider: TranslationProvider {
    struct Config {
        var baseURL: String
        var model: String
        var costClass: CostClass
        var timeout: TimeInterval = 10
    }

    /// API Key 在 Keychain 的帳戶名稱
    static let keyAccount = "ai.apiKey"

    let id: ProviderID = .openAICompatible
    var costClass: CostClass { config().costClass }
    /// 每次請求時讀取最新設定（設定頁修改後立即生效）
    private let config: () -> Config
    private let promptBuilder: PromptBuilder

    init(promptBuilder: PromptBuilder, config: @escaping () -> Config) {
        self.promptBuilder = promptBuilder
        self.config = config
    }

    /// 已填好 Base URL、模型與金鑰（Ollama 可不填金鑰）
    var isConfigured: Bool {
        let c = config()
        let hasKey = !(Keychain.read(account: Self.keyAccount) ?? "").isEmpty
        return !c.baseURL.trimmingCharacters(in: .whitespaces).isEmpty && !c.model.isEmpty
            && (hasKey || c.costClass == .free)
    }

    func translate(_ request: TranslationRequest) async throws -> [TranslatedSegment] {
        let config = config()
        var base = config.baseURL.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        guard !base.isEmpty, let url = URL(string: base + "/chat/completions") else {
            throw TranslationError.notConfigured("AI 網址")
        }
        guard !config.model.isEmpty else { throw TranslationError.notConfigured("AI 模型") }
        let apiKey = Keychain.read(account: Self.keyAccount)
        if (apiKey ?? "").isEmpty, config.costClass != .free { throw TranslationError.notConfigured("AI 金鑰") }

        let prompt = promptBuilder.build(request)
        let body: [String: Any] = [
            "model": config.model,
            "temperature": 0.3,
            "messages": [
                ["role": "system", "content": prompt.system],
                ["role": "user", "content": prompt.user],
            ],
        ]

        var urlRequest = URLRequest(url: url, timeoutInterval: config.timeout)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

        let result: (Data, URLResponse)
        do {
            result = try await URLSession.shared.data(for: urlRequest)
        } catch {
            if (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw TranslationError.network(error.localizedDescription)
        }
        let (data, response) = result
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 429 { throw TranslationError.rateLimited }
        guard (200..<300).contains(status) else {
            // 只記錄伺服器錯誤訊息的開頭，不含金鑰
            let detail = String(data: data.prefix(300), encoding: .utf8) ?? ""
            if status == 401 || status == 403 { throw TranslationError.notConfigured("金鑰無效或沒有權限（HTTP \(status)）") }
            if status == 400 || status == 404 { throw TranslationError.badResponse("HTTP \(status) \(detail)") }
            throw TranslationError.network("HTTP \(status)")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String
        else { throw TranslationError.badResponse("缺少 choices[0].message.content") }

        return PromptBuilder.parseNumberedOutput(content, segments: request.segments)
    }
}
