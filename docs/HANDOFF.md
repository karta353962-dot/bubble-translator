# 交接文件：目前進度與下一步

> 最後更新：2026-12-09（公司電腦）
> 給「在其他電腦開新的 Claude 工作階段」或「之後的自己」看的進度摘要。
> 新工作階段請依序閱讀：本文件 → [SPEC.md](SPEC.md) → [VALIDATION.md](VALIDATION.md) → [../README.md](../README.md)。

---

## 1. 專案一句話

iOS「追星 AI 即時翻譯助手」第一階段技術驗證版：手動啟動一次螢幕廣播後，Bubble 聊天室出現藝人的新韓文訊息時，自動辨識、去重、翻譯（目前是 Mock），並顯示在 PiP 懸浮視窗。開發環境只有 Windows＋iPhone，原則是零付費優先。

## 2. 目前狀態

| 項目 | 狀態 |
|---|---|
| 規格 | ✅ [SPEC.md](SPEC.md)（v2，含架構擴充、全自動新訊息翻譯、貼圖處理、懸浮框尺寸、第二階段翻譯策略） |
| 第一階段程式骨架 | ✅ 已完成（見第 4 節） |
| 網頁版流程示意預覽 | ✅ [preview.html](preview.html)（用瀏覽器直接開啟；只是模擬，不代表實機結果） |
| GitHub repo | ✅ 公開：https://github.com/karta353962-dot/bubble-translator |
| 雲端編譯（V1） | ✅ **通過**：Actions run #1 第一次就成功，日誌確認 `ARCHIVE SUCCEEDED`、`BroadcastExtension.appex` 已打包、App Group entitlement 已寫入 |
| IPA | ✅ 在 Actions run #1 的 Artifacts（`BubbleTranslator-ipa`，保留到 2026-12-23）；公司電腦另有一份在 `build/`（不進版控） |
| 免費 Apple ID 側載（V2） | ✅ 主 App 可啟動、App Group 可用（**必須用 AltServer**；Sideloadly 不會註冊 App Group）。擴充程式待廣播測試 |
| 實機驗證 V2–V23 | ⏳ 全部尚未進行 |
| 第二階段（正式 AI 翻譯、直播字幕） | ⛔ 依規格，V1–V6 全部通過前不開始 |

**重要：** 目前沒有任何功能在實機上驗證過。模擬器、Mock 與網頁預覽的結果都不能記為實機成功。

## 3. 下一步（依序）

1. **安裝工具**：iTunes 與 iCloud 都要用 **Apple 官網 Windows 版**（不是 Microsoft Store 版），再裝 **AltServer**（winget `RileyTestut.AltServer`）。
   - ⚠ **不要用 Sideloadly**：它用免費帳號簽署時不會註冊 App Group，主 App 與廣播擴充無法交換影格（2026-12-09 實測）。
2. **取得 IPA**：登入 GitHub → repo 的 Actions → 最新一次成功的 run → Artifacts → `BubbleTranslator-ipa` → 解壓縮。
   - Artifact 過期後：到 Actions →「Build unsigned IPA」→ Run workflow 重新編譯。
   - 編譯機用 `macos-15-intel`：`macos-latest`（arm64）在 2026-12-09 連續因容量不足排不到。
3. **側載**：系統匣 AltServer 圖示 **Shift＋點擊** → Sideload .ipa… → 選 iPhone → 選 IPA → Apple ID。iPhone 在「VPN 與裝置管理」信任開發者。
   - App ID 名稱來自 `CFBundleDisplayName`，必須是英數字（中文名放在 `zh-Hant.lproj/InfoPlist.strings`）。
   - 實際 Bundle／App Group 會加上 Team ID：`com.kfansg86.bubbletranslator.88E26JPNK3`、`group.com.kfansg86.bubbletranslator.88E26JPNK3`（`AppGroup.swift` 會自動從描述檔找出）。
4. **依 [README](../README.md)「實機測試步驟」測試**，結果填入 [VALIDATION.md](VALIDATION.md)，優先順序：
   - V2 能否安裝、啟動
   - V4 擷取的 Bubble 畫面是否可見（測試頁「匯出最新擷取影格」）。**這是最大風險：若 Bubble 遮蔽擷取內容，螢幕翻譯模式在 Bubble 上不可行**
   - V3、V5、V6（核心：不碰手機也能自動更新 PiP）
5. 把測試頁「匯出日誌」的檔案交給 Claude 分析，再依結果調整參數或修正程式。

## 4. 程式架構速覽

