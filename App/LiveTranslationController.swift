import Foundation
import SwiftUI

struct PipelineMetrics {
    var framesProcessed = 0
    var lastOcrMs: Double = 0
    var newMessages = 0
    var translationRequests = 0
    var translationFailures = 0
    var scrolledFrames = 0
    var resets = 0
    var overlayMaskedFrames = 0
    var forcedFrames = 0
    var animatedLinesDropped = 0
    var imageTextSkipped = 0
    /// 每則最後顯示的譯文來源：AI 直接翻好／先機翻後換成 AI／只有機翻
    var aiDirect = 0
    var aiUpgraded = 0
    var machineOnly = 0
    /// 直播語音：辨識出的句數／無人聲而略過的片段
    var liveUtterances = 0
    var liveSilent = 0
    var lastOutcome = "-"
    var latenciesMs: [Double] = []

    func percentile(_ p: Double) -> Double? {
        guard !latenciesMs.isEmpty else { return nil }
        let sorted = latenciesMs.sorted()
        let index = min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))
        return sorted[index]
    }
}

/// 串接：擴充程式影格 → ScreenPipeline → MessageBatcher → TranslationRouter → PiP。
@MainActor
final class LiveTranslationController: ObservableObject {
    @Published private(set) var overlay = OverlayState()
    @Published private(set) var extensionStats: ExtensionStats?
    @Published private(set) var metrics = PipelineMetrics()
    @Published private(set) var logTail: [String] = []
    @Published private(set) var translationEnabled = false
    @Published var settings: AppSettings { didSet { settings.save(); applySettings() } }
    @Published var captureConfig: CaptureConfig { didSet { captureConfig.save() } }

    let pip = PiPController()

    private let renderer = OverlayRenderer()
    private let pipeline = ScreenPipeline()
    private let batcher = MessageBatcher()
    private let context = ContextManager()
    private let quota = QuotaGuard()
    private let router: TranslationRouter
    private let mock = MockProvider()
    private let glossary = ArtistGlossary.load()
    private let aiConfig = LockedValue(OpenAICompatibleProvider.Config(baseURL: "", model: "", costClass: .paid))
    private var ai: OpenAICompatibleProvider!
    private var apple: AppleTranslationProvider!
    private let keepAlive = SilentAudioKeeper()
    private let failureFlag = AtomicFlag()

    private var queued: [SourceSegment] = []        // 翻譯進行中時新到的訊息
    private var retryPending: [SourceSegment] = []  // 失敗待重送（恢復後合併成一批）
    private var inFlight = false
    /// 每次停止時遞增；停止前送出的請求即使晚到也會被丟棄
    private var generation = 0
    private var translateTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var capturedAt: [UUID: Double] = [:]
    /// 最近送翻的泡泡原文（正規化後），用來認出「同一則先讀到一半、之後又整則讀到」
    private var recentBubbleSources: [(id: UUID, key: String, at: Date)] = []
    /// 整則譯文到了要取代的舊「半則」譯文：新 id → 舊 id
    private var supersedes: [UUID: [UUID]] = [:]
    private var tickTimer: Timer?
    private var tick = 0
    private var injectedCount = 0

    /// 直播語音：擴充程式的音訊片段 → 辨識引擎
    private let liveReceiver = LiveAudioReceiver()
    private let liveEngine = LockedValue<LiveSpeechEngine?>(nil)
    private var appliedSource: (CaptureMode, LiveEngineKind)?
    var isLiveMode: Bool { settings.sourceMode == .live }

