#!/bin/bash
# Usage: bash Mastering/Tools/performance.sh <baseline-run> <candidate-run> <integration-output>
set -euo pipefail
cd "$(dirname "$0")/../.."
old=${1:?baseline directory}
new=${2:?candidate directory}
mix=${3:?integration output directory}
run=$(mktemp -d "$PWD/build/p6/perf.XXXXXX")
echo "$run"
mkdir -p "$run"/{input,out,home}
if [[ "${THEONE_SYNC:-0}" == 1 ]]; then
  bash Mastering/Tools/sync-fixture.sh "$run/input"
else
  cp "$new"/input/{clip.mp4,music.wav} "$run/input/"
fi
cp "$mix/mix-24.wav" "$run/input/mix.wav"
for type in song original; do
  if [[ "$type" == song ]]; then source=${THEONE_TEST_SONG:-}; else source=${THEONE_TEST_ORIGINAL:-}; fi
  if [[ -n "$source" ]]; then
    ffmpeg -v error -i "$source" -vn -map_metadata -1 -ar 48000 -ac 2 -c:a pcm_s24le "$run/input/$type.wav"
  fi
done
shasum -a 256 "$run"/input/* >"$run/hashes"
(sw_vers; sysctl machdep.cpu.brand_string hw.memsize; xcodebuild -version; ffmpeg -version |head -1
 system_profiler SPAudioDataType |grep -B2 'Default Output Device: Yes' || true) >"$run/system.log"
test -f "$old/out/selftest.room"
export HOME="$run/home" CFFIXED_USER_HOME="$run/home"
export THEONE_LEGACY_DOCUMENT="$old/out/selftest.room" THEONE_P6=1
/usr/bin/time -l "$new/Derived/Build/Products/Release/TheOne.app/Contents/MacOS/TheOne" \
  --selftest "$run/input" "$run/out" >"$run/performance.log" 2>&1 || {
  tail -40 "$run/performance.log" |cut -c1-200
  exit 1
}
grep -E '^(PERF |P6 |LEGACY |SKIP )' "$run/performance.log"
grep -qx 'P6 OK' "$run/performance.log"
if [[ "${THEONE_SYNC:-0}" == 1 ]]; then
  python3 Mastering/Tools/verify_sync.py "$run" | tee "$run/sync.log"
fi
python3 Mastering/Tools/verify_release.py "$old" "$new" "$run" | tee "$run/check.log"
