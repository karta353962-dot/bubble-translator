# 追星 AI 即時翻譯助手 — 開發規格 v2（架構擴充版）

> 文件狀態：草案 v2（2026-12-09）；2026-12-10 補上第二階段實作後的調整（2.4.1 先機翻後換 AI、3.3 下緣、3.5 對齊、3.6 高度與自動啟動、6.1–6.2 編譯與安裝）
> 取代範圍：本文件整合「原 Bubble AI 即時懸浮翻譯助手規格」與兩份追加需求（架構擴充、新訊息全自動即時翻譯）。原規格中與本文件衝突處，以本文件為準。
> 標記說明：✅ 已知可行（有 Apple 公開 API 或上架 App 佐證）／⚠️ 需實機驗證／❌ 已知限制

---

## 0. 一句話定義

使用者**只需手動啟動一次**系統螢幕廣播，之後切換到 Bubble 聊天室；App 在裝置端持續監測畫面，**藝人傳來新訊息時自動辨識、去重、翻譯，並更新 PiP 懸浮視窗**。不需要逐則複製、截圖、點擊翻譯或切換 App。

本專案**不是**「點一下懸浮按鈕才翻譯」的螢幕翻譯工具。若實機驗證證明全自動流程在 iOS 上不可行，必須如實標示為技術障礙，**不得以手動觸發方案替代並宣稱完成**。

---

## 1. 參考產品研究（僅公開資訊，禁止逆向工程）

### 1.1 研究結果

| 指定參考 App | 公開資料查核結果 |
|---|---|
| Ido 愛的翻譯機 | 網路搜尋未找到可確認的 App Store 頁面 |
| 浮光翻譯 | 同上 |
| Akari 即時字幕與翻譯 | 同上 |
| 透鏡翻譯 Loupe | 同上 |
| LiveCaption | 有多款同名或近似名稱 App，無法確定是哪一款 |

> 以上 App 可能是地區限定上架、已改名或已下架。**請使用者提供 App Store 連結或截圖**，再補充研究。研究範圍只限公開的商店頁面、說明文件與實際操作觀察。

改以功能相近、可查證的上架 App 作為**可行性佐證**：

| App（公開商店說明） | 公開宣稱的能力 | 對本專案的意義 |
|---|---|---|
| Capti: Transcribe Screen Audio | 把螢幕播放的音訊轉成即時字幕，用 PiP 懸浮顯示，可翻譯 | 證明「ReplayKit 內部音訊 → 語音辨識 → PiP 字幕」能通過 App Store 審核並運作 |
| Subtify | 裝置端語音辨識＋OCR 翻譯，PiP 懸浮字幕，切到背景不中斷 | 證明 PiP 可在背景持續更新；也印證裝置端辨識的路線 |
| momo 跨屏翻译官 | 懸浮窗翻譯直播與影片，雙語對照字幕，支援韓文 | 證明追星直播翻譯情境有需求 |
| Live Caption-Screen Translate | 翻譯系統音訊、麥克風及螢幕區域，支援韓文、繁體中文 | 證明螢幕與音訊兩種模式可以放在同一個 App |

**結論：** 「廣播擴充擷取 → 處理 → PiP 顯示」是 iOS 上已被驗證的商業模式。本專案的**差異與風險**在於：
1. 使用**免費 Apple 帳號**側載，且沒有 Mac。
2. 鎖定「**聊天新訊息偵測與去重**」，而不是整個畫面翻譯。

### 1.2 Apple 官方技術依據

| 能力 | API | 備註 |
|---|---|---|
| 跨 App 螢幕擷取 | ReplayKit Broadcast Upload Extension（`RPBroadcastSampleHandler`）＋`RPSystemBroadcastPickerView` | 擴充程式會收到 `.video`、`.audioApp`、`.audioMic` 三種樣本 |
| 韓文 OCR | Vision `VNRecognizeTextRequest`（`recognitionLanguages = ["ko-KR"]`，iOS 16 起支援韓文） | 完全在裝置端執行、免費 |
| 懸浮視窗 | `AVPictureInPictureController` 搭配 `AVSampleBufferDisplayLayer` 作為 ContentSource（iOS 15 起） | 把文字畫成影格，送進 PiP |
| 跨程序通訊 | App Group 共用容器＋Darwin Notification（`CFNotificationCenterGetDarwinNotifyCenter`） | 需要 App Group entitlement |
| 語音辨識 | `SFSpeechRecognizer`（`requiresOnDeviceRecognition`）；iOS 26 起另有 `SpeechAnalyzer`／`SpeechTranscriber` | 韓文裝置端支援程度需實機確認 |
| 裝置端翻譯 | Translation framework（`TranslationSession`） | iOS 18 起只能透過 SwiftUI `.translationTask` 使用；iOS 26 起可直接建立 Session。韓→繁中語言包需實機確認 |

---

## 2. 共用核心架構

### 2.1 分層

