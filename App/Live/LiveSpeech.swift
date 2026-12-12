import Foundation

/// 直播語音辨識引擎的輸出。
enum LiveResult {
    /// 辨識出一句韓文（iPhone 內建辨識），由 Controller 送去翻譯
    case korean(String)
    /// 已含譯文（Gemini 聽寫＋翻譯一次完成）
    case translated(korean: String, chinese: String)
    /// 即時口譯：同一行字幕（相同 id）持續更新，isFinal 表示這一行已完成
    case subtitle(id: UUID, korean: String, chinese: String, isFinal: Bool)
    /// 即時口譯：聽到的一整句韓文，交給 AI 精譯後取代初稿（at：這句結束的時間）
    case sentence(korean: String, at: Date)
    /// 即時口譯：連線就緒
    case connected
    /// 這段音訊沒有人說話（只有音樂或雜音）
    case silent
    case failed(TranslationError)
}

/// 直播字幕的辨識方式（設定頁切換）。
enum LiveEngineKind: String, Codable, CaseIterable, Identifiable {
    case geminiLive, apple, gemini
    var id: String { rawValue }
    var label: String {
        switch self {
        case .geminiLive: return "Gemini 即時口譯"
        case .apple: return "iPhone 內建"
        case .gemini: return "Gemini 聽寫"
        }
    }
    var footnote: String {
        switch self {
        case .geminiLive:
            return "聲音連續串流給 Google 的即時口譯模型，聽出韓文後每句（長句會在子句處先切一段）交給 AI 翻譯，字幕約慢 1～2 秒。每句用 1 次 AI 額度（說話密集時每分鐘約 15～20 次）；額度用完或請求太頻繁時，改用即時口譯模型自己的翻譯（字較暗）。會多用約每分鐘 3 MB 網路流量。"
        case .apple:
            return "iPhone 語音辨識把韓文轉成文字（不支援本機韓文辨識的手機會連網辨識），再交給 AI 翻譯。字幕約慢 2～4 秒；常把一句話切成碎片，背景音樂大、多人同時說話時容易聽錯。"
        case .gemini:
            return "每 6～10 秒把聲音直接交給 Gemini 聽寫並翻譯。較能分辨背景音樂裡的人聲，但字幕約慢 8～12 秒，每分鐘約用掉 6～10 次 AI 額度。"
        }
    }
}

/// 所有方法都可以從任意執行緒呼叫；onResult 會在引擎自己的佇列上呼叫。
protocol LiveSpeechEngine: AnyObject {
    var onResult: ((LiveResult) -> Void)? { get set }
    func start()
    /// 16 kHz 單聲道 Int16 樣本
    func feed(_ samples: [Int16])
    func stop()
}

/// 依序讀取擴充程式寫出的音訊片段（AudioChunkStore），交給目前的辨識引擎。
final class LiveAudioReceiver {
    private let queue = DispatchQueue(label: "live.audio", qos: .userInitiated)
    private var lastSeq = -1
    private var enabled = false
    private(set) var chunksReceived = 0
    private(set) var chunksMissed = 0

    /// 在 live.audio 佇列上呼叫
    var onSamples: (([Int16]) -> Void)?

    func setEnabled(_ on: Bool) { queue.async { self.enabled = on } }

    func reset() {
        queue.async {
            self.lastSeq = -1
            self.chunksReceived = 0
            self.chunksMissed = 0
        }
    }

    func chunkReady() { queue.async { self.drain() } }

    private func drain() {
        let chunks = AudioChunkStore.readNew(after: lastSeq)
        guard enabled else {
            if let last = chunks.last { lastSeq = last.seq }
            return
        }
        for chunk in chunks {
            if lastSeq >= 0, chunk.seq > lastSeq + 1 {
                chunksMissed += chunk.seq - lastSeq - 1
                DebugLog.log("live audio gap: missed \(chunk.seq - lastSeq - 1) chunk(s) before #\(chunk.seq)")
            }
            lastSeq = chunk.seq
            chunksReceived += 1
            onSamples?(chunk.samples)
        }
    }
}

enum WAV {
    /// 16-bit PCM 單聲道 WAV
    static func encode(_ samples: [Int16], sampleRate: Int) -> Data {
        var data = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let byteCount = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); u32(36 + byteCount)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        data.append(contentsOf: Array("data".utf8)); u32(byteCount)
        samples.withUnsafeBufferPointer { data.append(Data(buffer: $0)) }
        return data
    }

    /// 均方根音量（0…1）
    static func rms<C: Collection>(_ samples: C) -> Double where C.Element == Int16 {
        guard !samples.isEmpty else { return 0 }
        var sum: Double = 0
        for s in samples { let v = Double(s) / 32768; sum += v * v }
        return (sum / Double(samples.count)).squareRoot()
    }
}
