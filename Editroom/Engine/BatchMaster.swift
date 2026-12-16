import AVFoundation
import Darwin

struct BatchTrack: Identifiable {
    let id = UUID()
    let url: URL
    var target: Double
    var trim = 0.0
    var tone: BuiltInTone?
}

struct BatchOptions: Equatable {
    var album = false
    var target = -14.0
    var gap = 2.0
    var ceiling = -1.0
    var depth = WAVDepth.pcm24
    var effects = MasteringSettings()
}

struct BatchResult {
    let file: RenderFile
    let before, after: LoudnessMeter.Result
    let startLUFS, endLUFS, requested, confirmed, gain: Double
    var relativeChange: Double { (after.lufs - endLUFS) - (before.lufs - startLUFS) }
}

enum BatchProblem: LocalizedError {
    case track(Int, String), space, mismatch, silent, peaks, exists
    var errorDescription: String? {
        switch self {
        case let .track(i, message): return "#\(i + 1) · \(message)"
        case .space: return "Not enough free disk space.".localized
        case .mismatch: return "Target unreachable. Lower the target and try again.".localized
        case .silent: return "Not enough measurable audio.".localized
        case .peaks: return "True peak exceeded the ceiling.".localized
        case .exists: return "File exists. Choose another folder.".localized
        }
    }
}

enum BatchMaster {
    static func checkSpace(_ directory: URL, bytes: Int64) throws {
        let capacity = try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        if let capacity, Int64(capacity) < bytes { throw BatchProblem.space }
    }

