import AVKit
import AVFoundation
import SwiftUI
import UIKit

/// 以 AVSampleBufferDisplayLayer 作為 PiP 內容來源，把自繪影格送入懸浮視窗。
final class PiPController: NSObject, ObservableObject {
    let displayLayer = AVSampleBufferDisplayLayer()
    @Published private(set) var isActive = false
    @Published private(set) var isPossible = false
    @Published private(set) var lastError: String?
    /// PiP 視窗目前的顯示寬度（pt）；未開啟 PiP 時為 nil
    @Published private(set) var displayWidth: CGFloat?
    /// 系統回報的原始 render size（除錯用）
    @Published private(set) var rawRenderSize: String = "-"
    /// 使用者縮放 PiP 後呼叫（主執行緒）
    var onDisplayWidthChange: ((CGFloat?) -> Void)?

    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var lastPixelBuffer: CVPixelBuffer?

    func setUp() {
        guard controller == nil else { return }
        displayLayer.videoGravity = .resizeAspect

        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            lastError = "此裝置不支援 PiP"
            DebugLog.log("PiP not supported")
            return
        }
        do {
            // 與其他 App 的聲音混音，不打斷 Bubble／直播的音訊
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            DebugLog.log("AVAudioSession error: \(error.localizedDescription)")
        }

        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: displayLayer,
                                                                 playbackDelegate: self)
        let pip = AVPictureInPictureController(contentSource: source)
        pip.delegate = self
        pip.canStartPictureInPictureAutomaticallyFromInline = true
        pip.requiresLinearPlayback = true
        possibleObservation = pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] c, _ in
            DispatchQueue.main.async { self?.isPossible = c.isPictureInPicturePossible }
        }
        controller = pip
        DebugLog.log("PiP controller ready")
    }

    /// 離開 App 時是否自動開懸浮框。使用者按 PiP 的 ✕ 關掉後就停用，
    /// 直到再按「啟動 PiP」，否則每次切換 App 都會再跳出來。
    func setAutoStart(_ on: Bool, reason: String) {
        guard let controller, controller.canStartPictureInPictureAutomaticallyFromInline != on else { return }
        controller.canStartPictureInPictureAutomaticallyFromInline = on
        DebugLog.log("PiP auto-start \(on ? "on" : "off") (\(reason))")
    }

    /// 使用者按了 PiP 的「回到 App」按鈕（不是 ✕）
    private var restoringToApp = false
    /// 由 App 自己呼叫 stop()
    private var stoppingByApp = false

    func start() {
        guard let controller else { return }
        if lastPixelBuffer == nil { lastError = "尚未有影格" }
        setAutoStart(true, reason: "started by user")
        controller.startPictureInPicture()
    }

    func stop() {
        stoppingByApp = true
        setAutoStart(false, reason: "stopped in app")
        controller?.stopPictureInPicture()
    }

    /// 送入新影格（主執行緒呼叫）。
    func display(_ pixelBuffer: CVPixelBuffer) {
        lastPixelBuffer = pixelBuffer
        enqueue(pixelBuffer)
    }

    /// 閒置時定期重送同一影格，避免 PiP 判定為停止播放。
    func refresh() {
        if let lastPixelBuffer { enqueue(lastPixelBuffer) }
    }

    private func enqueue(_ pixelBuffer: CVPixelBuffer) {
        guard let sample = Self.makeSampleBuffer(pixelBuffer) else { return }
        if displayLayer.status == .failed {
            DebugLog.log("displayLayer failed: \(displayLayer.error?.localizedDescription ?? "-") → flush")
            displayLayer.flush()
        }
        displayLayer.enqueue(sample)
    }

    private static func makeSampleBuffer(_ pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                                                     formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                                                 formatDescription: format, sampleTiming: &timing,
                                                 sampleBufferOut: &sample)
        guard let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }
}

extension PiPController: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
        isActive = true
        lastError = nil
        DebugLog.log("PiP started")
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        isActive = false
        displayWidth = nil
        onDisplayWidthChange?(nil)
        if !restoringToApp && !stoppingByApp {
            // 按 ✕ 關掉：不要在下次切換 App 時又自己跳出來
            setAutoStart(false, reason: "closed with ✕")
        }
        DebugLog.log("PiP stopped\(restoringToApp ? " (back to app)" : "")")
        restoringToApp = false
        stoppingByApp = false
    }

    func pictureInPictureController(_ c: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        restoringToApp = true
        completionHandler(true)
    }

    func pictureInPictureController(_ c: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        lastError = error.localizedDescription
        DebugLog.log("PiP failed to start: \(error.localizedDescription)")
    }
}

extension PiPController: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {}

    func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
        // 直播型內容：無限長度
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { false }

    func pictureInPictureController(_ c: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        // ⚠️ 需實機確認回報單位：寬度大於螢幕 pt 寬度時視為像素並換算成 pt
        let screen = UIScreen.main
        var width = CGFloat(newRenderSize.width)
        if width > screen.bounds.width { width /= screen.scale }
        let raw = "\(newRenderSize.width)x\(newRenderSize.height)"
        DebugLog.log("PiP render size \(raw) → display width \(Int(width))pt")
        DispatchQueue.main.async {
            self.rawRenderSize = raw
            guard width > 0 else { return }
            self.displayWidth = width
            self.onDisplayWidthChange?(width)
        }
    }

    func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}

/// 把 displayLayer 放進畫面（PiP 需要 layer 位於可見的視圖階層中）。
struct PiPHostView: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.backgroundColor = .black
        view.layer.addSublayer(layer)
        view.hostedLayer = layer
        return view
    }

    func updateUIView(_ uiView: HostView, context: Context) {}

    final class HostView: UIView {
        weak var hostedLayer: CALayer?
        override func layoutSubviews() {
            super.layoutSubviews()
            hostedLayer?.frame = bounds
        }
    }
}
