import Foundation

/// Gemini 即時口譯（Live API，gemini-4-live-translate）。
///
/// 音訊（16 kHz 單聲道 PCM）以約 100 ms 一包連續串流到 WebSocket，模型邊聽邊翻，
/// 透過 outputAudioTranscription 傳回中文譯文的文字（一小段一小段累加）、
/// inputAudioTranscription 傳回韓文原文。模型一定會同時傳回翻譯語音，這裡直接丟棄。
///
/// 字幕：同一行持續更新（isFinal = false），遇到句末標點、太長或模型一輪結束就收成一行。
/// 連線中斷、伺服器要求換線（goAway，單次連線上限 60 分鐘）時自動重連。
final class GeminiLiveTranslateEngine: LiveSpeechEngine {
    static let model = "models/gemini-4-live-translate"
    private static let endpoint =
        "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"

    var onResult: ((LiveResult) -> Void)?

    private let queue = DispatchQueue(label: "live.geminiLive", qos: .userInitiated)
    private let apiKey: () -> String?
    private let session = URLSession(configuration: .default)
    private var task: URLSessionWebSocketTask?
    private var running = false
    private var ready = false
    private var connection = 0
    private var reconnectDelay = 1.0
    private var connectedAt: TimeInterval = 0

    // 目前這一行字幕
    private var lineID = UUID()
    private var chinese = ""
    private var korean = ""
    private var lineStartedAt: TimeInterval = 0

    // 統計
    private var packetsSent = 0
    private var sendErrors = 0
    private var audioBytesReceived = 0
    private var lastStatsLog: TimeInterval = 0

    init(apiKey: @escaping () -> String?) {
        self.apiKey = apiKey
    }

    func start() {
        queue.async {
            guard !self.running else { return }
            self.running = true
            self.reconnectDelay = 1
            self.resetLine()
            self.connect()
        }
    }

    func stop() {
        queue.async {
            guard self.running else { return }
            self.running = false
            self.ready = false
            self.connection += 1
            self.task?.cancel(with: .normalClosure, reason: nil)
            self.task = nil
            DebugLog.log("live translate stop (sent \(self.packetsSent) packets)")
        }
    }

    func feed(_ samples: [Int16]) {
        queue.async {
            guard self.running, self.ready, let task = self.task else { return }
            // 官方建議每包約 100 ms（1,600 個樣本）
            var i = 0
            while i < samples.count {
                let end = min(i + 1_600, samples.count)
                self.sendAudio(Array(samples[i..<end]), task: task)
                i = end
            }
            self.logStatsIfDue()
        }
    }

    // MARK: - 連線（都在 queue 上）

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func connect() {
        guard running else { return }
        guard let key = apiKey(), !key.isEmpty else {
            onResult?(.failed(.notConfigured("AI 金鑰（Gemini）")))
            return
        }
        connection += 1
        let conn = connection
        ready = false
        var components = URLComponents(string: Self.endpoint)!
        components.queryItems = [URLQueryItem(name: "key", value: key)]
        let task = session.webSocketTask(with: components.url!)
        task.maximumMessageSize = 16 * 1024 * 1024
        self.task = task
        task.resume()
        connectedAt = now()
        DebugLog.log("live translate connecting #\(conn) model=\(Self.model)")   // 不記錄金鑰

        let setup: [String: Any] = [
            "setup": [
                "model": Self.model,
                "inputAudioTranscription": [String: Any](),
                "outputAudioTranscription": [String: Any](),
                "generationConfig": [
                    "responseModalities": ["AUDIO"],
                    "translationConfig": ["targetLanguageCode": "zh-Hant"],
                ] as [String: Any],
            ] as [String: Any],
        ]
        send(setup, task: task, conn: conn)
        receive(task, conn: conn)
    }

