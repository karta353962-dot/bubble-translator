import UIKit
import CoreVideo

/// 把 OverlayState 畫成 PiP 影格（BGRA CVPixelBuffer）。
///
/// 尺寸策略：
/// - 影格長寬比由 OverlayShape 決定，PiP 視窗形狀會跟著改變；視窗大小由使用者用系統手勢縮放。
/// - PiP 會把影格等比縮放到視窗大小，所以字級以「螢幕上實際看到的 pt」為目標，
///   依實際顯示寬度換算成影格像素。視窗縮小 → 影格內字變大、可放的則數自動減少；
///   視窗放大 → 字恢復、顯示更多則（上限為 maxEntries）。
///
/// 泡泡模式時四邊中央的洋紅色短標記是給 OverlayMarkerDetector 辨認 PiP 自身用的，請勿移除。
final class OverlayRenderer {
    static let markerColor = UIColor(red: 1, green: 0, blue: 1, alpha: 1)

    /// 螢幕上的目標字級（pt），再乘上 FontScale
    private static let translationPt: CGFloat = 15
    private static let sourcePt: CGFloat = 11
    private static let statusPt: CGFloat = 10
    private static let borderPt: CGFloat = 3

    private struct Metrics {
        let pxPerPt: CGFloat
        let border: CGFloat
        let padX: CGFloat
        let padY: CGFloat
        let gap: CGFloat
        let status: UIFont
        let translation: UIFont
        let translationOld: UIFont
        let source: UIFont
        let hint: UIFont
    }

