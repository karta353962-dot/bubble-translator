# 交接文件：目前進度與下一步

> 最後更新：2026-12-11（家用電腦）
> 給「在其他電腦開新的 Claude 工作階段」或「之後的自己」看的進度摘要。
> 新工作階段請依序閱讀：本文件 → [SPEC.md](SPEC.md) → [VALIDATION.md](VALIDATION.md) → [../README.md](../README.md)。

---

## 1. 專案一句話

iOS「追星 AI 即時翻譯助手」：手動啟動一次螢幕廣播後，Bubble 聊天室出現藝人的新韓文訊息時，自動辨識、去重、用 AI 翻成繁體中文（Apple 機翻備援），並顯示在 PiP 懸浮視窗。開發環境只有 Windows＋iPhone，原則是零付費優先。

## 2. 目前狀態

| 項目 | 狀態 |
|---|---|
| 規格 | ✅ [SPEC.md](SPEC.md)（v2，含第二階段翻譯策略、先機翻後換 AI） |
| GitHub repo | ✅ 公開：https://github.com/karta353962-dot/bubble-translator（公開 repo 的 Actions 免費、不計分鐘數） |
| 雲端編譯 | ✅ 可用，但 GitHub 的 macOS 編譯機常排不到（見第 7 節） |
| 免費 Apple ID 側載 | ✅ **只能用 AltServer**（Sideloadly 不會註冊 App Group） |
| 第一階段（擷取 → OCR → 去重 → PiP） | ✅ 在**模擬聊天室**上穩定；V2–V6 已通過（V5、V6 只在模擬聊天室上測過） |
| 第二階段（AI 翻譯＋Apple 機翻備援） | ✅ 已實作並在模擬聊天室實測 4 輪，最後兩輪 47/48、24/24 則翻出，**最終譯文 100% 是 AI**（見 VALIDATION 第二階段） |
| **真實 Bubble 上的完整測試** | ⏳ **尚未進行，是下一步最重要的工作** |
| 第三階段：直播字幕（YouTube） | 🧪 已實作（v15，commit `3433c59`），**待實機測試**。12-11 實測 YouTube 的 App 音訊收得到（peak 0.4–1.0） |
| 回覆翻譯 | ⛔ 未開始（只預留介面） |

目前安裝在使用者 iPhone 上的是 **v15**（Actions run #36 第 2 次嘗試、手動觸發、Intel 編譯機，含直播字幕；2026-12-11 晚上安裝，約 12-18 到期）。

. **直播字幕實機測試（v15）**：翻譯來源選「直播語音」，兩種辨識方式（iPhone 內建／Gemini 聽寫）各測幾分鐘 YouTube，匯出 debug.log。看 `live heard`／`live subtitle`、`live gemini send/done`、`live chunks`、`live apple error`；比較準確度、延遲、額度。也要確認主 App 在背景時 iPhone 內建辨識能否持續運作。
1. **真實 Bubble 測試**（藝人上線時）：開翻譯實際使用，匯出 debug.log、狀態頁截圖交給 Claude 分析。重點：
   - 下方排除值（擷取參數「下方排除」，預設 0.14）是否剛好只蓋住 Bubble 的輸入列，不蓋住最新訊息。
   - 真實的 ARTIST 標籤、暱稱、時間、貼圖、照片是否被正確排除或處理（V9、V16–V19）。
   - 日誌每格的 `bottomEdge=保留/丟棄` 與 `underPiP`：若又出現「最新一則要等下一則推上去才翻」，用這兩個數字判斷原因。
2. 依 Bubble 實測結果填寫 [VALIDATION.md](VALIDATION.md) 剩下的項目（V7–V23）。
3. 視需要：改用 SideStore 讓使用者在外面也能自己續簽（見第 7 節）。

## 4. 程式架構速覽

| 目錄 | 內容 |
|---|---|
| `project.yml` | XcodeGen 專案定義（唯一需要手動維護的專案設定） |
| `.github/workflows/build.yml` | 雲端編譯 → 未簽署 IPA（先以 ad-hoc 簽章嵌入 App Group entitlement） |
| `Shared/` | 主 App 與廣播擴充共用：App Group 解析（優先讀 embedded.mobileprovision）、Darwin 通知、影格交換（FrameStore，含 `change` 變化量）、日誌、設定 |
| `BroadcastExtension/` | ReplayKit 廣播擴充：節流 → ROI → 格點差異比對 → 動畫區排除 → 穩定判定／最長等待保底／動畫區移開補輸出 → 輸出影格 |
| `Recognition/` | Vision OCR、PiP 洋紅邊框偵測、聊天解析（標頭排除、下緣完整行判斷、圖片文字）、序列對齊去重（Smith–Waterman） |
| `Core/` | 翻譯核心：Provider（OpenAI 相容、Apple Translation、Mock）、Router（AI 為主＋機翻備援＋先機翻後換 AI）、額度、提示詞、詞庫、Keychain |
| `App/` | 主 App：PiP（自繪影格、形狀、字級、高度）、ScreenPipeline、MessageBatcher、LiveTranslationController、AppleTranslationBridge、開發測試頁 |
| `tools/mock-chat/` | 模擬 Bubble 聊天室的網頁（在 iPhone Safari 開啟，會自動發訊息並可匯出發送紀錄） |

