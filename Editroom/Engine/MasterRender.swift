import AVFoundation
import Accelerate

struct MasterBus: Codable, Hashable {
    var effects = MasteringSettings()
    var target: Double?
    var ceiling = -1.0
}

/// Immutable audio snapshot. The builder already resolved mute, solo, gain, fades and ducking.
struct MasterPlan: Sendable, Equatable {
    let bus: MasterBus
    let tracks: [UUID: MasteringSettings]
    let prioritizeTarget: Bool

    init(_ project: Project, target: Double? = nil, prioritizeTarget: Bool = false) {
        var bus = project.mastering ?? MasterBus()
        if let target { bus.target = target }
        self.bus = bus
        tracks = Dictionary(uniqueKeysWithValues: project.audioTracks.compactMap { track in
            track.processing.map { (track.id, $0) }
        })
        self.prioritizeTarget = prioritizeTarget
    }
}

enum MasterFailure: LocalizedError {
    case source, verification, conflict(Double, Double)
    var errorDescription: String? {
        switch self {
        case .source: return "Could not read the complete mastering mix."
        case .verification: return "Mastering verification failed. The destination was not replaced."
        case let .conflict(target, suggested):
            return String(format: "Target %.1f LUFS needs heavy limiting. Try %.1f LUFS or confirm the original target.", target, suggested)
        }
    }
}

/// A private render is kept alive only while a consumer is reading it.
final class RenderFile: @unchecked Sendable {
    let url: URL
    fileprivate(set) var calibration: Float = 1
    init(ext: String = "caf", directory: URL = FileManager.default.temporaryDirectory) {
        url = directory.appendingPathComponent(".theone-\(UUID().uuidString).\(ext)")
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

enum WAVDepth: Int, CaseIterable {
    case pcm16 = 16, pcm24 = 24, float32 = 32
    var label: String { self == .float32 ? "32-bit Float" : "\(rawValue)-bit PCM" }
}

/// One completed render per media store. In-flight jobs never publish after invalidation.
@MainActor
final class MasterCache {
    private var last: (key: Int, plan: MasterPlan, file: RenderFile)?
    private var generation = 0

    func prepare(_ built: BuiltTimeline, key: Int, plan: MasterPlan) async throws -> RenderFile {
        try Task.checkCancellation()
        if let last, last.key == key, last.plan == plan,
           FileManager.default.fileExists(atPath: last.file.url.path) { return last.file }
        generation &+= 1
        let request = generation
        let file = try await MasterRender.prepare(built, plan: plan)
        try Task.checkCancellation()
        if generation == request { last = (key, plan, file) }
        return file
    }
}

/// Streaming disk-backed passes keep the amount of resident PCM independent of song length.
enum MasterRender {
    static func prepare(_ built: BuiltTimeline, plan: MasterPlan) async throws -> RenderFile {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) { try render(built, plan: plan) }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }

    static let frames = 8192
    static func writer(_ file: RenderFile, depth: WAVDepth = .float32) throws -> AVAudioFile {
        try AVAudioFile(forWriting: file.url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: depth.rawValue,
            AVLinearPCMIsFloatKey: depth == .float32, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ], commonFormat: .pcmFormatFloat32, interleaved: true)
    }