```
┌──────────────────────── 輸入層 (Capture) ────────────────────────┐
│ ScreenCaptureSource      AudioCaptureSource      ManualInputSource │
│ (ReplayKit .video)       (ReplayKit .audioApp)   (使用者輸入中文)    │
└──────────┬───────────────────────┬──────────────────────┬────────┘
           ▼                       ▼                      │
┌──── 辨識層 (Recognition) ────┐ ┌── SpeechRecognizer ──┐ │
│ FrameDiffer → StabilityGate │ │ AppleSpeech (優先)    │ │
│ → VisionOCR → ChatParser    │ │ (預留其他引擎)        │ │
│ → MessageDeduplicator       │ └──────────┬───────────┘ │
└──────────┬──────────────────┘            │             │
           ▼                               ▼             ▼
┌──────────────────────── 共用核心 (TranslatorCore) ──────────────────┐
│ ContextManager   PromptBuilder   ArtistGlossary   QuotaGuard        │
│ TranslationRouter → [Mock | AppleTranslation | OpenAICompatible |   │
│                      Gemini | Ollama | Custom]                      │
│ ProviderSettings (Keychain)                                         │
└──────────┬──────────────────────────────────────────────────────────┘
           ▼
┌──────────────────────── 輸出層 (Presentation) ─────────────────────┐
│ PiPOverlayRenderer（文字→影格）   InAppView（回覆翻譯、設定）        │
└────────────────────────────────────────────────────────────────────┘
```

### 2.2 三種模式共用的元件

| 模式 | 輸入 | 辨識 | 共用核心 | 輸出 | 階段 |
|---|---|---|---|---|---|
| Screen Translation（含 Bubble 自動翻譯） | ReplayKit 影像 | Vision OCR＋聊天解析 | ✔ | PiP | **第一階段** |
| Live Translation | ReplayKit App 音訊 | Apple Speech | ✔ | PiP 字幕 | 只預留介面 |
| Reply Translation（中→韓） | 使用者輸入 | 無 | ✔（反向提示詞） | App 內＋複製 | 只預留介面 |

共用：翻譯引擎、提示詞範本、藝人專屬詞庫、上下文管理、API 設定、免費額度管理。

### 2.3 核心介面（Swift，第一階段就要定義）

```swift
enum TranslationMode { case screen, live, reply }

struct SourceSegment {            // 一則待翻譯單位
    let id: UUID
    let text: String              // 韓文（reply 模式為中文）
    let speaker: Speaker          // .artist / .user / .unknown
    let observedAt: Date
    let mode: TranslationMode
}

struct TranslationRequest {
    let segments: [SourceSegment] // 支援批次（藝人連續短訊息）
    let context: [SourceSegment]  // 有限的歷史上下文，不重新翻譯
    let sourceLang: String        // "ko"
    let targetLang: String        // "zh-Hant"
    let artistProfileID: String?
}

protocol TranslationProvider {
    var id: String { get }
    var costClass: CostClass { get }   // .free / .freeTierLimited / .paid
    func translate(_ req: TranslationRequest) async throws -> [TranslatedSegment]
}

protocol CaptureSource { func start() throws; func stop() }      // 影像/音訊
protocol SpeechRecognizerEngine {                                  // 只預留
    func feed(_ buffer: CMSampleBuffer)
    var onFinalText: ((String, Date) -> Void)? { get set }
}
protocol OverlayPresenter { func show(_ state: OverlayState) }
```

### 2.4 翻譯引擎與零付費原則

| Provider | 類型 | 預設狀態 |
|---|---|---|
| `MockProvider` | 回傳固定格式假翻譯（例如 `〔模擬譯文 #3〕原文 12 字`，刻意不含韓文，以免 PiP 內容被 OCR 誤判為新訊息） | **第一階段預設，唯一啟用** |
| `AppleTranslationProvider` | 裝置端機器翻譯、免費、可離線 | **第二階段的備援引擎**（需在主 App 的 SwiftUI 環境執行） |
| `OpenAICompatibleProvider` | 一套實作就能涵蓋 OpenAI GPT、Gemini（OpenAI 相容端點）、Groq、OpenRouter、Ollama（`/v1/chat/completions`）、自訂端點 | **第二階段的主要引擎**，使用者自行填 Base URL、Key、Model |

規則：
- **不得自動產生付費請求**：`costClass == .paid` 的 Provider 必須由使用者在設定中明確選擇，並手動輸入 Key。App 不內建任何 Key。
- `QuotaGuard`：每個 Provider 設定每日請求上限與每分鐘上限（預設保守值），超過時依 2.4.1 的規則改用免費備援，或暫停並在 PiP 顯示「額度已達上限」。**絕不自動切換到付費 Provider。**
- 只有 `MessageDeduplicator` 輸出「真正的新訊息」時，才會建立 `TranslationRequest`。
- 無伺服器、無雲端資料庫。API Key 存在 Keychain；詞庫、歷史與設定存在 App Group 本機檔案。

### 2.4.1 第二階段預設翻譯策略：AI 為主、Apple 機翻備援