## 5. 已確定的設計決策（不要再改，除非使用者要求）

- **App ID**：`com.kfansg86.bubbletranslator`（廣播擴充 `.Broadcast`；App Group `group.com.kfansg86.bubbletranslator`）。免費帳號每 7 天最多註冊 10 個 App ID，**不要更換**。
- **翻譯策略（預設「AI 為主＋機翻備援」）**：
  - AI 走 OpenAI 相容介面，使用者在設定頁自己貼 Gemini Key（存在 Keychain，**不進 repo，Claude 也不經手**）。使用者目前用 Gemini 3.5 系列的模型（預設 `gemini-3.5-flash-lite`），**使用者決定維持這個模型**。
  - **先機翻後換 AI**：AI 超過 3 秒（可調 0–8 秒）還沒回來，先顯示 Apple 機翻（標「［機翻］」），AI 回來後原地替換成 AI 譯文。使用者明確要求「不要變成全部都是機翻」，所以 AI 請求一律繼續跑完。
  - 備援只能是 Apple 機翻，**絕不是另一個付費 AI**。
  - 「加快回應」會送 `reasoning_effort: none`；模型不接受（HTTP 400）時自動拿掉重送，該次執行不再送。
- **不得以「手動點擊翻譯」取代全自動流程**；若 iOS 限制導致無法實現，必須如實標示。
- **貼圖**：動畫區排除＋2 秒最長等待保底；動畫區裡的文字一律略過；圖片文字預設「合併成一則翻譯」。
- **懸浮框**：大小與位置由系統手勢控制（App 無法指定）；App 控制形狀（16:9／4:3／3:4）、字級、**高度（40–100%）**，並依實際顯示寬度自動調整則數。使用時 **PiP 要放在畫面上方**，放下方會蓋住最新一則。按 ✕ 關閉後不會再自動跳出，重新開啟翻譯才恢復。
- **Mock 譯文刻意不含韓文**，避免 PiP 內容被 OCR 誤判為新訊息。

## 6. 尚待實機確認的假設（⚠️）

| 假設 | 驗證項目 | 目前狀況 |
|---|---|---|
| Bubble 不會遮蔽螢幕擷取內容 | V4 | ✅ 已確認 |
| PiP 開啟時主 App 在背景能持續 OCR 與翻譯 | V5、V6 | ✅ 模擬聊天室 30 分鐘以上沒問題；Bubble 上待確認 |
| 藝人訊息靠左、使用者訊息靠右 | V9 | 模擬聊天室正確；Bubble 待確認 |
| 下方排除 0.14 只蓋住 Bubble 輸入列 | V6 | ⏳ 待 Bubble 確認 |
| 「字明顯比較小 = 圖片文字」的判斷 | V19 | ⏳ |
| Apple Translation 在主 App 背景時可用 | 第二階段 | ✅ 實測可用（先機翻後換 AI 有實際出現機翻） |
| Gemini 免費額度在藝人密集傳訊息時夠用 | 第二階段 | ⏳ 模擬聊天室 15 分鐘約 20–33 次請求，沒有碰到限流；真實情況待觀察 |
| 擴充程式記憶體 < 40 MB（上限約 50 MB） | 測試頁「擴充記憶體」 | ✅ 峰值 32–35 MB |

## 7. 環境與帳號注意事項

- **編譯機常排不到**：GitHub 免費的 macOS 編譯機（arm64 `macos-15` 和 Intel `macos-15-intel` 都有）時常出現「The job was not acquired by Runner」，約 15 分鐘後被取消。處理方式：到該次 run 按 **Re-run jobs → Re-run all jobs**；連續失敗就在 `build.yml` 換另一種機器。目前用 `macos-15-intel`（2026-12-10 arm64 顯示容量不足）。
- **查 CI 狀態**：未登入的 GitHub API 每小時只有 60 次，頻繁輪詢會被限流；改用瀏覽器開 Actions 頁面確認。
- **安裝流程（AltServer）**：
  1. 使用者在 run 頁面的 Artifacts 下載 `BubbleTranslator-ipa`。
  2. 解壓縮到 `Downloads\BubbleTranslator-ipa-vN`（每版一個資料夾）。
  3. 使用者接上 iPhone，**Shift＋左鍵**點系統匣的 AltServer 圖示 → Sideload .ipa… → 選 iPhone。
  4. 在檔案名稱欄位填入 IPA 路徑。
  5. **Apple ID 與密碼一律由使用者自己輸入**。
