import Foundation
import CoreGraphics

enum DisplayMode: String, Codable, CaseIterable, Identifiable {
    case chineseOnly, bilingual
    var id: String { rawValue }
    var label: String { self == .chineseOnly ? "只顯示中文" : "中韓對照" }
}

/// 懸浮框形狀：PiP 視窗會依影格長寬比調整形狀，大小則由使用者用系統手勢縮放。
enum OverlayShape: String, Codable, CaseIterable, Identifiable {
    case wide, standard, portrait
    var id: String { rawValue }
    var label: String {
        switch self {
        case .wide: return "橫式 16:9"
        case .standard: return "4:3"
        case .portrait: return "直式 3:4"
        }
    }
    /// 影格像素尺寸
    var frameSize: CGSize {
        switch self {
        case .wide: return CGSize(width: 960, height: 540)
        case .standard: return CGSize(width: 960, height: 720)
        case .portrait: return CGSize(width: 720, height: 960)
        }
    }
    var aspectRatio: CGFloat { frameSize.width / frameSize.height }
    /// 依「高度」設定縮短影格（寬度不變），PiP 視窗會跟著變矮
    func frameSize(heightScale: Double) -> CGSize {
        let base = frameSize
        let h = (base.height * CGFloat(min(1, max(0.3, heightScale))) / 2).rounded() * 2
        return CGSize(width: base.width, height: h)
    }
    func aspectRatio(heightScale: Double) -> CGFloat {
        let s = frameSize(heightScale: heightScale)
        return s.width / s.height
    }
    /// 尚未取得實際顯示尺寸時假設的 PiP 寬度（pt）
    var assumedDisplayWidth: CGFloat { self == .portrait ? 180 : 280 }
}

/// 字級：以「懸浮框實際顯示在螢幕上的字大小」為準。
enum FontScale: String, Codable, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var label: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        }
    }
    var multiplier: CGFloat {
        switch self {
        case .small: return 0.85
        case .medium: return 1.0
        case .large: return 1.25
        }
    }
}

/// 圖片或靜態貼圖裡的文字要怎麼處理。
/// 動態貼圖裡的文字一律略過（每一格辨識結果都不同，會造成重複翻譯）。
enum ImageTextPolicy: String, Codable, CaseIterable, Identifiable {
    case skip, merge, translate
    var id: String { rawValue }
    var label: String {
        switch self {
        case .skip: return "略過"
        case .merge: return "合併成一則翻譯"
        case .translate: return "逐行翻譯"
        }
    }
}

extension CaptureMode: Identifiable {
    var id: String { rawValue }
    var label: String { self == .bubble ? "泡泡聊天室" : "直播語音" }
}

/// 只有主 App 使用的設定（擷取參數放在 Shared/CaptureConfig）。
struct AppSettings: Codable, Equatable {
    /// 翻譯來源：泡泡聊天室或直播語音（二擇一）
    var sourceMode: CaptureMode = .bubble
    var liveEngine: LiveEngineKind = .geminiLive
    var overlayShape: OverlayShape = .wide
    /// 懸浮框高度（相對於所選形狀，0.4–1）
    var overlayHeight: Double = 1
    var fontScale: FontScale = .medium
    var imageTextPolicy: ImageTextPolicy = .merge
    var artistSide: ChatSide = .left
    var displayMode: DisplayMode = .chineseOnly
    var maxEntries: Int = 4
    /// 直播語音模式懸浮框最多顯示幾句（含正在聽的藍字）
    var liveMaxEntries: Int = 3
    var strategy: TranslationStrategy = .aiWithFallback
    var aiPresetID: String = "gemini"
    var aiBaseURL: String = ProviderPreset.find("gemini").baseURL
    var aiModel: String = ProviderPreset.find("gemini").defaultModel
    /// 自設的 AI 請求上限（免費額度保護，超過即改用機翻或暫停）
    var aiPerMinute: Int = 10
    var aiPerDay: Int = 400
    /// 要求 AI 不要先思考（加快回應）
    var aiNoThinking = true
    /// AI 超過幾秒沒回應就先顯示機翻，AI 到了再替換（0 = 關閉）
    var aiHedgeSeconds: Double = 3
    /// 無法判定左右時仍翻譯，避免漏翻藝人訊息
    var translateUnknownSpeaker = true
    var simulateNetworkFailure = false
    /// 實驗：播放靜音音訊協助主 App 在背景存活（預設關閉，V5/V6 失敗時再測）
    var keepAliveAudio = false
    var batchQuietWindow: Double = 1.2
    var batchMaxWait: Double = 3.0