**為什麼 AI 為主：** 追星聊天的重點是語氣與稱呼（撒嬌、口語、網路用語、藝人暱稱、粉絲梗）。AI 可以依提示詞保留語氣、套用藝人詞庫，並把連續多則訊息當成一段話理解；Apple 機翻只能逐句翻譯，詞庫也只能在翻譯後替換字詞。

**為什麼 Apple 機翻當備援：** 免費、不需要 Key、下載語言包後可離線使用。AI 無法使用時，仍能持續提供譯文，而且不違反零付費原則。

**引擎選擇流程（每一批訊息）：**

```
使用者已設定 AI 引擎？
 ├─ 否 → Apple 機翻（若語言包不可用 → 暫停，顯示「尚未設定翻譯引擎」）
 └─ 是 → AI 額度與網路正常？
          ├─ 是 → AI 翻譯
          │        └─ 失敗（重試 3 次後仍失敗）→ 本批改用 Apple 機翻
          └─ 否（額度用完／限流／離線）→ Apple 機翻
```

**規則：**

| 項目 | 規定 |
|---|---|
| 主要引擎 | 使用者自行選擇並填入 Key 的 AI 引擎。設定頁建議優先使用有免費額度的 Gemini、Groq，或區網電腦上的 Ollama |
| 備援引擎 | 只能是 Apple 機翻（免費）。**備援絕不能是另一個付費 AI** |
| 自動改用備援的時機 | ① AI 額度用完或被限流（`QuotaGuard`、HTTP 429）② 網路中斷或逾時，重試 3 次仍失敗 ③ 尚未設定 AI 引擎 |
| 回到 AI | 限流：1 分鐘後自動再試 AI。每日額度用完：隔天才再試。網路中斷：網路恢復後的下一批訊息改回 AI。改回時不重翻已經用機翻顯示過的訊息 |
| 標示 | 用機翻產生的譯文，在 PiP 上加「［機翻］」標記；狀態列顯示「● 等待新訊息（備援：機翻）」，讓使用者知道目前品質較低 |
| 詞庫 | AI：寫進提示詞。Apple 機翻：翻譯後替換字詞（`ArtistGlossary.applyReplacements`） |
| 上下文 | 只有 AI 會使用上下文；機翻逐則翻譯 |
| 使用者控制 | 設定可選：「AI 為主＋機翻備援（預設）」「只用 AI（額度用完時暫停）」「只用機翻」 |
| 兩者都無法使用 | 例如尚未下載語言包又離線：暫停，顯示異常狀態，訊息保留在待翻譯佇列，恢復後合併成一批送出（與 3.7 的網路中斷規則相同） |

**第二階段需實機確認（⚠️）：**
- Apple Translation 是否支援韓文 → 繁體中文、語言包大小，以及背景執行時能否使用（iOS 18–25 只能透過 SwiftUI `.translationTask` 取得 Session，主 App 在背景時是否仍可呼叫需要實測；iOS 26 起可直接建立 Session）。
- Gemini、Groq 的免費額度，在藝人密集傳訊息的時段是否夠用（以實測的請求數估算）。

**實作影響（第二階段）：** `TranslationRouter` 由「單一引擎」改為「主要引擎＋備援引擎」，並回傳實際使用的引擎（供 PiP 標示）；`QuotaGuard` 超額時丟出的錯誤由 Router 處理成改用備援，而不是直接暫停。

**先機翻後換 AI（2026-12-10 實作）：** Gemini 免費方案的回應時間呈兩極（約 1 s 或 5–10 s），單純等 AI 會讓部分訊息很慢才出現。

| 項目 | 規定 |
|---|---|
| 觸發 | 策略為「AI 為主＋機翻備援」，且 AI 超過 `hedgeAfter` 秒（預設 3，設定頁可調 0–8，0 = 關閉）還沒回來 |
| 先顯示 | 立刻用 Apple 機翻顯示，標「［機翻］」 |
| AI 請求 | **繼續跑完，不取消**。AI 回來後，以訊息 id 原地替換成 AI 譯文（`onUpgrade`）。使用者要求「不能變成全部都是機翻」 |
| 機翻也失敗 | 不顯示機翻，改等 AI |
| AI 最後也失敗 | 保留機翻譯文 |
| 狀態列 | 這種情況不算「備援中」，狀態列不顯示「（備援：機翻）」 |
| 統計 | 測試頁「譯文來源」：AI 直接翻出／先機翻後換 AI／只有機翻 |

**加快回應：** 設定「要求 AI 不要先思考」開啟時，請求加上 `reasoning_effort: "none"`。若模型回 HTTP 400，自動拿掉這個欄位重送，該次執行不再加。

### 2.5 提示詞與藝人詞庫

