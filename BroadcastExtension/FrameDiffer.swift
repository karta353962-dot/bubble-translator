import CoreVideo
import CoreGraphics

/// 把 ROI 降採樣成 cols×rows 的亮度格點，用來做便宜的畫面差異比對。
/// 支援 ReplayKit 常見的 NV12（420YpCbCr8BiPlanar）與 BGRA。
struct FrameDiffer {
    let cols: Int
    let rows: Int

    func signature(_ pixelBuffer: CVPixelBuffer, roi: CGRect) -> [Float]? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let isBiPlanar = format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let isBGRA = format == kCVPixelFormatType_32BGRA
        guard isBiPlanar || isBGRA else { return nil }

        let base: UnsafeMutableRawPointer?
        let bytesPerRow: Int
        let width: Int
        let height: Int
        if isBiPlanar {
            base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)
            bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
            height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        } else {
            base = CVPixelBufferGetBaseAddress(pixelBuffer)
            bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            width = CVPixelBufferGetWidth(pixelBuffer)
            height = CVPixelBufferGetHeight(pixelBuffer)
        }
        guard let base else { return nil }
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let x0 = max(0, Int(roi.minX)), x1 = min(width, Int(roi.maxX))
        let y0 = max(0, Int(roi.minY)), y1 = min(height, Int(roi.maxY))
        guard x1 > x0, y1 > y0 else { return nil }

        let cellW = Double(x1 - x0) / Double(cols)
        let cellH = Double(y1 - y0) / Double(rows)
        let step = max(1, Int(min(cellW, cellH) / 6))   // 每格約取 6×6 個樣本

        var result = [Float](repeating: 0, count: cols * rows)
        for r in 0..<rows {
            let cy0 = y0 + Int(Double(r) * cellH)
            let cy1 = min(y1, y0 + Int(Double(r + 1) * cellH))
            for c in 0..<cols {
                let cx0 = x0 + Int(Double(c) * cellW)
                let cx1 = min(x1, x0 + Int(Double(c + 1) * cellW))
                var sum = 0, n = 0
                var y = cy0
                while y < cy1 {
                    let row = ptr + y * bytesPerRow
                    var x = cx0
                    while x < cx1 {
                        if isBiPlanar {
                            sum += Int(row[x])
                        } else {
                            let p = row + x * 4   // B G R A
                            sum += (Int(p[0]) + 2 * Int(p[1]) + Int(p[2])) >> 2
                        }
                        n += 1
                        x += step
                    }
                    y += step
                }
                result[r * cols + c] = n > 0 ? Float(sum) / Float(n) / 255 : 0
            }
        }
        return result
    }

    /// 平均絕對差（0…1）。`excluding` 為 true 的格點（動畫區）不計入。
    static func distance(_ a: [Float], _ b: [Float], excluding mask: [Bool]? = nil) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        var total: Float = 0
        var n = 0
        for i in a.indices {
            if let mask, i < mask.count, mask[i] { continue }
            total += abs(a[i] - b[i])
            n += 1
        }
        return n > 0 ? Double(total / Float(n)) : 0
    }

    /// 亮度差超過 `cellDelta` 的格點數（排除動畫區）。
    /// 平均差會被大片沒變的區域稀釋：聊天室還沒滿、沒有捲動時，只多一個白色短氣泡，
    /// 平均差常低於變化門檻；用「有幾格明顯變了」補抓這種局部變化。
    static func changedCells(_ a: [Float], _ b: [Float], excluding mask: [Bool]? = nil,
                             cellDelta: Float = 0.05) -> Int {
        guard a.count == b.count else { return 0 }
        var n = 0
        for i in a.indices where abs(a[i] - b[i]) > cellDelta {
            if let mask, i < mask.count, mask[i] { continue }
            n += 1
        }
        return n
    }

    static func formatName(_ format: OSType) -> String {
        switch format {
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: return "420f"
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: return "420v"
        case kCVPixelFormatType_32BGRA: return "BGRA"
        default: return String(format: "0x%08X", format)
        }
    }
}
