import Foundation

/// 48 kHz stereo. Collect 50 ms windows and ignore quiet gaps when assessing balance.
struct AutoTone {
    struct Report {
        let level: LoudnessMeter.Result
        let low, high, harshFraction, spread, correlation, crest: Double
        let sideRatio: Double
        let clipped: Int
        let effects: MasteringSettings
    }

    private struct Window {
        var power = 0.0, bass = 0.0, treble = 0.0
    }
    private var windows: [Window] = []
    private var window = Window()
    private var left = 0.0, right = 0.0, cross = 0.0
    private var frames = 0, clipped = 0
    private var low1 = SIMD2<Double>.zero, low2 = SIMD2<Double>.zero
    private var smooth = SIMD2<Double>.zero
    private let bassRate = 1 - exp(-2 * Double.pi * 200 / 48000)
    private let highRate = 1 - exp(-2 * Double.pi * 5000 / 48000)

    mutating func add(_ block: [Float]) throws {
        guard block.count.isMultiple(of: 2) else { throw MasteringError.invalidPCM }
        for i in stride(from: 0, to: block.count, by: 2) {
            let l = Double(block[i]), r = Double(block[i + 1])
            guard l.isFinite, r.isFinite else { throw MasteringError.invalidPCM }
            let x = SIMD2(l, r)
            low1 += (x - low1) * bassRate
            low2 += (low1 - low2) * bassRate
            smooth += (x - smooth) * highRate
            let high = x - smooth
            window.power += l*l + r*r
            window.bass += low2.x*low2.x + low2.y*low2.y
            window.treble += high.x*high.x + high.y*high.y
            left += l*l
            right += r*r
            cross += l*r
            if max(abs(l), abs(r)) >= 1 { clipped += 1 }
            frames += 1
            if frames.isMultiple(of: 2400) {
                windows.append(window)
                window = Window()
            }
        }
    }

    func report(_ level: LoudnessMeter.Result, from base: MasteringSettings, ceiling: Double) throws -> Report {
        guard base.valid else { throw MasteringError.invalidSettings }
        let gate = max(0.0048, (windows.map(\.power).max() ?? 0) * 0.001)
        let active = windows.filter { $0.power >= gate }
        guard frames >= 144000, active.count >= 40 else { throw MasteringError.insufficientSignal }
        let powers = active.map(\.power).sorted()
        let total = powers.reduce(0, +)
        let low = active.reduce(0) { $0 + $1.bass } / total
        let high = active.reduce(0) { $0 + $1.treble } / total
        let spread = 10 * log10(powers[powers.count * 9 / 10] / powers[powers.count / 10])
        let crest = level.peakDB - 10 * log10(total / Double(active.count * 4800))
        let correlation = cross / max(1e-12, sqrt(left * right))
        let ratios = active.map { $0.treble / $0.power }.sorted()
        let edge = max(0.08, ratios[ratios.count / 2] * 3)
        let harsh = Double(ratios.filter { $0 > edge }.count) / Double(active.count)
        let headroom = level.truePeakDB < ceiling && clipped == 0
        var s = base
        if low > 0.48 { s.bass = max(-12, s.bass - 1.5) }
        else if headroom && low > 0.005 && low < 0.12 { s.bass = min(12, s.bass + 1.5) }
        if harsh >= 0.03 {
            s.harshness = min(100, s.harshness + (harsh > 0.12 ? 35 : 20))
        } else if high > 0.12 {
            s.clarity = max(-12, s.clarity - 1.5)
        } else if headroom && high > 0.0005 && high < 0.01 {
            s.clarity = min(12, s.clarity + 1.5)
        }
        if correlation < 0.1 && min(left, right) > 0.1 * max(left, right) && s.width > 0 {
            s.width = max(0, s.width - 10)
        }
        if clipped > 0 || level.truePeakDB > ceiling {
            s.density = max(-6, s.density - 1.5)
        } else if spread > 14 && crest > 15 && level.lufs < -16 && level.truePeakDB < ceiling - 2 {
            s.density = min(12, s.density + 1.5)
        }
        return Report(level: level, low: low, high: high, harshFraction: harsh, spread: spread,
                      correlation: correlation, crest: crest,
                      sideRatio: max(0, left + right - 2 * cross) / max(1e-12, left + right + 2 * cross), clipped: clipped, effects: s)
    }
}
