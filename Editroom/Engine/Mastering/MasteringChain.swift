import Foundation

/// Immutable for the lifetime of one render. dB except width and harshness (percent).
struct MasteringSettings: Codable, Hashable {
    var bass = 0.0
    var warmth = 0.0
    var clarity = 0.0
    var width = 100.0
    var density = 0.0
    var harshness = 0.0
    var multiband = false
    var midDB = 0.0
    var midHz = 1000.0

    // Missing in older projects. Keep the unscaled controls intact even at zero.
    private(set) var intensity: Double? = nil
    var strength: Double {
        get { intensity ?? 100 }
        set { intensity = newValue == 100 ? nil : newValue }
    }

    var baseTone: Self {
        var copy = self
        copy.intensity = nil
        return copy
    }

    /// Resolve once at chain construction. Frequency, calibration and the ceiling are absolute.
    var effectiveTone: Self {
        guard strength != 100 else { return baseTone }
        guard strength > 0 else { return Self() }
        let factor = strength / 100
        func scaled(_ value: Double, _ range: ClosedRange<Double>) -> Double {
            min(range.upperBound, max(range.lowerBound, value * factor))
        }
        var tone = baseTone
        tone.bass = scaled(bass, -12...12)
        tone.warmth = scaled(warmth, -6...6)
        tone.clarity = scaled(clarity, -12...12)
        tone.width = 100 + scaled(width - 100, -100...100)
        tone.density = scaled(density, -6...12)
        tone.harshness = scaled(harshness, 0...100)
        tone.midDB = scaled(midDB, -12...12)
        return tone
    }

    var valid: Bool {
        (0...200).contains(strength) && (-12...12).contains(bass) && (-6...6).contains(warmth) && (-12...12).contains(clarity)
            && (0...200).contains(width) && (-6...12).contains(density) && (0...100).contains(harshness)
            && (-12...12).contains(midDB) && (20...20000).contains(midHz)
    }
}

private typealias Stereo = SIMD2<Double>

private struct Section {
    let c: [Double]
    var z1 = Stereo.zero, z2 = Stereo.zero
    init(_ c: [Double]) { self.c = c }

    static func lowPass(_ hz: Double, q: Double) -> Section {
        let w = 2 * Double.pi * hz / 48000
        let a = sin(w) / (2 * q)
        let b = (1 - cos(w)) / (2 * (1 + a))
        return Section([b, 2 * b, b, -2 * cos(w) / (1 + a), (1 - a) / (1 + a)])
    }

    mutating func run(_ x: Stereo) -> Stereo {
        let y = x * c[0] + z1
        z1 = x * c[1] - y * c[3] + z2
        z2 = x * c[2] - y * c[4]
        return y
    }
}

/// Linked peak envelope and quadratic soft knee. Coefficients are calculated once per plan.
private struct Compressor {
    let threshold, knee, slope, rise, fall: Double
    var envelope = 0.0

    init(_ threshold: Double, _ knee: Double, _ ratio: Double, _ attack: Double, _ release: Double) {
        self.threshold = threshold
        self.knee = knee
        slope = 1 / ratio - 1
        rise = exp(-1 / (48000 * attack))
        fall = exp(-1 / (48000 * release))
    }

    mutating func gain(_ peak: Double) -> Double {
        let k = peak > envelope ? rise : fall
        envelope = k * envelope + (1 - k) * peak
        let above = 20 * log10(max(envelope, 1e-12)) - threshold
        let half = knee / 2
        if above <= -half { return 1 }
        let excess = above >= half ? above : (above + half) * (above + half) / (2 * knee)
        return pow(10, slope * excess / 20)
    }

    mutating func run(_ x: Stereo) -> Stereo {
        x * gain(max(abs(x.x), abs(x.y)))
    }
}

private struct Dynamics {
    var glue, peak: Compressor
    let wet: Double

    init(_ d: Double) {
        glue = Compressor(-10 - d * 0.15, 20, 1.1 + d * 0.028, 0.07, 0.28)
        peak = Compressor(-4 - d * 0.12, 16, 1.15 + d * 0.032, 0.016, 0.17)
        wet = min(0.2, 0.05 + d * 0.01)
    }

    mutating func run(_ x: Stereo) -> Stereo {
        let compressed = peak.run(glue.run(x))
        return x + (compressed - x) * wet
    }
}

/// 2x interpolation and a symmetric three-tap decimator on the nonlinear residual.
/// Retain one dry frame so the blend stays aligned, including across block boundaries.
private struct Warmth {
    var previous = Stereo.zero, lastHalf = Stereo.zero
    let drive: Double
    func residual(_ x: Stereo) -> Stereo {
        let k = 1 + 3 * drive
        let magnitude = Stereo(abs(x.x), abs(x.y))
        return (x * (1 + k) / (1 + magnitude * k) - x) * (drive * 0.28)
    }
    mutating func run(_ x: Stereo) -> Stereo {
        let half = residual((x + previous) * 0.5)
        let result = previous + (lastHalf + 2 * residual(previous) + half) * 0.25
        lastHalf = half
        previous = x
        return result
    }
}

