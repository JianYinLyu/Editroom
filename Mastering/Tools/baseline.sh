#!/bin/bash
# Original mode changes only the self-test driver. Refactor mode also overlays the P1 engine files.
set -euo pipefail
cd "$(dirname "$0")/../.."
dir="$PWD/build/p1"
mode="${1:-original}"
case "$mode" in
    original|refactor) ;;
    *) echo "usage: bash Mastering/Tools/baseline.sh [original|refactor] [input.wav]" >&2; exit 2 ;;
esac
host="$dir/probe-$mode"
rev=b7b4fd1
mkdir -p "$host"
git archive "$rev" Editroom Editroom.xcodeproj Vendor Info.plist LICENSE | tar -xf - -C "$host"
if [[ "$mode" == refactor ]]; then
    cp Editroom/Engine/{EqualizerFilter,Loudness}.swift "$host/Editroom/Engine/"
    mkdir -p "$host/Editroom/Engine/Mastering"
    cp Editroom/Engine/Mastering/*.swift "$host/Editroom/Engine/Mastering/"
fi
python3 - "$host/Editroom/App/SelfTest.swift" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
s = p.read_text()
export = s[s.index("    private static func export("):s.index("    static func run(mediaDir:")]
p.write_text("""import AppKit
@MainActor enum SelfTest {
    static func log(_ text: String) { print(text) }
    nonisolated static func runIfRequested() {
        let args = CommandLine.arguments
        guard args.count == 4, args[1] == "--selftest" else { return }
        let mediaDir = URL(fileURLWithPath: args[2])
        let outDir = URL(fileURLWithPath: args[3])
        Task { @MainActor in
            await BaseVideo.load()
            let media = MediaStore()
            guard let asset = await media.importFile(mediaDir) else { exit(2) }
            var p = Project()
            p.assets = [asset]
            p.clips = [Clip(trackID: p.audioTracks[0].id, kind: .audio, assetID: asset.id, start: 0, duration: asset.duration)]
            var settings = ExportSettings()
            settings.format = .wav
            settings.loudness = -14
            for i in 1...5 {
                let url = outDir.appendingPathComponent("baseline-" + String(i) + ".wav")
                guard await export(p, media, settings, to: url) else { exit(3) }
            }
            exit(0)
        }
    }
""" + export + "}\n")
PY
xcodebuild -quiet -project "$host/Editroom.xcodeproj" -scheme Editroom -configuration Debug \
  -derivedDataPath "$dir/ProbeDerived-$mode" \
  CODE_SIGN_IDENTITY=- build > "$dir/probe-$mode.log" 2>&1 || { tail -40 "$dir/probe-$mode.log"; exit 1; }
input="${2:-$dir/source.wav}"
test -f "$input"
out=$(mktemp -d "$dir/$mode.XXXXXX")
echo "$out"
"$dir/ProbeDerived-$mode/Build/Products/Debug/TheOne.app/Contents/MacOS/TheOne" --selftest "$input" "$out"