| 目錄 | 內容 |
|---|---|
| `project.yml` | XcodeGen 專案定義（唯一需要手動維護的專案設定） |
| `.github/workflows/build.yml` | 雲端編譯 → 未簽署 IPA（先以 ad-hoc 簽章嵌入 App Group entitlement） |
| `Shared/` | 主 App 與廣播擴充共用：App Group 解析（優先讀 embedded.mobileprovision）、Darwin 通知、影格交換（FrameStore、AnimatedGrid）、日誌、設定 |
| `BroadcastExtension/` | ReplayKit 廣播擴充：節流 → ROI → 格點差異比對 → 動畫區排除 → 穩定判定／最長等待保底 → 輸出影格；音訊只做統計 |
| `Recognition/` | Vision OCR、PiP 洋紅邊框偵測、聊天解析（左右判定說話者、圖片文字）、序列對齊去重 |
| `Core/` | 翻譯核心：Provider 介面、Mock、OpenAI 相容骨架、Apple Translation 空殼、Router、額度、提示詞、詞庫、Keychain |
| `App/` | 主 App：PiP（自繪影格、形狀、字級、依顯示尺寸自動排版）、ScreenPipeline、MessageBatcher、LiveTranslationController、開發測試頁 |

## 5. 已確定的設計決策（不要再改，除非使用者要求）

- **App ID**：`com.kfansg86.bubbletranslator`（廣播擴充 `.Broadcast`；App Group `group.com.kfansg86.bubbletranslator`）。免費帳號每 7 天最多註冊 10 個 App ID，**不要更換**。
- **第一階段只用 Mock 翻譯**；設定裡選了其他引擎也會被強制改回 Mock，不會發出任何 API 請求。
- **第二階段翻譯策略**：AI 為主、Apple 機翻備援（SPEC 2.4.1）。備援絕不是付費 AI，機翻的譯文標「［機翻］」。
- **不得以「手動點擊翻譯」取代全自動流程**；若 iOS 限制導致無法實現，必須如實標示。
- **貼圖**：動畫區排除＋2 秒最長等待保底；動畫區裡的文字一律略過；圖片文字預設「合併成一則翻譯」。
- **懸浮框**：大小由系統手勢控制（App 無法指定）；App 控制形狀（16:9／4:3／3:4）、字級（小／中／大），並依實際顯示寬度自動調整則數。
- **Mock 譯文刻意不含韓文**，避免 PiP 內容被 OCR 誤判為新訊息。

## 6. 尚待實機確認的假設（⚠️）

| 假設 | 驗證項目 |
|---|---|
| 免費 Apple ID 可簽署含廣播擴充與 App Group 的 IPA | V2 |
| Bubble 不會遮蔽螢幕擷取內容 | V4 |
| PiP 開啟時，主 App 在背景能持續執行 OCR（否則開啟「靜音音訊保活」實驗開關，或把 OCR 移入擴充程式） | V5、V6 |
| PiP 視窗會出現在擷取畫面中，且洋紅邊框可被偵測 | V11 |
| 藝人訊息靠左、使用者訊息靠右（可在測試頁切換） | V9 |
| 「字明顯比較小 = 圖片文字」的判斷 | V19 |
| PiP `didTransitionToRenderSize` 回報的單位（pt 或像素） | V21 |
| 使用中途切換形狀時，PiP 視窗是否會跟著變形 | V22 |
| 擴充程式記憶體 < 40 MB（上限約 50 MB） | 測試頁「擴充記憶體」 |

## 7. 環境與帳號注意事項

- 公司電腦已安裝 Git（winget），並以 Git Credential Manager 登入 GitHub。
- commit 使用 GitHub noreply email：`karta353962-dot@users.noreply.github.com`。
- 免費 Apple ID：側載的 App **每 7 天到期**，需用 AltServer 重新安裝（Sideloadly 不會註冊 App Group，不能用）；同時最多 3 個側載 App，本 App（含廣播擴充）佔 2 個。建議固定在同一台電腦安裝。
- 參考 App（Ido 愛的翻譯機、浮光翻譯、Akari、透鏡翻譯 Loupe、LiveCaption）在網路上查不到可確認的商店頁面；需要使用者提供 App Store 連結才能補充研究。

## 8. 進度紀錄

| 日期 | 內容 |
|---|---|
| 2026-12-09 | 完成規格 v2、第一階段骨架、貼圖處理、懸浮框形狀與字級、第二階段翻譯策略；建立 GitHub repo；雲端編譯 run #1 成功（V1 通過）；IPA 已下載到公司電腦 |
| 2026-12-09（家用電腦） | 加 App 圖示（泡泡）；CI 改用 macos-15-intel；Sideloadly 安裝後 App Group 不可用 → 加診斷 → 改用 AltServer（顯示名稱改英數字＋zh-Hant 在地化）→ **App Group 可用**。下一步：V3／V4 廣播擷取測試 |