    private func send(_ object: [String: Any], task: URLSessionWebSocketTask, conn: Int) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { [weak self] error in
            guard let self, let error else { return }
            self.queue.async {
                guard conn == self.connection else { return }
                self.sendErrors += 1
                if self.sendErrors <= 3 { DebugLog.log("live translate send error: \(error.localizedDescription)") }
            }
        }
    }

    private func sendAudio(_ samples: [Int16], task: URLSessionWebSocketTask) {
        let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        send(["realtimeInput": ["audio": ["data": data.base64EncodedString(), "mimeType": "audio/pcm;rate=16000"]]],
             task: task, conn: connection)
        packetsSent += 1
    }

    private func receive(_ task: URLSessionWebSocketTask, conn: Int) {
        task.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard self.running, conn == self.connection else { return }
                switch result {
                case .success(let message):
                    switch message {
                    case .data(let data): self.handle(data)
                    case .string(let text): self.handle(Data(text.utf8))
                    @unknown default: break
                    }
                    if self.running, conn == self.connection { self.receive(task, conn: conn) }
                case .failure(let error):
                    let reason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    self.connectionLost("\(error.localizedDescription) close=\(task.closeCode.rawValue) \(reason)")
                }
            }
        }
    }

    private func connectionLost(_ why: String) {
        guard running else { return }
        let wasReady = ready
        ready = false
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        finishLine()
        let lived = now() - connectedAt
        DebugLog.log(String(format: "live translate disconnected after %.0fs (ready=%@): %@", lived,
                            wasReady ? "yes" : "no", String(why.prefix(300))))
        if wasReady && lived > 30 { reconnectDelay = 1 }
        onResult?(.failed(.network("即時口譯連線中斷，\(Int(reconnectDelay)) 秒後重新連線")))
        let delay = reconnectDelay
        reconnectDelay = min(reconnectDelay * 2, 15)
        connection += 1
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.connect() }
    }

    // MARK: - 伺服器訊息

    private func handle(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if field(json, "setupComplete") != nil {
            ready = true
            DebugLog.log(String(format: "live translate ready (%.1fs)", now() - connectedAt))
            onResult?(.connected)
            return
        }
        if let goAway = field(json, "goAway") {
            DebugLog.log("live translate goAway \(goAway) → reconnect")
            reconnectDelay = 0.2
            connectionLost("goAway")
            return
        }
        guard let content = field(json, "serverContent") as? [String: Any] else { return }

        if let model = field(content, "modelTurn") as? [String: Any],
           let parts = model["parts"] as? [[String: Any]] {
            for part in parts {
                if let inline = field(part, "inlineData") as? [String: Any], let b64 = inline["data"] as? String {
                    audioBytesReceived += b64.count * 3 / 4   // 翻譯語音：不播放，只統計
                }
            }
        }
        if let input = field(content, "inputTranscription") as? [String: Any], let text = input["text"] as? String {
            korean += text
        }
        if let output = field(content, "outputTranscription") as? [String: Any], let text = output["text"] as? String {
            if chinese.isEmpty { lineStartedAt = now() }
            chinese += text
            splitCompletedSentences()
            emit(isFinal: false)
        }
        if (field(content, "turnComplete") as? Bool) == true || (field(content, "generationComplete") as? Bool) == true {
            finishLine()
        }
    }

    /// 伺服器 JSON 是 camelCase；保險起見也接受 snake_case。
    private func field(_ dict: [String: Any], _ camel: String) -> Any? {
        if let v = dict[camel] { return v }
        var snake = ""
        for c in camel {
            if c.isUppercase { snake += "_" + c.lowercased() } else { snake.append(c) }
        }
        return dict[snake]
    }

    // MARK: - 斷行

    private static let sentenceEnds: Set<Character> = ["。", "！", "？", "!", "?", "…"]

    /// 譯文裡有句末標點就把前面收成一行；一行太長則在逗號處斷開。
    private func splitCompletedSentences() {
        while true {
            let chars = Array(chinese)
            if let i = chars.indices.first(where: { Self.sentenceEnds.contains(chars[$0]) && $0 >= 5 }) {
                // 連續的標點（例如「！？」）一起留在這一行
                var end = i + 1
                while end < chars.count, Self.sentenceEnds.contains(chars[end]) { end += 1 }
                let line = String(chars[..<end])
                let rest = String(chars[end...])
                chinese = line
                finishLine()
                chinese = rest.trimmingCharacters(in: .whitespaces)
                if !chinese.isEmpty { lineStartedAt = now() }
                continue
            }
            if chars.count > 46 {
                let cut = chars[20...].lastIndex(where: { "，,、 ".contains($0) }).map { $0 + 1 } ?? 40
                let line = String(chars[..<cut])
                let rest = String(chars[cut...])
                chinese = line
                finishLine()
                chinese = rest.trimmingCharacters(in: .whitespaces)
                if !chinese.isEmpty { lineStartedAt = now() }
                continue
            }
            return
        }
    }

    private func emit(isFinal: Bool) {
        let zh = chinese.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !zh.isEmpty else { return }
        onResult?(.subtitle(id: lineID, korean: korean.trimmingCharacters(in: .whitespacesAndNewlines),
                            chinese: zh, isFinal: isFinal))
    }

    private func finishLine() {
        let zh = chinese.trimmingCharacters(in: .whitespacesAndNewlines)
        if !zh.isEmpty {
            emit(isFinal: true)
            DebugLog.log(String(format: "live translate line %.1fs: %@ → %@", now() - lineStartedAt,
                                String(korean.trimmingCharacters(in: .whitespaces).prefix(60)), String(zh.prefix(60))))
        }
        resetLine()
    }

    private func resetLine() {
        lineID = UUID()
        chinese = ""
        korean = ""
    }

    private func logStatsIfDue() {
        let t = now()
        guard t - lastStatsLog >= 30 else { return }
        lastStatsLog = t
        DebugLog.log("live translate stats sent=\(packetsSent) sendErrors=\(sendErrors) audioIn=\(audioBytesReceived / 1024)KB")
    }
}
