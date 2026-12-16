"""Independent diagnostics. Do not override the strict PCM comparison in verify_release."""
import array
import hashlib
import re
import subprocess
import sys
from pathlib import Path


def read(path):
    pcm = array.array('f')
    pcm.frombytes(subprocess.check_output(['ffmpeg', '-v', 'error', '-i', path, '-map', '0:a:0', '-f', 'f32le', '-']))
    assert pcm, path
    return pcm


def meter(path):
    log = subprocess.run(['ffmpeg', '-nostats', '-hide_banner', '-i', path, '-af', 'ebur128=peak=true',
                          '-f', 'null', '-'], stderr=subprocess.PIPE, text=True, check=True).stderr
    summary = log.split('Summary:')[-1]
    level = float(re.search(r'I:\s+([-.\d]+) LUFS', summary)[1])
    peak = float(re.search(r'Peak:\s+([-.\d]+)', summary)[1])
    return level, peak


old, new, integration = map(Path, sys.argv[1:])
for source in ['a_clip.mp4', 'b_tone.wav']:
    assert (old/'input'/source).read_bytes() == (new/'input'/source).read_bytes()
for stem in ['edit', 'ducked', 'loud_14', 'crossfade']:
    name = stem + '.wav'
    a, b = (read(run/'out'/name) for run in [old, new])
    assert len(a) == len(b) == 4 * 48000 * 2
    delta = [abs(x-y) for x, y in zip(a, b)]
    left, right = (meter(run/'out'/name) for run in [old, new])
    print('DIAGNOSTIC', name, 'peak delta', max(delta), 'old/new LUFS and dBTP', left, right)
    if stem == 'crossfade':
        assert max(delta) <= 1 / 8388608
for root, name in [(new/'out', 'loud_burst'), (integration, 'transient')]:
    for ext in ['wav', 'mp4']:
        path = root/(name + '.' + ext)
        level, peak = meter(path)
        print(path.name, level, peak)
        assert abs(level + 14) <= 0.2 and peak <= -1
        assert abs(len(read(path)) // 2 - 192000) <= (0 if ext == 'wav' else 1024)
waves = [new/'out'/'crossfade.wav'] + [new/'out'/f'crossfade-{n}.wav' for n in range(2, 6)]
variants = {hashlib.sha256(read(path)).hexdigest() for path in waves}
print('Crossfade decoded PCM variants over five runs', len(variants))
assert len(variants) == 1
