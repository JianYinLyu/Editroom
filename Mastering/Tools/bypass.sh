#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build/p6
run=$(mktemp -d "$PWD/build/p6/bypass.XXXXXX")
echo "$run"
mkdir -p "$run/input"
ffmpeg -v error -f lavfi -i 'sine=f=440:r=48000:d=6' -ac 2 "$run/input/music.wav"
ffmpeg -v error -f lavfi -i 'sine=f=110:r=48000:d=6' -ac 2 "$run/input/bed.wav"
ffmpeg -v error -f lavfi -i 'testsrc2=s=320x180:r=30:d=6' -c:v libx264 -preset veryfast "$run/input/picture.mp4"
for mode in baseline candidate; do
  root="$run/$mode"
  mkdir -p "$root"/{host,home}
  rev=b7b4fd1
  if [[ "$mode" == candidate ]]; then rev=HEAD; fi
  git archive "$rev" Editroom Editroom.xcodeproj Vendor Info.plist LICENSE | tar -xf - -C "$root/host"
  if [[ "$mode" == candidate ]]; then rsync -a Editroom/ "$root/host/Editroom/"; fi
  cp Mastering/Tests/Legacy/SelfTest.swift "$root/host/Editroom/App/SelfTest.swift"
  xcodebuild -quiet -project "$root/host/Editroom.xcodeproj" -scheme Editroom -configuration Debug \
    -derivedDataPath "$root/Derived" CODE_SIGN_IDENTITY=- PRODUCT_BUNDLE_IDENTIFIER="local.theone.bypass.$mode" \
    build >"$root/build.log" 2>&1 || { grep 'error:' "$root/build.log" | grep -v 'exit code 0'|head -8; exit 1; }
  HOME="$root/home" CFFIXED_USER_HOME="$root/home" "$root/Derived/Build/Products/Debug/TheOne.app/Contents/MacOS/TheOne" \
    --selftest "$run/input" "$root" >"$root/test.log" 2>&1
done
shasum -a 256 "$run"/*/*.pcm > "$run/hashes"
for name in plain eq duck crossfade; do
  cmp "$run/baseline/$name.pcm" "$run/candidate/$name.pcm"
  echo "PASS $name"
done
