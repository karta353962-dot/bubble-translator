import SwiftUI
import ReplayKit

/// 第一階段開發測試頁（非正式 UI）。
struct DevConsoleView: View {
    @EnvironmentObject private var controller: LiveTranslationController

    var body: some View {
        // PiPController 是獨立的 ObservableObject，交給子視圖觀察
        DevConsoleContent(pip: controller.pip)
    }
}

private struct DevConsoleContent: View {
    @EnvironmentObject private var controller: LiveTranslationController
    @ObservedObject var pip: PiPController

    @AppStorage(AppTheme.storageKey) private var themeRaw = AppTheme.default.rawValue
    private var p: ThemePalette { (AppTheme(rawValue: themeRaw) ?? .default).palette }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    previewCard
                    sourceCard
                    overlayCard
                }
                .padding(.horizontal, ThemePalette.pagePadding)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
            .background(p.background.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) { startBar }
            .navigationTitle("追星翻譯")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink { advancedPage } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(p.accent)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(p.accentSoft))
                    }
                    .accessibilityLabel("設定")
                }
            }
        }
        .tint(p.accent)
        .animation(.easeInOut(duration: 0.25), value: themeRaw)
        .onAppear { pip.setUp() }
    }

    // MARK: 主畫面

    private var isBroadcasting: Bool {
        controller.extensionStats?.state == .running && controller.isExtensionAlive
    }

    private var isRunning: Bool { isBroadcasting && controller.translationEnabled }

    private var needsKey: Bool {
        (controller.isLiveMode && controller.settings.liveEngine != .apple || !controller.isLiveMode)
            && controller.settings.strategy != .appleOnly && controller.settings.strategy != .mock
            && !controller.aiConfigured
    }

    /// 狀態：只用既有狀態，語意色不隨主題改變
    private var status: (text: String, color: Color) {
        if case .error = controller.overlay.status, controller.translationEnabled {
            return ("連線異常，重試中", ThemePalette.danger)
        }
        if controller.overlay.status == .quotaExceeded { return ("額度已達上限", ThemePalette.danger) }
        if isRunning { return (controller.isLiveMode ? "聆聽中" : "翻譯中", ThemePalette.success) }
        if controller.translationEnabled { return ("等待開始廣播", ThemePalette.warning) }
        return ("尚未開始", ThemePalette.idle)
    }

    /// 字幕預覽：內容就是實際懸浮框的畫面（不跟主題變色），外面包一層主題深色框
    private var previewCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            PiPHostView(layer: pip.displayLayer)
                .aspectRatio(controller.settings.overlayShape.aspectRatio(heightScale: controller.settings.overlayHeight),
                             contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(6)
                .background(RoundedRectangle(cornerRadius: ThemePalette.cardRadius, style: .continuous).fill(p.preview))
                .overlay(
                    RoundedRectangle(cornerRadius: ThemePalette.cardRadius, style: .continuous)
                        .strokeBorder(p.accent.opacity(isRunning ? 0.6 : 0), lineWidth: 1)
                )
            StatusPill(text: status.text, color: status.color)
        }
    }

    /// 翻譯來源
    private var sourceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ThemeIcon(systemName: controller.isLiveMode ? "waveform" : "bubble.left.and.bubble.right", palette: p)
                Text("翻譯來源").font(.headline).foregroundStyle(p.text)
            }
            ThemedSegmented(options: CaptureMode.allCases.map { (value: $0, title: $0.label) },
                            selection: $controller.settings.sourceMode,
                            palette: p,
                            disabled: controller.translationEnabled)
            if needsKey {
                Label("請先到右上角「設定」填好 AI 金鑰", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(ThemePalette.warning)
            } else if controller.translationEnabled {
                Label("停止翻譯後才能切換來源", systemImage: "lock")
                    .font(.footnote)
                    .foregroundStyle(p.textSecondary)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: ThemePalette.cardRadius, style: .continuous).fill(p.card))
        .overlay(RoundedRectangle(cornerRadius: ThemePalette.cardRadius, style: .continuous)
                    .strokeBorder(p.border, lineWidth: 1))
    }

    /// 懸浮框設定：放在首頁，調整時上面的預覽會跟著變，不用切到設定頁
    private var overlayCard: some View {
        let live = controller.isLiveMode
        let lines = live ? $controller.settings.liveMaxEntries : $controller.settings.maxEntries
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ThemeIcon(systemName: "pip", palette: p)
                Text("懸浮框").font(.headline).foregroundStyle(p.text)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("形狀").font(.subheadline).foregroundStyle(p.textSecondary)
                ThemedSegmented(options: OverlayShape.allCases.map { (value: $0, title: $0.label) },
                                selection: $controller.settings.overlayShape, palette: p)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("字級").font(.subheadline).foregroundStyle(p.textSecondary)
                ThemedSegmented(options: FontScale.allCases.map { (value: $0, title: $0.label) },
                                selection: $controller.settings.fontScale, palette: p)
            }
            Divider().overlay(p.border)
            Stepper(value: $controller.settings.overlayHeight, in: 0.4...1, step: 0.1) {
                Text("高度 \(Int((controller.settings.overlayHeight * 100).rounded()))%").foregroundStyle(p.text)
            }
            Divider().overlay(p.border)
            Stepper(value: lines, in: live ? 2...6 : 3...5) {
                Text(live ? "顯示 \(lines.wrappedValue) 句" : "顯示最近 \(lines.wrappedValue) 則").foregroundStyle(p.text)
            }
            Text(live ? "包含正在聽的藍字。句數多時建議把高度調高或字級調小，放不下的舊句子會自動不顯示。"
                      : "放不下的舊訊息會自動不顯示。懸浮框大小也可以用兩指縮放。")
                .font(.footnote)
                .foregroundStyle(p.textSecondary)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: ThemePalette.cardRadius, style: .continuous).fill(p.card))
        .overlay(RoundedRectangle(cornerRadius: ThemePalette.cardRadius, style: .continuous)
                    .strokeBorder(p.border, lineWidth: 1))
    }

    /// 底部固定的開始／停止按鈕（單手好按）
    private var startBar: some View {
        VStack(spacing: 8) {
            Button {
                if isRunning {
                    controller.setTranslationEnabled(false)   // 會一併結束廣播
                    if pip.isActive { pip.stop() }
                } else {
                    // 一鍵：開即時翻譯 → 開懸浮框 → 叫出系統廣播畫面（iOS 規定最後要自己按「開始廣播」）
                    if !controller.translationEnabled { controller.setTranslationEnabled(true) }
                    if !pip.isActive && pip.isPossible { pip.start() }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        if !BroadcastLauncher.show() {
                            DebugLog.log("quick start: broadcast picker not found")
                        }
                    }
                }
            } label: {
                Label(isRunning ? "停止翻譯" : "開始翻譯",
                      systemImage: isRunning ? "stop.fill" : "play.fill")
                    .font(.headline)
                    .foregroundStyle(p.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: ThemePalette.buttonHeight)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(isRunning ? p.stop : (needsKey ? p.textSecondary.opacity(0.5) : p.accent))
                    )
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(!isRunning && needsKey)
            // 隱藏的系統廣播按鈕，供上面的按鈕用程式點擊
            .background(BroadcastPickerView().frame(width: 1, height: 1).opacity(0.01))

            Text(isRunning
                 ? "切到 YouTube 或 Bubble，字幕會顯示在懸浮框"
                 : "按下後在系統畫面點「開始廣播」")
                .font(.footnote)
                .foregroundStyle(p.textSecondary)
        }
        .padding(.horizontal, ThemePalette.pagePadding)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(p.background.opacity(0.96).ignoresSafeArea(edges: .bottom))
    }

    // MARK: 設定頁

    private var advancedPage: some View {
        Form {
            Section("外觀") {
                NavigationLink { ThemePickerView(selection: $themeRaw) } label: {
                    HStack {
                        ThemeRowLabel(title: "主題配色", systemName: "paintpalette", palette: p)
                        Spacer()
                        Text((AppTheme(rawValue: themeRaw) ?? .default).name).foregroundStyle(p.textSecondary)
                    }
                }
            }
            .listRowBackground(p.card)
            if controller.isLiveMode { liveEngineSection.listRowBackground(p.card) }
            if controller.settings.strategy != .appleOnly && controller.settings.strategy != .mock {
                aiSection.listRowBackground(p.card)
            }
            engineSection.listRowBackground(p.card)
            appleSection.listRowBackground(p.card)
            settingsSection.listRowBackground(p.card)
            Section("開發測試") {
                NavigationLink { devPage } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "hammer")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(p.textSecondary)
                            .frame(width: 30, height: 30)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(p.border))
                        Text("狀態、擷取參數與日誌")
                    }
                }
            }
            .listRowBackground(p.card)
        }
        .scrollContentBackground(.hidden)
        .background(p.background.ignoresSafeArea())
        .navigationTitle("設定")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var devPage: some View {
        Form {
            broadcastSection.listRowBackground(p.card)
            pipControlSection.listRowBackground(p.card)
            statusSection.listRowBackground(p.card)
            captureSection.listRowBackground(p.card)
            testSection.listRowBackground(p.card)
            logSection.listRowBackground(p.card)
        }
        .scrollContentBackground(.hidden)
        .background(p.background.ignoresSafeArea())
        .navigationTitle("開發測試")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var liveEngineSection: some View {
        Section {
            Picker(selection: $controller.settings.liveEngine) {
                ForEach(LiveEngineKind.allCases) { Text($0.label).tag($0) }
            } label: { ThemeRowLabel(title: "語音辨識", systemName: "waveform", palette: p) }
            .disabled(controller.translationEnabled)
            if controller.settings.liveEngine == .apple {
                row("語音辨識權限", controller.speechStatusText)
            }
        } header: {
            Text("直播語音")
        } footer: {
            Text(controller.settings.liveEngine.footnote)
        }
    }

    private var pipControlSection: some View {
        Section("PiP 懸浮視窗") {
            row("PiP 顯示寬度", pip.displayWidth.map { "\(Int($0)) pt（系統回報 \(pip.rawRenderSize)）" } ?? "未開啟")
            HStack {
                Button(pip.isActive ? "停止 PiP" : "啟動 PiP") {
                    pip.isActive ? pip.stop() : pip.start()
                }
                .disabled(!pip.isPossible && !pip.isActive)
                Spacer()
                Text(pip.isActive ? "顯示中" : (pip.isPossible ? "可啟動" : "尚不可啟動"))
                    .foregroundStyle(.secondary)
            }
            if let error = pip.lastError {
                Text(error).font(.footnote).foregroundStyle(.orange)
            }
        }
    }

    private var broadcastSection: some View {
        Section("翻譯開關") {
            Toggle("即時翻譯", isOn: Binding(
                get: { controller.translationEnabled },
                set: { controller.setTranslationEnabled($0) }))
            if BroadcastPickerView.extensionBundleID == nil {
                Text("⚠ 找不到廣播擴充程式（.appex），請檢查 IPA 內容").foregroundStyle(.red)
            }
        }
    }

    private var statusSection: some View {
        Section("狀態") {
            row("App Group", AppGroup.isAvailable ? "可用（\(AppGroup.source)）" : "⚠ 不可用")
            row("Group ID", AppGroup.identifier)
            Text(AppGroup.diagnostics)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(AppGroup.isAvailable ? Color.secondary : Color.orange)
                .textSelection(.enabled)
            if let s = controller.extensionStats {
                row("擴充程式", "\(s.state.rawValue)\(controller.isExtensionAlive ? "" : "（無心跳）")")
                row("影格 收到/取樣/輸出", "\(s.framesSeen) / \(s.framesSampled) / \(s.framesEmitted)")
                row("畫面", "\(s.frameSize) \(s.pixelFormat) 方向\(s.orientation)")
                row("擴充記憶體", String(format: "%.1f MB（峰值 %.1f）", s.memoryMB, s.peakMemoryMB))
                row("動畫區格數 / 保底輸出", "\(s.animatedCells) / \(s.forcedEmits)")
                row("App 音訊", s.audioAppBuffers > 0
                    ? String(format: "%d 包 %@ 峰值 %.2f", s.audioAppBuffers, s.audioAppFormat, s.audioAppPeak)
                    : "無資料")
            } else {
                row("擴充程式", "尚未啟動過")
            }
            let m = controller.metrics
            row("OCR 次數 / 上次耗時", String(format: "%d / %.0f ms", m.framesProcessed, m.lastOcrMs))
            row("上次結果", m.lastOutcome)
            row("新訊息 / 翻譯請求 / 失敗", "\(m.newMessages) / \(m.translationRequests) / \(m.translationFailures)")
            row("捲動略過 / 重設 / 遮蔽 PiP", "\(m.scrolledFrames) / \(m.resets) / \(m.overlayMaskedFrames)")
            row("動畫區略過文字 / 圖片文字略過", "\(m.animatedLinesDropped) / \(m.imageTextSkipped)")
            row("延遲 P50 / P90", latencyText(m))
            row("譯文來源 AI / 先機翻後換 AI / 只有機翻", "\(m.aiDirect) / \(m.aiUpgraded) / \(m.machineOnly)")
            if controller.isLiveMode {
                row("直播 辨識句數 / 無人聲略過", "\(m.liveUtterances) / \(m.liveSilent)")
            }
        }
    }

    private var engineSection: some View {
        Section("翻譯引擎") {
            Picker("翻譯方式", selection: $controller.settings.strategy) {
                ForEach(TranslationStrategy.allCases) { Text($0.label).tag($0) }
            }
            Text(strategyNote).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var strategyNote: String {
        switch controller.settings.strategy {
        case .aiWithFallback:
            return "平常用 AI 翻譯；沒設定金鑰、額度用完、被限流或連不上時，自動改用免費的 Apple 機翻，譯文前標「［機翻］」。不會改用其他付費服務。"
        case .aiOnly: return "只用 AI。額度用完或連不上時暫停翻譯，不會改用機翻。"
        case .appleOnly: return "只用 iPhone 內建的免費機翻，不需要金鑰，下載語言包後可離線使用。"
        case .mock: return "測試用：只顯示固定的假翻譯，不會發出任何請求。"
        }
    }

    @State private var appleTestResult = ""
    @State private var aiTestResult = ""
    @State private var testing = false
    @State private var keyInput = ""

    private var appleSection: some View {
        Section("Apple 機翻（免費）") {
            AppleStatusRow()
            Button("下載／檢查語言包（韓文 → 繁體中文）") {
                AppleTranslationBridge.shared.requestDownload()
            }
            Button("測試 Apple 機翻") {
                testing = true
                Task {
                    appleTestResult = await controller.testEngine(.appleTranslation)
                    testing = false
                }
            }
            .disabled(testing)
            if !appleTestResult.isEmpty { Text(appleTestResult).font(.footnote) }
        }
    }

    private var aiSection: some View {
        Section("AI 翻譯") {
            Picker("服務", selection: Binding(
                get: { controller.settings.aiPresetID },
                set: { controller.applyPreset($0) })) {
                ForEach(ProviderPreset.all) { Text($0.name).tag($0.id) }
            }
            let preset = ProviderPreset.find(controller.settings.aiPresetID)
            if !preset.keyURL.isEmpty, let url = URL(string: preset.keyURL) {
                Link("申請金鑰：\(preset.keyURL)", destination: url).font(.footnote)
            }
            VStack(alignment: .leading) {
                Text("網址").font(.footnote)
                TextField("https://…/v1", text: $controller.settings.aiBaseURL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.system(size: 13, design: .monospaced))
            }
            VStack(alignment: .leading) {
                Text("模型").font(.footnote)
                TextField("模型名稱", text: $controller.settings.aiModel)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.system(size: 13, design: .monospaced))
            }
            VStack(alignment: .leading) {
                Text(controller.hasAPIKey ? "金鑰：已儲存（只存在本機鑰匙圈）" : "金鑰：尚未設定").font(.footnote)
                HStack {
                    SecureField("貼上金鑰", text: $keyInput)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("儲存") {
                        controller.saveAPIKey(keyInput)
                        keyInput = ""
                    }
                    .disabled(keyInput.isEmpty)
                }
                if controller.hasAPIKey {
                    Button("刪除金鑰", role: .destructive) { controller.saveAPIKey("") }.font(.footnote)
                }
            }
            Toggle("加快回應（要求 AI 不要先思考）", isOn: $controller.settings.aiNoThinking)
            if controller.settings.strategy == .aiWithFallback {
                Stepper(controller.settings.aiHedgeSeconds > 0
                        ? "AI 超過 \(Int(controller.settings.aiHedgeSeconds)) 秒先顯示機翻"
                        : "AI 太慢時先顯示機翻：關閉",
                        value: $controller.settings.aiHedgeSeconds, in: 0...8, step: 1)
                Text("先顯示機翻（標［機翻］），AI 譯文到了會自動換掉。").font(.footnote).foregroundStyle(.secondary)
            }
            Stepper("每分鐘最多 \(controller.settings.aiPerMinute) 次", value: $controller.settings.aiPerMinute, in: 1...60)
            Stepper("每天最多 \(controller.settings.aiPerDay) 次（今天已用 \(controller.aiUsedToday)）",
                    value: $controller.settings.aiPerDay, in: 10...5000, step: 10)
            Text("請設得比服務的免費額度低一點。超過上限時改用機翻（或暫停），不會自動付費。")
                .font(.footnote).foregroundStyle(.secondary)
            Button("測試 AI 翻譯") {
                testing = true
                Task {
                    aiTestResult = await controller.testEngine(.openAICompatible)
                    testing = false
                }
            }
            .disabled(testing || !controller.aiConfigured)
            if !aiTestResult.isEmpty { Text(aiTestResult).font(.footnote) }
        }
    }

    private var settingsSection: some View {
        Section("翻譯設定") {
            Picker("藝人訊息在", selection: $controller.settings.artistSide) {
                Text("左側").tag(ChatSide.left)
                Text("右側").tag(ChatSide.right)
            }
            Picker("顯示", selection: $controller.settings.displayMode) {
                ForEach(DisplayMode.allCases) { Text($0.label).tag($0) }
            }
            Picker("圖片／貼圖裡的文字", selection: $controller.settings.imageTextPolicy) {
                ForEach(ImageTextPolicy.allCases) { Text($0.label).tag($0) }
            }
            Text("動態貼圖裡的文字一律略過（每一格辨識結果不同，會造成重複翻譯）。").font(.footnote).foregroundStyle(.secondary)
            Toggle("無法判定左右時仍翻譯", isOn: $controller.settings.translateUnknownSpeaker)
            Toggle("模擬網路中斷", isOn: $controller.settings.simulateNetworkFailure)
            Toggle("實驗：靜音音訊保活", isOn: $controller.settings.keepAliveAudio)
        }
    }

    private var captureSection: some View {
        Section("擷取參數（擴充程式約 2 秒內套用）") {
            sliderRow("上方排除", $controller.captureConfig.roiTop, 0...0.4, "%.2f")
            sliderRow("下方排除", $controller.captureConfig.roiBottom, 0...0.5, "%.2f")
            sliderRow("靜止門檻", $controller.captureConfig.motionThreshold, 0.001...0.02, "%.3f")
            sliderRow("變化門檻", $controller.captureConfig.changeThreshold, 0.001...0.03, "%.3f")
            Stepper("取樣間隔 \(controller.captureConfig.sampleIntervalMs) ms",
                    value: $controller.captureConfig.sampleIntervalMs, in: 200...1000, step: 50)
            Stepper("穩定次數 \(controller.captureConfig.stableFrames)",
                    value: $controller.captureConfig.stableFrames, in: 1...5)
            Stepper("持續變動保底 \(controller.captureConfig.maxUnstableMs) ms",
                    value: $controller.captureConfig.maxUnstableMs, in: 1000...5000, step: 500)
            Button("恢復預設值") { controller.captureConfig = CaptureConfig() }
        }
    }

    private var testSection: some View {
        Section("測試") {
            Button("注入 1 則模擬訊息") { controller.injectTestMessages(count: 1) }
            Button("注入連續 3 則模擬訊息") { controller.injectTestMessages(count: 3) }
            Button("重設歷史與計數", role: .destructive) { controller.resetHistory() }
        }
    }

    private var logSection: some View {
        Section("日誌") {
            if let url = DebugLog.fileURL {
                ShareLink("匯出日誌", item: url)
            }
            if let frame = FrameStore.latestImageURL() {
                ShareLink("匯出最新擷取影格（檢查 Bubble 內容是否可見）", item: frame)
            }
            Button("清除日誌", role: .destructive) { controller.clearLog() }
            ForEach(Array(controller.logTail.reversed().enumerated()), id: \.offset) { _, line in
                Text(line).font(.system(size: 10, design: .monospaced))
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
        .font(.footnote)
    }

    private func sliderRow(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ format: String) -> some View {
        VStack(alignment: .leading) {
            Text("\(title) \(String(format: format, value.wrappedValue))").font(.footnote)
            Slider(value: value, in: range)
        }
    }

    private func latencyText(_ m: PipelineMetrics) -> String {
        guard let p50 = m.percentile(0.5), let p90 = m.percentile(0.9) else { return "-" }
        return String(format: "%.0f / %.0f ms（n=%d）", p50, p90, m.latenciesMs.count)
    }
}

private struct AppleStatusRow: View {
    @ObservedObject var bridge = AppleTranslationBridge.shared
    var body: some View {
        HStack {
            Text("語言包").font(.footnote)
            Spacer()
            Text(bridge.availability.label).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

/// 用程式點系統廣播按鈕，叫出「開始廣播」畫面。
enum BroadcastLauncher {
    static weak var picker: RPSystemBroadcastPickerView?

    @discardableResult
    static func show() -> Bool {
        guard let picker,
              let button = picker.subviews.compactMap({ $0 as? UIButton }).first else { return false }
        button.sendActions(for: .touchUpInside)
        return true
    }
}

/// 系統螢幕廣播按鈕；自動尋找內嵌的廣播擴充程式（側載工具可能改寫 bundle ID）。
struct BroadcastPickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 56, height: 56))
        picker.preferredExtension = Self.extensionBundleID
        picker.showsMicrophoneButton = false
        BroadcastLauncher.picker = picker
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}

    static var extensionBundleID: String? {
        guard let dir = Bundle.main.builtInPlugInsURL,
              let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return nil }
        for item in items where item.pathExtension == "appex" {
            guard let bundle = Bundle(url: item),
                  let ext = bundle.object(forInfoDictionaryKey: "NSExtension") as? [String: Any],
                  ext["NSExtensionPointIdentifier"] as? String == "com.apple.broadcast-services-upload"
            else { continue }
            return bundle.bundleIdentifier
        }
        return nil
    }
}
