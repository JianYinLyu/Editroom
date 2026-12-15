import Foundation

/// Integrated loudness (ITU-R BS.1770, as LUFS), sample peak and true peak of a timeline's audio mix or a file.
enum LoudnessMeter {
    struct Result {
        let lufs: Double
        let peakDB: Double
        /// Including peaks between samples (dBTP).
        let truePeakDB: Double
    }

    private struct Biquad {
        let b0, b1, b2, a1, a2: Double
        var z1 = 0.0, z2 = 0.0
        mutating func run(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }

    /// Sound as 48 kHz interleaved stereo, a stretch at a time from `next` until it gives nil.
    static func measure(gainDB: Double, limitDB: Double?, next: () -> [Float]?) -> Result? {
        // K-weighting at 48 kHz: a high shelf, then a high-pass.
        func filters() -> [Biquad] {
            [Biquad(b0: 1.53512485958697, b1: -2.69169618940638, b2: 1.19839281085285, a1: -1.69065929318241, a2: 0.73248077421585),
             Biquad(b0: 1, b1: -2, b2: 1, a1: -1.99004745483398, a2: 0.99007225036621)]
        }
        var left = filters(), right = filters()
        // Mean square in 100ms steps; blocks are four steps (400ms, 75% overlap).
        let step = 4800
        var steps: [Double] = []
        var acc = 0.0, count = 0
        var peak: Float = 0, truePeak: Float = 0
        var detector = TruePeakDetector()
        var limiter = limitDB.map { PeakLimiter(ceilingDB: $0) }
        let gain = Float(pow(10, gainDB / 20))
        var finished = false
        while !finished {
            var data: [Float]
            if let read = next() {
                data = read
                if gain != 1 { for k in data.indices { data[k] *= gain } }
                limiter?.process(&data)
            } else {
                // The limiter's last moments, and the detector's.
                data = limiter?.flush() ?? []
                data += [Float](repeating: 0, count: TruePeakDetector.half * 2)
                finished = true
            }
            var i = 0
            while i + 1 < data.count {
                let l = data[i], r = data[i + 1]
                peak = max(peak, abs(l), abs(r))
                truePeak = max(truePeak, detector.push(l, r))
                var x = Double(l), y = Double(r)
                x = left[1].run(left[0].run(x))
                y = right[1].run(right[0].run(y))
                acc += x * x + y * y
                count += 1
                if count == step {
                    steps.append(acc / Double(step))
                    acc = 0
                    count = 0
                }
                i += 2
            }
        }
        guard steps.count >= 4 else { return nil }
        var blocks: [Double] = []
        for k in 0...(steps.count - 4) { blocks.append((steps[k] + steps[k + 1] + steps[k + 2] + steps[k + 3]) / 4) }
        func lufs(_ power: Double) -> Double { -0.691 + 10 * log10(max(power, 1e-12)) }
        let absolute = blocks.filter { lufs($0) > -70 }
        guard !absolute.isEmpty else { return nil }
        let relativeGate = lufs(absolute.reduce(0, +) / Double(absolute.count)) - 10
        let gated = absolute.filter { lufs($0) > relativeGate }
        guard !gated.isEmpty else { return nil }
        let integrated = lufs(gated.reduce(0, +) / Double(gated.count))
        func db(_ v: Float) -> Double { v > 0 ? 20 * log10(Double(v)) : -120 }
        return Result(lufs: integrated, peakDB: db(peak), truePeakDB: db(max(truePeak, peak)))
    }
}
