import CoreGraphics

/// PiP 懸浮視窗本身也會出現在螢幕擷取畫面中。
/// PiP 影格四周畫有洋紅色邊框（OverlayRenderer.markerColor），
/// 這裡在擷取影像中找出該邊框的範圍，OCR 結果落在範圍內的一律丟棄。
enum OverlayMarkerDetector {
    /// 回傳正規化（0…1，左上原點）的 PiP 區域。
    static func detect(in image: CGImage) -> CGRect? {
        // 縮到寬 360 再掃描，邊框在縮圖中仍保有數個像素
        let targetWidth = 360
        let scale = Double(targetWidth) / Double(image.width)
        let w = targetWidth
        let h = max(1, Int(Double(image.height) * scale))
        let bytesPerRow = w * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * h)

        let drawn: Bool = pixels.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1, count = 0
        for y in 0..<h {
            let row = y * bytesPerRow
            for x in 0..<w {
                let i = row + x * 4
                let r = pixels[i], g = pixels[i + 1], b = pixels[i + 2]
                // 洋紅：R、B 高，G 低（容忍 JPEG 壓縮與縮放的色偏）
                if r > 190 && b > 190 && g < 90 {
                    count += 1
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        // CGContext 的列 0 對應影像最上方（bitmap 記憶體順序為由上而下）
        guard count >= 40, maxX > minX, maxY > minY else { return nil }
        let rect = CGRect(x: Double(minX) / Double(w), y: Double(minY) / Double(h),
                          width: Double(maxX - minX + 1) / Double(w), height: Double(maxY - minY + 1) / Double(h))
        // 太小的區域視為雜訊（PiP 最小也約占寬度 1/3）
        guard rect.width > 0.15, rect.height > 0.04 else { return nil }
        return rect.insetBy(dx: -0.01, dy: -0.01)
    }
}
