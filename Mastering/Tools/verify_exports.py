"""Decode the stock self-test exports and check the selected range on both streams."""
from pathlib import Path
import json
import subprocess
import sys

root = Path(sys.argv[1])
log = (root / 'selftest.log').read_text().splitlines()
names = [line.removeprefix('EXPORT OK ') for line in log if line.startswith('EXPORT OK ')]
errors = []
if 'SELFTEST OK' not in log or any('FAIL' in line for line in log):
    errors.append('stock self-test')
required = {'edit_h264.mp4', 'edit_hevc_4k_web.mp4', 'edit_noaudio.mp4', 'edit.wav', 'range.mp4'}
errors.extend('missing ' + name for name in sorted(required.difference(names)))
for name in names:
    path = root / 'out' / name
    try:
        info = subprocess.check_output(['ffprobe', '-v', 'error', '-show_streams', '-of', 'json', path])
        streams = json.loads(info)['streams']
        audio = [s for s in streams if s['codec_type'] == 'audio']
        video = [s for s in streams if s['codec_type'] == 'video']
        if not audio and not video:
            errors.append(name + ' no media')
        if name == 'edit_noaudio.mp4' and (audio or not video):
            errors.append(name + ' expected video only')
        if name in ('edit_h264.mp4', 'edit_hevc_4k_web.mp4'):
            expected = ('h264', 720) if 'h264' in name else ('hevc', 2160)
            if [(v['codec_name'], v['height']) for v in video] != [expected] or [a['codec_name'] for a in audio] != ['aac']:
                errors.append(name + ' unexpected stream format')
        if name == 'range.mp4':
            if len(audio) != 1 or len(video) != 1:
                errors.append(name + ' expected one audio and one video stream')
            for stream in audio + video:
                end = float(stream['start_time']) + float(stream['duration'])
                print(name, stream['codec_name'], 'end', end)
                # The fixture cuts 1.0 to 2.5 s. Allow one video frame or AAC packet.
                tolerance = 1024 / int(stream['sample_rate']) if stream['codec_type'] == 'audio' else 1 / 30
                if abs(end - 1.5) > tolerance:
                    errors.append(f'{name} {stream["codec_name"]} end {end:.6f}s')
        subprocess.run(['ffmpeg', '-v', 'error', '-xerror', '-threads', '2', '-i', path,
                        '-map', '0:v?', '-map', '0:a?', '-f', 'null', '-'], check=True)
        print('DECODE OK', name)
    except (subprocess.CalledProcessError, ValueError, KeyError) as error:
        errors.append(f'{name} {error}')
if errors:
    raise SystemExit('Export failures ' + str(errors))
