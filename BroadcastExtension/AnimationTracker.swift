import Foundation

/// 偵測「持續在動」的區域（動態貼圖、GIF、播放中的影片、會動的頭像）。
///
/// 做法：記錄每個格點最近 `window` 次取樣是否有變化。
/// 若某格在其中 ≥ `minHits` 次都在動，就標記為動畫區，並向外擴張 1 格涵蓋邊緣。
/// 判斷畫面是否靜止、是否有有效變化時都排除動畫區，
/// 否則只要動態貼圖留在畫面上，就永遠等不到「靜止」，新訊息也不會被辨識。
///
/// 全畫面大範圍變動（捲動、鍵盤開合）的取樣不納入學習，避免整個畫面被誤標為動畫區。
struct AnimationTracker {
    let cols: Int
    let rows: Int
    var window = 6
    var minHits = 4
    /// 單一格點亮度差超過此值視為「有動」
    var cellThreshold: Float = 0.03
    /// 超過此比例的格點同時在動 → 視為捲動等全畫面變化，不學習
    var globalMotionLimit = 0.4

    private var history: [[Bool]] = []
    private(set) var mask: [Bool]

    init(cols: Int, rows: Int) {
        self.cols = cols
        self.rows = rows
        mask = Array(repeating: false, count: cols * rows)
    }

    var animatedCount: Int { mask.reduce(0) { $0 + ($1 ? 1 : 0) } }
    var animatedIndices: [Int] { mask.indices.filter { mask[$0] } }

    mutating func reset() {
        history.removeAll()
        mask = Array(repeating: false, count: cols * rows)
    }

    mutating func update(previous: [Float], current: [Float]) {
        let count = cols * rows
        guard previous.count == count, current.count == count else { return }

        var moving = [Bool](repeating: false, count: count)
        var movingCount = 0
        for i in 0..<count where abs(previous[i] - current[i]) > cellThreshold {
            moving[i] = true
            movingCount += 1
        }
        if Double(movingCount) / Double(count) > globalMotionLimit { return }

        history.append(moving)
        if history.count > window { history.removeFirst(history.count - window) }

        var hits = [Int](repeating: 0, count: count)
        for sample in history {
            for i in 0..<count where sample[i] { hits[i] += 1 }
        }
        let core = hits.map { $0 >= minHits }

        var dilated = core
        for r in 0..<rows {
            for c in 0..<cols where core[r * cols + c] {
                for dr in -1...1 {
                    for dc in -1...1 {
                        let rr = r + dr, cc = c + dc
                        if rr >= 0, rr < rows, cc >= 0, cc < cols { dilated[rr * cols + cc] = true }
                    }
                }
            }
        }
        mask = dilated
    }
}