- Windows 偶爾跳出「程式相容性助理：Bonjour `mdnsNSP.dll` 被本機安全性授權保護擋下」：無害，USB 安裝不受影響，按取消即可。**不要建議關閉 LSA 保護。**
- **免費 Apple ID**：側載的 App **每 7 天到期**，用 AltServer 重新安裝同一個 App 即可延長，資料與設定都會保留。同時最多 3 個側載 App，本 App（含廣播擴充）佔 2 個。
- **在外面續簽（2026-12-10 實測 SideStore：失敗，暫停）**：
  - 查證結果：SideStore 原始碼（`FetchProvisioningProfilesOperation.swift`）會把 IPA 的 App Group 註冊成 `<group>.<TeamID>` 並指派給主 App 與擴充，**App Group 理論上可用**，不必改程式。
  - 已用 iloader v2.4.3（官方 MSI）以**另建的 SideStore 專用 Apple ID**（非使用者主帳號）裝好 SideStore，配對檔自動放好。
  - **卡關**：LocalDevVPN 已從 App Store 下架（台灣、美國區 404）。改用官方備用的 WireGuard＋`SideStore.conf`，並開啟 SideStore「User Customizations → EMProxy (WireGuard) Server」。重開機後 Health Check 四項皆綠（Ping 可達、配對檔有效、remotepairing 埠 49152），但刷新一直報 `DeviceEndpointNotInitialized`。試過手動 Device IP `10.7.0.1`、清空、改 libimobiledevice 後端都不行。SideStore GitHub #1486 回報 0.7.0 起 EMProxy/WireGuard 模式壞掉。
  - 結論：免費的手機端續簽目前走不通（iOS 27.2.1＋SideStore 0.7.0＋無 LocalDevVPN）。可行選項：繼續每 7 天用 AltServer 重簽；或付費 Apple 開發者帳號（99 美元／年，簽一次一年）；或等 LocalDevVPN 回歸／SideStore 修好再試。
  - 手機上目前有 SideStore（佔 1 個側載名額）＋AltServer 裝的追星翻譯（2 個）＝3 個上限；若繼續用 AltServer 可刪掉 SideStore。IPA 另存一份在 iCloud 雲碟「追星翻譯」資料夾。
- Git：`C:\Program Files\Git\cmd\git.exe`，commit 使用 GitHub noreply email：`karta353962-dot@users.noreply.github.com`。
- 使用者要求所有回覆用**繁體中文**。

## 8. 進度紀錄

| 日期 | 內容 |
|---|---|
| 2026-12-09 | 完成規格 v2、第一階段骨架、貼圖處理、懸浮框形狀與字級、第二階段翻譯策略；建立 GitHub repo；雲端編譯 run #1 成功（V1 通過） |
| 2026-12-09（家用電腦） | 加 App 圖示；Sideloadly 安裝後 App Group 不可用 → 改用 AltServer → **App Group 可用**。V2–V4 通過。做模擬聊天室網頁，第一階段實測 6 輪，修正標頭誤判、對齊容錯、PiP 遮擋、動畫區等問題（詳見 VALIDATION V6） |
| 2026-12-10 | **第二階段**：AI 翻譯（OpenAI 相容／Gemini）＋Apple 機翻備援；「加快回應」；先機翻後換 AI；譯文來源統計。模擬聊天室實測 4 輪（第 7–10 測），修正：連發訊息被靜態貼圖擠出畫面時漏翻、第一則延遲 77 秒、最新一則落在下緣而延遲。PiP 可調高度、按 ✕ 後不再自動跳出。CI 編譯機兩種都曾排不到，最後用 Intel。目前版本 v14（run #31） |
| 2026-12-11 | 確認 YouTube 的 App 音訊收得到（使用者先前用麥克風收音的方法辨識率很低，因為混入環境音）。使用者決定：兩種辨識方式都做可切換、字幕只顯示中文 2～3 句、與泡泡翻譯二擇一。**第三階段直播字幕**實作完成（v15 待測） 。CI 整晚排不到 macOS 編譯機（#32、#33、#35、#36 都在 15 分鐘時逾時；macos-14 已停用），隔天重跑 #36 才成功；workflow 改成手動觸發時可以選編譯機。AltServer 安裝時出現 `WinHttpReceiveResponse: 12175`：Windows 根憑證區少了 Apple Root CA（微軟的自動更新已不再提供，回傳 404），導致 gsa.apple.com 憑證驗證失敗。從 apple.com/appleca 下載並核對指紋 611E5B66…DF6C60 後，加入使用者的受信任根憑證區即解決。v15 已安裝 |
