import Foundation

/// Band power fractions and dynamic range are gain invariant. Compare at a common
/// listening level without applying the reference track's absolute gain to the mix.
struct ReferenceCurve: Codable, Equatable {
    let bass, clarity, density, width: Double

    init(source: AutoTone.Report, reference: AutoTone.Report) {
        func difference(_ a: Double, _ b: Double, limit: Double) -> Double {
            guard min(a, b) > 0.0001 else { return 0 }
            let db = 10 * log10((b + 0.0001) / (a + 0.0001))
            return max(-limit, min(limit, db * 0.65))
        }
        bass = difference(source.low, reference.low, limit: 4)
        clarity = difference(source.high, reference.high, limit: 3)
        let dynamicGap = 0.6 * (source.spread - reference.spread) + 0.4 * (source.crest - reference.crest)
        density = max(-3, min(3, dynamicGap * 0.5))
        let sideGap = difference(source.sideRatio, reference.sideRatio, limit: 4)
        width = source.correlation < 0 ? min(0, sideGap * 6) : sideGap * 6
    }

    func apply(_ base: MasteringSettings, amounts: MatchAmounts) -> MasteringSettings {
        if base.strength == 0 {
            let fromSilence = apply(MasteringSettings(), amounts: amounts)
            return fromSilence == MasteringSettings() ? base : fromSilence
        }
        let tone = amounts.tone / 100
        let dynamics = amounts.dynamics / 100
        let stereo = amounts.stereo / 100
        var s = base
        // Respect both the raw control limits and the effective limits at high strength.
        let scale = max(1, base.strength / 100)
        s.bass = max(-12, min(12, base.bass + bass * tone / scale))
        s.clarity = max(-12, min(12, base.clarity + clarity * tone / scale))
        s.density = max(-6, min(12, base.density + density * dynamics / scale))
        s.width = max(0, min(200, base.width + width * stereo / scale))
        return s
    }
}

struct MatchAmounts: Codable, Equatable {
    var tone = 65.0
    var dynamics = 50.0
    var stereo = 50.0
    var valid: Bool { [tone, dynamics, stereo].allSatisfy { (0...100).contains($0) } }
}