- `PromptBuilder` 依模式選擇範本：`screen_chat_ko2zh`、`live_subtitle_ko2zh`、`reply_zh2ko`。
- 範本變數：藝人名稱與稱呼、粉絲名、詞庫（韓文 → 指定譯法，例如暱稱、梗）、語氣指示（保留撒嬌與口語語感）、上下文段落、本次需翻譯的段落（以編號區分，要求每行輸出「[編號] 譯文」，才能逐則對應）。
- 詞庫格式：JSON，`{ "artistId", "artistName", "fanName", "terms": [{ "ko", "zh", "note" }] }`（範例見 `docs/glossary.example.json`），同時給 AI 提示詞，以及 Apple 機翻的翻譯後替換使用。

---

## 3. Bubble 新訊息全自動即時翻譯（第一階段核心）

### 3.1 程序分工

| 程序 | 職責 | 理由 |
|---|---|---|
| **Broadcast Upload Extension** | 接收影格 → 降採樣差異比對 → 穩定判定 → 只在需要時輸出裁切後的聊天區影像 | 擴充程式記憶體上限約 50 MB，只做輕量工作 |
| **主 App（背景中，由 PiP 維持運作）** | Vision OCR → 聊天解析 → 去重 → 上下文 → 翻譯 → 畫成 PiP 影格 | 記憶體空間較大；Translation、網路、Keychain 都在這裡 |

> 備選方案：若實測發現主 App 在背景無法穩定執行 OCR，就把 OCR 移到擴充程式內（只裁切聊天區、縮小解析度、使用 `.fast` 模式），主 App 只負責翻譯與 PiP。兩種方案都要量測記憶體與延遲。

### 3.2 處理流程

```
影格 (每秒 ~30)
  │  ① 節流：每 300–500 ms 只取 1 格
  ▼
② 裁切 ROI：排除狀態列（上方 safe area）、輸入列＋鍵盤區（下方）、可設定的邊距
  ▼
③ 降採樣到 ~64×128 灰階，計算 dHash／區塊平均差
  │  差異 < 門檻 → 丟棄（時間、電池、網路圖示已在 ROI 外）
  ▼
④ 穩定判定：連續 N 格（約 400–600 ms）差異小於門檻才放行 → 過濾動畫與捲動中的畫面
  ▼
⑤ 輸出聊天區影像（JPEG／HEIC，品質適中）到 App Group，並送出 Darwin 通知 "frame.ready"
  ▼ ─── 主 App ───
⑥ Vision OCR（ko-KR，.accurate；同時保留每行的 boundingBox）
  ▼
⑦ ChatParser：把行合併成氣泡、判斷說話者、抽出時間戳
  ▼
⑧ MessageDeduplicator：和歷史序列對齊，只取出「真正的新訊息」
  ▼
⑨ BatchWindow：收到新訊息後等 1.2 s，期間又有新訊息就延長，最多 3 s → 合併成一批
  ▼
⑩ TranslationRouter（Mock／選定的 Provider）＋ContextManager（最近 6–10 則，只當上下文）
  ▼
⑪ PiPOverlayRenderer 更新 → 回到等待
```

### 3.3 非訊息變化的排除策略

| 干擾來源 | 對策 |
|---|---|
| 系統時間、電池、網路圖示 | ROI 排除上方狀態列 |
| 鍵盤開合 | ROI 排除下方輸入區；偵測到下半部大面積突變、但聊天區文字內容沒變時，只更新 ROI 位置，不觸發翻譯 |
| 使用者輸入文字 | 輸入框在 ROI 外；使用者送出的訊息由 ChatParser 判定為 `.user`，不翻譯（可選擇只顯示為上下文） |
| PiP 懸浮視窗本身（會出現在擷取畫面中） | 1) PiP 影格加上獨特色框，裁切前偵測並遮蔽該區域；2) OCR 結果若與自己最近輸出的韓文或中文相符，直接丟棄；3) 只接受含韓文字（Hangul）比例 ≥ 門檻的行 |
| 畫面動畫、送出中的氣泡 | 穩定判定（④） |
| 動態貼圖、GIF、播放中的影片（持續在動） | **動畫區排除**：某些格點在最近 6 次取樣中有 ≥ 4 次在動，就標記為動畫區（並向外擴 1 格），判斷靜止與變化時都不計入。捲動等全畫面變化不納入學習。**最長等待保底**：畫面持續變動超過 2 秒，仍強制輸出一張去辨識（只做裝置端 OCR，不呼叫 API）。若不處理，動態貼圖只要留在畫面上，新訊息就永遠不會被辨識 |
| 靜態貼圖、沒有文字的照片 | OCR 不會產生文字，不列入訊息序列，也不影響去重；不會發出翻譯請求 |
| 只有表情符號的訊息 | 沒有韓文字、英文字母少於 3 個 → 不翻譯 |
| 圖片或貼圖裡的文字 | 字高明顯小於一般訊息（< 0.72 倍）→ 標記為「圖片文字」，依設定處理：略過、**合併成一則翻譯（預設）**、逐行翻譯，譯文前加上「［圖片］」。**動畫區裡的文字一律略過**，因為每一格的辨識結果都可能不同，會被誤判成新訊息而重複翻譯 |
| 上下捲動讓歷史訊息重新出現 | 序列對齊去重（3.5） |
| 最新一則貼近偵測範圍下緣 | 上緣的行一律丟棄（捲出畫面的半行）。下緣的行若字高 ≥ 一般字高的 85%，代表整行可見，照常保留；字高不足才是被裁切而丟棄。日誌每格記錄 `bottomEdge=保留/丟棄`，以及被 PiP 蓋住的行數 `underPiP`。⚠️ 下方排除值需在 Bubble 上確認只蓋住輸入列 |

