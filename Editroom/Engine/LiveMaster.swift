import AVFoundation

/// Used only on AudioStream's serial queue. All readers of a loop share the current controls.
final class LiveMaster {
    let timeline: BuiltTimeline
    var plan: MasterPlan
    private(set) var gain: Float
    private var target: Float
    private var ramp = 0

    func calibrate(_ value: Float) {
        guard value != target else { return }
        target = value
        ramp = 4800
    }

    func applyGain(_ data: inout [Float]) {
        if ramp == 0 && gain == 1 { return }
        for i in stride(from: 0, to: data.count, by: 2) {
            if ramp > 0 {
                gain += (target - gain) / Float(ramp)
                ramp -= 1
            }
            data[i] *= gain
            data[i + 1] *= gain
        }
    }

    init(_ timeline: BuiltTimeline, plan: MasterPlan, gain: Float) {
        self.timeline = timeline
        self.plan = plan
        self.gain = gain
        target = gain
    }
}

/// Hold a fixed frame of latency even when switching saturation on/off. Prime the new
/// filter with recent input, then blend for five milliseconds to avoid coefficient clicks.
struct LiveEffect {
    private var settings: MasteringSettings?
    private var chain: MasteringChain?
    private var history: [Float] = []

    private func run(_ chain: inout MasteringChain?, _ input: [Float]) throws -> [Float] {
        var data = input
        try chain?.process(&data)
        if chain?.latencyFrames != 1 {
            data = Array(history.suffix(2)) + Array(data.dropLast(2))
            if history.isEmpty { data.insert(contentsOf: [0, 0], at: 0) }
        }
        return data
    }

    mutating func process(_ data: inout [Float], settings next: MasteringSettings) throws {
        guard !data.isEmpty else { return }
        let input = data
        var current = chain
        if next != settings {
            var replacement = try MasteringChain(next)
            var warm = history
            try replacement.process(&warm)
            var fresh: MasteringChain? = replacement
            data = try run(&fresh, input)
            if settings != nil {
                let old = try run(&current, input)
                let frames = min(240, input.count / 2)
                for i in 0..<(2 * frames) {
                    data[i] = old[i] + (data[i] - old[i]) * Float(i / 2 + 1) / Float(frames)
                }
            }
            current = fresh
            settings = next
        } else {
            data = try run(&current, input)
        }
        chain = current
        history = Array(input.suffix(1024))
    }
}

/// A timestamped stereo stream. Decoder pre-roll is discarded by AudioStream after DSP.
final class LiveReader {
    let mix: EqualizedMix
    private let live: LiveMaster
    private var bus = LiveEffect()
    private var limiter: PeakLimiter
    private var skip: Int
    private var position: CMTime
    private var ended = false
    private var remaining = 0

    init?(_ live: LiveMaster, reader: AVAssetReader, start: CMTime) {
        guard let source = EqualizedMix(live.timeline, reader: reader, plan: live.plan, live: live,
                                        startFrame: Int((start.seconds * 48000).rounded())) else { return nil }
        self.live = live
        mix = source
        limiter = PeakLimiter(ceilingDB: live.plan.bus.ceiling - OfflineMaster.safetyDB)
        skip = (limiter.latency + 2) * 2
        position = start
    }

    func next() -> CMSampleBuffer? {
        while !ended {
            var data: [Float]
            if let block = mix.next() {
                data = block
                remaining += data.count
            } else {
                guard remaining > 0 else { return nil }
                ended = true
                remaining -= 2 // Exclude the track alignment tail.
                data = [0, 0]
            }
            do { try bus.process(&data, settings: live.plan.bus.effects) }
            catch { return nil }
            live.applyGain(&data)
            limiter.process(&data)
            if ended { data += limiter.flush() }
            let drop = min(skip, data.count)
            skip -= drop
            let pcm = Array(data.dropFirst(drop).prefix(remaining))
            if pcm.isEmpty { continue }
            remaining -= pcm.count
            guard let buffer = AudioStream.stereoBuffer(at: position, frames: pcm.count / 2),
                  let block = CMSampleBufferGetDataBuffer(buffer),
                  pcm.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                      offsetIntoDestination: 0, dataLength: $0.count) }) == noErr else { return nil }
            position = position + CMTime(value: Int64(pcm.count / 2), timescale: 48000)
            return buffer
        }
        return nil
    }
}
