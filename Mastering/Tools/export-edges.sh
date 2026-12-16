#!/bin/bash
# Run against the isolated ENABLE_SELFTEST build from legacy-check.sh candidate.
set -euo pipefail
cd "$(dirname "$0")/../.."
candidate=${1:?candidate self-test directory}
app="$candidate/Derived/Build/Products/Release/TheOne.app/Contents/MacOS/TheOne"
test -x "$app"
mkdir -p build/p6
root=$(mktemp -d "$PWD/build/p6/edges.XXXXXX")
echo "$root"
for i in {1..5}; do
  run="$root/$i"
  mkdir -p "$run"/{home,out}
  log="$run/selftest.log"
  HOME="$run/home" CFFIXED_USER_HOME="$run/home" THEONE_EDGE_TEST=1 \
    "$app" --selftest "$candidate/input" "$run/out" >"$log" 2>&1 || { tail -30 "$log"; exit 1; }
  grep -qx 'EDGE OK' "$log" || { tail -30 "$log"; exit 1; }
  python3 - "$run/out" <<'PY'
import array
import json
import math
from pathlib import Path
import subprocess
import sys

out = Path(sys.argv[1])
for name in ('range.wav', 'eq.wav', 'range.mp4', 'eq.mp4'):
    path = out / name
    streams = json.loads(subprocess.check_output(
        ['ffprobe', '-v', 'error', '-show_streams', '-of', 'json', path]))['streams']
    expected = ['audio', 'video'] if name.endswith('.mp4') else ['audio']
    if sorted(s['codec_type'] for s in streams) != expected:
        raise SystemExit(f'{name}: unexpected streams')
    for stream in streams:
        end = float(stream.get('start_time', 0)) + float(stream['duration'])
        if abs(end - 1.5) > 1 / 48000:
            raise SystemExit(f'{name}: {stream["codec_type"]} ends at {end}')
    # A container-only trim can hide extra encoded samples. Check decoded PCM too.
    audio = subprocess.check_output(['ffmpeg', '-v', 'error', '-xerror', '-i', path,
                                     '-map', '0:a:0', '-f', 'f32le', '-'])
    if len(audio) != 72000 * 2 * 4:
        raise SystemExit(f'{name}: expected 72,000 stereo frames, got {len(audio) // 8}')

def decode(name):
    data = subprocess.check_output(['ffmpeg', '-v', 'error', '-i', out / name, '-f', 'f32le', '-'])
    pcm = array.array('f', data)[::2]
    if len(pcm) != 4 * 48000 or not all(map(math.isfinite, pcm)):
        raise SystemExit(f'{name}: invalid PCM')
    return pcm

# The foreground is 440 Hz. Measure just the 1 kHz bed during its steady portion.
def bed(pcm, start):
    samples = pcm[start:start+24000]
    return math.hypot(*(sum(v * fn(i * math.pi / 24) for i, v in enumerate(samples))
                        for fn in (math.sin, math.cos))) * 2 / len(samples)

depths = []
for name in ('cold.wav', 'warm.wav'):
    pcm = decode(name)
    depth = 20 * math.log10(bed(pcm, 72000) / bed(pcm, 0))
    if abs(depth + 12) > 0.2:
        raise SystemExit(f'{name}: ducking depth {depth} dB')
    depths.append(depth)
if abs(depths[0] - depths[1]) > 0.01:
    raise SystemExit(f'Cold/warm mismatch {depths}')
print('Range 1.500 s, ducking dB (cold, warm)', depths)
PY
done
