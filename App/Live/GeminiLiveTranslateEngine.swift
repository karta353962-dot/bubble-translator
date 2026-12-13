import Foundation

/// Gemini 即時口譯（Live API，gemini-4-live-translate）。
///
/// 音訊（16 kHz 單聲道 PCM）以約 100 ms 一包連續串流到 WebSocket，模型邊聽邊翻，
/// 透過 outputAudioTranscription 傳回中文譯文的文字（一小段一小段累加）、
/// inputAudioTranscription 傳回韓文原文。模型一定會同時傳回翻譯語音，這裡直接丟棄。
///
/// 兩段式字幕：
/// 1. 初稿：模型的中文同步口譯，同一行持續更新（isFinal = false），遇到句末標點、太長或模型一輪結束就收成一行。
/// 2. 精譯：韓文原文湊成完整句子（.sentence）交給 Controller，用 AI 翻譯模型（含詞彙表與上下文）重新翻譯後取代初稿。
/// 連線中斷、伺服器要求換線（goAway，單次連線上限 60 分鐘）時自動重連。
final class GeminiLiveTranslateEngine: LiveSpeechEngine {
    static let model = "models/gemini-4-live-translate"
    private static let endpoint =
        "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"

    var onResult: ((LiveResult) -> Void)?

    private let queue = DispatchQueue(label: "live.geminiLive", qos: .userInitiated)
    private let apiKey: () -> String?
    private let instruction: String
    private var useInstruction = true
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
    private var lineStartedAt: TimeInterval = 0

    // 韓文原文：湊成完整的句子交給 Controller 精譯
    private var pendingKorean = ""
    private var lastInputAt: TimeInterval = 0
    private var sentencesSent = 0

    // 統計
    private var packetsSent = 0
    private var sendErrors = 0
    private var audioBytesReceived = 0
    private var lastStatsLog: TimeInterval = 0

    init(apiKey: @escaping () -> String?, instruction: String) {
        self.apiKey = apiKey
        self.instruction = instruction
    }

