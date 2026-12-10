# 追星 AI 即時翻譯助手（第二階段：AI 翻譯驗證版）

**目前進度與下一步：[docs/HANDOFF.md](docs/HANDOFF.md)**（換電腦或開新的工作階段時，請先讀這份）

規格見 [docs/SPEC.md](docs/SPEC.md)。驗證結果填寫在 [docs/VALIDATION.md](docs/VALIDATION.md)。流程示意預覽：[docs/preview.html](docs/preview.html)。

> 翻譯預設為「**AI 為主＋Apple 機翻備援**」。AI 需要自己在設定頁貼上 API Key（例如 Gemini），Key 只存在手機的 Keychain。
> 目前在實機的**模擬聊天室**（[tools/mock-chat](tools/mock-chat/)）上驗證通過；**在真實 Bubble 上的完整測試尚未進行**。詳見 [docs/VALIDATION.md](docs/VALIDATION.md)。

## 目前範圍

| 已做 | 未做（刻意延後） |
|---|---|
| 廣播擴充：節流、ROI、差異比對、穩定判定、動畫區排除、輸出影格 | 正式 UI |
| 主 App 背景：PiP 遮蔽、Vision OCR、聊天解析、序列去重、批次 | 直播語音辨識（只記錄音訊統計） |
| AI 翻譯（OpenAI 相容：Gemini、Groq、OpenAI、OpenRouter、Ollama）、Apple 機翻備援、AI 太慢時先顯示機翻再換成 AI | 回覆翻譯 UI |
| 重試、額度保護、上下文、提示詞、詞庫 | |
| PiP 自繪影格：狀態、最近 3–5 則、只顯示中文／中韓對照、形狀、字級、高度 | |
| 開發測試頁：參數調整、計數器、延遲、譯文來源統計、日誌匯出 | |

## 一、雲端編譯（Windows 即可）

1. 到 GitHub 建立一個 **Public** repository。公開 repo 的 Actions 免費且不計分鐘數；私人 repo 每月只有約 200 分鐘 macOS 額度。程式碼中沒有任何 Key，可以安全公開。
2. 先修改 `project.yml` 中的 `com.example.bubbletranslator`（共 6 處，含 App Group），改成你自己的唯一 ID。
3. 上傳整個 `bubble-translator` 資料夾的內容到 repo 根目錄。可以用 GitHub Desktop，或在網頁上直接上傳。
4. 到 repo 的 **Actions** → **Build unsigned IPA**。推送到 `main` 時會自動執行，也可以按 **Run workflow** 手動執行。
5. 完成後，在該次執行頁面下方的 **Artifacts** 下載 `BubbleTranslator-ipa`，解壓後會得到 `BubbleTranslator.ipa`。
   - 編譯失敗時，下載 `xcodebuild-log` 查看錯誤，或把錯誤訊息貼給我。

## 二、免費 Apple ID 安裝（AltServer）

> ⚠️ **不要用 Sideloadly**：它用免費帳號簽署時不會註冊 App Group，主 App 與廣播擴充程式無法交換影格（2026-12-09 實測）。

1. Windows 安裝 Apple 官網版的 iTunes 與 iCloud（非 Microsoft Store 版），再安裝 AltServer。
2. 用 USB 連接 iPhone，並在手機上選擇「信任這部電腦」。
3. 按住 **Shift** 用左鍵點系統匣的 AltServer 圖示 → **Sideload .ipa…** → 選 iPhone → 選 IPA → 輸入 Apple ID 與密碼。建議使用專門用來開發的 Apple ID。
4. iPhone 設定：
   - 「設定 → 隱私權與安全性 → 開發者模式」開啟後重新開機（iOS 16 以上）。
   - 「設定 → 一般 → VPN 與裝置管理」信任你的 Apple ID。
5. **7 天後憑證到期**，用同樣方式重新安裝即可，設定與 API Key 都會保留。
6. Windows 若跳出「Bonjour `mdnsNSP.dll` 被本機安全性授權保護擋下」，按取消即可，不影響 USB 安裝；**不要**為此關閉安全性保護。

⚠️ 免費帳號同時最多只能有 3 個側載 App，**廣播擴充程式也算 1 個**，所以本 App 會佔 2 個名額。

## 三、實機測試步驟

1. 開啟 App →「PiP 懸浮視窗」區塊按 **啟動 PiP**。
2. 開啟 **即時翻譯** 開關。
3. 點廣播按鈕，選擇「追星翻譯廣播」，然後按「開始直播」。
4. 切換到 Bubble 聊天室，之後不要再碰手機，等待新訊息。
5. 回到 App 查看計數器。用「匯出日誌」存下日誌，用「匯出最新擷取影格」確認 Bubble 畫面內容可見（V4）。

開始前先校正：
- 在「翻譯設定」選擇藝人訊息位於左側或右側。
- 在「擷取參數」調整上方與下方的排除比例，讓標題列與輸入列都不在偵測範圍內。

沒有廣播時，可以按「注入模擬訊息」，單獨測試批次處理、翻譯與 PiP 更新。

## 目錄

```
project.yml                 XcodeGen 專案定義（唯一需要手動維護的專案設定）
.github/workflows/build.yml 雲端編譯 → 未簽署 IPA（含 ad-hoc entitlements）
Shared/                     App 與擴充程式共用：App Group、Darwin 通知、影格交換、日誌
BroadcastExtension/         ReplayKit 廣播擴充：FrameProcessor、FrameDiffer、AudioTap
Recognition/                VisionOCR、OverlayMarkerDetector、ChatParser、MessageDeduplicator
Core/                       翻譯核心：Provider（OpenAI 相容、Apple Translation、Mock）、Router、額度、提示詞、詞庫
App/                        主 App：PiP、OverlayRenderer、ScreenPipeline、MessageBatcher、開發測試頁
docs/                       規格、驗證紀錄、交接文件、詞庫範例
tools/mock-chat/            模擬 Bubble 聊天室網頁（實機測試用）
```

## 詞庫

把 [docs/glossary.example.json](docs/glossary.example.json) 改好後命名為 `glossary.json`，用「檔案」App 放到「我的 iPhone → 追星翻譯」資料夾，然後重新開啟 App。AI 翻譯時詞庫會寫進提示詞；Apple 機翻時則在翻譯後替換字詞。
