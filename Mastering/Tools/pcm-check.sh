#!/bin/bash
# Run a new application process and use a clean home for every render.
set -euo pipefail
cd "$(dirname "$0")/../.."
candidate=${1:?candidate self-test directory}
app="$candidate/Derived/Build/Products/Release/TheOne.app/Contents/MacOS/TheOne"
test -x "$app"
mkdir -p build/p6
root=$(mktemp -d "$PWD/build/p6/pcm.XXXXXX")
echo "$root"
input="$candidate/input"
if [[ ${2:-} == mono ]]; then
  mkdir "$root/input"
  ffmpeg -v error -i "$input/a_clip.mp4" -c:v copy -ac 1 -ar 44100 -c:a aac "$root/input/a_clip.mp4"
  ffmpeg -v error -i "$input/b_tone.wav" -ac 1 -ar 44100 "$root/input/b_tone.wav"
  input="$root/input"
fi
for i in {1..5}; do
  run="$root/$i"
  mkdir -p "$run"/{home,out}
  log="$run/selftest.log"
  HOME="$run/home" CFFIXED_USER_HOME="$run/home" THEONE_PCM_TEST=1 \
    "$app" --selftest "$input" "$run/out" >"$log" 2>&1 || { tail -30 "$log"; exit 1; }
  grep -qx 'PCM OK' "$log" || { tail -20 "$log"; exit 1; }
done
python3 - "$root" <<'PY'
import array, hashlib, math, re, subprocess, sys
from pathlib import Path

def read(path):
    pcm = array.array('f', subprocess.check_output(['ffmpeg', '-v', 'error', '-i', path, '-f', 'f32le', '-']))
    if len(pcm) != round((4.5 if path.stem == 'master' else 4)*48000)*2 or not all(map(math.isfinite, pcm)):
        raise ValueError(path)
    return pcm

def amplitude(pcm, hz, start, stop):
    samples = pcm[2*round(start*48000):2*round(stop*48000):2]
    step = 2*math.pi*hz/48000
    return 2*math.hypot(sum(x*math.sin(i*step) for i,x in enumerate(samples)),
                        sum(x*math.cos(i*step) for i,x in enumerate(samples)))/len(samples)

root = Path(sys.argv[1])
failed = []
for name in ('edit', 'ducked', 'fixed', 'loud_14', 'crossfade', 'master'):
    runs = [read(root/str(i)/'out'/(name+'.wav')) for i in range(1,6)]
    variants = len({hashlib.sha256(p).digest() for p in runs})
    print(name, 'PCM variants', variants)
    if variants != 1:
        failed.append(name)
    pcm = runs[0]
    if name in ('master', 'loud_14'):
        path = root/'1'/'out'/(name+'.wav')
        log = subprocess.run(['ffmpeg','-hide_banner','-nostats','-i',path,'-af','ebur128=peak=true','-f','null','-'],
                             text=True, stderr=subprocess.PIPE, check=True).stderr.split('Summary:')[-1]
        level = float(re.search(r'I:\s+([-.0-9]+) LUFS', log)[1])
        peak = float(re.search(r'Peak:\s+([-.0-9]+)', log)[1])
        print(name, level, 'LUFS', peak, 'dBTP')
        if abs(level+14) > 0.2 or peak > -1:
            failed.append(name+' level')
    if name == 'edit':
        edit = pcm
        for start in (2.1, 2.5, 2.85):
            tone = amplitude(pcm, 1000, start, start+0.1)
            if tone < 0.02 or amplitude(pcm, 4000, start, start+0.1) > tone/10:
                failed.append('pitch at '+str(start))
    if name == 'ducked' and amplitude(pcm,440,1.2,1.6) >= amplitude(edit,440,1.2,1.6)*0.2:
        failed.append('ducking depth')
    if name == 'crossfade' and amplitude(pcm,1000,1.45,1.55) < 0.02:
        failed.append('crossfade midpoint')
if failed:
    raise SystemExit('PCM failures '+str(failed))
PY
