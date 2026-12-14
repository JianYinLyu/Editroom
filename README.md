[English](README.md) · [繁體中文](README.zh-Hant.md) · [简体中文](README.zh-Hans.md) · [日本語](README.ja.md) · [Tiếng Việt](README.vi.md)

# <img src="docs/icon.png" width="48" height="48" align="absmiddle" alt=""> TheOne — Video & Audio Editor for Mac

[Website](https://jianyinlyu.github.io/TheOne/?lang=en) · [Download Preview 2](https://github.com/JianYinLyu/TheOne/releases/tag/theone-v1.3.7-preview.2)

TheOne is an open-source macOS editor for cutting video, mixing sound, grading footage, and exporting a finished edit from one timeline.

## What you can do

- Edit multiple video and audio tracks with ripple edits, markers, transitions, speed ramps, text, and captions.
- Grade clips with color wheels and LUTs, then add grain, masks, or blend modes.
- Mix music and dialog with track controls, meters, EQ, voice isolation, and loudness targets.
- Search footage by scenes or speech and export at horizontal, vertical, or square aspect ratios.
- Use Magic with your Mac’s on-device model or connect Claude, ChatGPT/Codex, or Gemini through their respective tools.

## Languages

The interface is available in English, Traditional Chinese, Simplified Chinese, Japanese, and Vietnamese. TheOne follows the preferred language macOS supplies for the app.

## Install

Download the [TheOne preview](https://github.com/JianYinLyu/TheOne/releases/tag/theone-v1.3.7-preview.2) and drag TheOne into Applications. This locally signed build hasn’t been notarized by Apple. macOS may block it on first launch. The release includes a SHA-256 checksum.

TheOne can open existing Editroom `.room` and Cut and Play `.cutplay` projects. The two apps can be installed side by side and store their settings independently.

## Build

Use an Apple silicon Mac running macOS 14 or later. To build from source, open `Editroom.xcodeproj` in Xcode 26 or later and run the **Editroom** scheme. The built app is `TheOne.app`.

Run `./scripts/release.sh` to build a locally signed, unnotarized DMG and its SHA-256 checksum in `dist/`. The local Magic model requires Apple Intelligence on macOS 26 or later.

## License

TheOne is based on [Editroom](https://github.com/robbietilton/Editroom) by Wonder Assembly LLC. The original copyright notice and the MIT license are in [LICENSE](LICENSE) and ship with the app.

The app runs [FFmpeg](Vendor/ffmpeg/README.md) as a separate executable under the GNU LGPL 2.1 or later.
