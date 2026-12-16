import Accelerate
import Foundation

/// In-memory reference renderer for P1. Block state is independent of the caller's buffer size.
enum OfflineMaster {
    static func measure(_ pcm: [Float]) -> LoudnessMeter.Result? {
        var pending: [Float]? = pcm
        return LoudnessMeter.measure(gainDB: 0, limitDB: nil) {
            defer { pending = nil }
            return pending
        }
    }

    static func render(_ input: [Float], settings: MasteringSettings, blockFrames: Int = 1024) throws -> [Float] {
        guard blockFrames > 0, blockFrames <= Int.max / 2, input.count.isMultiple(of: 2) else {
            throw MasteringError.invalidPCM
        }
        var chain = try MasteringChain(settings)
        var output = [Float]()
        output.reserveCapacity(input.count + 2 * chain.latencyFrames)
        for start in stride(from: 0, to: input.count, by: 2 * blockFrames) {
            let count = min(input.count - start, 2 * blockFrames)
            var chunk = Array(input[start..<(start + count)])
            try chain.process(&chunk)
            output += chunk
        }
        output += try chain.flush()
        output.removeFirst(2 * chain.latencyFrames)
        return output
    }

    struct Final {
        let pcm: [Float]
        let reading: LoudnessMeter.Result
        let gainDB: Double
        let passes: Int
    }

    // The independent oversampling meter read up to 0.13 dB above our estimate
    // on the clarity fixture. Leave headroom even with loudness matching disabled.
    static let safetyDB = 0.25

    static func limit(_ pcm: [Float], ceiling: Double = -1) throws -> [Float] {
        guard ceiling.isFinite, ceiling <= 0 else { throw MasteringError.invalidSettings }
        guard pcm.count.isMultiple(of: 2), pcm.allSatisfy(\.isFinite) else {
            throw MasteringError.invalidPCM
        }
        var limiter = PeakLimiter(ceilingDB: ceiling - safetyDB)
        var out = pcm
        limiter.process(&out)
        out += limiter.flush()
        out.removeFirst(2 * limiter.latency)
        guard out.allSatisfy(\.isFinite) else { throw MasteringError.invalidPCM }
        return out
    }

    /// Always restart from the same pre-limiter signal. Never normalize an already limited pass.
    static func calibrate(_ pcm: [Float], target: Double, ceiling: Double = -1) throws -> Final {
        guard target.isFinite, ceiling.isFinite, ceiling <= 0, target <= 0, target >= -70 else {
            throw MasteringError.invalidSettings
        }
        guard pcm.count.isMultiple(of: 2), pcm.allSatisfy(\.isFinite) else { throw MasteringError.invalidPCM }
        guard let initial = measure(pcm) else { throw MasteringError.insufficientSignal }
        var gain = target - initial.lufs
        var extraMargin = 0.0
        var correction = LoudnessCorrection()
        for pass in 1...3 {
            let scaled = vDSP.multiply(Float(pow(10, gain / 20)), pcm)
            let out = try limit(scaled, ceiling: ceiling - extraMargin)
            guard let reading = measure(out) else { throw MasteringError.insufficientSignal }
            let error = target - reading.lufs
            if abs(error) <= 0.2 && reading.truePeakDB <= ceiling {
                return Final(pcm: out, reading: reading, gainDB: gain, passes: pass)
            }
            if reading.truePeakDB > ceiling { extraMargin += reading.truePeakDB - ceiling + 0.05 }
            gain = correction.next(gain: gain, level: reading.lufs, target: target)
        }
        throw MasteringError.targetUnreachable
    }
}