enum MasteringError: Error { case invalidSettings, invalidPCM, insufficientSignal, targetUnreachable }

/// A single-owner, stateful 48 kHz stereo chain. Use a fresh instance for each stream.
/// No loudness target or limiter here: those belong to the final bus only.
struct MasteringChain {
    private let original: MasteringSettings
    private let settings: MasteringSettings
    private var tone = [Section](), edge = [Section]()
    private var saturation: Warmth?
    private var clarity, side: Section?
    private var deess: Compressor?
    private var split = Section.lowPass(3400, q: pow(10, 0.5 / 20))
    private var crossover = Section.lowPass(180, q: sqrt(0.5))
    private var body, upper: Dynamics
    private let drive, makeup: Double
    private var drained = false
    var latencyFrames: Int { saturation == nil ? 0 : 1 }

    init(_ input: MasteringSettings) throws {
        guard input.valid else { throw MasteringError.invalidSettings }
        original = input
        let s = input.effectiveTone
        settings = s
        let d = s.density
        body = Dynamics(d)
        upper = Dynamics(d)
        drive = pow(10, (d > 0 ? d * 0.14 : d) / 20)
        makeup = pow(10, max(0, d) * 0.72 / 20)
        typealias Co = FilterCoefficients
        if s.midDB != 0 { tone.append(Section(Co.bell(s.midHz, s.midDB, 1, 48000))) }
        if s.bass != 0 { tone.append(Section(Co.shelf(high: false, 180, s.bass, sqrt(0.5), 48000))) }
        if s.warmth != 0 { tone.append(Section(Co.bell(320, s.warmth, 0.85, 48000))) }
        if s.warmth > 0 { saturation = Warmth(drive: s.warmth / 6) }
        if s.clarity != 0 { clarity = Section(Co.shelf(high: true, 7500, s.clarity, sqrt(0.5), 48000)) }
        if s.width != 100 { side = Section(Co.highPass(100, pow(10, 0.707 / 20), 48000)) }
        let t = s.harshness / 100
        if t > 0 {
            edge = [
                Section(Co.bell(3200, -5.5 * t * 0.12, 1.15, 48000)),
                Section(Co.bell(6500, -4.8 * t * 0.12, 1.45, 48000)),
                Section(Co.shelf(high: true, 10500, -1.8 * t * 0.12, sqrt(0.5), 48000)),
            ]
            deess = Compressor(-6 - t * 7, 12 + t * 4, 1.18 + t * 0.85, 0.006, 0.14 + (1 - t) * 0.06)
        }
    }

    mutating func reset() throws { self = try Self(original) }

    mutating func process(_ samples: inout [Float]) throws {
        guard !drained, samples.count.isMultiple(of: 2), samples.allSatisfy(\.isFinite) else {
            throw MasteringError.invalidPCM
        }
        if settings == MasteringSettings() { return }
        for i in stride(from: 0, to: samples.count, by: 2) {
            var x = Stereo(Double(samples[i]), Double(samples[i + 1]))
            for j in tone.indices { x = tone[j].run(x) }
            x = saturation?.run(x) ?? x
            x = clarity?.run(x) ?? x
            if side != nil {
                let mid = (x.x + x.y) * 0.5
                let diff = side!.run(x)
                // Blend in the side high-pass too, so 1% does not abruptly remove stereo bass.
                let amount = min(1, original.strength / 100)
                let sideSignal = amount == 1 ? diff : x + (diff - x) * amount
                let width = (sideSignal.x - sideSignal.y) * settings.width / 200
                x = Stereo(mid + width, mid - width)
            }
            x *= drive
            if settings.density > 0 {
                if settings.multiband {
                    let low = crossover.run(x)
                    x = body.run(low) + upper.run(x - low)
                } else {
                    x = body.run(x)
                }
            }
            x *= makeup
            for j in edge.indices { x = edge[j].run(x) }
            if deess != nil {
                // Residual crossover reconstructs exactly at unity. Attenuate high Mid only.
                let high = x - split.run(x)
                let mid = (high.x + high.y) * 0.5
                x += mid * (deess!.gain(abs(mid)) - 1)
            }
            samples[i] = Float(x.x)
            samples[i + 1] = Float(x.y)
        }
        guard samples.allSatisfy(\.isFinite) else { throw MasteringError.invalidPCM }
    }

    mutating func flush() throws -> [Float] {
        if drained { return [] }
        var tail = [Float](repeating: 0, count: latencyFrames * 2)
        try process(&tail)
        drained = true
        return tail
    }
}
