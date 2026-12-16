"""Validate isolated release runs. Never interpret a zero process exit as a test pass."""
import array
import hashlib
import math
import json
import re
import subprocess
import sys
from pathlib import Path

old, new, perf = map(Path, sys.argv[1:])
errors = []

def check(condition, label):
    print('PASS' if condition else 'FAIL', label)
    if not condition:
        errors.append(label)

def digest(path, pcm=False):
    if pcm:
        data = subprocess.check_output(['ffmpeg', '-v', 'error', '-i', path, '-map', '0:a:0', '-f', 'f32le', '-'])
        if not data:
            raise ValueError('Empty decoded stream')
    else:
        data = path.read_bytes()
    return hashlib.sha256(data).hexdigest()

def meter(path, reverse=False, comparison=False):
    def measure(filters):
        return subprocess.run(['ffmpeg', '-nostats', '-hide_banner', '-i', path, '-af',
            ('areverse,' if reverse else '') + filters, '-f', 'null', '-'], check=True,
            text=True, stderr=subprocess.PIPE).stderr
    summary = measure('ebur128=peak=true').split('Summary:')[-1]
    loudness = float(re.search(r'I:\s+([-.\d]+) LUFS', summary)[1])
    peak = float(re.search(r'Peak:\s+([-.\d]+)', summary)[1])
    print('EBU', path.name, loudness, peak)
    if comparison:
        # Compare reported INPUT only. Fixed parameters select the linear code path.
        for mode, params in [('dynamic', ''), ('linear', ':linear=true:measured_I=-16:measured_TP=-4:measured_LRA=4:measured_thresh=-26')]:
            log = measure('loudnorm=I=-16:TP=-1:LRA=11:print_format=json' + params)
            result = json.JSONDecoder().raw_decode(log[log.rindex('{'):])[0]
            print('PROBE', mode, 'reverse', reverse, result['input_i'], result['input_tp'])
            check(result['normalization_type'] == mode, mode + ' mode')
    return loudness, peak

for f in ('clip.mp4', 'music.wav', 'a_clip.mp4', 'a_main.mp4', 'b_tone.wav', 'c_clip.mp4', 'd_clip.mp4', 'e_clip.mp4'):
    check(digest(old/'input'/f) == digest(new/'input'/f), 'same input ' + f)
for run in (old, new):
    lines = (run/'selftest.log').read_text().splitlines()
    print(run.name, [line[:90] for line in lines if 'FAIL' in line])
    check('SELFTEST OK' in lines and not any('FAIL' in line for line in lines), run.name + ' stock checks')
# These two deliberately change gain. Verify against the target, not old off-target PCM.
for ext in ('wav', 'mp4'):
    name = 'loud_burst.' + ext
    before, _ = meter(old/'out'/name)
    after, peak = meter(new/'out'/name)
    print('CALIBRATION', name, before, after, peak)
    check(abs(after+14) <= 0.20001 and peak <= -1, name + ' corrected output')
for f in ('edit.wav', 'crossfade.wav', 'ducked.wav', 'loud_14.wav',
          'tone_0db.wav', 'tone_plus6.wav', 'tone_minus12.wav'):
    a, b = old/'out'/f, new/'out'/f
    same = a.exists() and b.exists() and digest(a, True) == digest(b, True)
    check(same, 'decoded legacy PCM ' + f)
    if not same and a.exists() and b.exists():
        def samples(path):
            data = array.array('f')
            data.frombytes(subprocess.check_output(['ffmpeg','-v','error','-i',path,'-f','f32le','-']))
            return data
        x, y = samples(a), samples(b)
        delta = [abs(l-r) for l,r in zip(x,y)]
        if delta:
            print('DIFF', f, len(x)//2, len(y)//2, 'peak', max(delta),
                  'rms dBFS', 10*math.log10(max(1e-20, sum(v*v for v in delta)/len(delta))))

log = (perf/'performance.log').read_text().splitlines()
check('LEGACY ROUNDTRIP OK' in log and 'P6 OK' in log, 'legacy decode and P6 completion')
rows = [line.split() for line in log if line.startswith('PERF ')]
check(len(rows) == 6 and {r[1] for r in rows} == {f'{mode}-{n}' for n in (1,4,8)
    for mode in ('audio', 'video')}, 'six performance cases')
for row in rows:
    name = row[1]
    path = perf/'out'/(name + ('.mp4' if name.startswith('video') else '.wav'))
    info = json.loads(subprocess.check_output(['ffprobe','-v','error','-show_streams','-of','json',path]))
    types = sorted(s['codec_type'] for s in info['streams'])
    check(types == (['audio','video'] if name.startswith('video') else ['audio']), name + ' streams')
    audio = next(s for s in info['streams'] if s['codec_type'] == 'audio')
    check(abs(float(audio['duration']) - 12) < 0.05 and audio['channels'] == 2 and audio['sample_rate'] == '48000',
          name + ' audio duration and format')
    loudness, peak = meter(path)
    check(abs(loudness + 14) <= .20001 and peak <= -1, name + ' EBU')
for source in sorted((perf/'input').glob('*.wav')):
    hashes = set()
    for i in range(1, 6):
        path = perf/'out'/f'repeat-{source.stem}-{i}.wav'
        if not path.exists():
            check(False, 'missing ' + path.name)
            continue
        hashes.add(digest(path, True))
        loudness, peak = meter(path)
        check(abs(loudness + 14) <= .20001 and peak <= -1, path.name + ' EBU')
    check(len(hashes) == 1, source.name + ' identical PCM over five runs')
for reverse in (False, True):
    meter(perf/'input'/'mix.wav', reverse, True)
print('Release check failures', errors)
sys.exit(bool(errors))
