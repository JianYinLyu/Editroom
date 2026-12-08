#!/bin/bash
# Build the ad-hoc signed Traditional Chinese community DMG on an Apple silicon Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist
work=$(mktemp -d "${TMPDIR:-/tmp}/editroom-release.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

project=(-project Editroom.xcodeproj -scheme Editroom -configuration Release
  -destination generic/platform=macOS
  ARCHS=arm64 CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=)
xcodebuild "${project[@]}" -quiet build
xcodebuild "${project[@]}" -showBuildSettings -json > "$work/settings.json"
products=$(plutil -extract 0.buildSettings.TARGET_BUILD_DIR raw "$work/settings.json")
stage="$work/stage"
app="$stage/Editroom.app"
mkdir "$stage"
ditto "$products/Editroom.app" "$app"
codesign --verify --deep --strict "$app"
# Exercise dyld on the packaged executable. A valid code signature alone cannot catch load failures.
"$app/Contents/MacOS/Editroom" --mcp </dev/null
test -s "$app/Contents/Resources/zh-Hant.lproj/Localizable.strings"
test -x "$app/Contents/MacOS/ffmpeg"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
name="Editroom-$version-zh-Hant-arm64.dmg"
ln -s /Applications "$stage/Applications"
hdiutil create -quiet -volname "Editroom" -srcfolder "$stage" -fs HFS+ -format UDZO "$work/$name"
hdiutil verify -quiet "$work/$name"
mv -f "$work/$name" "dist/$name"
shasum -a 256 "dist/$name"
