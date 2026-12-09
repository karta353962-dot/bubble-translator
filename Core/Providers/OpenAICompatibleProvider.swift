import Foundation

/// 一套實作涵蓋 OpenAI GPT、Gemini（OpenAI 相容端點）、Groq、OpenRouter、Ollama、自訂端點。
/// 第一階段只保留骨架，TranslationRouter 不會選用它。
final class OpenAICompatibleProvider: TranslationProvider {
    struct Config {
        var baseURL: String
        var model: String
        var apiKeyAccount: String     // Keychain 帳戶名稱
        var costClass: CostClass
        var timeout: TimeInterval = 20
    }

    let id: ProviderID = .openAICompatible
    var costClass: CostClass { config.costClass }
    private let config: Config
    private let promptBuilder: PromptBuilder

    init(config: Config, promptBuilder: PromptBuilder) {
        self.config = config
        self.promptBuilder = promptBuilder
    }

    func translate(_ request: TranslationRequest) async throws -> [TranslatedSegment] {
        guard let url = URL(string: config.baseURL.trimmingCharacters(in: .whitespaces) + "/chat/completions") else {
            throw TranslationError.notConfigured("Base URL")
        }
        guard !config.model.isEmpty else { throw TranslationError.notConfigured("Model") }
        let apiKey = Keychain.read(account: config.apiKeyAccount)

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
            throw TranslationError.network(error.localizedDescription)
        }
        let (data, response) = result
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 429 { throw TranslationError.rateLimited }
        guard (200..<300).contains(status) else {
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
