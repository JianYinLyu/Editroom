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
