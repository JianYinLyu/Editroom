import Foundation

// Read 48 kHz interleaved stereo Float32 from stdin and emit the same format on stdout.
struct ReferencePreset: Decodable {
    let bass, warmth, clarity, width, loudness, harshness, targetIntegratedLufs: Double
    let targetLoudnessEnabled: Bool
}

let args = CommandLine.arguments
guard args.count == 2 else { exit(2) }
let data = FileHandle.standardInput.readDataToEndOfFile()
guard !data.isEmpty, data.count.isMultiple(of: 8) else { throw MasteringError.invalidPCM }
var pcm = [Float](repeating: 0, count: data.count / 4)
_ = pcm.withUnsafeMutableBytes { data.copyBytes(to: $0) }
if args[1] == "measure" {
    guard let m = OfflineMaster.measure(pcm) else { throw MasteringError.insufficientSignal }
    print(m.lufs, m.truePeakDB)
} else {
    let p = try JSONDecoder().decode(ReferencePreset.self, from: Data(args[1].utf8))
    let settings = MasteringSettings(
        bass: p.bass, warmth: p.warmth, clarity: p.clarity, width: p.width,
        density: p.loudness, harshness: p.harshness)
    var out = try OfflineMaster.render(pcm, settings: settings)
    if p.targetLoudnessEnabled {
        out = try OfflineMaster.calibrate(out, target: p.targetIntegratedLufs).pcm
    } else if settings != MasteringSettings() {
        out = try OfflineMaster.limit(out)
    }
    out.withUnsafeBytes { FileHandle.standardOutput.write(Data($0)) }
}
