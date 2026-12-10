import ReplayKit
import CoreMedia

/// 廣播擴充程式入口。
/// 職責保持輕量（記憶體上限約 50 MB）：節流 → ROI 差異比對 → 穩定判定 → 輸出聊天區影格。
/// OCR、去重、翻譯都在主 App 進行。
final class SampleHandler: RPBroadcastSampleHandler {
    private let stats = ExtensionStatsBox()
    private lazy var frameProcessor = FrameProcessor(stats: stats)
    private lazy var audioTap = AudioTap(stats: stats)
    private var statsTimer: DispatchSourceTimer?
    private var lastStopCheck: TimeInterval = 0
    private var stopping = false
    private let modeLock = NSLock()
    private var mode: CaptureMode = .bubble
    private var lastModeCheck: TimeInterval = 0

    /// 主 App 切換「翻譯來源」時寫入 App Group，這裡每秒讀一次（影像與音訊執行緒都會呼叫）。
    private func refreshModeIfDue() {
        let now = ProcessInfo.processInfo.systemUptime
        modeLock.lock()
        let due = now - lastModeCheck >= 1
        if due { lastModeCheck = now }
        modeLock.unlock()
        guard due else { return }
        let current = CaptureMode.current
        if (current == .live) != isLiveMode { applyMode(current) }
    }

    private var isLiveMode: Bool { modeLock.lock(); defer { modeLock.unlock() }; return mode == .live }

    private func applyMode(_ newMode: CaptureMode) {
        modeLock.lock(); mode = newMode; modeLock.unlock()
        audioTap.liveEnabled = newMode == .live
        DebugLog.log("capture mode → \(newMode.rawValue)")
    }

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        DebugLog.process = "ext"
        DebugLog.log("broadcastStarted appGroup=\(AppGroup.identifier) available=\(AppGroup.isAvailable) [\(AppGroup.diagnostics.replacingOccurrences(of: "\n", with: " | "))] mem=\(String(format: "%.1f", MemoryUsage.footprintMB()))MB")
        AppGroup.defaults.set(false, forKey: SharedKey.stopRequested)
        audioTap.liveWriter.reset()
        applyMode(CaptureMode.current)
        stats.update { $0.state = .running }
        startStatsTimer()
        DarwinCenter.shared.post(.broadcastStarted)
    }

    override func broadcastPaused() {
        stats.update { $0.state = .paused }
        DebugLog.log("broadcastPaused")
    }

    override func broadcastResumed() {
        stats.update { $0.state = .running }
        DebugLog.log("broadcastResumed")
    }

    override func broadcastFinished() {
        stats.update { $0.state = .stopped }
        writeStats()
        statsTimer?.cancel()
        statsTimer = nil
        DebugLog.log("broadcastFinished")
        DarwinCenter.shared.post(.broadcastFinished)
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        switch sampleBufferType {
        case .video:
            stats.update { $0.framesSeen += 1 }
            if shouldStop() { return }
            refreshModeIfDue()
            // 直播模式不需要畫面文字，省下 CPU 與記憶體
            if isLiveMode { return }
            frameProcessor.handle(sampleBuffer)
        case .audioApp:
            refreshModeIfDue()
            audioTap.handle(sampleBuffer, source: .app)
        case .audioMic:
            audioTap.handle(sampleBuffer, source: .mic)
        @unknown default:
            break
        }
    }

    /// 主 App 關閉「即時翻譯」時會寫入 stopRequested，這裡每秒檢查一次並結束廣播。
    private func shouldStop() -> Bool {
        if stopping { return true }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastStopCheck >= 1 else { return false }
        lastStopCheck = now
        guard AppGroup.defaults.bool(forKey: SharedKey.stopRequested) else { return false }
        stopping = true
        DebugLog.log("stopRequested → finishBroadcast")
        let error = NSError(domain: "BubbleTranslator", code: 1,
                            userInfo: [NSLocalizedDescriptionKey: "已從 App 關閉即時翻譯"])
        finishBroadcastWithError(error)
        return true
    }

    private func startStatsTimer() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "ext.stats"))
        timer.schedule(deadline: .now() + 1, repeating: 2)
        timer.setEventHandler { [weak self] in self?.writeStats() }
        timer.resume()
        statsTimer = timer
    }

    private func writeStats() {
        let mem = MemoryUsage.footprintMB()
        stats.update {
            $0.heartbeat = Date().timeIntervalSince1970
            $0.memoryMB = mem
            $0.peakMemoryMB = max($0.peakMemoryMB, mem)
        }
        stats.snapshot().save()
        audioTap.logIfDue()
    }
}
