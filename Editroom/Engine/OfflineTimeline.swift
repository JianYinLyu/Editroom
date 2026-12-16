import AVFoundation

/// For steady edits, render each automated segment against the composition's sample clock.
/// Keep the original track IDs so EQ, track grouping and headroom still apply downstream.
enum OfflineTimeline {
    private static let hz: CMTimeScale = 48000
    private static func frame(_ t: CMTime) -> Int {
        Int(CMTimeConvertScale(t, timescale: hz, method: .roundHalfAwayFromZero).value)
    }

    static func needsRender(_ project: Project) -> Bool {
        let clips = project.clips.filter { $0.kind == .audio }
        // A speed envelope needs continuous pitch state across its short slices.
        // Preserve the existing time-domain voice algorithm and variable-rate joins.
        guard !clips.contains(where: { $0.isRamped || $0.isFreeze ||
            (abs($0.speed - 1) > 1e-6 && ($0.speed <= 2 || $0.speed > 4)) }) else { return false }
        return project.audioTracks.contains { $0.duckUnder != nil } ||
            clips.contains { $0.speed > 2 || !project.audioCrossfade($0).isNone }
    }

    static func prepare(_ input: BuiltTimeline) async throws -> BuiltTimeline {
        let worker = Task.detached(priority: .userInitiated) { try render(input) }
        return try await withTaskCancellationHandler(operation: { try await worker.value },
                                                     onCancel: { worker.cancel() })
    }

