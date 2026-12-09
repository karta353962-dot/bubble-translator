import CoreMedia
import CoreImage
import ImageIO
import ReplayKit

/// 節流 → 差異比對（排除動畫區）→ 穩定判定（含最長等待保底）→ 輸出 ROI 影格到 App Group。
final class FrameProcessor {
    static let gridCols = 24
    static let gridRows = 48

    private let stats: ExtensionStatsBox
    private let differ = FrameDiffer(cols: FrameProcessor.gridCols, rows: FrameProcessor.gridRows)
    private var animation = AnimationTracker(cols: FrameProcessor.gridCols, rows: FrameProcessor.gridRows)
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    private var config = CaptureConfig.load()
    private var lastConfigLoad: TimeInterval = 0
    private var lastSample: TimeInterval = 0
    private var previousSignature: [Float]?
    private var lastEmittedSignature: [Float]?
    private var stableCount = 0
    /// 畫面開始持續變動的時間（靜止時為 nil）
    private var unstableSince: TimeInterval?
    private var lastForcedEmit: TimeInterval = 0
    private var lastAnimatedCount = 0
    private var seq = AppGroup.defaults.integer(forKey: SharedKey.frameSeq)
    private var loggedFormat = false

    init(stats: ExtensionStatsBox) {
        self.stats = stats
    }

    func handle(_ sampleBuffer: CMSampleBuffer) {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastConfigLoad > 2 {
            let newConfig = CaptureConfig.load()
            if newConfig != config {
                // 參數改變（例如 ROI）後重新建立基準
                lastEmittedSignature = nil
                previousSignature = nil
                animation.reset()
                DebugLog.log("config reloaded \(newConfig)")
            }
            config = newConfig
            lastConfigLoad = now
        }
        guard now - lastSample >= Double(config.sampleIntervalMs) / 1000 else { return }
        lastSample = now

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        stats.update { $0.framesSampled += 1 }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        if !loggedFormat {
            loggedFormat = true
            let format = FrameDiffer.formatName(CVPixelBufferGetPixelFormatType(pixelBuffer))
            let orientation = (CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString,
                                               attachmentModeOut: nil) as? NSNumber)?.intValue ?? -1
            stats.update {
                $0.pixelFormat = format
                $0.frameSize = "\(width)x\(height)"
                $0.orientation = orientation
            }
            DebugLog.log("first frame \(width)x\(height) format=\(format) orientation=\(orientation)")
        }

        let roi = config.roiRect(width: width, height: height)
        guard let signature = differ.signature(pixelBuffer, roi: roi) else { return }
        let previous = previousSignature
        previousSignature = signature

        // 0) 學習動畫區
        if let previous { animation.update(previous: previous, current: signature) }
        noteAnimationChange()
        let mask = animation.mask

        // 1) 畫面仍在變動（排除動畫區後）→ 等待穩定
        let motion = previous.map { FrameDiffer.distance($0, signature, excluding: mask) } ?? 1
        if motion > config.motionThreshold {
            stableCount = 0
            if unstableSince == nil { unstableSince = now }
            forceEmitIfWaitedTooLong(pixelBuffer, signature: signature, mask: mask, roi: roi,
                                     width: width, height: height, now: now)
            return
        }
        unstableSince = nil
        stableCount += 1
        guard stableCount >= config.stableFrames else { return }

        // 2) 穩定後與上次輸出比較，有效變化才輸出
        let change = lastEmittedSignature.map { FrameDiffer.distance($0, signature, excluding: mask) } ?? 1
        let cells = lastEmittedSignature.map { FrameDiffer.changedCells($0, signature, excluding: mask) } ?? 0
        guard change > config.changeThreshold || cells >= Self.localChangeCells else {
            reemitIfAnimatedRegionMoved(pixelBuffer, signature: signature, mask: mask, roi: roi,
                                        width: width, height: height, now: now)
            return
        }

