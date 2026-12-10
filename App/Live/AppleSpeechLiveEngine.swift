import Foundation
import Speech
import AVFoundation

/// iPhone 內建語音辨識（SFSpeechRecognizer，韓文）。
///
/// 斷句：辨識中的文字停止變化約 1 秒（說話停頓）、或一句太長，就把這一句結束，
/// 立刻開新的辨識請求接續後面的聲音；舊請求收尾後的最終文字當作一句送出。
/// 裝置支援時只用本機辨識（不上傳、不受每分鐘限制）。
final class AppleSpeechLiveEngine: LiveSpeechEngine {
    var onResult: ((LiveResult) -> Void)?

    private let queue = DispatchQueue(label: "live.apple", qos: .userInitiated)
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ko-KR"))
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AudioChunkStore.sampleRate,
                                       channels: 1, interleaved: false)!
    private var running = false
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var generation = 0
    private var latestText = ""
    private var lastChange: TimeInterval = 0
    private var requestStart: TimeInterval = 0
    /// 已結束、等待最終文字的舊請求
    private var closing: [Int: (text: String, task: SFSpeechRecognitionTask?)] = [:]
    private var timer: DispatchSourceTimer?
    private var errorsLogged = 0

    static var isAuthorized: Bool { SFSpeechRecognizer.authorizationStatus() == .authorized }

    static func requestAuthorization(_ completion: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in completion(status == .authorized) }
    }

    static var statusText: String {
        let auth: String
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: auth = "已允許"
        case .denied: auth = "已拒絕（請到 iPhone 設定 → 追星翻譯 → 語音辨識 開啟）"
        case .restricted: auth = "受限制"
        case .notDetermined: auth = "尚未詢問（開始時會詢問）"
        @unknown default: auth = "未知"
        }
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: "ko-KR")) else { return auth + "｜不支援韓文" }
        return auth + (r.supportsOnDeviceRecognition ? "｜韓文本機辨識" : "｜韓文（需連網辨識）")
    }

    func start() {
        queue.async {
            guard !self.running else { return }
            guard let recognizer = self.recognizer else {
                self.onResult?(.failed(.unavailable("這支 iPhone 不支援韓文語音辨識")))
                return
            }
            self.running = true
            DebugLog.log("live apple start onDevice=\(recognizer.supportsOnDeviceRecognition) available=\(recognizer.isAvailable)")
            self.beginRequest()
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.timer = timer
        }
    }

    func stop() {
        queue.async {
            guard self.running else { return }
            self.running = false
            self.timer?.cancel()
            self.timer = nil
            self.generation += 1
            self.task?.cancel()
            self.request = nil
            self.task = nil
            for (_, c) in self.closing { c.task?.cancel() }
            self.closing.removeAll()
            DebugLog.log("live apple stop")
        }
    }

    func feed(_ samples: [Int16]) {
        queue.async {
            guard self.running, let request = self.request,
                  let buffer = AVAudioPCMBuffer(pcmFormat: self.format, frameCapacity: AVAudioFrameCount(samples.count)),
                  let channel = buffer.floatChannelData?[0] else { return }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            for i in 0..<samples.count { channel[i] = Float(samples[i]) / 32768 }
            request.append(buffer)
        }
    }

    // MARK: - 內部（都在 queue 上）

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func beginRequest() {
        guard let recognizer else { return }
        generation += 1
        let gen = generation
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        req.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        latestText = ""
        lastChange = now()
        requestStart = now()
        request = req
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            self?.queue.async { self?.handle(gen: gen, text: text, isFinal: isFinal, error: error) }
        }
    }

    private func handle(gen: Int, text: String?, isFinal: Bool, error: Error?) {
        guard running else { return }
        if gen == generation {
            if let text, text != latestText {
                latestText = text
                lastChange = now()
            }
            if isFinal || error != nil {
                // 進行中的請求自己結束了（逾時、錯誤）：送出目前文字並重新開始
                if let error { logError(error) }
                emit(latestText)
                if error != nil {
                    // 避免錯誤時快速重試空轉
                    request = nil
                    task = nil
                    queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                        guard let self, self.running, self.generation == gen else { return }
                        self.beginRequest()
                    }
                } else {
                    beginRequest()
                }
            }
        } else if var c = closing[gen] {
            if let text, text.count >= c.text.count { c.text = text }
            if isFinal || error != nil {
                closing[gen] = nil
                emit(c.text)
            } else {
                closing[gen] = c
            }
        }
    }

    private func tick() {
        guard running, request != nil else { return }
        let t = now()
        let age = t - requestStart
        if latestText.isEmpty {
            // 一直只有音樂、沒有說話：定期換新請求，避免單一請求太長（連網辨識上限約 1 分鐘）
            if age > 50 { rotate() }
            return
        }
        let idle = t - lastChange
        if idle >= 1.0 || age >= 15 || (latestText.count >= 50 && idle >= 0.5) {
            rotate()
        }
    }

    /// 結束目前這一句，馬上開新請求接續後面的聲音。
    private func rotate() {
        let gen = generation
        closing[gen] = (latestText, task)
        request?.endAudio()
        // 最多等 1.5 秒最終文字，沒等到就用最後的部分結果
        queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, let c = self.closing.removeValue(forKey: gen) else { return }
            c.task?.cancel()
            self.emit(c.text)
        }
        beginRequest()
    }

    private func emit(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 太短（例如「음」「네」）多半是雜音或語助詞，不值得一則字幕
        let letters = trimmed.filter { $0.isLetter }
        guard letters.count >= 2 else { return }
        onResult?(.korean(trimmed))
    }

    private func logError(_ error: Error) {
        let ns = error as NSError
        // 1110 = 沒偵測到說話；216/301 = 請求被取消，屬正常情況
        if [1110, 216, 301].contains(ns.code) { return }
        errorsLogged += 1
        if errorsLogged <= 5 || errorsLogged % 20 == 0 {
            DebugLog.log("live apple error \(ns.domain) \(ns.code): \(ns.localizedDescription) (#\(errorsLogged))")
        }
    }
}
