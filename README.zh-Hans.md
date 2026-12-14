[English](README.md) · [繁體中文](README.zh-Hant.md) · [简体中文](README.zh-Hans.md) · [日本語](README.ja.md) · [Tiếng Việt](README.vi.md)

# <img src="docs/icon.png" width="48" height="48" align="absmiddle" alt=""> TheOne｜Mac 音视频剪辑器

[官网](https://jianyinlyu.github.io/TheOne/?lang=zh-Hans) · [下载预览版 2](https://github.com/JianYinLyu/TheOne/releases/tag/theone-v1.3.7-preview.2)

TheOne 是一款开源的 macOS 音视频剪辑器，可以在同一条时间线上剪辑视频、混音、调色并导出成片。

## 主要功能

- 支持多条视频和音频轨道，以及波纹编辑、标记、转场、速度曲线、文字和字幕。
- 使用色轮和 LUT 调色，叠加颗粒、遮罩或混合模式。
- 通过轨道控制、电平表、均衡器、人声分离和目标响度混合音乐与对白。
- 按场景或台词搜索素材，导出横屏、竖屏或方形视频。
- Magic 可以使用 Mac 上的本地模型，也能通过各自的工具连接 Claude、ChatGPT／Codex 或 Gemini。

## 语言

界面支持简体中文、繁体中文、英语、日语和越南语。TheOne 会根据 macOS 提供的 App 首选语言显示。

## 安装

下载 [TheOne 预览版](https://github.com/JianYinLyu/TheOne/releases/tag/theone-v1.3.7-preview.2)，打开 DMG 后将 TheOne 拖入“应用程序”文件夹。此版本采用本地签名，未经 Apple 公证，首次打开时 macOS 可能会阻止运行。发布页提供 SHA-256 校验值。

TheOne 可以打开已有的 Editroom `.room` 和 Cut and Play `.cutplay` 项目。两款 App 可以同时安装，各自保存设置。

## 构建

需要搭载 Apple 芯片且运行 macOS 14 或更高版本的 Mac。用 Xcode 26 或更高版本打开 `Editroom.xcodeproj`，运行 **Editroom** scheme，即可构建 `TheOne.app`。

运行 `./scripts/release.sh` 可在 `dist/` 生成经过本地签名、未经 Apple 公证的 DMG 和 SHA-256 校验值。Magic 的本地模型需要 macOS 26 或更高版本及 Apple Intelligence。

## 许可证

TheOne 基于 Wonder Assembly LLC 的 [Editroom](https://github.com/robbietilton/Editroom)。原始版权声明和 MIT 许可证保存在 [LICENSE](LICENSE) 中，并随 App 一同分发。

App 将 [FFmpeg](Vendor/ffmpeg/README.md) 作为独立程序运行，其许可证为 GNU LGPL 2.1 或更高版本。
