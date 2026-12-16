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
  for i in 1 2 3 4 5; do
    out="$root"
    if [[ $i != 1 ]]; then
      out="$root/repeat-$i"
      mkdir -p "$out"
    fi
    HOME="$root/home" CFFIXED_USER_HOME="$root/home" "$root/Derived/Build/Products/Debug/TheOne.app/Contents/MacOS/TheOne" \
      --selftest "$run/input" "$out" >"$out/test.log" 2>&1
  done
done
shasum -a 256 "$run"/*/*.pcm "$run"/*/repeat-*/*.pcm > "$run/hashes"
python3 - "$run" <<'CHECK'
import array
from pathlib import Path
import sys
run = Path(sys.argv[1])
failed = []
for name in ('plain', 'eq', 'duck', 'crossfade'):
    reference = array.array('f', (run/'baseline'/(name+'.pcm')).read_bytes())
    for mode in ('baseline', 'candidate'):
        files = list((run/mode).rglob(name+'.pcm'))
        assert len(files) == 5
        peak = 0
        for path in files:
            actual = array.array('f', path.read_bytes())
            assert len(actual) == len(reference) == 384000
            peak = max(peak, max(abs(x-y) for x,y in zip(reference, actual)))
        print(mode, name, 'peak difference vs first baseline', peak)
        if peak: failed.append((mode, name))
if failed:
    sys.exit('Strict PCM mismatch: ' + str(failed))
CHECK
