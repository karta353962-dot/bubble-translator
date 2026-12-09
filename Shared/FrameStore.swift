import Foundation
import CoreGraphics

/// 動畫區格點（與擴充程式的差異比對格點相同，覆蓋整個 ROI 影像）。
struct AnimatedGrid: Codable {
    let cols: Int
    let rows: Int
    let cells: [Int]

    var isEmpty: Bool { cells.isEmpty }

    /// 正規化座標（0…1，左上原點）的點是否落在動畫區。
    func contains(_ point: CGPoint) -> Bool {
        guard !cells.isEmpty else { return false }
        let c = min(cols - 1, max(0, Int(point.x * Double(cols))))
        let r = min(rows - 1, max(0, Int(point.y * Double(rows))))
        return cellSet.contains(r * cols + c)
    }

    /// 文字框中心或過半取樣點落在動畫區「核心」即視為動畫區內的文字。
    ///
    /// 擴充程式會把動畫區向外擴張 1 格（約一行字高）以涵蓋邊緣；用來判斷畫面靜止沒問題，
    /// 但緊貼在動態貼圖下方的訊息會整行落在這圈擴張裡而被誤略過。
    /// 判斷文字時先內縮 1 格（形態學 opening），只略過真正在動的區域。
    func covers(_ box: CGRect) -> Bool {
        guard !cells.isEmpty else { return false }
        let core = coreSet
        let inCore = { (p: CGPoint) -> Bool in core.contains(self.cellIndex(p)) }
        if inCore(CGPoint(x: box.midX, y: box.midY)) { return true }
        let samples = [0.15, 0.5, 0.85].map { CGPoint(x: box.minX + box.width * $0, y: box.midY) }
        return samples.filter(inCore).count >= 2
    }

    private func cellIndex(_ p: CGPoint) -> Int {
        let c = min(cols - 1, max(0, Int(p.x * Double(cols))))
        let r = min(rows - 1, max(0, Int(p.y * Double(rows))))
        return r * cols + c
    }

    private var cellSet: Set<Int> { Set(cells) }

    /// 內縮 1 格：周圍 8 格（超出邊界的不算）都在動畫區的格子才算核心。
    private var coreSet: Set<Int> {
        let all = cellSet
        return all.filter { i in
            let r = i / cols, c = i % cols
            for dr in -1...1 {
                for dc in -1...1 {
                    let rr = r + dr, cc = c + dc
                    guard rr >= 0, rr < rows, cc >= 0, cc < cols else { continue }
                    if !all.contains(rr * cols + cc) { return false }
                }
            }
            return true
        }
    }
}

/// 擴充程式輸出的影格中繼資料。
struct FrameMeta: Codable {
    let seq: Int
    /// 擷取時間（epoch 秒），用於量測端到端延遲
    let capturedAt: Double
    /// 原始畫面大小
    let fullWidth: Int
    let fullHeight: Int
    /// ROI 在原始畫面中的位置（像素，左上原點）
    let roiY: Double
    let roiHeight: Double
    /// 影格檔名（輪替槽位）
    let fileName: String
    /// 動畫區（動態貼圖等）；舊版擴充程式沒有此欄位
    var animated: AnimatedGrid?
    /// 是否為「最長等待保底」強制輸出的影格
    var forced: Bool?
    /// 與上一張輸出影格的畫面差異（0–1）；舊版擴充程式沒有此欄位
    var change: Double?
}

/// 透過 App Group 共用容器交換影格。
/// 影像寫入輪替槽位，最後才寫 latest.json，避免讀到寫一半的檔案。
enum FrameStore {
    private static let slotCount = 4

    static var directory: URL? {
        AppGroup.containerURL?.appendingPathComponent("frames", isDirectory: true)
    }

    static func write(jpeg: Data, seq: Int, capturedAt: Double, fullWidth: Int, fullHeight: Int,
                      roiY: Double, roiHeight: Double, animated: AnimatedGrid?, forced: Bool,
                      change: Double? = nil) throws {
        guard let dir = directory else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "frame-\(seq % slotCount).jpg"
        try jpeg.write(to: dir.appendingPathComponent(name), options: .atomic)
        let meta = FrameMeta(seq: seq, capturedAt: capturedAt, fullWidth: fullWidth, fullHeight: fullHeight,
                             roiY: roiY, roiHeight: roiHeight, fileName: name,
                             animated: animated, forced: forced, change: change)
        try JSONEncoder().encode(meta).write(to: dir.appendingPathComponent("latest.json"), options: .atomic)
    }

    /// 最新一張擷取影格的檔案位置（測試頁匯出用，驗證 V4）。
    static func latestImageURL() -> URL? {
        guard let dir = directory,
              let metaData = try? Data(contentsOf: dir.appendingPathComponent("latest.json")),
              let meta = try? JSONDecoder().decode(FrameMeta.self, from: metaData) else { return nil }
        let url = dir.appendingPathComponent(meta.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func readLatest() -> (FrameMeta, Data)? {
        guard let dir = directory,
              let metaData = try? Data(contentsOf: dir.appendingPathComponent("latest.json")),
              let meta = try? JSONDecoder().decode(FrameMeta.self, from: metaData),
              let jpeg = try? Data(contentsOf: dir.appendingPathComponent(meta.fileName))
        else { return nil }
        return (meta, jpeg)
    }
}
