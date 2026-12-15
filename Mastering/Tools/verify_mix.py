"""Compare the timeline render, WAV and decoded AAC. Do not treat a UI seek as sync evidence."""
import array
import json
from pathlib import Path
import re
import subprocess
import sys

folder = Path(sys.argv[1])
def run(*args):
    return subprocess.check_output(args)

def pcm(name):
    values = array.array('f')
    values.frombytes(run('ffmpeg','-v','error','-i', folder/name,'-map','0:a:0','-f','f32le','-'))
    return values

def levels(name):
    def log(filter_name):
        return subprocess.run(['ffmpeg','-nostats','-hide_banner','-i',folder/name,'-af',filter_name,
                               '-f','null','-'],stderr=subprocess.PIPE,text=True,check=True).stderr
    ebu = log('ebur128=peak=true').split('Summary:')[-1]
    loudness = float(re.search(r'I:\s+([-.\d]+) LUFS',ebu)[1])
    peak = float(re.search(r'Peak:\s+([-.\d]+)',ebu)[1])
    other = log('loudnorm=I=-16:TP=-1:print_format=json')
    stats = json.JSONDecoder().raw_decode(other[other.rindex('{'):])[0]
    print(name, 'ebu', loudness, peak, 'loudnorm', stats['input_i'], stats['input_tp'])
    assert abs(loudness+16)<=0.20001 and max(peak,float(stats['input_tp']))<=-1
    if abs(float(stats['input_i'])+16)>0.20001:
        print('REVIEW: loudnorm disagrees with the 48 kHz EBU meter')

preview = pcm('preview.caf')
assert len(preview) == 576000
assert pcm('voice.caf') == pcm('solo.caf') == pcm('muted.caf')
assert pcm('music.caf') != preview != pcm('voice.caf')
levels('preview.caf')
for bits, fmt in [(16,'pcm_s16le'), (24,'pcm_s24le'), (32,'pcm_f32le')]:
    name = f'mix-{bits}.wav'
    assert run('ffprobe','-v','error','-show_entries','stream=codec_name,sample_rate,channels',
               '-of','csv=p=0',folder/name).decode().strip() == f'{fmt},48000,2'
    samples = pcm(name)
    assert len(samples)==len(preview)
    maximum = max(abs(x-y) for x,y in zip(samples,preview))
    print(name,'max absolute error',maximum)
    assert maximum <= {16:2/32768,24:1/8388608,32:0}[bits]
    levels(name)
movie = pcm('mix.mp4')
assert abs(len(movie)-len(preview)) <= 2048
levels('mix.mp4')
# Estimate offsets around actual speech; skip AAC priming and end padding.
for start in (48000, 144000, 216000):
    def error(delay):
        return sum((movie[2*(i+delay)]-preview[2*i])**2 for i in range(start,start+12000,17))
    offset = min(range(-480,481),key=error)
    print('AAC offset at',start/48000,'seconds:',offset,'frames')
    assert abs(offset)<=240
print('P2 PCM, formats and alignment checks passed')

# P5 uses the same musical signal at two levels. Decode the published WAVs independently.
def batch_levels(paths):
    args = ['ffmpeg', '-nostats', '-hide_banner']
    for name in paths:
        stream = json.loads(run('ffprobe', '-v', 'error', '-select_streams', 'a:0', '-show_entries',
                                'stream=codec_name,sample_rate,channels,duration', '-of', 'json', folder/name))['streams'][0]
        assert stream['codec_name'] == 'pcm_s24le' and stream['sample_rate'] == '48000' and stream['channels'] == 2
        assert abs(float(stream['duration']) - 6) < 0.001
        args.extend(['-i', folder/name])
    chain = '[0:a]'
    if len(paths) == 2:
        chain = ('anullsrc=r=48000:cl=stereo:d=1.5[gap];'
                 '[0:a][gap][1:a]concat=n=3:v=0:a=1,')
    report = subprocess.run(args + ['-filter_complex', chain + 'ebur128=peak=true', '-f', 'null', '-'],
                            stderr=subprocess.PIPE, text=True, check=True).stderr.split('Summary:')[-1]
    lufs = float(re.search(r'I:\s+([-.\d]+) LUFS', report)[1])
    peak = float(re.search(r'Peak:\s+([-.\d]+)', report)[1])
    print('P5 EBU', paths, lufs, peak)
    assert peak <= -1
    return lufs

for name in ['intro - Master.wav', 'retry/music - Master.wav']:
    assert abs(batch_levels([name]) + 14) <= 0.20001
album = ['01 - intro - Master.wav', '02 - music - Master.wav']
intro, main = (batch_levels([name]) for name in album)
assert abs(main - intro - 12) < 0.21
batch_levels(album)  # Report whole-album loudness without an acceptance threshold.
