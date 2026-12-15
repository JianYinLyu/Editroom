"""Render P1 and measure all decoded outputs using both Swift and FFmpeg."""
import argparse
import csv
import hashlib
import json
import subprocess
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("original", type=Path, help="baseline.sh output directory")
parser.add_argument("--refactor", type=Path, help="refactor-mode WAV export directory")
args = parser.parse_args()
root = Path(__file__).resolve().parents[2]
build = root / "build/p1"
render = build / "render"
engine = root / "Editroom/Engine"
subprocess.run(["swiftc", "-O", *sorted((engine/"Mastering").glob("*.swift")),
                engine/"Limiter.swift", root/"Mastering/Tools/Render/main.swift", "-o", render], check=True)


def ff(*options, data=None):
    return subprocess.run(["ffmpeg", "-v", "error", *options], input=data,
                          stdout=subprocess.PIPE, check=True).stdout


def decode(path):
    return ff("-i", path, "-f", "f32le", "-")


def inspect(label, path, target=None):
    raw = decode(path)
    metadata = json.loads(subprocess.check_output([
        "ffprobe", "-v", "error", "-show_streams", "-of", "json", path]))["streams"][0]
    if metadata["sample_rate"] != "48000" or metadata["channels"] != 2 or len(raw) != len(source):
        raise ValueError(f"Format or length mismatch: {path}")
    log = subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-i", path, "-af",
                          "loudnorm=I=-14:TP=-1:print_format=json", "-f", "null", "-"],
                         stderr=subprocess.PIPE, text=True, check=True).stderr
    stats, _ = json.JSONDecoder().raw_decode(log[log.rindex("{"):])
    lu, tp = float(stats["input_i"]), float(stats["input_tp"])
    swift_lu, swift_tp = map(float, subprocess.check_output([render, "measure"], input=raw).split())
    row = [label, metadata["codec_name"], len(raw)//8, target, lu, tp, round(swift_lu, 3),
           round(swift_tp, 3), hashlib.sha256(raw).hexdigest()]
    print(*row[:8])
    rows.append(row)
    if label.startswith(("swift-", "baseline-", "refactor-")) and label != "swift-neutral":
        bad_level = target is not None and max(abs(lu-target), abs(swift_lu-target)) > 0.200001
        if bad_level or max(tp, swift_tp) > -1:
            failures.append(label)
    return raw


source = decode(build/"source.wav")
rows, failures = [], []
inspect("source", build/"source.wav")
originals = [inspect(f"baseline-{i}", args.original/f"baseline-{i}.wav", -14) for i in range(1,6)]
if len(set(originals)) != 1:
    failures.append("original repeatability")
if args.refactor:
    for i in range(1, 6):
        raw = inspect(f"refactor-{i}", args.refactor/f"baseline-{i}.wav", -14)
        if raw != originals[i-1]:
            failures.append(f"refactor-{i} changed PCM")
for name, preset in json.loads((build/"presets.json").read_text()).items():
    target = preset["targetIntegratedLufs"] if preset["targetLoudnessEnabled"] else None
    for reference in ["standard-v1", "super-v1"]:
        label = f"{reference}-{name}"
        inspect(label, build/f"{label}.wav", target)
    path = build/f"swift-{name}.wav"
    raw = subprocess.check_output([render, json.dumps(preset)], input=source)
    ff("-y", "-f", "f32le", "-ar", "48000", "-ac", "2", "-i", "-", "-c:a", "pcm_f32le", path, data=raw)
    if inspect(path.stem, path, target) != source and name == "neutral":
        failures.append("neutral changed")
with (build/"measurements.csv").open("w", newline="") as dest:
    writer = csv.writer(dest, lineterminator="\n")
    writer.writerow(["case", "codec", "frames", "target", "ffmpeg_lufs", "ffmpeg_dbtp",
                     "swift_lufs", "swift_dbtp", "decoded_f32le_sha256"])
    writer.writerows(rows)
if failures:
    raise SystemExit(f"Failed: {failures}")