    func render(_ state: OverlayState) -> CVPixelBuffer? {
        let size = state.shape.frameSize(heightScale: state.heightScale)
        let w = Int(size.width), h = Int(size.height)
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA,
                                  attrs as CFDictionary, &buffer) == kCVReturnSuccess,
              let pixelBuffer = buffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer), width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }

        // 翻轉成 UIKit 座標（左上原點）
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx)
        draw(state, in: CGRect(origin: .zero, size: size), metrics: metrics(for: state, frameWidth: size.width))
        UIGraphicsPopContext()
        return pixelBuffer
    }

    private func metrics(for state: OverlayState, frameWidth: CGFloat) -> Metrics {
        let displayWidth = max(80, state.displayWidth ?? state.shape.assumedDisplayWidth)
        // 每 1pt 螢幕距離對應的影格像素；限制範圍避免極端尺寸時字過大或過小
        let k = min(8, max(1.5, frameWidth / displayWidth))
        let s = state.fontScale.multiplier
        return Metrics(
            pxPerPt: k,
            border: max(8, Self.borderPt * k),
            padX: 8 * k,
            padY: 6 * k,
            gap: 5 * k,
            status: .systemFont(ofSize: Self.statusPt * s * k, weight: .semibold),
            translation: .systemFont(ofSize: Self.translationPt * s * k, weight: .medium),
            translationOld: .systemFont(ofSize: Self.translationPt * s * k, weight: .regular),
            source: .systemFont(ofSize: Self.sourcePt * s * k),
            hint: .systemFont(ofSize: 12 * s * k))
    }

    private func draw(_ state: OverlayState, in rect: CGRect, metrics m: Metrics) {
        UIColor(white: 0.07, alpha: 1).setFill()
        UIRectFill(rect)

        let b = m.border
        if !state.isLive {
            // 只在四邊中央畫短短的洋紅標記：偵測器取所有洋紅像素的外框，四段就能定出 PiP 範圍。
            // （直播模式不做畫面辨識，不需要標記）
            Self.markerColor.setFill()
            let len = min(rect.width, rect.height) * 0.18
            UIRectFill(CGRect(x: rect.midX - len / 2, y: 0, width: len, height: b))
            UIRectFill(CGRect(x: rect.midX - len / 2, y: rect.height - b, width: len, height: b))
            UIRectFill(CGRect(x: 0, y: rect.midY - len / 2, width: b, height: len))
            UIRectFill(CGRect(x: rect.width - b, y: rect.midY - len / 2, width: b, height: len))
        }

        let inner = rect.insetBy(dx: b + m.padX, dy: b + m.padY)

        NSAttributedString(string: state.status.label(live: state.isLive),
                           attributes: [.font: m.status, .foregroundColor: state.status.color])
            .draw(with: CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: m.status.lineHeight + 2),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        let top = inner.minY + m.status.lineHeight + m.gap

        if state.entries.isEmpty {
            NSAttributedString(string: state.isLive
                               ? "播放韓文影片或直播，說話內容會自動翻成字幕"
                               : "切換到 Bubble 聊天室，藝人傳來新訊息時會自動翻譯",
                               attributes: [.font: m.hint, .foregroundColor: UIColor(white: 0.55, alpha: 1)])
                .draw(with: CGRect(x: inner.minX, y: top + m.gap, width: inner.width, height: inner.maxY - top),
                      options: [.usesLineFragmentOrigin], context: nil)
            return
        }

        // 最亮的是「最新一則正式字幕」；正在聽的初稿另外用藍灰色
        let newestFinal = state.entries.last(where: { !$0.isDraft })?.id
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine]
        let visible = Array(state.entries.suffix(state.maxEntries).reversed())
        func text(_ index: Int, _ entry: OverlayEntry) -> (NSAttributedString, CGFloat) {
            let t = attributedText(entry, mode: state.displayMode,
                                   isNewest: entry.id == newestFinal || (newestFinal == nil && index == 0),
                                   live: state.isLive, metrics: m)
            let h = ceil(t.boundingRect(with: CGSize(width: inner.width, height: .greatestFiniteMagnitude),
                                        options: options, context: nil).height)
            return (t, h)
        }
        let line = max(1, m.pxPerPt * 0.5)

        if state.isLive {
            // 直播字幕：由上往下排，最新一則在最上方（視線停在影片附近）
            var y = top
            for (index, entry) in visible.enumerated() {
                let (t, h) = text(index, entry)
                if y + h > inner.maxY {
                    guard index == 0 else { break }   // 較舊的放不下就不顯示
                }
                t.draw(with: CGRect(x: inner.minX, y: y, width: inner.width, height: min(h, inner.maxY - y)),
                       options: options, context: nil)
                y += h + m.gap * 1.6
                if inner.maxY - y > m.translation.lineHeight {
                    UIColor(white: 1, alpha: 0.12).setFill()
                    UIRectFill(CGRect(x: inner.minX, y: y - m.gap * 0.8, width: inner.width, height: line))
                } else {
                    break
                }
            }
            return
        }

        // 聊天室：由下往上排，最新一則在最下方；放不下的舊訊息自動不顯示
        var bottom = inner.maxY
        for (index, entry) in visible.enumerated() {
            let (t, height) = text(index, entry)
            var y = bottom - height
            if y < top {
                guard index == 0 else { break }   // 較舊的放不下就不顯示
                y = top                           // 最新一則太長：從頂端開始畫，末尾截斷
            }
            t.draw(with: CGRect(x: inner.minX, y: y, width: inner.width, height: bottom - y),
                   options: options, context: nil)
            bottom = y - m.gap * 1.6
            if bottom - top > m.translation.lineHeight {
                UIColor(white: 1, alpha: 0.12).setFill()
                UIRectFill(CGRect(x: inner.minX, y: bottom + m.gap * 0.8, width: inner.width, height: line))
            } else {
                break
            }
        }
    }

    private func attributedText(_ entry: OverlayEntry, mode: DisplayMode, isNewest: Bool, live: Bool,
                                metrics m: Metrics) -> NSAttributedString {
        let alpha: CGFloat = entry.isDraft ? 0.9 : (isNewest ? 1 : 0.6)
        let result = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = m.pxPerPt
        if mode == .bilingual {
            result.append(NSAttributedString(string: entry.source + "\n", attributes: [
                .font: m.source,
                .foregroundColor: UIColor(white: 0.62, alpha: alpha),
                .paragraphStyle: paragraph,
            ]))
        }
        result.append(NSAttributedString(string: entry.translated, attributes: [
            // 直播字幕：每行字型一樣，只用顏色深淺區分新舊／藍字白字，避免藍轉白或換最新一行時字寬改變、換行跳動
            .font: live ? m.translation : (isNewest && !entry.isDraft ? m.translation : m.translationOld),
            .foregroundColor: entry.isDraft ? UIColor(red: 0.6, green: 0.75, blue: 0.95, alpha: alpha) : UIColor(white: 1, alpha: alpha),
            .paragraphStyle: paragraph,
        ]))
        return result
    }
}