### 3.4 說話者判定（藝人 vs 使用者）

- Bubble 畫面中藝人訊息與使用者訊息在左右對齊、氣泡顏色上有差異（⚠️ 實機截圖確認實際版面）。
- 規則：以 boundingBox 的 `minX`／`maxX` 判斷靠左或靠右，再加上 ROI 內取樣的氣泡底色作為輔助特徵。
- 提供「校正」步驟：第一次使用時擷取一張畫面，讓使用者確認哪一側是藝人。結果存在設定中，以後不用重複。
- 無法判定時標記為 `.unknown`，**預設仍翻譯**，避免漏翻藝人訊息。

### 3.5 去重與「相同內容的不同訊息」

- 每則訊息的指紋 = 正規化文字（去除空白與標點差異、修正常見 OCR 混淆字）＋說話者＋時間戳文字（如果有）。
- 維護一條**有序歷史序列** H（只存在記憶體與 App Group，上限約 200 則）。
- 每次 OCR 得到畫面序列 S，以「最長共同子序列／錨點比對」把 S 對齊到 H：
  - S 完全落在 H 內 → 只是捲動，**不翻譯**。
  - S 的尾端超出 H 的最後一個錨點 → 超出的部分才是新訊息。
  - S 尾端出現與 H 末筆相同的文字，但對齊後**數量增加**（例如原本 1 則「사랑해」，現在底部是連續 2 則）→ 視為新訊息（支援藝人傳送相同內容的不同訊息）。
  - 無法對齊（例如切到其他聊天室）→ 重設錨點，**不翻譯畫面上已有的內容**，只把它當上下文，避免一次大量呼叫 API。
- OCR 誤差容忍：使用正規化編輯距離 ≤ 0.15 當作同一則。
- 實作採容錯的局部序列對齊（Smith–Waterman）：
  - 計分：相符 +2、大概相同 +1、不符 −2、跳過一則 −1。
  - 「結束在歷史最後一則」的分數 ≥「畫面全部用完」的分數，且至少為 1，就視為畫面在最底端。只對到 1 則也算，避免短畫面被誤判成捲動。
- 局部變化的例外：完全對不上歷史時，若擴充程式回報這張只有局部變化（變化量 < 0.12），且畫面上 ≤ 8 則，視為**全部都是新訊息**，不重設。這是大貼圖讓畫面只剩一兩則、連發訊息一次把舊訊息全擠出畫面的情況。變化量更大時（切換聊天室、整頁跳動）才重設。

### 3.6 PiP 懸浮視窗

- 實作：`AVSampleBufferDisplayLayer` 加上自行繪製的 `CVPixelBuffer`（Core Graphics／Core Text 排版）→ `CMSampleBuffer` → enqueue。內容有變動才重繪，閒置時每 1–2 秒補送一格維持 PiP。
- 主 App 需要 Background Mode：`audio`（Audio, AirPlay, and Picture in Picture）。PiP 必須在主 App 位於前景、由使用者操作啟動（先啟動 PiP，再開始廣播）。
- 顯示內容：
  - 最近 3–5 則翻譯（數量可設定），長訊息自動換行，超出時只保留最新的幾則。
  - 模式：只顯示中文／中韓對照。
  - 狀態列：`● 等待新訊息`、`◐ 翻譯中…`、`⚠ 連線異常（重試中）`、`⏸ 廣播已停止`、`⛔ 額度已達上限`；第二階段使用備援時顯示 `● 等待新訊息（備援：機翻）`，機翻的譯文前加「［機翻］」（見 2.4.1）。
- 移動與縮放：只使用 iOS 系統提供的 PiP 手勢（拖曳、兩指縮放、推到邊緣收起）。**App 無法用程式指定 PiP 視窗的大小或位置。**
- 形狀：PiP 視窗依影格長寬比決定形狀，可在設定中選擇橫式 16:9、4:3、直式 3:4（⚠️ 使用中途切換形狀時，視窗是否會跟著變形需實機確認）。
- 字級：小／中／大，以「螢幕上實際看到的大小」為準（譯文約 15pt × 倍率）。
- 高度：40–100%（每 10% 一級），只縮短影格高度、寬度不變，讓則數少時框內上方不會留太多空白。
- 位置：使用時 PiP 應放在畫面**上方**，放在下方會蓋住最新一則（緊貼 PiP 上緣的氣泡會暫緩輸出）。
- 自動啟動：只在開啟翻譯時開啟「離開 App 自動進入 PiP」。使用者按 ✕ 關閉、或關閉翻譯後就關掉，之後回到或離開 App 都不會再自己跳出。
- 自動排版：系統在使用者縮放 PiP 後會回報新的顯示尺寸（`didTransitionToRenderSize`），App 依此換算影格內字的像素大小。縮小時字不會跟著變小，而是自動減少顯示則數；放大時顯示更多則（上限為設定的 3–5 則）。⚠️ 回報尺寸的單位（pt 或像素）需實機確認，程式目前以「大於螢幕寬度即視為像素」判斷。

