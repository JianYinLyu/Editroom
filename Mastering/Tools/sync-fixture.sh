#!/bin/bash
# Three one-frame flashes and matching 50 ms bursts at 1, 6 and 11 seconds.
set -euo pipefail
dir=${1:?isolated input folder}
ffmpeg -v error -f lavfi -i "color=c=black:s=640x360:r=30:d=12,drawbox=color=white:t=fill:enable='eq(n,30)+eq(n,180)+eq(n,330)'" \
    -c:v libx264 -preset veryfast -pix_fmt yuv420p "$dir/clip.mp4"
ffmpeg -v error -f lavfi -i "aevalsrc='0.08*sin(880*PI*t)+0.20*sin(3000*PI*t)*(between(n,48000,50399)+between(n,288000,290399)+between(n,528000,530399))':s=48000:d=12" \
    -ac 2 -c:a pcm_s24le "$dir/music.wav"