    init() {
        DebugLog.process = "app"
        settings = AppSettings.load()
        captureConfig = CaptureConfig.load()
        router = TranslationRouter(quota: quota)

        mock.simulateFailure = { [failureFlag] in failureFlag.value }
        router.register(mock)
        let aiConfig = self.aiConfig
        ai = OpenAICompatibleProvider(promptBuilder: PromptBuilder(glossary: glossary)) { aiConfig.value }
        apple = AppleTranslationProvider(glossary: glossary) { texts in
            try await AppleTranslationBridge.shared.translate(texts)
        }
        router.register(ai)
        router.register(apple)
        let ai = self.ai!
        router.aiConfigured = { ai.isConfigured }

        DebugLog.log("app launch appGroup=\(AppGroup.identifier) available=\(AppGroup.isAvailable)\n\(AppGroup.diagnostics)")
        DispatchQueue.global(qos: .utility).async { VisionOCR.logSupportedLanguages() }

        let liveEngine = self.liveEngine
        liveReceiver.onSamples = { samples in liveEngine.value?.feed(samples) }
        wirePipeline()
        observeExtension()
        applySettings()
        render()

        tickTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.onTick() }
        }
    }

    // MARK: - 設定與開關

    func setTranslationEnabled(_ on: Bool) {
        translationEnabled = on
        AppGroup.defaults.set(!on, forKey: SharedKey.stopRequested)
        if on {
            pipeline.reset()
            context.reset()
            pipeline.setEnabled(!isLiveMode)
            if isLiveMode { startLive() }
            let running = extensionStats?.state == .running && isExtensionAlive
            overlay.status = running ? .waiting : .notStarted
            pip.setAutoStart(true, reason: "translation enabled")
            DebugLog.log("translation enabled source=\(settings.sourceMode.rawValue)\(isLiveMode ? "/\(settings.liveEngine.rawValue)" : "")")
        } else {
            pip.setAutoStart(false, reason: "translation disabled")
            stopEverything(reason: "translation disabled by user")
        }
        render()
    }

    func resetHistory() {
        pipeline.reset()
        context.reset()
        recentBubbleSources.removeAll()
        supersedes.removeAll()
        overlay.entries.removeAll()
        metrics = PipelineMetrics()
        DebugLog.log("history & metrics reset")
        render()
    }

    func clearLog() {
        DebugLog.clear()
        logTail = []
    }

    /// 不經過螢幕擷取，直接注入模擬訊息（用來單獨測試批次、翻譯與 PiP）。
    func injectTestMessages(count: Int) {
        let samples = ["오늘 너무 보고 싶었어", "밥 먹었어?", "사랑해 💕", "곧 컴백이야!! 기대해줘"]
        let now = Date()
        let segments = (0..<count).map { i -> SourceSegment in
            injectedCount += 1
            return SourceSegment(text: samples[(injectedCount - 1) % samples.count], speaker: .artist,
                                 observedAt: now.addingTimeInterval(Double(i) * 0.1), mode: .screen)
        }
        for s in segments { capturedAt[s.id] = now.timeIntervalSince1970 }
        DebugLog.log("inject \(count) test message(s)")
        batcher.add(segments)
    }

    // MARK: - AI 設定

    var hasAPIKey: Bool { !(Keychain.read(account: OpenAICompatibleProvider.keyAccount) ?? "").isEmpty }
    var aiConfigured: Bool { ai.isConfigured }
    var aiUsedToday: Int { quota.usedToday(.openAICompatible) }

    /// 金鑰只存在 Keychain，不寫入設定或日誌
    func saveAPIKey(_ key: String) {
        Keychain.save(key.trimmingCharacters(in: .whitespacesAndNewlines), account: OpenAICompatibleProvider.keyAccount)
        DebugLog.log("api key \(hasAPIKey ? "saved" : "cleared")")
        objectWillChange.send()
    }

    func applyPreset(_ id: String) {
        let preset = ProviderPreset.find(id)
        settings.aiPresetID = id
        if !preset.baseURL.isEmpty { settings.aiBaseURL = preset.baseURL }
        if !preset.defaultModel.isEmpty { settings.aiModel = preset.defaultModel }
    }

    /// 設定頁的「測試」按鈕：直接用指定引擎翻一句，不經過備援
    func testEngine(_ id: ProviderID) async -> String {
        let segment = SourceSegment(text: "오늘 날씨 진짜 좋다 다들 뭐 해요?", speaker: .artist, observedAt: Date(), mode: .screen)
        let request = TranslationRequest(segments: [segment], context: [], sourceLanguage: "ko",
                                         targetLanguage: "zh-Hant", mode: .screen, artistProfileID: glossary.artistId)
        let provider: TranslationProvider = id == .appleTranslation ? apple : ai
        let start = Date()
        do {
            if id == .openAICompatible { try quota.consume(.openAICompatible) }
            let result = try await provider.translate(request)
            let ms = Date().timeIntervalSince(start) * 1000
            DebugLog.log(String(format: "test %@ ok %.0fms", id.rawValue, ms))
            return String(format: "✓ %@（%.1f 秒）", result.first?.translated ?? "", ms / 1000)
        } catch {
            DebugLog.log("test \(id.rawValue) failed: \(error.localizedDescription)")
            return "✗ " + ((error as? TranslationError)?.errorDescription ?? error.localizedDescription)
        }
    }

    var isExtensionAlive: Bool {
        guard let s = extensionStats else { return false }
        return Date().timeIntervalSince1970 - s.heartbeat < 6
    }

    private func applySettings() {
        if overlay.shape != settings.overlayShape {
            DebugLog.log("overlay shape → \(settings.overlayShape.rawValue)")
        }
        overlay.displayMode = settings.displayMode
        // 直播字幕與聊天室各自設定要顯示幾句
        overlay.maxEntries = isLiveMode ? settings.liveMaxEntries : settings.maxEntries
        overlay.isLive = isLiveMode
        AppGroup.defaults.set(settings.sourceMode.rawValue, forKey: SharedKey.captureMode)
        let source = (settings.sourceMode, settings.liveEngine)
        if let applied = appliedSource, applied != source {
            DebugLog.log("source → \(source.0.rawValue)/\(source.1.rawValue)")
            overlay.entries.removeAll()
            if translationEnabled {
                stopLive()
                pipeline.setEnabled(!isLiveMode)
                if isLiveMode { startLive() }
            }
        }
        appliedSource = source
        overlay.shape = settings.overlayShape
        overlay.heightScale = settings.overlayHeight
        overlay.fontScale = settings.fontScale
        pipeline.setArtistSide(settings.artistSide)
        failureFlag.value = settings.simulateNetworkFailure
        batcher.quietWindow = settings.batchQuietWindow
        batcher.maxWait = settings.batchMaxWait
        router.strategy = settings.strategy
        router.hedgeAfter = settings.aiHedgeSeconds
        quota.aiLimits = QuotaGuard.Limits(perMinute: settings.aiPerMinute, perDay: settings.aiPerDay)
        aiConfig.value = OpenAICompatibleProvider.Config(
            baseURL: settings.aiBaseURL, model: settings.aiModel.trimmingCharacters(in: .whitespaces),
            costClass: ProviderPreset.find(settings.aiPresetID).costClass,
            reasoningEffort: settings.aiNoThinking ? "none" : nil)
        if settings.keepAliveAudio { keepAlive.start() } else { keepAlive.stop() }
        if !settings.simulateNetworkFailure, !retryPending.isEmpty { scheduleRetry(after: 0.2) }
        render()
    }

    // MARK: - 串接

    private func wirePipeline() {
        pipeline.onReport = { [weak self] report in
            Task { @MainActor in self?.record(report) }
        }
        pipeline.onNewMessages = { [weak self] messages, meta in
            Task { @MainActor in self?.handleNew(messages, meta: meta) }
        }
        batcher.onFlush = { [weak self] batch in
            self?.translate(batch)
        }
        pip.onDisplayWidthChange = { [weak self] width in
            guard let self else { return }
            self.overlay.displayWidth = width
            self.render()
        }
    }

    private func observeExtension() {
        DarwinCenter.shared.observe(.frameReady) { [pipeline] in
            pipeline.frameReady()
        }
        DarwinCenter.shared.observe(.audioReady) { [liveReceiver] in
            liveReceiver.chunkReady()
        }
        DarwinCenter.shared.observe(.broadcastStarted) { [weak self] in
            Task { @MainActor in self?.broadcastStarted() }
        }
        DarwinCenter.shared.observe(.broadcastFinished) { [weak self] in
            Task { @MainActor in self?.broadcastFinished() }
        }
    }

    private func broadcastStarted() {
        DebugLog.log("app: broadcast started")
        pipeline.reset()
        liveReceiver.reset()
        if !translationEnabled {
            // 從控制中心直接開廣播時，自動開啟翻譯（離開 App 會自動開懸浮框）
            DebugLog.log("broadcast started while translation off → auto-enable")
            setTranslationEnabled(true)
            overlay.status = .waiting
        } else {
            overlay.status = .waiting
            if isLiveMode { startLive() }
        }
        render()
    }

    private func broadcastFinished() {
        DebugLog.log("app: broadcast finished")
        stopEverything(reason: "broadcast finished")
        render()
    }

    private func stopEverything(reason: String) {
        generation += 1
        capturedAt.removeAll()
        pipeline.setEnabled(translationEnabled && !isLiveMode)
        stopLive()
        batcher.cancel()
        translateTask?.cancel()
        retryTask?.cancel()
        translateTask = nil
        retryTask = nil
        queued.removeAll()
        retryPending.removeAll()
        inFlight = false
        overlay.status = .stopped
        DebugLog.log("stop: \(reason) (requests so far=\(metrics.translationRequests))")
    }

    private func record(_ report: FrameReport) {
        metrics.framesProcessed += 1
        metrics.lastOcrMs = report.ocrMs
        metrics.lastOutcome = report.outcome
        if report.overlayMasked { metrics.overlayMaskedFrames += 1 }
        if report.outcome == "scrolled" { metrics.scrolledFrames += 1 }
        if report.outcome.hasPrefix("reset") { metrics.resets += 1 }
        if report.forced { metrics.forcedFrames += 1 }
        metrics.animatedLinesDropped += report.animatedLinesDropped
    }

    private func handleNew(_ messages: [ChatMessage], meta: FrameMeta) {
        guard translationEnabled else { return }
        metrics.newMessages += messages.count
        let wanted = messages.filter { m in
            m.speaker == .artist || (m.speaker == .unknown && settings.translateUnknownSpeaker)
        }
        var segments: [SourceSegment] = []
        for m in wanted {
            switch (m.kind, settings.imageTextPolicy) {
            case (.text, _):
                let segment = SourceSegment(text: m.text, speaker: m.speaker, observedAt: m.firstSeen, mode: .screen)
                guard let replaced = checkAlreadyTranslated(segment) else { continue }
                if !replaced.isEmpty { supersedes[segment.id] = replaced }
                segments.append(segment)
            case (.imageText, .skip):
                metrics.imageTextSkipped += 1
                DebugLog.log("image text skipped (policy=skip): \(m.text.prefix(40))")
            case (.imageText, .merge):
                segments.append(SourceSegment(text: m.lines.joined(separator: " "), speaker: m.speaker,
                                              observedAt: m.firstSeen, mode: .screen, isImageText: true))
            case (.imageText, .translate):
                segments += m.lines.map {
                    SourceSegment(text: $0, speaker: m.speaker, observedAt: m.firstSeen, mode: .screen, isImageText: true)
                }
            }
        }
        for s in segments { capturedAt[s.id] = meta.capturedAt }
        // 使用者自己的訊息不翻譯，但保留為上下文
        let userContext = messages.filter { $0.speaker == .user && $0.kind == .text }.map {
            SourceSegment(text: $0.text, speaker: .user, observedAt: $0.firstSeen, mode: .screen)
        }
        context.record(userContext)
        batcher.add(segments)
    }

    /// 同一則訊息常被分次讀到（先讀到前兩行、之後才整則；或兩則被讀成一則）。
    /// - 內容全部都已經翻過 → 回傳 nil，不再翻
    /// - 包含之前翻過的「半則」→ 照常翻整則，回傳要被取代的舊譯文 id
    private func checkAlreadyTranslated(_ segment: SourceSegment) -> [UUID]? {
        let key = MessageDeduplicator.normalize(segment.text)
        let now = Date()
        recentBubbleSources.removeAll { now.timeIntervalSince($0.at) > 600 }
        var remaining = key
        var replaced: [UUID] = []
        for old in recentBubbleSources.reversed() where old.key.count >= 6 {
            let common = Self.longestCommonSubstring(remaining, old.key)
            guard common.count >= 6, let range = remaining.range(of: common) else { continue }
            remaining.removeSubrange(range)
            if common.count == old.key.count { replaced.append(old.id) }
        }
        if remaining.count < 3 && remaining.count < key.count {
            DebugLog.log("  skip (already translated): \(segment.text.prefix(40))")
            return nil
        }
        recentBubbleSources.append((id: segment.id, key: key, at: now))
        if recentBubbleSources.count > 30 { recentBubbleSources.removeFirst() }
        if !replaced.isEmpty { DebugLog.log("  full message replaces \(replaced.count) partial translation(s)") }
        return replaced
    }

    static func longestCommonSubstring(_ a: String, _ b: String) -> String {
        let x = Array(a), y = Array(b)
        guard !x.isEmpty, !y.isEmpty else { return "" }
        var prev = [Int](repeating: 0, count: y.count + 1)
        var best = 0, end = 0
        for i in 1...x.count {
            var curr = [Int](repeating: 0, count: y.count + 1)
            for j in 1...y.count where x[i - 1] == y[j - 1] {
                curr[j] = prev[j - 1] + 1
                if curr[j] > best { best = curr[j]; end = i }
            }
            prev = curr
        }
        return String(x[(end - best)..<end])
    }

    /// AI 判斷是亂碼、暱稱等不需要翻的那一則
    private static func isSkip(_ translated: String) -> Bool {
        translated.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "SKIP"
    }

    // MARK: - 翻譯

    private func translate(_ newSegments: [SourceSegment]) {
        if inFlight {
            queued.append(contentsOf: newSegments)
            return
        }
        let batch = retryPending + newSegments
        retryPending.removeAll()
        guard !batch.isEmpty else { return }

        inFlight = true
        overlay.status = .translating
        render()
        metrics.translationRequests += 1

        let request = TranslationRequest(segments: batch, context: context.context(), sourceLanguage: "ko",
                                         targetLanguage: "zh-Hant", mode: batch.first?.mode ?? .screen,
                                         artistProfileID: glossary.artistId)
        DebugLog.log("translate request #\(metrics.translationRequests) segments=\(batch.count) context=\(request.context.count) strategy=\(router.strategy.rawValue)")

        let router = self.router
        let requestGeneration = generation
        let imageIDs = Set(batch.filter(\.isImageText).map(\.id))
        let upgrade: ([TranslatedSegment]) -> Void = { [weak self] late in
            Task { @MainActor in
                guard let self, self.generation == requestGeneration else { return }
                self.upgrade(late, imageIDs: imageIDs)
            }
        }
        translateTask = Task { [weak self] in
            do {
                let results = try await router.translate(request, onUpgrade: upgrade)
                guard let self, self.generation == requestGeneration else { return }
                self.didTranslate(batch, results)
            } catch is CancellationError {
                // 已停止
            } catch {
                guard let self, self.generation == requestGeneration else { return }
                self.didFail(batch, error)
            }
        }
    }

    private func didTranslate(_ batch: [SourceSegment], _ results: [TranslatedSegment]) {
        inFlight = false
        let skipped = Set(results.filter { Self.isSkip($0.translated) }.map(\.id))
        if !skipped.isEmpty { DebugLog.log("AI skipped \(skipped.count) garbage line(s)") }
        context.record(batch.filter { !skipped.contains($0.id) })
        let now = Date()
        let imageIDs = Set(batch.filter(\.isImageText).map(\.id))
        let superseded = Set(batch.flatMap { supersedes.removeValue(forKey: $0.id) ?? [] })
        if !superseded.isEmpty { overlay.entries.removeAll { superseded.contains($0.id) } }
        overlay.append(results.filter { !skipped.contains($0.id) }.map {
            let prefix = ($0.isMachine && settings.strategy != .appleOnly ? "［機翻］" : "")
                + (imageIDs.contains($0.id) ? "［圖片］" : "")
            return OverlayEntry(id: $0.id, source: $0.source, translated: prefix + $0.translated, time: now)
        })
        let usedFallback = settings.strategy == .aiWithFallback && router.lastEngine == .appleTranslation
            && !router.lastHedged
        if router.lastEngine == .openAICompatible { metrics.aiDirect += results.count }
        if router.lastEngine == .appleTranslation { metrics.machineOnly += results.count }
        overlay.status = usedFallback ? .waitingFallback : .waiting
        DebugLog.log("translated by \(router.lastEngine?.rawValue ?? "-")\(usedFallback ? "（備援：\(router.lastFallbackReason ?? "")）" : "")")
        render()

        for segment in batch {
            if let t = capturedAt.removeValue(forKey: segment.id) {
                let ms = (now.timeIntervalSince1970 - t) * 1000
                metrics.latenciesMs.append(ms)
                if metrics.latenciesMs.count > 200 { metrics.latenciesMs.removeFirst() }
                DebugLog.log(String(format: "latency %.0fms (stable frame → PiP)", ms))
            }
        }
        drainQueue()
    }

    /// AI 譯文比機翻晚到：把 PiP 上那幾則的機翻換成 AI 譯文
    private func upgrade(_ late: [TranslatedSegment], imageIDs: Set<UUID>) {
        var replaced = 0
        for s in late {
            if Self.isSkip(s.translated) {
                // 機翻先顯示了亂碼的翻譯，AI 判斷不用翻 → 拿掉
                overlay.entries.removeAll { $0.id == s.id }
                replaced += 1
            } else if overlay.replace(id: s.id, translated: (imageIDs.contains(s.id) ? "［圖片］" : "") + s.translated) {
                replaced += 1
            }
        }
        metrics.aiUpgraded += late.count
        metrics.machineOnly = max(0, metrics.machineOnly - late.count)
        DebugLog.log("upgraded \(replaced)/\(late.count) machine translation(s) to AI")
        if replaced > 0 { render() }
    }

    private func didFail(_ batch: [SourceSegment], _ error: Error) {
        inFlight = false
        metrics.translationFailures += 1
        // 失敗期間新到的訊息併入待重送，恢復後一起送出
        retryPending = batch + retryPending + queued
        queued.removeAll()
        if case TranslationError.quotaExceeded = error {
            overlay.status = .quotaExceeded
        } else {
            overlay.status = .error((error as? TranslationError)?.errorDescription ?? error.localizedDescription)
            scheduleRetry(after: 5)
        }
        DebugLog.log("translate failed: \(error.localizedDescription); pending=\(retryPending.count)")
        render()
    }

    private func drainQueue() {
        guard !queued.isEmpty else { return }
        let next = queued
        queued.removeAll()
        translate(next)
    }

    private func scheduleRetry(after seconds: Double) {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self, !self.retryPending.isEmpty, !self.inFlight else { return }
            self.translate([])
        }
    }

    // MARK: - 直播語音

    var speechStatusText: String { AppleSpeechLiveEngine.statusText }

    private func startLive() {
        guard liveEngine.value == nil else { return }
        let engine: LiveSpeechEngine
        switch settings.liveEngine {
        case .apple:
            guard AppleSpeechLiveEngine.isAuthorized else {
                AppleSpeechLiveEngine.requestAuthorization { ok in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        DebugLog.log("speech authorization \(ok ? "granted" : "denied")")
                        self.objectWillChange.send()
                        if ok {
                            if self.translationEnabled, self.isLiveMode { self.startLive() }
                        } else {
                            self.overlay.status = .error("請到 iPhone 設定允許「語音辨識」")
                            self.render()
                        }
                    }
                }
                return
            }
            engine = AppleSpeechLiveEngine()
        case .geminiLive:
            guard hasAPIKey else {
                overlay.status = .error("即時口譯需要先在「AI 翻譯」填好 Gemini 金鑰")
                DebugLog.log("live translate: no API key")
                render()
                return
            }
            refineReset()
            engine = GeminiLiveTranslateEngine(apiKey: { Keychain.read(account: OpenAICompatibleProvider.keyAccount) },
                                               instruction: PromptBuilder(glossary: glossary).liveTranslateInstruction())
        case .gemini:
            guard ai.isConfigured else {
                overlay.status = .error("Gemini 聽寫需要先填好 AI 金鑰")
                DebugLog.log("live gemini: AI not configured")
                render()
                return
            }
            let provider = self.ai!
            let quota = self.quota
            engine = GeminiAudioLiveEngine { wav, context in
                try await MainActor.run { try quota.consume(.openAICompatible) }
                return try await provider.transcribeAndTranslate(wav: wav, context: context)
            }
        }
        engine.onResult = { [weak self] result in
            Task { @MainActor in self?.handleLive(result) }
        }
        liveEngine.value = engine
        engine.start()
        liveReceiver.setEnabled(true)
    }

    private func stopLive() {
        logRefineStats()
        // 停止後才回來的精譯結果不要再畫到字幕上
        generation += 1
        refineFlushTask?.cancel()
        refineFlushTask = nil
        pendingSentences.removeAll()
        liveReceiver.setEnabled(false)
        liveEngine.value?.stop()
        liveEngine.value = nil
    }

    private func handleLive(_ result: LiveResult) {
        guard translationEnabled, isLiveMode, liveEngine.value != nil else { return }
        switch result {
        case .korean(let text):
            metrics.liveUtterances += 1
            DebugLog.log("live heard: \(text.prefix(80))")
            let segment = SourceSegment(text: text, speaker: .artist, observedAt: Date(), mode: .live)
            capturedAt[segment.id] = Date().timeIntervalSince1970
            translate([segment])
        case .translated(let korean, let chinese):
            metrics.liveUtterances += 1
            metrics.aiDirect += 1
            DebugLog.log("live subtitle: \(korean.prefix(60)) → \(chinese.prefix(60))")
            context.record([SourceSegment(text: korean, speaker: .artist, observedAt: Date(), mode: .live)])
            overlay.append([OverlayEntry(id: UUID(), source: korean, translated: chinese, time: Date())])
            overlay.status = .waiting
            render()
        case .subtitle(let id, let korean, let chinese, let isFinal):
            showDraft(id: id, korean: korean, chinese: chinese, isFinal: isFinal)
        case .sentence(let korean, let at):
            enqueueSentence(korean, at: at)
        case .connected:
            overlay.status = .waiting
            render()
        case .silent:
            metrics.liveSilent += 1
        case .failed(let error):
            metrics.translationFailures += 1
            DebugLog.log("live failed: \(error.localizedDescription)")
            if case .quotaExceeded = error {
                overlay.status = .quotaExceeded
            } else {
                overlay.status = .error(error.errorDescription ?? "")
            }
            render()
        }
    }

    // MARK: - 即時口譯精譯
    //
    // 畫面：最下面一行是「正在聽」的句子（即時口譯模型的中文，藍灰色，邊講邊長），只顯示一行；
    // 那句講完就收起來，等 AI 精譯回來後以白字顯示在上面（一句一行）。
    // 被取代的初稿 id 記在 suppressedDrafts，之後模型再更新那一行也不會重新冒出來（避免重複）。
    // 送精譯有節流：兩次請求至少間隔 refineInterval 秒，期間聽到的句子合併成一次送出，
    // 避免碰到 Gemini 每分鐘次數上限；被限流時暫時拉長間隔。

    private var refineIssued = 0
    private var refineNext = 0
    private var refineDone: [Int: (entries: [OverlayEntry], cutoff: Date)] = [:]
    private var refineFailStreak = 0
    private var lastRefineCutoff = Date.distantPast
    private var recentDrafts: [(id: UUID, text: String, time: Date)] = []
    private var suppressedDrafts: Set<UUID> = []
    private var growingDraftID: UUID?
    private var draftCovered: [UUID: String] = [:]
    private var rateLimitStreak = 0
    private var refinePausedUntil = Date.distantPast
    /// 精譯用的短期前文：最近幾句韓文與已確認的中文（同一場直播內，重新開始或換來源就清空）
    private var liveHistory: [(id: UUID, korean: String, chinese: String?)] = []
    private static let historyLimit = 5
    /// 本場統計：精譯耗時、被丟棄的過期結果
    private var refineLatencies: [Double] = []
    private var staleDiscarded = 0
    private var lastRenderAt = Date.distantPast
    private var draftRenderPending = false
    private var pendingSentences: [(korean: String, at: Date)] = []
    private var lastRefineSentAt = Date.distantPast
    private var refineBackoffUntil = Date.distantPast
    private var refineFlushTask: Task<Void, Never>?
    private static let refineInterval: TimeInterval = 3.0
    private static let refineBackoffInterval: TimeInterval = 8.0
    private static let draftCatchUp: TimeInterval = 1.0
    private var dailyLimitLogged = false

    /// 本場精譯統計（P50／P95、請求數、被丟棄的過期結果）
    private func logRefineStats() {
        guard !refineLatencies.isEmpty else { return }
        let s = refineLatencies.sorted()
        func pct(_ p: Double) -> Int { Int(s[min(s.count - 1, Int(Double(s.count - 1) * p))].rounded()) }
        DebugLog.log("live refine stats: ok=\(s.count) issued=\(refineIssued) p50=\(pct(0.5))ms p95=\(pct(0.95))ms staleDiscarded=\(staleDiscarded)")
    }

    private func refineReset() {
        // 新的一場：舊場次還沒回來的精譯結果一律丟棄（換來源時也會走到這裡）
        generation += 1
        dailyLimitLogged = false
        liveHistory.removeAll()
        refineLatencies.removeAll()
        staleDiscarded = 0
        refineIssued = 0
        refineNext = 0
        refineDone.removeAll()
        refineFailStreak = 0
        lastRefineCutoff = .distantPast
        recentDrafts.removeAll()
        suppressedDrafts.removeAll()
        growingDraftID = nil
        draftCovered.removeAll()
        rateLimitStreak = 0
        refinePausedUntil = .distantPast
        pendingSentences.removeAll()
        lastRefineSentAt = .distantPast
        refineBackoffUntil = .distantPast
        refineFlushTask?.cancel()
        refineFlushTask = nil
    }

    private func showDraft(id: UUID, korean: String, chinese rawChinese: String, isFinal: Bool) {
        let chinese = Self.toTraditional(rawChinese)
        if let i = recentDrafts.firstIndex(where: { $0.id == id }) {
            recentDrafts[i].text = chinese
        } else {
            recentDrafts.append((id, chinese, Date()))
            if recentDrafts.count > 30 { recentDrafts.removeFirst(recentDrafts.count - 30) }
        }
        guard !suppressedDrafts.contains(id) else { return }
        // 講完的初稿不收起來：原地留著藍字，等 AI 精譯回來在同一個位置換成白字
        // （以前是先消失、過一兩秒白字才在別的位置冒出來，看起來一直跳）
        // 這行前半段已經被精譯（白字）顯示過的話，藍字只顯示後面還沒翻到的部分，避免同一句話藍白各出現一次
        let shown = Self.uncovered(chinese, covered: draftCovered[id])
        if shown.isEmpty {
            overlay.entries.removeAll { $0.id == id }
        } else {
            overlay.upsert(OverlayEntry(id: id, source: korean, translated: shown, time: Date(), isDraft: true))
        }
        if !isFinal {
            growingDraftID = id
        } else if growingDraftID == id {
            growingDraftID = nil
        }
        // 等精譯的藍字最多留 3 行（精譯一直失敗時避免越堆越多；失敗的那段之後會用初稿補成白字）
        let waiting = overlay.entries.filter { $0.isDraft && $0.id != growingDraftID }
        if waiting.count > 3 {
            let drop = Set(waiting.prefix(waiting.count - 3).map(\.id))
            overlay.entries.removeAll { drop.contains($0.id) }
        }
        if case .error = overlay.status {} else { overlay.status = .waiting }
        // 藍字一小段一小段長出來：最多每 0.3 秒重畫一次，避免閃爍；一行講完時立刻畫
        if isFinal { render() } else { renderThrottled() }
    }

    private func renderThrottled() {
        let since = Date().timeIntervalSince(lastRenderAt)
        if since >= 0.3 { render(); return }
        guard !draftRenderPending else { return }
        draftRenderPending = true
        let delay = UInt64((0.3 - since) * 1_000_000_000)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self else { return }
            self.draftRenderPending = false
            self.render()
        }
    }

    /// 去掉初稿裡已被精譯涵蓋的前半段（初稿通常是往後接著長；若前面被改寫，就以字數估計）
    private static func uncovered(_ text: String, covered: String?) -> String {
        guard let covered, !covered.isEmpty else { return text }
        let rest: Substring = text.hasPrefix(covered) ? text.dropFirst(covered.count)
            : (text.count > covered.count ? text.dropFirst(covered.count) : "")
        let junk = CharacterSet.whitespaces.union(.punctuationCharacters)
        return String(rest.drop(while: { $0.unicodeScalars.allSatisfy(junk.contains) }))
    }

    /// AI 偶爾會冒出簡體字（例如「东西」）：只轉換「一定是簡體」的常用字，
    /// 不碰兩岸共用的字（里、后、发、面…），避免把「公里」之類改錯
    private static let simplifiedMap: [Character: Character] = ["东": "東", "丝": "絲", "个": "個", "为": "為", "么": "麼", "乐": "樂", "习": "習", "书": "書", "买": "買", "产": "產", "亲": "親", "从": "從", "们": "們", "价": "價", "众": "眾", "优": "優", "会": "會", "传": "傳", "伤": "傷", "体": "體", "关": "關", "写": "寫", "剧": "劇", "动": "動", "华": "華", "卖": "賣", "压": "壓", "厌": "厭", "双": "雙", "变": "變", "号": "號", "吗": "嗎", "听": "聽", "员": "員", "响": "響", "团": "團", "园": "園", "围": "圍", "国": "國", "图": "圖", "场": "場", "坏": "壞", "块": "塊", "声": "聲", "处": "處", "备": "備", "够": "夠", "头": "頭", "妈": "媽", "学": "學", "宝": "寶", "实": "實", "对": "對", "导": "導", "尔": "爾", "尝": "嘗", "尽": "盡", "层": "層", "岁": "歲", "帅": "帥", "师": "師", "带": "帶", "帮": "幫", "广": "廣", "庆": "慶", "应": "應", "开": "開", "张": "張", "强": "強", "归": "歸", "当": "當", "录": "錄", "忆": "憶", "怀": "懷", "态": "態", "总": "總", "恋": "戀", "惊": "驚", "惯": "慣", "戏": "戲", "战": "戰", "护": "護", "报": "報", "换": "換", "摄": "攝", "数": "數", "断": "斷", "无": "無", "旧": "舊", "时": "時", "显": "顯", "术": "術", "机": "機", "杂": "雜", "条": "條", "来": "來", "极": "極", "标": "標", "树": "樹", "样": "樣", "梦": "夢", "检": "檢", "欢": "歡", "毕": "畢", "气": "氣", "汉": "漢", "没": "沒", "泪": "淚", "满": "滿", "灯": "燈", "点": "點", "烧": "燒", "热": "熱", "爱": "愛", "爷": "爺", "独": "獨", "现": "現", "确": "確", "礼": "禮", "紧": "緊", "红": "紅", "约": "約", "级": "級", "线": "線", "练": "練", "终": "終", "经": "經", "结": "結", "给": "給", "绝": "絕", "续": "續", "综": "綜", "网": "網", "艺": "藝", "节": "節", "药": "藥", "虽": "雖", "见": "見", "视": "視", "觉": "覺", "认": "認", "讨": "討", "让": "讓", "记": "記", "讲": "講", "识": "識", "词": "詞", "试": "試", "话": "話", "该": "該", "语": "語", "说": "說", "请": "請", "读": "讀", "谁": "誰", "调": "調", "谈": "談", "谢": "謝", "贝": "貝", "质": "質", "费": "費", "资": "資", "赶": "趕", "车": "車", "轻": "輕", "较": "較", "边": "邊", "达": "達", "过": "過", "运": "運", "还": "還", "这": "這", "进": "進", "远": "遠", "迟": "遲", "选": "選", "针": "針", "钟": "鐘", "钱": "錢", "铁": "鐵", "银": "銀", "锅": "鍋", "错": "錯", "镜": "鏡", "长": "長", "门": "門", "闪": "閃", "问": "問", "间": "間", "闹": "鬧", "闻": "聞", "队": "隊", "阳": "陽", "际": "際", "险": "險", "随": "隨", "难": "難", "韩": "韓", "页": "頁", "顶": "頂", "项": "項", "顺": "順", "须": "須", "顾": "顧", "顿": "頓", "领": "領", "频": "頻", "题": "題", "颜": "顏", "风": "風", "飞": "飛", "饭": "飯", "饮": "飲", "饿": "餓", "馆": "館", "马": "馬", "验": "驗", "骑": "騎", "鱼": "魚", "鲜": "鮮", "鸡": "雞", "龙": "龍"]

    private static func toTraditional(_ text: String) -> String {
        guard text.contains(where: { simplifiedMap[$0] != nil }) else { return text }
        return String(text.map { simplifiedMap[$0] ?? $0 })
    }

    /// 精譯結果整理：去掉模型偶爾附上的「原文 → 譯文」前半段；韓文比中文多就當作沒翻好
    private static func cleanRefined(_ text: String) -> String? {
        var t = text
        for arrow in ["->", "→"] {
            if let r = t.range(of: arrow, options: .backwards) { t = String(t[r.upperBound...]) }
        }
        t = Self.toTraditional(t.trimmingCharacters(in: .whitespacesAndNewlines))
        var hangul = 0, han = 0, letters = 0
        for s in t.unicodeScalars where CharacterSet.letters.contains(s) {
            letters += 1
            switch s.value {
            case 0xAC00...0xD7A3, 0x1100...0x11FF, 0x3130...0x318F: hangul += 1
            case 0x4E00...0x9FFF, 0x3400...0x4DBF: han += 1
            default: break
            }
        }
        if t.isEmpty || t.contains("未取得譯文") { return nil }
        if letters == 0 { return nil }
        // 字幕不該出現任何韓文字（例如「불리소的大小便」），有就當作沒翻好
        if hangul > 0 { return nil }
        return t
    }

    private func enqueueSentence(_ korean: String, at: Date) {
        metrics.liveUtterances += 1
        pendingSentences.append((korean, at))
        scheduleRefineFlush()
    }

    private func scheduleRefineFlush() {
        guard refineFlushTask == nil, !pendingSentences.isEmpty else { return }
        let interval = Date() < refineBackoffUntil ? Self.refineBackoffInterval : Self.refineInterval
        // 句子聽完後再等約 1 秒才送精譯：讓口譯模型的初稿先翻完，AI 拿到完整的參考翻譯，
        // 比較能把聽錯的字修回來（白字因此晚約 1 秒，藍字不受影響）
        let draftWait = pendingSentences.last!.at.addingTimeInterval(Self.draftCatchUp).timeIntervalSinceNow
        let wait = max(0, lastRefineSentAt.addingTimeInterval(interval).timeIntervalSinceNow, draftWait)
        refineFlushTask = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard !Task.isCancelled, let self else { return }
            self.refineFlushTask = nil
            self.flushSentences()
        }
    }

    private func flushSentences() {
        guard !pendingSentences.isEmpty else { return }
        let batch = pendingSentences
        pendingSentences.removeAll()
        lastRefineSentAt = Date()
        refine(batch)
    }

    /// 把聽到的韓文交給 AI（含詞彙表、上下文）翻譯，完成後依序取代初稿。
    /// 把聽到的韓文（可能好幾句）一次交給 AI（含詞彙表、上下文）翻譯，一句一行，完成後依序取代初稿。
    private func refine(_ batch: [(korean: String, at: Date)]) {
        let seq = refineIssued
        refineIssued += 1
        let cutoff = batch.last!.at.addingTimeInterval(0.5)
        let segments = batch.map { SourceSegment(text: $0.korean, speaker: .artist, observedAt: $0.at, mode: .live) }
        // 口譯模型的初稿（同一時段）一起給 AI 參考，辨識錯字時以它的意思為準
        let since = batch.first!.at.addingTimeInterval(-6)
        let hint = recentDrafts.filter { $0.time >= since }.suffix(5).map(\.text).joined(separator: " ")
        // 前文：最近幾句「韓文 → 已確認的中文」（還沒翻好的只放韓文），只供理解，不重翻
        let history = liveHistory.suffix(Self.historyLimit).map { h in
            SourceSegment(text: h.chinese.map { "\(h.korean) → \($0)" } ?? h.korean,
                          speaker: .artist, observedAt: Date(), mode: .live)
        }
        let request = TranslationRequest(segments: segments, context: Array(history), sourceLanguage: "ko",
                                         targetLanguage: "zh-Hant", mode: .live, artistProfileID: glossary.artistId,
                                         hint: hint)
        context.record(segments)
        liveHistory += segments.map { (id: $0.id, korean: $0.text, chinese: String?.none) }
        if liveHistory.count > 20 { liveHistory.removeFirst(liveHistory.count - 20) }
        // 連續被 Gemini 限流（多半是當天免費額度用完）：暫停精譯，直接用初稿，不再浪費次數
        if Date() < refinePausedUntil {
            refineFinished(seq, entries: [], cutoff: cutoff)
            return
        }
        do {
            try quota.consume(.openAICompatible)
        } catch {
            if case TranslationError.quotaExceeded = error {
                // 每日上限只記一次，避免整份 log 都是同一行
                if !dailyLimitLogged {
                    dailyLimitLogged = true
                    DebugLog.log("live refine stopped: app daily AI limit reached (used \(quota.usedToday(.openAICompatible))/\(settings.aiPerDay)) → drafts only (raise「每天最多」in settings)")
                }
            } else {
                DebugLog.log("live refine #\(seq) skipped (app AI limit): \(error.localizedDescription) → keep drafts")
            }
            refineBackoffUntil = Date().addingTimeInterval(20)
            refineFinished(seq, entries: [], cutoff: cutoff)
            return
        }
        metrics.translationRequests += 1
        let provider = self.ai!
        let refineQuota = self.quota
        let generation = self.generation
        let started = Date()
        Task { [weak self] in
            var entries: [OverlayEntry] = []
            var rateLimited = false
            do {
                for attempt in 0..<2 {
                    let results = try await provider.translateLive(request)
                    let cleaned = zip(segments, results).map { (seg, r) in (seg, Self.cleanRefined(r.translated)) }
                    // 沒翻好（含韓文、空白）或模型少回了幾則，都算沒翻好
                    let bad = cleaned.filter { $0.1 == nil }.count + (segments.count - cleaned.count)
                    if bad == 0 {
                        entries = cleaned.compactMap { seg, text in
                            text.map { OverlayEntry(id: seg.id, source: seg.text, translated: $0, time: seg.observedAt) }
                        }
                        break
                    }
                    if attempt == 1 {
                        // 重翻還是有沒翻好的：整批改用初稿顯示，避免字幕少一句或出現韓文
                        DebugLog.log("live refine #\(seq) untranslated \(bad)/\(segments.count) after retry → keep drafts")
                        entries = []
                        break
                    }
                    DebugLog.log("live refine #\(seq) untranslated \(bad)/\(segments.count) (try \(attempt + 1))")
                    // 重翻也是一次 Gemini 請求，要算進每日次數
                    await MainActor.run { try? refineQuota.consume(.openAICompatible) }
                }
                let ms = Date().timeIntervalSince(started) * 1000
                DebugLog.log(String(format: "live refine #%d %.0fms x%d: %@ → %@", seq, ms, segments.count,
                                    String(segments.map(\.text).joined(separator: " / ").prefix(80)),
                                    String(entries.map(\.translated).joined(separator: " / ").prefix(80))))
            } catch {
                if case TranslationError.rateLimited = error { rateLimited = true }
                DebugLog.log("live refine #\(seq) failed: \(error.localizedDescription)")
            }
            let finalEntries = entries
            let limited = rateLimited
            let elapsedMs = Date().timeIntervalSince(started) * 1000
            await MainActor.run {
                guard let self else { return }
                guard self.generation == generation else {
                    self.staleDiscarded += 1
                    DebugLog.log("live refine #\(seq) discarded (old session)")
                    return
                }
                if !finalEntries.isEmpty { self.refineLatencies.append(elapsedMs) }
                for e in finalEntries {
                    if let i = self.liveHistory.firstIndex(where: { $0.id == e.id }) { self.liveHistory[i].chinese = e.translated }
                }
                if limited {
                    self.refineBackoffUntil = Date().addingTimeInterval(60)
                    self.rateLimitStreak += 1
                    if self.rateLimitStreak >= 3 {
                        self.refinePausedUntil = Date().addingTimeInterval(300)
                        self.rateLimitStreak = 0
                        DebugLog.log("live refine paused 5 min (rate limited 3x in a row; daily quota may be used up) → drafts only")
                    }
                } else if !finalEntries.isEmpty {
                    self.rateLimitStreak = 0
                }
                if finalEntries.isEmpty {
                    self.metrics.translationFailures += 1
                    self.refineFailStreak += 1
                } else {
                    self.metrics.aiDirect += finalEntries.count
                    self.refineFailStreak = 0
                }
                self.refineFinished(seq, entries: finalEntries, cutoff: cutoff)
            }
        }
    }


    /// 精譯可能不按順序回來：依序放上 PiP。失敗的那段用期間的初稿補成一般字幕。
    private func refineFinished(_ seq: Int, entries: [OverlayEntry], cutoff: Date) {
        refineDone[seq] = (entries, cutoff)
        var changed = false
        while let done = refineDone.removeValue(forKey: refineNext) {
            refineNext += 1
            var list = done.entries
            if list.isEmpty {
                let from = lastRefineCutoff
                let text = recentDrafts.filter { $0.time > from && $0.time <= done.cutoff }.map(\.text).joined(separator: " ")
                if !text.isEmpty { list = [OverlayEntry(id: UUID(), source: "", translated: text, time: done.cutoff)] }
            }
            lastRefineCutoff = max(lastRefineCutoff, done.cutoff)
            // 這段期間開始的初稿都由精譯取代，之後不再顯示；
            // 但「還在長的那一行」不動，等它講完、下一次精譯再取代（避免講到一半整行消失）
            let growing = growingDraftID
            for d in recentDrafts where d.time <= done.cutoff && d.id != growing {
                suppressedDrafts.insert(d.id)
                draftCovered[d.id] = nil
            }
            // 還在長的那行：目前為止的內容算是已翻好，之後只顯示新長出來的部分
            if let g = growing, let d = recentDrafts.first(where: { $0.id == g }), d.time <= done.cutoff {
                draftCovered[g] = d.text
                overlay.entries.removeAll { $0.id == g }   // 新的字長出來時會再出現
            }
            overlay.entries.removeAll { $0.isDraft && $0.time <= done.cutoff && $0.id != growing }
            for e in list {
                if !done.entries.isEmpty {
                    metrics.latenciesMs.append(Date().timeIntervalSince(e.time) * 1000)
                    if metrics.latenciesMs.count > 200 { metrics.latenciesMs.removeFirst() }
                }
                overlay.insertFinal(e, removingDraftsBefore: done.cutoff, keeping: growing)
            }
            changed = true
        }
        if changed { render() }
    }


    // MARK: - 畫面

    private func render() {
        lastRenderAt = Date()
        guard let buffer = renderer.render(overlay) else { return }
        pip.display(buffer)
    }

    private func onTick() {
        tick += 1
        pip.refresh()
        extensionStats = ExtensionStats.load()
        if tick % 2 == 0 { logTail = DebugLog.tail(lines: 40) }
    }
}
