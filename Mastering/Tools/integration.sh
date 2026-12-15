#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
base="$PWD/build/p2"
host="$base/host"
mkdir -p "$host" "$base/input"
rsync -a --delete Editroom/ "$host/Editroom/"
cp Mastering/Tests/Integration/SelfTest.swift "$host/Editroom/App/SelfTest.swift"
cp -R Editroom.xcodeproj Vendor Info.plist LICENSE "$host/"
config=Debug
if [[ "${THEONE_TEST_TRANSPORT:-0}" == 1 ]]; then
  config=Release
  # Mute only this test process, leaving the system output and the installed app untouched.
  sed -i '' 's/lane.renderer.enqueue(h.buffer)/lane.renderer.isMuted = true; print("PACKET", h.render.seconds, h.length.seconds, (h.render - synchronizer.currentTime() - latency).seconds, live != nil); lane.renderer.enqueue(h.buffer)/' "$host/Editroom/Engine/AudioStream.swift"
fi
xcodebuild -quiet -project "$host/Editroom.xcodeproj" -scheme Editroom -configuration "$config" \
  -derivedDataPath "$base/Derived" CODE_SIGN_IDENTITY=- build > "$base/build.log" 2>&1 || {
  grep 'error:' "$base/build.log" | grep -v 'exit code 0' | head -12 | cut -c1-300
  exit 1
}
rm -f "$base/input/voice.aiff"
say -v Meijia -o "$base/input/voice.aiff" '今天我們在這裡，聽見兩條音軌的聲音。'
ffmpeg -v error -y -i "$base/input/voice.aiff" -ar 48000 "$base/input/voice.wav"
ffmpeg -v error -y -f lavfi -i 'aevalsrc=0.14*sin(440*PI*t)+0.12*sin(880*PI*t)+0.05*sin(13000*PI*t)|0.13*sin(440*PI*t)+0.11*sin(1320*PI*t)+0.04*sin(13000*PI*t):s=48000:d=6' "$base/input/music.wav"
ffmpeg -v error -y -f lavfi -i 'aevalsrc=0.2*sin(120*PI*t)|0.18*sin(120*PI*t):s=44100:d=4' "$base/input/reference.wav"
ffmpeg -v error -y -i "$base/input/music.wav" -af volume=-12dB -ar 44100 "$base/input/intro.wav"
out=$(mktemp -d "$base/check.XXXXXX")
echo "$out"
"$base/Derived/Build/Products/$config/TheOne.app/Contents/MacOS/TheOne" --selftest "$base/input" "$out" | tee "$out/test.log" | grep -v '^PACKET '
grep -qx 'P2 OK' "$out/test.log" || { echo 'Self-test ended before completion'; exit 1; }
if [[ "$config" == Release ]]; then
  python3 - "$out/test.log" <<'CHECK'
import sys
trace = open(sys.argv[1]).read().split("Begin transport")[1].split("End transport")[0]
packets = [r.split() for r in trace.splitlines() if r.startswith("PACKET ")]
# A paused prime can be flushed and replaced on start. Check from the final zero-time
# packet through every update and the completion of loudness calibration.
assert packets and float(packets[0][1]) == 0
# Devices with longer latency may need more than one packet for a paused prime.
restart = max(i for i, row in enumerate(packets) if float(row[1]) == 0)
if restart:
    prime = packets[:restart]
    assert all(row[-1] == "false" and float(row[3]) <= 0.06 for row in prime)
    assert [row[1:3] for row in prime] == [row[1:3] for row in packets[restart:2*restart]]
    packets = packets[restart:]
live = [r for r in packets if r[-1] == 'true']
assert len(live) > 100
gaps = [float(b[1])-float(a[1])-float(a[2]) for a,b in zip(packets,packets[1:])]
ahead = [float(r[3]) for r in packets if float(r[1]) > .35]
print("Live packets", len(live), "gap range", min(gaps), max(gaps), "min lead", min(ahead))
assert max(map(abs,gaps)) < 1.1/48000 and min(ahead) > 0
CHECK
fi
python3 Mastering/Tools/verify_mix.py "$out"