### 3.7 狀態與停止

- 使用者停止廣播（紅色狀態列或控制中心）→ 擴充程式 `broadcastFinished` → 發送 Darwin 通知 → 主 App 清空佇列、**取消進行中的 API 請求**，PiP 顯示 `⏸ 廣播已停止`。
- 主 App 關閉即時翻譯開關時 → 寫入 App Group 旗標，擴充程式看到後呼叫 `finishBroadcastWithError` 結束擷取。
- 網路中斷：請求失敗後以指數退避重試（最多 3 次），期間的新訊息先排隊，恢復後**合併成一批**送出，不逐則補打。

### 3.8 效能目標（以實測為準）

| 指標 | 初期目標 |
|---|---|
| 新訊息出現 → PiP 顯示翻譯（Mock） | ≤ 1.5 s |
| 新訊息出現 → PiP 顯示翻譯（雲端 AI） | 1–3 s |
| 聊天室靜止 5 分鐘的 API 請求數 | **0** |
| 擴充程式峰值記憶體 | < 40 MB（保留安全餘裕） |

---

## 4. 直播語音翻譯（第三階段，v15 已實作、待實機測試）

使用者決定（2026-12-11）：
- 平台先以 **YouTube** 為主。實測 YouTube 的 `.audioApp` 收得到（peak 0.4–1.0）。
- 「翻譯來源」**二擇一**：泡泡聊天室（畫面文字）或直播語音（App 音訊）。直播模式時擴充程式不處理畫面，避免把 YouTube 的留言、標題誤當訊息翻譯。
- 兩種辨識方式**都做、可切換**，實測後再決定預設值。
- 字幕只顯示**中文**最近 **2～3 句**（沿用「顯示」設定，可改中韓對照）。

流程：
1. 擴充程式（`LiveAudioWriter`）把 `.audioApp`（實測 44.1 kHz 雙聲道 16-bit big-endian）轉成 16 kHz 單聲道 Int16。轉檔用區間平均降頻，兼做簡易抗混疊。
2. 每 0.5 秒寫成一個片段到 App Group 的 `audio/`（`AudioChunkStore`），再發 `audioReady` 通知。主 App 沒在讀時，最多保留約 20 秒。
3. 主 App 的 `LiveAudioReceiver` 依序讀取、讀完刪除，交給目前的辨識引擎。語音辨識放在主 App，避開擴充程式 50 MB 的記憶體上限。
4. 兩種辨識引擎：
   - **iPhone 內建**（`AppleSpeechLiveEngine`）：
     - 使用 `SFSpeechRecognizer` ko-KR；裝置支援時只用本機辨識。
     - 斷句：辨識文字約 1 秒沒變化，或一句超過 15 秒／50 字，就結束這一句，並立刻開新請求接續後面的聲音。
     - 每句以 `SourceSegment(mode: .live)` 走原本的翻譯流程（AI 為主、3 秒先機翻）。
   - **Gemini 聽寫**（`GeminiAudioLiveEngine`）：
     - 在 6 秒之後找最安靜的 0.3 秒當切點；停頓夠明顯就切，否則最晚 10 秒在最安靜處切。
     - 每段編成 WAV，以 OpenAI 相容格式的 `input_audio` 送出，一次完成聽寫加翻譯。輸出格式為 `KO:`／`ZH:`，沒有人說話時回 `NONE`。
     - 幾乎無聲的段落不送出。每段至少 6 秒，所以每分鐘最多 10 次，符合預設的 AI 每分鐘上限。請求可以重疊，字幕仍依原本順序顯示。
5. 需要的權限：語音辨識（`NSSpeechRecognitionUsageDescription`），不使用麥克風。

待實機確認：
- ⚠️ 主 App 在背景時（PiP 顯示中），`SFSpeechRecognizer` 能否持續辨識。
- ⚠️ 韓文本機辨識是否支援（設定頁會顯示「韓文本機辨識」或「需連網辨識」）。
- ⚠️ 兩種方式的準確度與延遲。預估 iPhone 內建慢 2～4 秒；Gemini 聽寫慢 8～12 秒，每小時約用掉 360–600 次 AI 額度。每日上限預設 400 次，可能不夠看完一場直播。
- ⚠️ 戴耳機時是否仍收得到；其他 App（Weverse、Instagram、TikTok）是否可用，或會因 DRM 而靜音。

## 5. 回覆翻譯（中→韓，只預留）