    static func write(_ pcm: [Float], to file: AVAudioFile) throws {
        guard !pcm.isEmpty else { return }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(pcm.count/2)),
              let dst = buffer.floatChannelData else { throw MasterFailure.source }
        buffer.frameLength = buffer.frameCapacity
        pcm.withUnsafeBufferPointer { dst[0].update(from: $0.baseAddress!, count: pcm.count) }
        try file.write(from: buffer)
    }

    static func sum(_ built: BuiltTimeline, plan: MasterPlan, into file: RenderFile) throws {
        let reader = try AVAssetReader(asset: built.composition)
        guard let mix = EqualizedMix(built, reader: reader, plan: plan), reader.startReading() else {
            throw reader.error ?? MasterFailure.source
        }
        defer { reader.cancelReading() }
        let output = try writer(file)
        var chain = try MasteringChain(plan.bus.effects)
        var skip = 2 * chain.latencyFrames
        var remaining = Int((built.duration * 48000).rounded()) * 2
        func append(_ pcm: [Float]) throws {
            let count = min(skip, pcm.count)
            skip -= count
            try write(Array(pcm.dropFirst(count)), to: output)
        }
        while let block = autoreleasepool(invoking: { mix.next() }) {
            try Task.checkCancellation()
            if let error = mix.failure { throw error }
            var pcm = Array(block.prefix(remaining))
            remaining -= pcm.count
            try chain.process(&pcm)
            try append(pcm)
        }
        if let error = mix.failure ?? reader.error { throw error }
        guard reader.status == .completed, output.length > 0 else { throw MasterFailure.source }
        // Video may extend beyond the final sound. Run zeros through filter history to the edit boundary.
        while remaining > 0 {
            try Task.checkCancellation()
            var silence = [Float](repeating: 0, count: min(2 * frames, remaining))
            remaining -= silence.count
            try chain.process(&silence)
            try append(silence)
        }
        try append(chain.flush())
    }

    private static func read(_ file: RenderFile, _ consume: ([Float]) throws -> Void) throws {
        let input = try AVAudioFile(forReading: file.url, commonFormat: .pcmFormatFloat32, interleaved: true)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: AVAudioFrameCount(frames)),
              let data = buffer.floatChannelData else { throw MasterFailure.source }
        while input.framePosition < input.length {
            try Task.checkCancellation()
            try input.read(into: buffer)
            guard buffer.frameLength > 0 else { throw MasterFailure.source }
            try consume(Array(UnsafeBufferPointer(start: data[0], count: 2 * Int(buffer.frameLength))))
        }
    }

    private static func finalize(_ source: RenderFile, into file: RenderFile, gain: Double, ceiling: Double) throws {
        let output = try writer(file)
        var limiter = PeakLimiter(ceilingDB: ceiling - OfflineMaster.safetyDB)
        var trim = 2 * limiter.latency
        let scale = Float(pow(10, gain / 20))
        func append(_ pcm: [Float]) throws {
            let drop = min(trim, pcm.count)
            trim -= drop
            try write(Array(pcm.dropFirst(drop)), to: output)
        }
        try read(source) { block in
            var pcm = vDSP.multiply(scale, block)
            limiter.process(&pcm)
            try append(pcm)
        }
        try append(limiter.flush())
    }

    static func render(_ built: BuiltTimeline, plan: MasterPlan) throws -> RenderFile {
        let ceiling = plan.bus.ceiling
        guard (-30...0).contains(ceiling), plan.bus.target.map({ (-70...0).contains($0) }) ?? true else {
            throw MasteringError.invalidSettings
        }
        let mix = RenderFile()
        try sum(built, plan: plan, into: mix)
        try Task.checkCancellation()
        var gain = 0.0
        if let target = plan.bus.target {
            guard let level = LoudnessMeter.measure(file: mix.url) else { throw MasteringError.insufficientSignal }
            gain = target - level.lufs
            let excess = level.truePeakDB + gain - ceiling
            if excess > 6 && !plan.prioritizeTarget { throw MasterFailure.conflict(target, target - excess + 6) }
        }
        for _ in 1...3 {
            try Task.checkCancellation()
            let result = RenderFile()
            result.calibration = Float(pow(10, gain / 20))
            try finalize(mix, into: result, gain: gain, ceiling: ceiling)
            guard let target = plan.bus.target else { return result }
            guard let level = LoudnessMeter.measure(file: result.url) else { throw MasteringError.insufficientSignal }
            let delta = target - level.lufs
            if abs(delta) <= 0.2 && level.truePeakDB <= ceiling { return result }
            gain += delta
        }
        throw MasteringError.targetUnreachable
    }

    static func replacingAudio(_ built: BuiltTimeline, with file: RenderFile, repeatToEnd: Bool = false) throws -> BuiltTimeline {
        let asset = AVURLAsset(url: file.url)
        guard let sound = asset.tracks(withMediaType: .audio).first,
              let copy = built.composition.mutableCopy() as? AVMutableComposition else { throw MasterFailure.source }
        for track in copy.tracks(withMediaType: .audio) { copy.removeTrack(track) }
        guard let track = copy.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw MasterFailure.source }
        let length = sound.timeRange.duration
        guard length.isNumeric, length > .zero else { throw MasterFailure.source }
        var cursor = CMTime.zero
        repeat {
            try track.insertTimeRange(sound.timeRange, of: sound, at: cursor)
            cursor = cursor + length
        } while repeatToEnd && cursor.seconds < built.duration
        return BuiltTimeline(composition: copy, videoComposition: built.videoComposition,
                             scrubInstruction: built.scrubInstruction, audioMix: nil, duration: built.duration,
                             signature: built.signature, hasAudio: true)
    }

    static func wav(_ source: RenderFile, into dest: RenderFile, depth: WAVDepth) throws {
        let output = try writer(dest, depth: depth)
        var dither = TPDFDither()
        try read(source) { block in
            var pcm = block
            if depth == .pcm16 {
                dither.apply(to: &pcm)
            }
            try write(pcm, to: output)
        }
    }
}

/// One quantization step of triangular noise before 16-bit conversion only.
struct TPDFDither {
    private var seed: UInt64 = 0x9e3779b97f4a7c15

    private mutating func uniform() -> Float {
        seed ^= seed << 13
        seed ^= seed >> 7
        seed ^= seed << 17
        return Float(seed >> 40) / 16777216
    }

    mutating func apply(to pcm: inout [Float]) {
        for i in pcm.indices { pcm[i] += (uniform() - uniform()) / 32768 }
    }
}
