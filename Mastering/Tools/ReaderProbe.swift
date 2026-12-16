import AVFoundation

// Isolate AVFoundation from both versions of the editor. No gain, EQ, limiter or writer.
func read(_ source: URL, rate: Int32, algorithm: AVAudioTimePitchAlgorithm, bits: Int, fade: Bool) throws -> Data {
    let asset = AVURLAsset(url: source)
    guard let track = asset.tracks(withMediaType: .audio).first else { throw CocoaError(.fileReadCorruptFile) }
    let edit = AVMutableComposition()
    let mix = AVMutableAudioMix()
    var lanes = [AVAudioMixInputParameters]()
    for i in 0..<(fade ? 2 : 1) {
        guard let lane = edit.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw CocoaError(.fileReadUnknown) }
        let params = AVMutableAudioMixInputParameters(track: lane)
        let start = CMTime(value: Int64(i), timescale: 1)
        let range = CMTimeRange(start: CMTime(value: Int64(2 * i), timescale: 1),
                                duration: CMTime(value: Int64(2 * rate + Int32(i)), timescale: 1))
        try lane.insertTimeRange(range, of: track, at: start)
        if rate != 1 { lane.scaleTimeRange(range, toDuration: CMTime(value: 2, timescale: 1)) }
        params.audioTimePitchAlgorithm = algorithm
        if fade {
            func amplitude(_ step: Int) -> Float {
                let x = Double(step) / 60 * (.pi / 2)
                return Float(i == 0 ? cos(x) : sin(x))
            }
            for k in 0..<60 {
                let span = CMTimeRange(start: CMTime(value: Int64(60 + k), timescale: 60),
                                       duration: CMTime(value: 1, timescale: 60))
                params.setVolumeRamp(fromStartVolume: amplitude(k), toEndVolume: amplitude(k + 1), timeRange: span)
            }
        }
        lanes.append(params)
    }
    mix.inputParameters = lanes
    let reader = try AVAssetReader(asset: edit)
    let output = AVAssetReaderAudioMixOutput(audioTracks: edit.tracks(withMediaType: .audio), audioSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: bits, AVLinearPCMIsFloatKey: bits == 32, AVLinearPCMIsNonInterleaved: false
    ])
    output.alwaysCopiesSampleData = false
    output.audioMix = mix
    output.audioTimePitchAlgorithm = algorithm
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
    var raw = Data()
    while let sample = output.copyNextSampleBuffer() {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { throw CocoaError(.fileReadCorruptFile) }
        var samples = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(block))
        let n = samples.count
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n, destination: &samples) == noErr else {
            throw CocoaError(.fileReadCorruptFile)
        }
        raw.append(contentsOf: samples)
    }
    guard reader.status == .completed, !raw.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    return raw
}

guard CommandLine.arguments.count == 2 else {
    print("Usage: ReaderProbe <legacy-check input directory>")
    exit(2)
}
let input = URL(fileURLWithPath: CommandLine.arguments[1])
for file in ["a_clip.mp4", "music.wav"] {
    for (rate, algorithm, bits, fade) in [(1, AVAudioTimePitchAlgorithm.spectral, 32, false),
        (1, .spectral, 32, true), (1, .spectral, 24, true), (2, .timeDomain, 32, false),
        (4, .spectral, 32, false), (4, .varispeed, 32, false)] {
        let runs = try (0..<5).map { _ in try read(input.appendingPathComponent(file), rate: Int32(rate),
                                                  algorithm: algorithm, bits: bits, fade: fade) }
        let bytes = (fade ? 4 : 2) * 48000 * 2 * bits / 8
        let common = min(bytes, runs.map(\.count).min()!)
        let variants = Set(runs.map { $0.prefix(common) }).count
        let first = runs.dropFirst().compactMap { other in
            (0..<common).first { runs[0][$0] != other[$0] }
        }.min()
        var maxDelta = 0.0
        if fade {
            func values(_ pcm: Data) -> [Double] {
                pcm.withUnsafeBytes { bytes in
                    stride(from: 0, to: common, by: bits/8).map { offset in
                        if bits == 32 { return Double(bytes.loadUnaligned(fromByteOffset: offset, as: Float.self)) }
                        let packed = Int32(bytes[offset]) | (Int32(bytes[offset+1]) << 8) | (Int32(bytes[offset+2]) << 16)
                        return Double((packed << 8) >> 8) / 8388608
                    }
                }
            }
            let reference = values(runs[0])
            for pcm in runs.dropFirst() {
                for (a,b) in zip(reference, values(pcm)) { maxDelta = max(maxDelta, abs(a - b)) }
            }
        }
        print(file, rate, algorithm.rawValue, bits, fade, "variants", variants, "fadePeakDelta", maxDelta,
              "firstFrame", first.map { $0 / (2 * bits / 8) } ?? -1, "frames", runs.map { $0.count / (2 * bits / 8) })
    }
}
