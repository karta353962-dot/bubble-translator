import Foundation

/// 一套實作涵蓋 OpenAI、Gemini（OpenAI 相容端點）、Groq、OpenRouter、Ollama、自訂端點。
final class OpenAICompatibleProvider: TranslationProvider {
    struct Config {
        var baseURL: String
        var model: String
        var costClass: CostClass
        var timeout: TimeInterval = 10
        /// 要求模型不要先「思考」再回答（翻譯短句不需要，思考會讓延遲從 1 秒變 6–8 秒）。
        /// 送出 OpenAI 相容的 `reasoning_effort`；服務不支援（HTTP 400）時自動改為不送。
        var reasoningEffort: String?
    }

    /// 服務拒絕 reasoning_effort 後就不再送（本次執行期間）
    private let reasoningRejected = LockedValue(false)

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
        let prompt = promptBuilder.build(request)
        let content = try await complete(messages: [
            ["role": "system", "content": prompt.system],
            ["role": "user", "content": prompt.user],
        ])
        return PromptBuilder.parseNumberedOutput(content, segments: request.segments)
    }

    /// 直播即時口譯的精譯：逾時較短（太晚到就沒意義，保留初稿）。
    func translateLive(_ request: TranslationRequest) async throws -> [TranslatedSegment] {
        let prompt = promptBuilder.build(request)
        let content = try await complete(messages: [
            ["role": "system", "content": prompt.system],
            ["role": "user", "content": prompt.user],
        ], timeout: 5)   // 精譯依序顯示：一則卡住會擋住後面的白字，所以不等太久（平常 0.5～1.5 秒）
        return PromptBuilder.parseNumberedOutput(content, segments: request.segments)
    }

    /// 直播字幕（Gemini 聽寫）：送出一段 WAV，請模型聽寫韓文並翻成中文。
    /// 沒有人說話（只有音樂、歌聲或雜音）時回傳 nil。
    func transcribeAndTranslate(wav: Data, context: [String]) async throws -> (korean: String, chinese: String)? {
        var text = ""
        if !context.isEmpty {
            text += "【前面的字幕，僅供理解，不要重複】\n" + context.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
        }
        text += "請聽這段音訊。"
        let content = try await complete(messages: [
            ["role": "system", "content": promptBuilder.liveAudioSystemPrompt()],
            ["role": "user", "content": [
                ["type": "text", "text": text],
                ["type": "input_audio", "input_audio": ["data": wav.base64EncodedString(), "format": "wav"]],
            ] as [[String: Any]]],
        ], timeout: 20)
        return PromptBuilder.parseLiveAudioOutput(content)
    }

    /// 呼叫 /chat/completions，回傳 choices[0].message.content。
    private func complete(messages: [[String: Any]], timeout: TimeInterval? = nil) async throws -> String {
        let config = config()
        var base = config.baseURL.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        guard !base.isEmpty, let url = URL(string: base + "/chat/completions") else {
            throw TranslationError.notConfigured("AI 網址")
        }
        guard !config.model.isEmpty else { throw TranslationError.notConfigured("AI 模型") }
        let apiKey = Keychain.read(account: Self.keyAccount)
        if (apiKey ?? "").isEmpty, config.costClass != .free { throw TranslationError.notConfigured("AI 金鑰") }

        var body: [String: Any] = [
            "model": config.model,
            "temperature": 0.3,
            "messages": messages,
        ]
        // 被拒絕過就記住（存在手機裡，下次開 App 不必再白送一次）
        let rejectedKey = "reasoningRejected|\(config.baseURL)|\(config.model)"
        let sendReasoning = config.reasoningEffort != nil && !reasoningRejected.value
            && !UserDefaults.standard.bool(forKey: rejectedKey)
        if sendReasoning, let effort = config.reasoningEffort { body["reasoning_effort"] = effort }
        let timeout = timeout ?? config.timeout

        do {
            return try await send(body, url: url, apiKey: apiKey, timeout: timeout)
        } catch TranslationError.badResponse(let detail) where sendReasoning && detail.hasPrefix("HTTP 400") {
            reasoningRejected.value = true
            UserDefaults.standard.set(true, forKey: rejectedKey)
            DebugLog.log("reasoning_effort rejected, retrying without it: \(detail.prefix(160))")
            body.removeValue(forKey: "reasoning_effort")
            return try await send(body, url: url, apiKey: apiKey, timeout: timeout)
        }
    }

    private func send(_ body: [String: Any], url: URL, apiKey: String?, timeout: TimeInterval) async throws -> String {
        var urlRequest = URLRequest(url: url, timeoutInterval: timeout)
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

        return content
    }
}
