import Foundation

/// 第一階段預設引擎：不呼叫任何網路服務，用來驗證完整流程。
/// 輸出刻意不含韓文，避免 PiP 中的文字被 OCR 誤當成新訊息。
/// 模擬聊天室（tools/mock-chat）的固定句子會顯示對應中文，方便在手機上直接對照有沒有翻到；
/// 其他句子只顯示編號與字數。
final class MockProvider: TranslationProvider {
    let id: ProviderID = .mock
    let costClass: CostClass = .free

    /// 測試頁「模擬網路中斷」開關
    var simulateFailure: () -> Bool = { false }
    var latency: TimeInterval = 0.3
    private var counter = 0

    func translate(_ request: TranslationRequest) async throws -> [TranslatedSegment] {
        try await Task.sleep(nanoseconds: UInt64(latency * 1_000_000_000))
        if simulateFailure() {
            throw TranslationError.network("模擬網路中斷")
        }
        return request.segments.map { segment in
            counter += 1
            let body: String
            if let known = Self.lookup(segment.text) {
                body = known
            } else {
                let length = segment.text.filter { !$0.isWhitespace }.count
                body = "（未知句子，原文 \(length) 字）"
            }
            return TranslatedSegment(id: segment.id, source: segment.text,
                                     translated: "#\(counter) \(body)")
        }
    }

    /// 容許 OCR 讀錯少數字、漏掉表情符號，或長訊息只讀到前半
    static func lookup(_ text: String) -> String? {
        let key = MessageDeduplicator.normalize(text)
        guard key.count >= 2 else { return nil }
        var best: (String, Double)?
        for (korean, chinese) in phrasebook {
            let k = MessageDeduplicator.normalize(korean)
            if k == key { return chinese }
            if key.count >= 12, k.hasPrefix(key) { return chinese + "（只讀到前半）" }
            let d = Double(MessageDeduplicator.levenshtein(k, key)) / Double(max(k.count, key.count))
            if d <= 0.25, d < (best?.1 ?? 1) { best = (chinese, d) }
        }
        return best?.0
    }

    /// 與 tools/mock-chat/index.html 的句庫一致
    static let phrasebook: [(String, String)] = [
        ("다들 저녁 먹었어?", "大家吃晚餐了嗎？"), ("오늘 날씨 진짜 좋다", "今天天氣真好"),
        ("연습 끝났어요 ㅎㅎ", "練習結束了呵呵"), ("보고 싶었어요", "好想你們"),
        ("지금 뭐 해요?", "現在在做什麼？"), ("졸려요 ㅠㅠ", "好睏 TT"),
        ("오늘도 고마워요", "今天也謝謝你們"), ("커피 마시는 중", "正在喝咖啡"),
        ("내일 비 온대요 우산 챙겨요", "聽說明天會下雨，記得帶傘"), ("방금 일어났어요", "剛起床"),
        ("노래 듣고 있어요", "正在聽歌"), ("배고프다", "肚子好餓"),
        ("다들 잘 자요", "大家晚安"), ("오늘 하루 어땠어요?", "今天過得怎麼樣？"),
        ("새 옷 샀어요", "買了新衣服"), ("산책 다녀왔어요", "散步回來了"),
        ("생각보다 춥네요", "比想像中冷耶"), ("물 많이 마셔요", "要多喝水喔"),
        ("곧 만나요", "很快見面吧"), ("사진 찍었는데 마음에 안 들어 ㅋㅋ", "拍了照但不太滿意哈哈"),
        ("점심 뭐 먹지", "午餐要吃什麼呢"), ("운동 하고 왔어요", "運動回來了"),
        ("고양이 영상 보는 중", "正在看貓咪影片"), ("오늘 너무 바빴어요", "今天太忙了"),
        ("주말에 뭐 해요?", "週末要做什麼？"), ("감기 조심해요", "小心感冒"),
        ("ㅋㅋㅋㅋㅋ", "哈哈哈哈哈"), ("헐 대박", "天啊太扯了"),
        ("응원해 줘서 고마워요", "謝謝你們的支持"), ("잠깐만요!", "等一下！"),
        ("오늘 다들 뭐 했어요?", "大家今天做了什麼？"), ("저는 연습하고 왔어요 ㅎㅎ", "我去練習回來了呵呵"),
        ("오늘 연습실에서 하루 종일 있었는데 생각보다 시간이 빨리 갔어요. 다들 오늘 하루도 정말 수고 많았어요",
         "今天一整天都在練習室，時間過得比想像中快。大家今天也辛苦了"),
        ("아까 길에서 강아지를 봤는데 너무 귀여워서 한참 쳐다봤어요 ㅋㅋ 다음에 사진 찍으면 보여줄게요",
         "剛剛在路上看到小狗，太可愛了盯著看了好久哈哈，下次拍到照片給你們看"),
        ("요즘 날씨가 갑자기 추워져서 감기 걸린 사람이 많대요. 따뜻하게 입고 다니고 밥도 꼭 챙겨 먹어요!",
         "最近天氣突然變冷，聽說很多人感冒。要穿暖一點，也一定要好好吃飯！"),
        ("내일은 조금 일찍 일어나야 해서 먼저 잘게요. 오늘 이야기 많이 해 줘서 고마워요 잘 자요",
         "明天要早點起床，我先睡了。謝謝你們今天陪我聊這麼多，晚安"),
        ("오늘도 화이팅!", "今天也加油！"), ("보고 싶어요", "好想你"),
        ("밥 먹었어요!", "吃飯了！"), ("사랑해요", "我愛你"),
    ]
}