        if emit(pixelBuffer, roi: roi, width: width, height: height, forced: false, change: Double(change)) {
            lastEmittedSignature = signature
            noteEmit(mask: mask, now: now)
            DebugLog.log(String(format: "emit seq=%d change=%.4f cells=%d animatedCells=%d",
                                seq, change, cells, animation.animatedCount))
        }
    }

    /// 局部變化：明顯變動的格點數達到此值也算有效變化（一個短氣泡約 10–20 格）
    private static let localChangeCells = 8

    private var maskAtEmit: [Bool] = []
    private var lastEmitAt: TimeInterval = 0
    private var reemitted = true

    private func noteEmit(mask: [Bool], now: TimeInterval) {
        maskAtEmit = mask
        lastEmitAt = now
        reemitted = false
    }

    /// 動畫區是用最近幾次取樣學出來的，畫面剛捲動時會短暫停在貼圖「原本」的位置，
    /// 剛好蓋住捲上來的新訊息，App 就把那行當貼圖略過。畫面靜止後動畫區跟上新位置，
    /// 但畫面沒有新變化就不會再輸出。所以輸出後若動畫區明顯移動，補輸出一次（每次輸出最多一次）。
    private func reemitIfAnimatedRegionMoved(_ pixelBuffer: CVPixelBuffer, signature: [Float], mask: [Bool],
                                             roi: CGRect, width: Int, height: Int, now: TimeInterval) {
        guard !reemitted, now - lastEmitAt >= 1, maskAtEmit.count == mask.count else { return }
        let moved = zip(maskAtEmit, mask).filter { $0 && !$1 }.count
        guard moved >= 4 else { return }
        reemitted = true
        if emit(pixelBuffer, roi: roi, width: width, height: height, forced: false) {
            lastEmittedSignature = signature
            maskAtEmit = mask
            DebugLog.log(String(format: "re-emit seq=%d (animated region moved, %d cells freed) animatedCells=%d",
                                seq, moved, animation.animatedCount))
        }
    }

    /// 保底：畫面持續變動超過 maxUnstableMs（動畫區沒學到、影片佔滿畫面等），
    /// 仍每隔 maxUnstableMs 輸出一張，確保新訊息不會一直等不到辨識。
    /// OCR 在裝置端執行，不會產生 API 請求；去重會擋掉沒有新內容的影格。
    private func forceEmitIfWaitedTooLong(_ pixelBuffer: CVPixelBuffer, signature: [Float], mask: [Bool],
                                          roi: CGRect, width: Int, height: Int, now: TimeInterval) {
        let limit = Double(config.maxUnstableMs) / 1000
        guard let since = unstableSince, now - since >= limit, now - lastForcedEmit >= limit else { return }
        let change = lastEmittedSignature.map { FrameDiffer.distance($0, signature, excluding: mask) } ?? 1
        guard change > config.changeThreshold else { return }
        lastForcedEmit = now
        if emit(pixelBuffer, roi: roi, width: width, height: height, forced: true, change: Double(change)) {
            lastEmittedSignature = signature
            noteEmit(mask: mask, now: now)
            stats.update { $0.forcedEmits += 1 }
            DebugLog.log(String(format: "forced emit seq=%d (unstable %.1fs) change=%.4f animatedCells=%d",
                                seq, now - since, change, animation.animatedCount))
        }
    }

    private func noteAnimationChange() {
        let count = animation.animatedCount
        guard count != lastAnimatedCount else { return }
        if (count == 0) != (lastAnimatedCount == 0) {
            DebugLog.log(count > 0 ? "animated region detected cells=\(count) → excluded from stability check"
                                   : "animated region cleared")
        }
        lastAnimatedCount = count
        stats.update { $0.animatedCells = count }
    }

    private func emit(_ pixelBuffer: CVPixelBuffer, roi: CGRect, width: Int, height: Int, forced: Bool,
                      change: Double? = nil) -> Bool {
        autoreleasepool {
            // CIImage 原點在左下，需要轉換 ROI
            let ciRect = CGRect(x: roi.minX, y: CGFloat(height) - roi.maxY, width: roi.width, height: roi.height)
            var image = CIImage(cvPixelBuffer: pixelBuffer)
                .cropped(to: ciRect)
                .transformed(by: CGAffineTransform(translationX: -ciRect.minX, y: -ciRect.minY))
            let scale = min(1, config.maxOutputWidth / Double(roi.width))
            if scale < 1 {
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
            let options = [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): config.jpegQuality]
            guard let jpeg = ciContext.jpegRepresentation(of: image, colorSpace: colorSpace, options: options) else {
                DebugLog.log("jpeg encode failed")
                return false
            }
            seq += 1
            let capturedAt = Date().timeIntervalSince1970
            let animated = AnimatedGrid(cols: Self.gridCols, rows: Self.gridRows, cells: animation.animatedIndices)
            do {
                try FrameStore.write(jpeg: jpeg, seq: seq, capturedAt: capturedAt,
                                     fullWidth: width, fullHeight: height,
                                     roiY: Double(roi.minY), roiHeight: Double(roi.height),
                                     animated: animated, forced: forced, change: change)
            } catch {
                DebugLog.log("frame write failed: \(error.localizedDescription)")
                return false
            }
            AppGroup.defaults.set(seq, forKey: SharedKey.frameSeq)
            stats.update {
                $0.framesEmitted += 1
                $0.lastEmitAt = capturedAt
            }
            DarwinCenter.shared.post(.frameReady)
            return true
        }
    }
}
