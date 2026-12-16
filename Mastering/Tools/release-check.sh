#!/bin/bash
# Local verification only. Do not publish or modify the installed app.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build/p6
run=$(mktemp -d "$PWD/build/p6/release.XXXXXX")
echo "$run"
xcodebuild -quiet -project Editroom.xcodeproj -scheme Editroom -configuration Release \
  -derivedDataPath "$run/Derived" CODE_SIGN_IDENTITY=- build >"$run/build.log" 2>&1
app="$run/Derived/Build/Products/Release/TheOne.app"
bin="$app/Contents/MacOS/TheOne"
codesign --verify --deep --strict "$app"
codesign -dv --verbose=2 "$app" 2>"$run/signature.log"
plutil -lint "$app/Contents/Info.plist"
plutil -p "$app/Contents/Info.plist" |grep -E 'CFBundle(Identifier|ShortVersionString|Version)|LSMinimumSystemVersion'
lipo -archs "$bin"
otool -L "$bin" | tail -n +2 >"$run/dependencies.log"
if grep -E '/Users/|/opt/homebrew|/usr/local/' "$run/dependencies.log"; then exit 1; fi
if strings "$bin" |grep -x 'THEONE_P6' >"$run/test-flag.log"; then exit 1; fi
plutil -extract 'Batch mastering' raw "$app/Contents/Resources/zh-Hant.lproj/Localizable.strings"
shasum -a 256 "$bin" >"$run/sha256"
echo 'Release structure and signature OK'
