<p align="center"><img src="docs/icon.png" width="128" alt="Editroom icon"></p>

<p align="center"><strong>繁體中文</strong> | <a href="README.en.md">English</a></p>

# Editroom

專為 Mac 打造的極速強大影片剪輯軟體。免費、開源，完全屬於你。

Editroom 內建專業剪輯所需的一切工具——調色、變速曲線、轉場、混音、響度目標與任意比例匯出——全部濃縮在僅 7.5 MB 的輕巧 App 中，免代理檔、免緩衝，即可即時流暢播放 4K 影片。只要說出你的想法，就能看著 Claude、ChatGPT 或你的 Mac 幫你完成剪輯。

由於完全開源，你可以直接下載 Xcode 專案，自由新增、移除或修改任何功能，打造最適合自己工作流程的剪輯工具。

![Editroom](docs/screenshot.webp)

## 安裝方式

前往[繁體中文官網](https://jianyinlyu.github.io/Editroom/)或 [GitHub Releases](https://github.com/JianYinLyu/Editroom/releases) 下載社群版 DMG，開啟後將 Editroom 拖至「應用程式」。本版採用本機簽署，未經 Apple 公證，首次開啟可能受 Gatekeeper 攔截。自動更新預設關閉，請從上述連結取得中文新版。

### 首次開啟被 macOS 攔截時

確認 DMG 來自本專案，且 SHA-256 與該版本 Releases 頁面列出的值相符後，開啟「終端機」執行：

```sh
xattr -cr /Applications/Editroom.app
```

這會遞迴清除 Editroom 的所有延伸屬性，包含下載時加上的隔離標記。指令成功時通常沒有輸出。接著從「應用程式」雙擊 Editroom 即可。

## 功能特色

### 剪輯
- 從剪輯到匯出全程即時 4K 銳利呈現：零卡頓、免緩衝、不需代理檔
- 支援各種格式：iPhone、Canon、Sony、Nikon 與 Fuji 攝影素材，以及 macOS 原生無法開啟的格式（MXF、MKV、WebM…）
- 標記與入點／出點，快速標註精彩片段，並針對局部範圍進行編輯或匯出
- 分割、波紋刪除、清除所有間隙、分離音訊、複製片段、定格畫面與倒轉播放
- 文字與色塊圖層，支援依需求無限新增視訊與音訊軌道
- 透明背景影片疊加（支援 ProRes 4444 與含 Alpha 通道的 HEVC），播放、拖曳預覽與匯出皆完整支援
- 可自訂鍵盤快捷鍵

### 調色
- 專業調色：載入自訂 LUT 或套用內建風格，並細調曝光、對比、白平衡與飽和度
- 可將單一片段的調色設定拷貝並貼上至其他片段

### 變速與轉場
- 變速曲線：將片段中特定區段放慢，再平滑銜接回正常速度
- 片段間支援融接、淡入黑場或擦除轉場
- 畫面與聲音皆可設定淡入淡出，並提供多種曲線選擇

### 音訊
- 踩點剪輯：自動對齊背景音樂節拍進行剪輯
- 各軌道皆可獨奏、靜音與調整音量，並具備即時音量錶與波形顯示
- 自動平衡各片段間的音量大小
- 任意音訊片段皆可套用等化器：內建「清晰人聲」、「背景音樂」等預設，也可手動調整低音、中音與高音
- 人聲隔離：保留清晰人聲並濾除環境背景雜音

### 匯出
- 響度目標：一鍵匯出符合 YouTube、Podcast 或廣播標準的音量（-14 LUFS 等），無需音訊工程背景也能輕鬆上手
- 任意比例匯出：將同一份剪輯快速轉換為直式、方形或人像比例，並自由指定畫面保留的主體構圖

### 快速尋找任何畫面
- 搜尋片段內容：直接搜尋人物、場景與物品（海灘、汽車、夜景、大笑、狗…）
- 自動轉錄每個片段的語音內容，直接用關鍵字搜尋說過的台詞

### Magic
只要說出你想要的效果，就能看它自動剪輯完成。輸入像是 *「把最精彩的瞬間剪成開場蒙太奇，配合音樂踩點，在 @birthday-party 丟蛋糕的地方放慢動作」* 的指令，並選擇由誰執行：

- **Claude** — 透過 Claude App 使用你的 Claude 訂閱方案
- **ChatGPT** — 透過 ChatGPT 或 Codex 使用你的 ChatGPT 訂閱方案
- **Local（本機）** — 完全在 Mac 上使用 Apple 裝置端模型運行，資料絕不外傳

使用 `@` 提及特定片段，或用 `@playhead` 指向目前播放頭位置。每一次 Magic 剪輯都能隨時復原。

### 與 AI 代理協作
- Claude 與 ChatGPT 可透過 MCP 直接編輯開啟中的專案，並在時間軸上擁有專屬游標。前往「設定 › Magic」即可連線，無需任何 API 金鑰。

## 系統需求

- 搭載 Apple 晶片的 Mac，系統版本需為 macOS 14 或以上
- Magic 的本機（Local）模式需要 Apple Intelligence（macOS 26 或以上）
- Magic 的 Claude 與 ChatGPT 模式需安裝並登入已訂閱方案的 Claude App，或 ChatGPT / Codex
- 從原始碼建置需要 Xcode 26 或以上版本

## 從原始碼建置

開啟 `Editroom.xcodeproj` 並執行 **Editroom** scheme 即可。

## 封裝與發佈

繁體中文社群版可在 Apple 晶片 Mac 執行 `./scripts/release-zh-hant.sh`，一鍵編譯 Release 並產生 `dist/Editroom-<version>-zh-Hant-arm64.dmg`。

上游的 `scripts/release.sh` 會建置 Release 版本、使用 Developer ID 簽章、送交公證（notarize）並裝訂憑證（staple），最後打包為 `dist/Editroom-<version>.dmg`。接著可執行 `scripts/publish.sh` 建立 GitHub Release 並更新 Sparkle 更新清單（`appcast.xml`）。

以上腳本需要下列外部憑證與工具（皆不存放於本儲存庫中）：

- 登入鑰匙圈中的 **Developer ID Application** 憑證
- 透過 `xcrun notarytool store-credentials "editroom-notary" …` 儲存的公證憑證
- 登入鑰匙圈中的 Sparkle 簽章金鑰（`generate_keys --account editroom`）
- [`create-dmg`](https://github.com/create-dmg/create-dmg)（`brew install create-dmg`）與 [`gh`](https://cli.github.com)

## 授權條款

採用 MIT 授權 — 詳見 [LICENSE](LICENSE)。

Editroom 內含 [FFmpeg](https://ffmpeg.org) 9.1（採用 GNU LGPL 2.1 或以上授權），以獨立程式形式執行以支援 macOS 原生無法開啟的影音格式。原始碼與編譯選項請見 [Vendor/ffmpeg](Vendor/ffmpeg/README.md)。自動更新機制採用 [Sparkle](https://sparkle-project.org)（MIT 授權）。