- 主 App 內的簡單輸入框 → `reply_zh2ko` 範本＋藝人詞庫 → 輸出韓文並提供「複製」按鈕。不會自動貼到 Bubble，也不會代替使用者送出。
- 第一階段只建立 Provider 呼叫路徑與 Mock 輸出，不做正式 UI。

---

## 6. 開發與安裝流程（只有 Windows＋iPhone）

### 6.1 編譯：GitHub Actions macOS Runner

- 專案用 **XcodeGen**（`project.yml`）產生 `.xcodeproj`，這樣不需要 Mac 也能維護專案設定。
- 編譯機：GitHub 免費的 macOS 編譯機時常排不到（arm64 與 Intel 都發生過），約 15 分鐘後被取消，需要重跑或換另一種機器；目前用 `macos-15-intel`。
- Workflow：`xcodegen` → `xcodebuild archive CODE_SIGNING_ALLOWED=NO` → 打包成**未簽署的 IPA**（`Payload/*.app`，內含 `PlugIns/*.appex`）→ 上傳為 Artifact。
- 費用：**公開 repo 的 GitHub Actions 免費且不計分鐘數**；私人 repo 每月 2,000 分鐘免費額度，macOS 以 10 倍計算，約等於 200 分鐘。建議公開 repo（不放任何 Key），或控制建置次數。

### 6.2 簽署與安裝：免費 Apple ID

| 方案 | 說明 |
|---|---|
| ~~Sideloadly（Windows）~~ | ❌ 2026-12-09 實測：用免費帳號簽出的描述檔**沒有 App Group**，主 App 與擴充程式無法交換影格，**不能用** |
| **AltServer（Windows，採用）** | ✅ 直接 Sideload .ipa，會註冊加上 Team ID 的 App Group（`group.….88E26JPNK3`），程式自動採用。顯示名稱必須是英數字 |
| SideStore（尚未採用） | 第一次用電腦安裝並放好配對檔，之後搭配免費的 LocalDevVPN 在手機上直接續簽，不需要電腦；本身佔一個 App 名額 |

免費帳號的限制（❌ 已知）：
- 憑證**每 7 天到期**，需要重新簽署：用 AltServer 重新安裝同一個 App，資料與設定會保留；SideStore 可在手機上續簽。
- 同時最多 **3 個**側載 App；**App Extension 也會佔名額**。本專案是主 App＋廣播擴充程式 = 2 個；用 AltStore 的話正好 3 個，沒有空位。
- 每 7 天最多註冊 10 個 App ID，頻繁更換 Bundle ID 容易用完。
- iOS 16 以上要開啟「開發者模式」，並在「設定 → 一般 → VPN 與裝置管理」信任開發者。
- 不能使用：推播通知、iCloud、Associated Domains、Network Extension 等。**本專案第一階段用不到這些功能。**

### 6.3 免費帳號對核心功能的影響評估

| 必要能力 | 需要的 entitlement／設定 | 免費帳號 |
|---|---|---|
| Broadcast Upload Extension | 一般 App Extension，不需特殊權限 | ✅ 預期可行（⚠️ 實測） |
| App Group（跨程序通訊） | `com.apple.security.application-groups` | ✅ 預期可行，個人團隊可以註冊 App Group（⚠️ 側載工具可能改寫 group ID，程式要從 entitlements 動態讀取，不能寫死） |
| PiP＋背景音訊模式 | Info.plist `UIBackgroundModes: audio`，不需特殊權限 | ✅ |
| Vision OCR／Speech／Translation | 不需付費權限；Speech 需要使用者授權 | ✅ |
| Keychain | 預設可用 | ✅ |

**若 App Group 無法使用的備案**（依序評估）：
1. 主 App 在 `127.0.0.1` 開啟 TCP 監聽（背景期間由 PiP 維持存活），擴充程式透過本機 socket 傳送裁切影像。
2. 把全部處理（OCR、去重、翻譯）放進擴充程式，只把結果文字用 Darwin `notify_set_state` 以分段方式傳出（容量很小，只能當最後手段）。

---

## 7. 第一階段範圍與驗證清單

### 7.1 範圍（只做這些）

1. GitHub Actions 雲端編譯出未簽署 IPA。
2. Sideloadly／AltStore 以免費 Apple ID 安裝到實機。
3. 主 App：一個開發測試頁（不做正式 UI）— 「啟動 PiP」、「開始廣播（RPSystemBroadcastPickerView）」、說話者校正、顯示模式切換、debug 日誌。
4. 擴充程式：節流、ROI、差異比對、穩定判定、輸出影格、送出 Darwin 通知、音訊統計日誌（預留）。
5. 主 App 背景：OCR → 解析 → 去重 → 批次 → `MockProvider` → PiP 更新。
6. `TranslationProvider`、`SpeechRecognizerEngine`、`CaptureSource` 介面，以及 `OpenAICompatibleProvider` 的骨架（預設停用）。
7. 計數器：OCR 次數、翻譯請求次數、各階段延遲，寫入 debug 日誌，可匯出。