    static func render(_ input: BuiltTimeline) throws -> BuiltTimeline {
        guard let copy = input.composition.mutableCopy() as? AVMutableComposition else { throw MasterFailure.source }
        var files: [RenderFile] = []
        for track in input.composition.tracks(withMediaType: .audio) {
            guard let dst = copy.track(withTrackID: track.trackID),
                  let params = input.audioMix?.inputParameters.first(where: { $0.trackID == track.trackID })
            else { throw MasterFailure.source }
            dst.segments = []
            for segment in track.segments where !segment.isEmpty {
                try Task.checkCancellation()
                let map = segment.timeMapping
                let first = frame(map.target.start)
                let count = frame(map.target.end) - first
                guard count > 0 else { continue }
                guard let url = segment.sourceURL else { throw MasterFailure.source }
                let original = AVURLAsset(url: url)

                guard let source = original.track(withTrackID: segment.sourceTrackID) else {
                    throw MasterFailure.source
                }
                let file = RenderFile()
                try withExtendedLifetime(original) {
                    try decode(source, range: map.source, into: file, first: first, count: count,
                               params: params, rate: map.source.duration.seconds / map.target.duration.seconds)
                }
                files.append(file)
                let asset = AVURLAsset(url: file.url)
                guard let audio = asset.tracks(withMediaType: .audio).first else { throw MasterFailure.source }
                try dst.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: Int64(count), timescale: hz)),
                                        of: audio, at: CMTime(value: Int64(first), timescale: hz))
            }
        }
        var result = input
        result.composition = copy
        result.audioMix = nil
        result.renderFiles = files
        return result
    }

    private static func decode(_ source: AVAssetTrack, range: CMTimeRange, into file: RenderFile,
                               first: Int, count: Int, params: AVAudioMixInputParameters, rate: Double) throws {
        let single = AVMutableComposition()
        guard let track = single.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw MasterFailure.source }
        // Decode at the source rate. Having the reader resample variable-sized
        // packets can lose converter tails and shift samples between renders.
        guard let desc = source.formatDescriptions.first,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc as! CMAudioFormatDescription)
        else { throw MasterFailure.source }
        let native = asbd.pointee.mSampleRate
        guard native.isFinite, native > 0 else { throw MasterFailure.source }
        let expected = Int((range.duration.seconds * native).rounded())
        try track.insertTimeRange(range, of: source, at: .zero)
        let reader = try AVAssetReader(asset: single)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: native, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false
        ])
        guard reader.canAdd(output) else { throw MasterFailure.source }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MasterFailure.source }
        defer { reader.cancelReading() }
        let writer = try MasterRender.writer(file)
        var written = 0
        var start = 0, end = 0
        var a: Float = 1, b: Float = 1
        func append(_ data: [Float]) throws {
            var pcm = Array(data.prefix(2 * (count - written)))
            for i in 0..<(pcm.count / 2) {
                let index = first + written + i
                if index >= end {
                    var span = CMTimeRange.invalid
                    // Query at the sample centre so a sub-sample boundary rounds
                    // consistently with the integer start and end above.
                    let time = CMTime(value: Int64(index)*2 + 1, timescale: hz*2)
                    guard params.getVolumeRamp(for: time, startVolume: &a, endVolume: &b, timeRange: &span),
                          span.isValid, frame(span.start) <= index, frame(span.end) > index else { throw MasterFailure.source }
                    start = frame(span.start)
                    end = frame(span.end)
                }
                let gain = a + (b-a) * (Float(index-start) / Float(end-start))
                pcm[2*i] *= gain
                pcm[2*i+1] *= gain
            }
            try MasterRender.write(pcm, to: writer)
            written += pcm.count / 2
        }
        let convert = abs(rate - 1) > 0.000001 || native != Double(hz)
        let scratch = RenderFile()
        var raw = try convert ? AVAudioFile(forWriting: scratch.url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: native, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false
        ], commonFormat: .pcmFormatFloat32, interleaved: true) : nil
        var read = 0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let block = CMSampleBufferGetDataBuffer(sample) else { throw MasterFailure.source }
                let bytes = CMBlockBufferGetDataLength(block)
                guard bytes > 0, bytes % 8 == 0 else { throw MasterFailure.source }
                var pcm = [Float](repeating: 0, count: bytes / 4)
                guard pcm.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes,
                                                                              destination: $0.baseAddress!) }) == noErr
                else { throw MasterFailure.source }
                let frames = min(expected - read, bytes / 8)
                if frames == 0 { return }
                pcm.removeLast(pcm.count - frames * 2)
                read += frames
                if let raw { try MasterRender.write(pcm, to: raw) } else { try append(pcm) }
            }
        }
        guard reader.status == .completed, read > 0, expected - read <= 2 else {
            throw reader.error ?? MasterFailure.source
        }
        raw = nil
        if convert {
            try convertFrames(scratch, rate: Float(rate), count: count, append: append)
        }
        if written < count { try append([Float](repeating: 0, count: (count-written)*2)) }
    }

    private static func convertFrames(_ file: RenderFile, rate: Float, count: Int,
                                append: ([Float]) throws -> Void) throws {
        defer { withExtendedLifetime(file) {} }
        let source = try AVAudioFile(forReading: file.url)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(hz), channels: 2)
        else { throw MasterFailure.source }
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        engine.attach(player)
        if abs(rate - 1) > 0.000001 {
            let pitch = AVAudioUnitTimePitch()
            engine.attach(pitch)
            engine.connect(player, to: pitch, format: source.processingFormat)
            engine.connect(pitch, to: engine.mainMixerNode, format: source.processingFormat)
            pitch.rate = rate
        } else {
            engine.connect(player, to: engine.mainMixerNode, format: source.processingFormat)
        }
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        player.scheduleFile(source, at: nil)
        try engine.start()
        defer { engine.stop() }
        player.play()
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024) else { throw MasterFailure.source }
        for base in stride(from: 0, to: count, by: 1024) {
            try Task.checkCancellation()
            guard try engine.renderOffline(1024, to: buffer) == .success, buffer.frameLength == 1024,
                  let channels = buffer.floatChannelData else { throw MasterFailure.source }
            var pcm = [Float](repeating: 0, count: 2 * min(1024, count-base))
            for i in 0..<(pcm.count / 2) {
                pcm[2*i] = channels[0][i]
                pcm[2*i+1] = channels[1][i]
            }
            try append(pcm)
        }
    }
}
