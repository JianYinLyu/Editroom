[English](README.md) · [繁體中文](README.zh-Hant.md) · [简体中文](README.zh-Hans.md) · [日本語](README.ja.md) · [Tiếng Việt](README.vi.md)

# <img src="docs/icon.png" width="48" height="48" align="absmiddle" alt=""> TheOne｜Mac 影音剪輯器

[官網](https://jianyinlyu.github.io/TheOne/?lang=zh-Hant) · [下載預覽版 2](https://github.com/JianYinLyu/TheOne/releases/tag/theone-v1.3.7-preview.2)

TheOne 是開源的 macOS 影音剪輯器，讓你在同一條時間軸剪片、混音、調色，再匯出成片。

## 主要功能

- 在多條視訊與音訊軌道剪輯，支援波紋編輯、標記、轉場、變速曲線、文字與字幕。
- 用色輪和 LUT 調色，並套用顆粒、遮罩或混合模式。
- 用軌道控制、音量錶、等化器、人聲隔離與響度目標混合音樂和對白。
- 依場景或台詞搜尋素材，匯出橫式、直式或方形影片。
- 可用 Mac 裝置端模型執行 Magic，也能透過各自的工具連接 Claude、ChatGPT／Codex 或 Gemini。

## 語言

介面支援繁體中文、英文、簡體中文、日文和越南文。TheOne 會依 macOS 提供的 App 偏好語言顯示。

## 安裝

下載 [TheOne 預覽版](https://github.com/JianYinLyu/TheOne/releases/tag/theone-v1.3.7-preview.2)，開啟 DMG 後把 TheOne 拖進「應用程式」。此版採本機簽署，未經 Apple 公證，首次開啟時 macOS 可能會攔截。發行頁附有 SHA-256 校驗值。

TheOne 可以開啟既有的 Editroom `.room` 和 Cut and Play `.cutplay` 專案。兩個 App 可以並存，各自保管設定。

## 建置

需要搭載 Apple 晶片且執行 macOS 14 以上的 Mac。使用 Xcode 26 以上開啟 `Editroom.xcodeproj`，執行 **Editroom** scheme，即可建置 `TheOne.app`。

執行 `./scripts/release.sh` 可在 `dist/` 產生本機簽署、未經 Apple 公證的 DMG 與 SHA-256 校驗值。Magic 的本機模型需要 macOS 26 以上及 Apple Intelligence。

## 授權

TheOne 源自 Wonder Assembly LLC 的 [Editroom](https://github.com/robbietilton/Editroom)。原始版權聲明和 MIT 授權文字保留在 [LICENSE](LICENSE)，並隨 App 一同提供。

App 以獨立程式執行 [FFmpeg](Vendor/ffmpeg/README.md)，其授權為 GNU LGPL 2.1 或以上版本。