**不做：** 正式 UI、直播字幕、正式 AI 串接、回覆翻譯 UI、詞庫編輯器。

### 7.2 實機驗證項目（每項都要記錄「通過／失敗／部分」與證據）

| # | 驗證項目 | 通過標準 |
|---|---|---|
| V1 | 雲端編譯 | Actions 產出 IPA，內含 `.appex` |
| V2 | 免費帳號側載 | 主 App 與擴充程式都安裝成功並可啟動 |
| V3 | 跨 App 廣播 | 切到 Bubble 後，擴充程式持續收到影格（日誌有時間戳） |
| V4 | Bubble 是否遮蔽擷取 | 擷取的影格中，聊天內容可見（不是黑畫面或被遮蔽） |
| V5 | PiP 持續顯示 | 切到 Bubble 後 PiP 仍存在 ≥ 30 分鐘 |
| V6 | 跨程序＋背景 OCR＋PiP 更新 **同時運作** | 新訊息出現後 PiP 自動更新 Mock 翻譯，全程不碰觸手機 |
| V7 | 靜止 5 分鐘 | 翻譯請求計數 = 0 |
| V8 | 單則／連續多則／相同內容多則 | 各自正確翻譯，連續多則合併成一批 |
| V9 | 使用者自己的回覆 | 不觸發翻譯 |
| V10 | 上下捲動 | 不重複翻譯 |
| V11 | 移動 PiP 位置 | 不觸發誤判（PiP 自身內容被排除） |
| V12 | 網路中斷與恢復（Mock 模擬失敗） | 顯示異常狀態，恢復後補送一批 |
| V13 | 停止廣播或關閉開關 | 擷取停止，計數器不再增加 |
| V14 | 延遲 | 記錄 P50／P90，與 3.8 的目標比較 |
| V15（預留） | `.audioApp` 是否有資料（喇叭／耳機） | 只記錄結果，不要求通過 |

**判定原則：** 只有 V1–V6 全部在實體 iPhone 上通過，才進入第二階段（正式 AI 翻譯與直播字幕）。模擬器結果、Mock 結果與推論**都不能記為實機成功**；Mock 只代表「翻譯以外的流程已打通」。

---

## 8. 已知限制與風險（如實揭露）

| 風險 | 程度 | 說明與對策 |
|---|---|---|
| Bubble 偵測螢幕擷取而遮蔽內容 | 高／未知 | App 可以透過 `UIScreen.isCaptured` 偵測錄影並隱藏內容。若 V4 失敗，**螢幕翻譯模式在 Bubble 上不可行**，沒有合規的繞過方式，只能如實回報 |
| 主 App 背景存活 | 中 | 依賴 PiP 讓主 App 保持運作；若系統仍暫停主 App，改用「OCR 移入擴充程式」的備案 |
| 擴充程式 50 MB 記憶體上限 | 中 | 降採樣、只裁切 ROI、重複使用緩衝區；超過上限時系統會直接終止廣播 |
| 7 天簽署到期 | 確定 | 每週用 AltServer 重新安裝，設定與 Key 都會保留（2026-12-10 多次重裝確認）；或改用 SideStore 在手機上續簽 |
| 3 個 App 名額 | 確定 | 本專案會佔 2 個 |
| OCR 準確度（小字、表情符號、韓文縮寫、混合英文） | 中 | 使用 `.accurate` 模式、讓使用者自行調整字體大小、加上語言修正；去重時容忍 OCR 誤差 |
| 系統擷取時的提示（紅色狀態列或膠囊） | 確定 | iOS 的設計就是如此，無法移除 |
| 直播 App 的 DRM 或音訊排除 | 未知 | 第二階段逐一實測各 App |

---

## 9. 專案目錄（規劃）

```
bubble-translator/
├─ project.yml                  # XcodeGen
├─ .github/workflows/build.yml  # 未簽署 IPA
├─ Shared/                      # 主 App 與擴充程式共用（App Group 路徑、IPC、模型）
├─ Core/                        # TranslatorCore：Router、Providers、Prompt、Glossary、Quota、Context
├─ Recognition/                 # VisionOCR、ChatParser、Deduplicator、(預留) Speech
├─ App/                         # 主 App：開發測試頁、PiP、設定
├─ BroadcastExtension/          # SampleHandler、FrameDiffer、StabilityGate、AudioTap(預留)
└─ docs/SPEC.md
```

---

## 附錄 A：參考資料（公開商店頁面）

- Capti: Transcribe Screen Audio — https://apps.apple.com/app/id6761366459
- Subtify — https://apps.apple.com/tw/app/subtify/id6760586123
- momo 跨屏翻译官 — https://apps.apple.com/mo/app/id6745543279
- Live Caption-Screen Translate — https://apps.apple.com/app/id6479691152
- Apple 開發者文件：ReplayKit、Vision `VNRecognizeTextRequest`、`AVPictureInPictureController`、Speech、Translation（developer.apple.com/documentation）
