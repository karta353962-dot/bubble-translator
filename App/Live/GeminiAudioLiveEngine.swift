import Foundation

/// Gemini 聽寫：把聲音切成 6～10 秒一段，直接交給 AI 聽寫韓文並翻成中文。
///
/// 切點：6 秒之後找最安靜的 0.3 秒（說話停頓）；停頓夠明顯就切，否則最晚 10 秒在最安靜處切。
/// 每段至少 6 秒，所以每分鐘最多 10 次請求（符合預設的 AI 每分鐘上限）。
/// 幾乎無聲的段落不送出，不耗額度。請求可以重疊，但字幕依原本順序顯示。
final class GeminiAudioLiveEngine: LiveSpeechEngine {
    typealias Transcriber = (_ wav: Data, _ context: [String]) async throws -> (korean: String, chinese: String)?

    var onResult: ((LiveResult) -> Void)?

    private let queue = DispatchQueue(label: "live.gemini", qos: .userInitiated)
    private let transcribe: Transcriber
    private let sampleRate = Int(AudioChunkStore.sampleRate)
    private let minSeconds = 6.0
    private let maxSeconds = 10.0
    /// 整段均方根音量低於此值視為無聲
    private let silenceRMS = 0.004
    private var running = false
    private var generation = 0
    private var buffer: [Int16] = []
    private var nextSendSeq = 0
    private var nextEmitSeq = 0
    private var finished: [Int: LiveResult] = [:]
    private var inFlight = 0
    private var recentKorean: [String] = []

    init(transcribe: @escaping Transcriber) {
        self.transcribe = transcribe
    }

    func start() {
        queue.async {
            guard !self.running else { return }
            self.running = true
            self.generation += 1
            self.buffer.removeAll()
            self.nextSendSeq = 0
            self.nextEmitSeq = 0
            self.finished.removeAll()
            self.inFlight = 0
            self.recentKorean.removeAll()
            DebugLog.log("live gemini start")
        }
    }

    func stop() {
        queue.async {
            guard self.running else { return }
            self.running = false
            self.generation += 1
            self.buffer.removeAll()
            DebugLog.log("live gemini stop")
        }
    }

    func feed(_ samples: [Int16]) {
        queue.async {
            guard self.running else { return }
            self.buffer.append(contentsOf: samples)
            self.cutIfReady()
        }
    }

    // MARK: - 內部（都在 queue 上）

    private func cutIfReady() {
        let minCount = Int(minSeconds * Double(sampleRate))
        let maxCount = Int(maxSeconds * Double(sampleRate))
        guard buffer.count >= minCount else { return }

        let window = sampleRate * 3 / 10   // 0.3 秒
        let step = sampleRate / 10         // 每 0.1 秒檢查一次
        var bestStart = -1
        var bestRMS = Double.greatestFiniteMagnitude
        var start = minCount - window
        while start + window <= min(buffer.count, maxCount) {
            let r = WAV.rms(buffer[start..<(start + window)])
            if r < bestRMS { bestRMS = r; bestStart = start }
            start += step
        }
        guard bestStart >= 0 else { return }
        let overall = WAV.rms(buffer[0..<min(buffer.count, maxCount)])
        let isPause = bestRMS < overall * 0.35 || bestRMS < silenceRMS
        guard isPause || buffer.count >= maxCount else { return }

        let cut = bestStart + window / 2
        let chunk = Array(buffer[0..<cut])
        buffer.removeFirst(cut)
        let level = WAV.rms(chunk)
        let seconds = Double(chunk.count) / Double(sampleRate)
        if level < silenceRMS {
            DebugLog.log(String(format: "live gemini skip silent %.1fs rms=%.4f", seconds, level))
            return
        }
        send(chunk, seconds: seconds, level: level, pause: isPause)
    }

    private func send(_ chunk: [Int16], seconds: Double, level: Double, pause: Bool) {
        let seq = nextSendSeq
        nextSendSeq += 1
        inFlight += 1
        let gen = generation
        let wav = WAV.encode(chunk, sampleRate: sampleRate)
        let context = Array(recentKorean.suffix(3))
        DebugLog.log(String(format: "live gemini send #%d %.1fs rms=%.3f cut=%@ inFlight=%d", seq, seconds, level,
                            pause ? "pause" : "max", inFlight))
        let transcribe = self.transcribe
        let started = Date()
        Task {
            let result: LiveResult
            do {
                if let r = try await transcribe(wav, context) {
                    result = .translated(korean: r.korean, chinese: r.chinese)
                } else {
                    result = .silent
                }
            } catch let error as TranslationError {
                result = .failed(error)
            } catch is CancellationError {
                result = .silent
            } catch {
                result = .failed(.network(error.localizedDescription))
            }
            let ms = Date().timeIntervalSince(started) * 1000
            self.queue.async {
                guard self.generation == gen else { return }
                self.inFlight -= 1
                DebugLog.log(String(format: "live gemini #%d done %.0fms", seq, ms))
                self.finished[seq] = result
                self.flushInOrder()
            }
        }
    }

    private func flushInOrder() {
        while let result = finished.removeValue(forKey: nextEmitSeq) {
            nextEmitSeq += 1
            if case .translated(let korean, _) = result {
                recentKorean.append(korean)
                if recentKorean.count > 6 { recentKorean.removeFirst() }
            }
            onResult?(result)
        }
    }
}
