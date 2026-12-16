#!/bin/bash
# Build a self-test-only copy with isolated preferences, leaving the installed app alone.
set -euo pipefail
cd "$(dirname "$0")/../.."
mode=${1:?baseline or candidate}
case "$mode" in
  baseline) rev=b7b4fd1 ;;
  candidate) rev=HEAD ;;
  *) exit 2 ;;
esac
base="$PWD/build/p6"
mkdir -p "$base"
run=$(mktemp -d "$base/$mode.XXXXXX")
echo "$run"
git rev-parse "$rev" > "$run/revision"
mkdir -p "$run"/{host,input,out,home}
git archive "$rev" Editroom Editroom.xcodeproj Vendor Info.plist LICENSE | tar -xf - -C "$run/host"
if [[ "$mode" == candidate ]]; then
  rsync -a Editroom/ "$run/host/Editroom/"
fi
ffmpeg -v error -f lavfi -i 'testsrc2=s=640x360:r=30:d=12' -f lavfi -i 'sine=f=1000:r=48000:d=12' \
  -ac 2 -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a aac "$run/input/clip.mp4"
ffmpeg -v error -f lavfi -i 'sine=f=440:r=48000:d=12' -ac 2 "$run/input/music.wav"
bash Mastering/Tools/legacy-fixtures.sh "$run"
# Muting here only changes the test renderer, never system volume.
sed -i '' 's/lane.renderer.enqueue(h.buffer)/lane.renderer.isMuted = true; lane.renderer.enqueue(h.buffer)/' "$run/host/Editroom/Engine/AudioStream.swift"
xcodebuild -quiet -project "$run/host/Editroom.xcodeproj" -scheme Editroom -configuration Release \
  -derivedDataPath "$run/Derived" CODE_SIGN_IDENTITY=- PRODUCT_BUNDLE_IDENTIFIER="local.theone.check.$mode" \
  SWIFT_COMPILATION_MODE=singlefile SWIFT_ACTIVE_COMPILATION_CONDITIONS=ENABLE_SELFTEST build >"$run/build.log" 2>&1 || {
  grep 'error:' "$run/build.log" | grep -v 'exit code 0' | head -12 | cut -c1-300
  exit 1
}
# The upstream language assertion expects the English display name for Vietnamese.
set -- --selftest "$run/input" "$run/out"
if [[ "$mode" == baseline ]]; then set -- "$@" -AppleLocale en_US -AppleLanguages '(en)'; fi
if [[ "$mode" == candidate ]]; then export THEONE_REPEAT_FADE=1; fi
export CFFIXED_USER_HOME="$run/home"
export HOME="$run/home"
/usr/bin/time -l "$run/Derived/Build/Products/Release/TheOne.app/Contents/MacOS/TheOne" \
  "$@" >"$run/selftest.log" 2>&1
grep -E 'FAIL|SELFTEST|EQUALIZER|maximum resident' "$run/selftest.log" | cut -c1-180
grep -qx 'SELFTEST OK' "$run/selftest.log"
