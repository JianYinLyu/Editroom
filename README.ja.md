[English](README.md) · [繁體中文](README.zh-Hant.md) · [简体中文](README.zh-Hans.md) · [日本語](README.ja.md) · [Tiếng Việt](README.vi.md)

# <img src="docs/icon.png" width="48" height="48" align="absmiddle" alt=""> TheOne｜Mac 向け動画・音声エディター

[ウェブサイト](https://jianyinlyu.github.io/TheOne/?lang=ja) · [プレビュー版 2 をダウンロード](https://github.com/JianYinLyu/TheOne/releases/tag/theone-v1.3.7-preview.2)

TheOne は、1 本のタイムラインで動画編集、音声ミックス、カラーグレーディング、書き出しまで行える macOS 向けのオープンソースエディターです。

## 主な機能

- 複数の映像・音声トラックで、リップル編集、マーカー、トランジション、速度ランプ、タイトル、字幕を使えます。
- カラーホイールや LUT で色を調整し、フィルムグレイン、マスク、描画モードを適用できます。
- トラックコントロール、レベルメーター、EQ、声の分離、ラウドネス目標を使って音楽と会話をミックスできます。
- シーンや発話から素材を検索し、横長、縦長、正方形の動画を書き出せます。
- Magic では Mac のオンデバイスモデルを使えるほか、各サービスのツールを通じて Claude、ChatGPT／Codex、Gemini に接続できます。

## 対応言語

画面表示は日本語、英語、繁体字中国語、簡体字中国語、ベトナム語に対応しています。TheOne は macOS から渡されるアプリの優先言語に従います。

## インストール

[TheOne プレビュー版](https://github.com/JianYinLyu/TheOne/releases/tag/theone-v1.3.7-preview.2) の DMG を開き、TheOne を「アプリケーション」にドラッグします。ローカル署名のみで Apple の公証を受けていないため、初回起動時に macOS が実行をブロックする場合があります。SHA-256 チェックサムはリリースページで確認できます。

Editroom の `.room` プロジェクトと、Cut and Play の `.cutplay` プロジェクトを開けます。TheOne と Editroom は同じ Mac にインストールでき、設定はアプリごとに保存されます。

## ビルド

macOS 14 以降を搭載した Apple シリコンの Mac が必要です。ソースからビルドするには、Xcode 26 以降で `Editroom.xcodeproj` を開き、**Editroom** スキームを実行します。生成されるアプリは `TheOne.app` です。

`./scripts/release.sh` を実行すると、アドホック署名済みで Apple の公証を受けていない DMG と SHA-256 チェックサムが `dist/` に生成されます。Magic のオンデバイスモデルには macOS 26 以降と Apple Intelligence が必要です。

## ライセンス

TheOne は Wonder Assembly LLC の [Editroom](https://github.com/robbietilton/Editroom) を基にしています。元の著作権表示と MIT ライセンスは [LICENSE](LICENSE) に収録され、アプリにも同梱されています。

[FFmpeg](Vendor/ffmpeg/README.md) は別の実行ファイルとして動作し、GNU LGPL 2.1 以降で提供されます。
