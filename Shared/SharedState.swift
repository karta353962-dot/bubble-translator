import Foundation
import CoreGraphics

/// 主 App ↔ 擴充程式共用的 UserDefaults key。
enum SharedKey {
    static let stopRequested = "stopRequested"
    static let captureConfig = "captureConfig"
    static let extensionStats = "extensionStats"
    static let frameSeq = "frameSeq"
    /// 翻譯來源（CaptureMode.rawValue），擴充程式每秒讀一次
    static let captureMode = "captureMode"
}

/// 翻譯來源：泡泡聊天室（畫面文字）或直播語音（App 音訊），二擇一。
enum CaptureMode: String, Codable, CaseIterable {
    case bubble, live

    static var current: CaptureMode {
        CaptureMode(rawValue: AppGroup.defaults.string(forKey: SharedKey.captureMode) ?? "") ?? .bubble
    }
}

enum ExtensionState: String, Codable {
    case idle, running, paused, stopped
}

/// 擴充程式的擷取參數，由主 App 的測試頁調整。
struct CaptureConfig: Codable, Equatable {
    /// 取樣間隔（毫秒）
    var sampleIntervalMs: Int = 350
    /// ROI：上方排除比例（狀態列、聊天室標題列）
    var roiTop: Double = 0.12
    /// ROI：下方排除比例（輸入列、鍵盤）
    var roiBottom: Double = 0.14
    /// 相鄰兩次取樣差異低於此值才算「靜止」
    var motionThreshold: Double = 0.004
    /// 與上次輸出影格差異高於此值才算「有效變化」
    var changeThreshold: Double = 0.006
    /// 連續靜止幾次取樣才輸出
    var stableFrames: Int = 2
    /// 畫面持續變動超過此時間（毫秒）仍強制輸出一張（動態貼圖、影片的保底）
    var maxUnstableMs: Int = 2000
    /// 輸出影像最大寬度（像素）
    var maxOutputWidth: Double = 828
    /// JPEG 品質
    var jpegQuality: Double = 0.8

    init() {}

    /// 逐欄解碼，舊版設定缺少新欄位時使用預設值。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CaptureConfig()
        sampleIntervalMs = try c.decodeIfPresent(Int.self, forKey: .sampleIntervalMs) ?? d.sampleIntervalMs
        roiTop = try c.decodeIfPresent(Double.self, forKey: .roiTop) ?? d.roiTop
        roiBottom = try c.decodeIfPresent(Double.self, forKey: .roiBottom) ?? d.roiBottom
        motionThreshold = try c.decodeIfPresent(Double.self, forKey: .motionThreshold) ?? d.motionThreshold
        changeThreshold = try c.decodeIfPresent(Double.self, forKey: .changeThreshold) ?? d.changeThreshold
        stableFrames = try c.decodeIfPresent(Int.self, forKey: .stableFrames) ?? d.stableFrames
        maxUnstableMs = try c.decodeIfPresent(Int.self, forKey: .maxUnstableMs) ?? d.maxUnstableMs
        maxOutputWidth = try c.decodeIfPresent(Double.self, forKey: .maxOutputWidth) ?? d.maxOutputWidth
        jpegQuality = try c.decodeIfPresent(Double.self, forKey: .jpegQuality) ?? d.jpegQuality
    }

    static func load() -> CaptureConfig {
        guard let data = AppGroup.defaults.data(forKey: SharedKey.captureConfig),
              let cfg = try? JSONDecoder().decode(CaptureConfig.self, from: data) else { return CaptureConfig() }
        return cfg
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            AppGroup.defaults.set(data, forKey: SharedKey.captureConfig)
        }
    }

    /// 以左上角為原點的像素座標 ROI。
    func roiRect(width: Int, height: Int) -> CGRect {
        let top = (Double(height) * roiTop).rounded()
        let bottom = (Double(height) * (1 - roiBottom)).rounded()
        return CGRect(x: 0, y: top, width: Double(width), height: max(1, bottom - top))
    }
}

/// 擴充程式定期寫出的統計，主 App 讀取顯示。
struct ExtensionStats: Codable {
    var state: ExtensionState = .idle
    var heartbeat: Double = 0          // epoch 秒
    var framesSeen: Int = 0
    var framesSampled: Int = 0
    var framesEmitted: Int = 0
    var forcedEmits: Int = 0
    var animatedCells: Int = 0
    var lastEmitAt: Double = 0
    var memoryMB: Double = 0
    var peakMemoryMB: Double = 0
    var pixelFormat: String = ""
    var frameSize: String = ""
    var orientation: Int = -1
    var audioAppBuffers: Int = 0
    var audioAppFormat: String = ""
    var audioAppPeak: Double = 0
    var audioMicBuffers: Int = 0

    static func load() -> ExtensionStats? {
        guard let data = AppGroup.defaults.data(forKey: SharedKey.extensionStats) else { return nil }
        return try? JSONDecoder().decode(ExtensionStats.self, from: data)
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            AppGroup.defaults.set(data, forKey: SharedKey.extensionStats)
        }
    }
}

/// 擴充程式內使用的執行緒安全統計容器。
final class ExtensionStatsBox {
    private let lock = NSLock()
    private var stats = ExtensionStats()

    func update(_ body: (inout ExtensionStats) -> Void) {
        lock.lock(); body(&stats); lock.unlock()
    }

    func snapshot() -> ExtensionStats {
        lock.lock(); defer { lock.unlock() }
        return stats
    }
}
