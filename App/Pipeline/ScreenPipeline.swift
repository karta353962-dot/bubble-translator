import Foundation
import CoreGraphics
import ImageIO

struct FrameReport {
    let seq: Int
    let capturedAt: Double
    let ocrMs: Double
    let lineCount: Int
    let bubbleCount: Int
    let imageTextBlocks: Int
    let animatedLinesDropped: Int
    let overlayMasked: Bool
    let forced: Bool
    let outcome: String
}

/// 主 App 背景處理：讀取影格 → 遮蔽 PiP → Vision OCR → 聊天解析（略過動畫區、分出圖片文字）→ 去重。
/// 全部在同一個序列佇列執行；影格來得太快時只處理最新的一張。
final class ScreenPipeline {
    private let queue = DispatchQueue(label: "screen.pipeline", qos: .userInitiated)
    private let ocr = VisionOCR()
    private let dedup = MessageDeduplicator()
    private var parser = ChatParser()
    private var enabled = false
    private var lastSeq = -1

    /// 在 pipeline 佇列上呼叫
    var onReport: ((FrameReport) -> Void)?
    /// 在 pipeline 佇列上呼叫
    var onNewMessages: (([ChatMessage], FrameMeta) -> Void)?

    func setEnabled(_ on: Bool) { queue.async { self.enabled = on } }
    func setArtistSide(_ side: ChatSide) { queue.async { self.parser.artistSide = side } }
    func reset() { queue.async { self.dedup.reset() } }
    func frameReady() { queue.async { self.processLatest() } }

    private func processLatest() {
        guard enabled, let (meta, jpeg) = FrameStore.readLatest(), meta.seq != lastSeq else { return }
        lastSeq = meta.seq

        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            DebugLog.log("frame \(meta.seq) decode failed")
            return
        }

        let start = CFAbsoluteTimeGetCurrent()
        let mask = OverlayMarkerDetector.detect(in: image)
        let lines: [OCRLine]
        do {
            lines = try ocr.recognize(image)
        } catch {
            DebugLog.log("OCR error: \(error.localizedDescription)")
            return
        }
        let ocrMs = (CFAbsoluteTimeGetCurrent() - start) * 1000

        let visible = mask.map { m in lines.filter { !$0.box.intersects(m) } } ?? lines
        let hiddenByPiP = lines.count - visible.count
        let parsed = parser.parse(visible, animated: meta.animated, occluder: mask)
        if parsed.keyboardVisible {
            DebugLog.log(String(format: "frame %d ocr=%.0fms lines=%d → keyboard on screen, skipped", meta.seq, ocrMs, lines.count))
            onReport?(FrameReport(seq: meta.seq, capturedAt: meta.capturedAt, ocrMs: ocrMs, lineCount: lines.count,
                                  bubbleCount: 0, imageTextBlocks: 0, animatedLinesDropped: 0,
                                  overlayMasked: mask != nil, forced: meta.forced == true, outcome: "keyboard"))
            return
        }
        // 切換聊天室或整頁跳動的差異通常 > 0.3；新訊息推上來約 0.003–0.04
        let localChange = (meta.change ?? 1) < 0.12
        // 用完捷徑回到泡泡、鍵盤收起時，差異也會到 0.2～0.35；真的換聊天室才會整頁都變
        let pageChange = (meta.change ?? 1) >= 0.45
        let historyTail = dedup.history.suffix(4).map { String($0.text.prefix(16)) }.joined(separator: " | ")
        let outcome = dedup.ingest(parsed.bubbles, localChange: localChange, pageChange: pageChange)
        let imageBlocks = parsed.bubbles.filter { $0.kind == .imageText }.count

        let summary: String
        switch outcome {
        case .empty: summary = "empty"
        case .baseline(let n): summary = "baseline(\(n))"
        case .unchanged: summary = "unchanged"
        case .scrolled: summary = "scrolled"
        case .reset(let n): summary = "reset(\(n))"
        case .appended(let m): summary = "new(\(m.count))"
        }
        DebugLog.log(String(format: "frame %d%@ ocr=%.0fms lines=%d header=%d bubbles=%d nearPiP=%d underPiP=%d bottomEdge=%d/%d imageText=%d animatedDropped=%d mask=%@ → %@",
                            meta.seq, meta.forced == true ? "(forced)" : "", ocrMs, lines.count, parsed.headerLinesDropped,
                            parsed.bubbles.count, parsed.occludedBubbles, hiddenByPiP,
                            parsed.bottomEdgeKept, parsed.bottomEdgeDropped,
                            imageBlocks, parsed.animatedLinesDropped, mask == nil ? "no" : "yes", summary))
        switch outcome {
        case .scrolled, .reset:
            // 方便從日誌判斷是真的捲動，還是對齊失敗
            let screenTail = parsed.bubbles.suffix(4).map { String($0.text.prefix(16)) }.joined(separator: " | ")
            DebugLog.log("  screen…: \(screenTail)")
            DebugLog.log("  history…: \(historyTail)")
        default: break
        }

        onReport?(FrameReport(seq: meta.seq, capturedAt: meta.capturedAt, ocrMs: ocrMs, lineCount: lines.count,
                              bubbleCount: parsed.bubbles.count, imageTextBlocks: imageBlocks,
                              animatedLinesDropped: parsed.animatedLinesDropped, overlayMasked: mask != nil,
                              forced: meta.forced == true, outcome: summary))

        if case .appended(let messages) = outcome {
            for m in messages { DebugLog.log("  + [\(m.speaker.rawValue)/\(m.kind.rawValue)] \(m.text)") }
            onNewMessages?(messages, meta)
        }
    }
}