    // Read each decoded file in order without resetting the K filters or loudness gate.
    static func measure(_ files: [RenderFile], gap: Double) throws -> LoudnessMeter.Result {
        var index = 0, silence = 0
        var input: AVAudioFile?
        var buffer: AVAudioPCMBuffer?
        var failure: Error?
        let level = LoudnessMeter.measure(gainDB: 0, limitDB: nil) {
            do {
                try Task.checkCancellation()
                if silence > 0 {
                    let n = min(8192, silence)
                    silence -= n
                    return [Float](repeating: 0, count: n * 2)
                }
                if input == nil {
                    guard index < files.count else { return nil }
                    let next = try AVAudioFile(forReading: files[index].url, commonFormat: .pcmFormatFloat32, interleaved: true)
                    guard next.processingFormat.channelCount == 2, next.processingFormat.sampleRate == 48000 else {
                        throw MasterFailure.source
                    }
                    input = next
                    buffer = AVAudioPCMBuffer(pcmFormat: next.processingFormat, frameCapacity: 8192)
                    index += 1
                }
                guard let reader = input, let buffer, let data = buffer.floatChannelData else { throw MasterFailure.source }
                try reader.read(into: buffer)
                guard buffer.frameLength > 0 else { throw MasterFailure.source }
                if reader.framePosition == reader.length {
                    input = nil
                    if index < files.count { silence = Int((gap * 48000).rounded()) }
                }
                return Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength) * 2))
            } catch { failure = error; return nil }
        }
        if let failure { throw failure }
        guard let level, level.lufs.isFinite else { throw BatchProblem.silent }
        return level
    }

    private static func prepare(_ item: BatchTrack, options: BatchOptions) throws -> RenderFile {
        guard FileManager.default.isReadableFile(atPath: item.url.path) else { throw CocoaError(.fileReadNoSuchFile) }
        let decoded = try MasterInput.decode(item.url)
        let effects = item.tone?.effects ?? options.effects
        let trim = options.album ? item.trim : 0
        if effects == MasteringSettings() && trim == 0 { return decoded }
        let mix = RenderFile()
        let writer = try MasterRender.writer(mix)
        var chain = try MasteringChain(effects)
        var skip = chain.latencyFrames * 2
        let scale = Float(pow(10, trim / 20))
        func append(_ samples: [Float]) throws {
            let drop = min(skip, samples.count)
            skip -= drop
            try MasterRender.write(samples.dropFirst(drop).map { $0 * scale }, to: writer)
        }
        try MasterRender.read(decoded) { block in
            var samples = block
            try chain.process(&samples)
            try append(samples)
        }
        try append(chain.flush())
        return mix
    }

    enum Phase { case analyzing, rendering, verifying }
    enum Choice { case ask, quality(Double), target }

    // A single track is a group of one. An album always uses one gain for the whole group.
    static func render(_ tracks: [BatchTrack], _ options: BatchOptions, choice: Choice = .ask,
                       progress: @Sendable (Int, Phase) -> Void = { _, _ in }) throws -> [BatchResult] {
        guard !tracks.isEmpty, options.album || tracks.count == 1,
              (0...10).contains(options.gap), (-30...0).contains(options.ceiling) else {
            throw MasteringError.invalidSettings
        }
        let requested = options.album ? options.target : tracks[0].target
        var target = requested
        if case let .quality(value) = choice { target = value }
        var estimate = 0.0, longest = 0.0
        for (i, track) in tracks.enumerated() {
            try Task.checkCancellation()
            guard FileManager.default.isReadableFile(atPath: track.url.path) else {
                throw BatchProblem.track(i, CocoaError(.fileReadNoSuchFile).localizedDescription)
            }
            let seconds = AVURLAsset(url: track.url).duration.seconds
            guard seconds.isFinite, seconds > 0 else { throw BatchProblem.track(i, MasterFailure.source.localizedDescription) }
            estimate += seconds
            longest = max(longest, seconds)
        }
        let required = (2 * estimate + longest) * 384000 + 1048576
        guard required < Double(Int64.max) else { throw BatchProblem.space }
        try checkSpace(FileManager.default.temporaryDirectory, bytes: Int64(required))
        var mixes = [RenderFile](), before = [LoudnessMeter.Result]()
        for (i, track) in tracks.enumerated() {
            progress(i, .analyzing)
            do {
                let mix = try prepare(track, options: options)
                before.append(try measure([mix], gap: 0))
                mixes.append(mix)
            } catch { throw BatchProblem.track(i, error.localizedDescription) }
        }
        let start = try mixes.count == 1 ? before[0] : measure(mixes, gap: options.gap)
        var gain = target - start.lufs
        let peak = before.map(\.truePeakDB).max()!
        var correction = LoudnessCorrection()
        for _ in 0..<3 {
            try Task.checkCancellation()
            let excess = peak + gain - options.ceiling
            if excess > 6.00001 {
                switch choice {
                case .target: break
                default: throw MasterFailure.conflict(requested, floor((target - excess - OfflineMaster.safetyDB) * 10) / 10)
                }
            }
            var waves = [RenderFile](), after = [LoudnessMeter.Result]()
            for (i, mix) in mixes.enumerated() {
                progress(i, .rendering)
                let output = RenderFile(ext: "wav")
                do {
                    let limited = RenderFile()
                    try MasterRender.finalize(mix, into: limited, gain: gain, ceiling: options.ceiling)
                    try MasterRender.wav(limited, into: output, depth: options.depth)
                    progress(i, .verifying)
                    let level = try measure([output], gap: 0)
                    guard level.truePeakDB <= options.ceiling else { throw BatchProblem.peaks }
                    after.append(level)
                    waves.append(output)
                } catch { throw BatchProblem.track(i, error.localizedDescription) }
            }
            let end = try waves.count == 1 ? after[0] : measure(waves, gap: options.gap)
            let delta = target - end.lufs
            // Album tolerance is still under review. Report the measurement without a pass claim.
            if options.album || abs(delta) <= 0.2 {
                return tracks.indices.map { BatchResult(file: waves[$0], before: before[$0], after: after[$0],
                    startLUFS: start.lufs, endLUFS: end.lufs, requested: requested, confirmed: target, gain: gain) }
            }
            gain = correction.next(gain: gain, level: end.lufs, target: target)
        }
        throw BatchProblem.mismatch
    }

    static func publish(_ file: RenderFile, to url: URL) throws {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        guard !fm.fileExists(atPath: url.path) else { throw BatchProblem.exists }
        let bytes = try file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        try checkSpace(directory, bytes: Int64(bytes ?? 0))
        let stage = RenderFile(ext: "wav", directory: directory)
        try Task.checkCancellation()
        try fm.copyItem(at: file.url, to: stage.url)
        try Task.checkCancellation()
        guard renamex_np(stage.url.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            if code == EEXIST { throw BatchProblem.exists }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }
}