    private static let key = "appSettings"

    init() {}

    /// 逐欄解碼，舊版設定缺少新欄位時使用預設值。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        sourceMode = try c.decodeIfPresent(CaptureMode.self, forKey: .sourceMode) ?? d.sourceMode
        liveEngine = try c.decodeIfPresent(LiveEngineKind.self, forKey: .liveEngine) ?? d.liveEngine
        overlayShape = try c.decodeIfPresent(OverlayShape.self, forKey: .overlayShape) ?? d.overlayShape
        overlayHeight = try c.decodeIfPresent(Double.self, forKey: .overlayHeight) ?? d.overlayHeight
        fontScale = try c.decodeIfPresent(FontScale.self, forKey: .fontScale) ?? d.fontScale
        imageTextPolicy = try c.decodeIfPresent(ImageTextPolicy.self, forKey: .imageTextPolicy) ?? d.imageTextPolicy
        artistSide = try c.decodeIfPresent(ChatSide.self, forKey: .artistSide) ?? d.artistSide
        displayMode = try c.decodeIfPresent(DisplayMode.self, forKey: .displayMode) ?? d.displayMode
        maxEntries = try c.decodeIfPresent(Int.self, forKey: .maxEntries) ?? d.maxEntries
        liveMaxEntries = try c.decodeIfPresent(Int.self, forKey: .liveMaxEntries) ?? d.liveMaxEntries
        strategy = try c.decodeIfPresent(TranslationStrategy.self, forKey: .strategy) ?? d.strategy
        aiPresetID = try c.decodeIfPresent(String.self, forKey: .aiPresetID) ?? d.aiPresetID
        aiBaseURL = try c.decodeIfPresent(String.self, forKey: .aiBaseURL) ?? d.aiBaseURL
        aiModel = try c.decodeIfPresent(String.self, forKey: .aiModel) ?? d.aiModel
        aiPerMinute = try c.decodeIfPresent(Int.self, forKey: .aiPerMinute) ?? d.aiPerMinute
        aiPerDay = try c.decodeIfPresent(Int.self, forKey: .aiPerDay) ?? d.aiPerDay
        aiNoThinking = try c.decodeIfPresent(Bool.self, forKey: .aiNoThinking) ?? d.aiNoThinking
        aiHedgeSeconds = try c.decodeIfPresent(Double.self, forKey: .aiHedgeSeconds) ?? d.aiHedgeSeconds
        translateUnknownSpeaker = try c.decodeIfPresent(Bool.self, forKey: .translateUnknownSpeaker) ?? d.translateUnknownSpeaker
        simulateNetworkFailure = try c.decodeIfPresent(Bool.self, forKey: .simulateNetworkFailure) ?? d.simulateNetworkFailure
        keepAliveAudio = try c.decodeIfPresent(Bool.self, forKey: .keepAliveAudio) ?? d.keepAliveAudio
        batchQuietWindow = try c.decodeIfPresent(Double.self, forKey: .batchQuietWindow) ?? d.batchQuietWindow
        batchMaxWait = try c.decodeIfPresent(Double.self, forKey: .batchMaxWait) ?? d.batchMaxWait
    }

    static func load() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

/// 跨執行緒讀寫的值。
final class LockedValue<T> {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

/// 跨執行緒讀取的布林旗標。
final class AtomicFlag {
    private let lock = NSLock()
    private var stored = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}