    func start() {
        queue.async {
            guard !self.running else { return }
            self.running = true
            self.reconnectDelay = 1
            self.resetLine()
            self.pendingKorean = ""
            self.connect()
            self.scheduleIdleCheck()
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
            DebugLog.log("live translate stop (sent \(self.packetsSent) packets, \(self.sentencesSent) sentences)")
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

        var setup: [String: Any] = [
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
        if useInstruction, var inner = setup["setup"] as? [String: Any] {
            inner["systemInstruction"] = ["parts": [["text": instruction]]]
            setup["setup"] = inner
        }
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
        if !wasReady && useInstruction {
            useInstruction = false
            reconnectDelay = 0.5
            DebugLog.log("live translate: retry without systemInstruction")
        }
        flushKorean()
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
            pendingKorean += text
            lastInputAt = now()
            splitKoreanSentences()
        }
        if let output = field(content, "outputTranscription") as? [String: Any], let text = output["text"] as? String {
            if chinese.isEmpty { lineStartedAt = now() }
            chinese += text
            splitCompletedSentences()
            emit(isFinal: false)
        }
        if (field(content, "turnComplete") as? Bool) == true || (field(content, "generationComplete") as? Bool) == true {
            finishLine()
            // 話還沒講完（沒有句末標點）先不送，交給停頓判斷，避免切出「지금 좀」「그래서」這種半句
            if (field(content, "turnComplete") as? Bool) == true, endsSentence(pendingKorean) { flushKorean() }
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
            // 句末標點就換行（「我很好奇。」這種短句也切開，不跟下一句黏在一起）
            if let i = chars.indices.first(where: { Self.sentenceEnds.contains(chars[$0]) && $0 >= 2 }) {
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
            // 一直講沒有句號：這行已經開了 4 秒以上、超過 20 字，就在逗號先換行，不必等十幾秒
            if chars.count > 20, now() - lineStartedAt > 4,
               let comma = chars[12...].lastIndex(where: { "，,、".contains($0) }) {
                let line = String(chars[...comma])
                let rest = String(chars[(comma + 1)...])
                chinese = line
                finishLine()
                chinese = rest.trimmingCharacters(in: .whitespaces)
                if !chinese.isEmpty { lineStartedAt = now() }
                continue
            }
            if chars.count > 36 {
                let cut = chars[16...].lastIndex(where: { "，,、 ".contains($0) }).map { $0 + 1 } ?? 32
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
        onResult?(.subtitle(id: lineID, korean: "", chinese: zh, isFinal: isFinal))
    }

    private func finishLine() {
        let zh = chinese.trimmingCharacters(in: .whitespacesAndNewlines)
        if !zh.isEmpty {
            emit(isFinal: true)
            DebugLog.log(String(format: "live draft %.1fs: %@", now() - lineStartedAt, String(zh.prefix(60))))
        }
        resetLine()
    }

    private func resetLine() {
        lineID = UUID()
        chinese = ""
    }

    // MARK: - 韓文斷句（精譯用）

    private static let koreanEnds: Set<Character> = [".", "?", "!", "。", "？", "！", "…"]
    /// 一句至少幾個字（不含空白）才在句號處切；太短的併到下一句，減少 AI 次數
    private static let minSentenceLetters = 16

    private func letterCount(_ chars: ArraySlice<Character>) -> Int { chars.filter { !$0.isWhitespace }.count }

    private func splitKoreanSentences() {
        while true {
            let chars = Array(pendingKorean)
            var cut: Int?
            var i = 0
            while i < chars.count {
                if Self.koreanEnds.contains(chars[i]) {
                    var end = i + 1
                    while end < chars.count, Self.koreanEnds.contains(chars[end]) { end += 1 }
                    if letterCount(chars[..<end]) >= Self.minSentenceLetters { cut = end; break }
                    i = end
                } else {
                    i += 1
                }
            }
            // 長句：不等整句講完，在逗號或子句連接處（…는데、…고、…서、…니까）先切一段，避免字幕晚一整句
            if cut == nil, letterCount(chars[...]) >= 30 {
                cut = clauseCut(chars)
                if cut == nil, letterCount(chars[...]) > 45 {
                    cut = chars[20...].lastIndex(where: { $0 == " " }).map { $0 + 1 } ?? chars.count
                }
            }
            guard let c = cut else { return }
            emitKorean(String(chars[..<c]))
            pendingKorean = String(chars[c...])
        }
    }

    private static let clauseEndings = ["는데", "은데", "인데", "는데요", "지만", "니까", "으니까", "어서", "아서", "해서", "거든", "거든요", "잖아", "잖아요"]

    /// 找最後一個「逗號」或「子句連接詞尾＋空白」的位置，前面至少 12 個字
    private func clauseCut(_ chars: [Character]) -> Int? {
        var i = chars.count - 1
        while i > 0 {
            let c = chars[i]
            if c == "," || c == "，" {
                if letterCount(chars[...i]) >= 12 { return i + 1 }
            } else if c == " " {
                let word = String(chars[..<i]).split(separator: " ").last.map(String.init) ?? ""
                if Self.clauseEndings.contains(where: { word.hasSuffix($0) }), letterCount(chars[..<i]) >= 12 {
                    return i + 1
                }
            }
            i -= 1
        }
        return nil
    }

    private func flushKorean() {
        let text = pendingKorean
        pendingKorean = ""
        emitKorean(text)
    }

    private func emitKorean(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.filter({ !$0.isWhitespace && !$0.isPunctuation }).count >= 2 else { return }
        sentencesSent += 1
        onResult?(.sentence(korean: t, at: Date()))
    }

    private func endsSentence(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespaces).last else { return true }
        return Self.koreanEnds.contains(last)
    }

    /// 停頓：句子已有句末標點時 0.7 秒就送出；話講到一半（沒有標點）則等 3 秒，避免把一句切成兩半
    private func scheduleIdleCheck() {
        queue.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.running else { return }
            if let last = self.pendingKorean.trimmingCharacters(in: .whitespaces).last {
                let wait = Self.koreanEnds.contains(last) ? 0.7 : 3.0
                if self.now() - self.lastInputAt >= wait { self.flushKorean() }
            }
            self.scheduleIdleCheck()
        }
    }

    private func logStatsIfDue() {
        let t = now()
        guard t - lastStatsLog >= 30 else { return }
        lastStatsLog = t
        DebugLog.log("live translate stats sent=\(packetsSent) sendErrors=\(sendErrors) audioIn=\(audioBytesReceived / 1024)KB")
    }
}
