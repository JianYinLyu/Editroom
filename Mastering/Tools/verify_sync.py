"""Compare decoded 1.5 kHz burst onsets with PTS of the actual white frames, not frame indices."""
import array
import cmath
import json
from pathlib import Path
import subprocess
import sys

run = Path(sys.argv[1])
def probe(path, selector, fields):
    return json.loads(subprocess.check_output(['ffprobe', '-v', 'error', '-select_streams', selector,
        '-show_entries', fields, '-of', 'json', path]))

def decode(path, *args):
    return subprocess.check_output(['ffmpeg', '-v', 'error', '-i', path, *args, '-'])

def onset(path):
    stream = probe(path, 'a:0', 'stream=start_time,sample_rate')['streams'][0]
    assert stream['sample_rate'] == '48000'
    start = float(stream.get('start_time', 0))
    audio = array.array('f')
    audio.frombytes(decode(path, '-map', '0:a:0', '-ac', '1', '-f', 'f32le'))
    # Two periods per window. At the half-amplitude boundary the window is centered on the onset.
    weights = [cmath.exp(-2j * cmath.pi * 1500 * i / 48000) for i in range(64)]
    def strength(n):
        return abs(sum(x * y for x, y in zip(audio[n-32:n+32], weights)))
    events = []
    for sec in [1, 6, 11]:
        mid = round((sec-start)*48000)
        low = max(strength(k) for k in range(mid-3600, mid-1600, 32))
        high = max(strength(k) for k in range(mid+480, mid+1600, 32))
        assert high > 4 * low, (path, low, high)
        sample = next(k for k in range(mid-1440, mid+1440) if strength(k) >= (low+high)/2)
        events.append(start + sample / 48000)
    return events

def flashes(path):
    times = probe(path, 'v:0', 'frame=best_effort_timestamp_time')['frames']
    pixels = decode(path, '-map', '0:v:0', '-vf', 'scale=1:1', '-fps_mode', 'passthrough', '-pix_fmt', 'gray', '-f', 'rawvideo')
    assert len(times) == len(pixels) == 360
    events = [float(f['best_effort_timestamp_time']) for f, v in zip(times, pixels) if v > 200]
    assert len(events) == 3
    return events

def check(name, video, audio):
    pts = flashes(video)
    sound = onset(audio)
    delta = [round((a-v)*48000) for a, v in zip(sound, pts)]
    print(name, 'flash PTS', pts, 'audio offsets (frames)', delta)
    assert max(abs(a-b) for a, b in zip(pts, (1, 6, 11))) < 0.0001
    assert max(map(abs, delta)) <= 240

check('fixture', run/'input/clip.mp4', run/'input/music.wav')
for count in [1, 4, 8]:
    output = run/'out'/f'video-{count}.mp4'
    check(output.name, output, output)
