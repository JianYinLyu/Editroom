#!/bin/bash
set -euo pipefail
run=${1:?isolated test directory}
mkdir -p "$run/rot"
cp "$run/input/clip.mp4" "$run/input/a_clip.mp4"
cp "$run/input/music.wav" "$run/input/b_tone.wav"
for spec in a_main:10 c_clip:4 d_clip:3 e_clip:2; do
  ffmpeg -v error -i "$run/input/clip.mp4" -t "${spec#*:}" -c:v libx264 -preset veryfast -c:a aac "$run/input/${spec%:*}.mp4"
done
ffmpeg -v error -i "$run/input/clip.mp4" -t 3 -vf scale=1280:720 -preset veryfast -c:v libx264 -an "$run/rot/plain.mov"
ffmpeg -v error -display_rotation 90 -i "$run/rot/plain.mov" -c copy "$run/rot/tagged.mov"
shasum -a 256 "$run"/input/* "$run"/rot/* >"$run/hashes"
