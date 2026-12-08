import Foundation

/// The equalizer's sound: one filter for the rumble cut and one per band, run in a row over interleaved Float
/// samples. The filters keep their memory as Double (transposed direct form II), which stays exact for a low band at
/// a high sample rate. A change of settings (or from one clip to the next) glides in over about 10 ms, so it never clicks.
/// Not safe across threads: each stream owns its own and uses it on one queue.
final class EqualizerFilter {
    /// One filter's coefficients (RBJ cookbook), already divided by a0.
    struct Co {
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0

        /// Filters need their frequency under half the sample rate; this keeps it clear of that edge.
        private static func angle(_ hz: Double, _ rate: Double) -> Double { 2 * Double.pi * min(hz, 0.45 * rate) / rate }

        static func bell(_ hz: Double, _ db: Double, _ q: Double, _ rate: Double) -> Co {
            let a = pow(10, db / 40), w = angle(hz, rate), al = sin(w) / (2 * q), c = cos(w)
            let a0 = 1 + al / a
            return Co(b0: (1 + al * a) / a0, b1: -2 * c / a0, b2: (1 - al * a) / a0, a1: -2 * c / a0, a2: (1 - al / a) / a0)
        }

        static func lowShelf(_ hz: Double, _ db: Double, _ q: Double, _ rate: Double) -> Co {
            let a = pow(10, db / 40), w = angle(hz, rate), c = cos(w), al = sin(w) / (2 * q), s = 2 * a.squareRoot() * al
            let a0 = (a + 1) + (a - 1) * c + s
            return Co(b0: a * ((a + 1) - (a - 1) * c + s) / a0, b1: 2 * a * ((a - 1) - (a + 1) * c) / a0,
                      b2: a * ((a + 1) - (a - 1) * c - s) / a0, a1: -2 * ((a - 1) + (a + 1) * c) / a0, a2: ((a + 1) + (a - 1) * c - s) / a0)
        }

        static func highShelf(_ hz: Double, _ db: Double, _ q: Double, _ rate: Double) -> Co {
            let a = pow(10, db / 40), w = angle(hz, rate), c = cos(w), al = sin(w) / (2 * q), s = 2 * a.squareRoot() * al
            let a0 = (a + 1) - (a - 1) * c + s
            return Co(b0: a * ((a + 1) + (a - 1) * c + s) / a0, b1: -2 * a * ((a - 1) + (a + 1) * c) / a0,
                      b2: a * ((a + 1) + (a - 1) * c - s) / a0, a1: 2 * ((a - 1) - (a + 1) * c) / a0, a2: ((a + 1) - (a - 1) * c - s) / a0)
        }

        static func highPass(_ hz: Double, _ q: Double, _ rate: Double) -> Co {
            let w = angle(hz, rate), c = cos(w), al = sin(w) / (2 * q), a0 = 1 + al
            return Co(b0: (1 + c) / 2 / a0, b1: -(1 + c) / a0, b2: (1 + c) / 2 / a0, a1: -2 * c / a0, a2: (1 - al) / a0)
        }

        static func band(_ shape: Equalizer.Shape, _ hz: Double, _ db: Double, _ q: Double, _ rate: Double) -> Co {
            switch shape {
            case .lowShelf: lowShelf(hz, db, q, rate)
            case .bell: bell(hz, db, q, rate)
            case .highShelf: highShelf(hz, db, q, rate)
            }
        }

        /// The gain in dB this filter gives at a frequency, straight from its transfer function.
        func gain(at hz: Double, _ rate: Double) -> Double {
            let w = 2 * Double.pi * min(hz, 0.5 * rate) / rate
            let nr = b0 + b1 * cos(w) + b2 * cos(2 * w), ni = -(b1 * sin(w) + b2 * sin(2 * w))
            let dr = 1 + a1 * cos(w) + a2 * cos(2 * w), di = -(a1 * sin(w) + a2 * sin(2 * w))
            return 10 * log10(max((nr * nr + ni * ni) / max(dr * dr + di * di, 1e-300), 1e-30))
        }
    }

    private struct Setting { var hz = 1000.0, db = 0.0, q = 1.0 }

    private static let bands = Equalizer.bandCount
    /// Coefficients are worked out afresh this often while a change glides in.
    private static let block = 32
    private static let glide = 0.010

    private var target = [Setting](repeating: Setting(), count: EqualizerFilter.bands)
    private var now = [Setting](repeating: Setting(), count: EqualizerFilter.bands)
    private var co = [Co](repeating: Co(), count: EqualizerFilter.bands)
    /// The rumble cut is mixed in from 0 (none of it) to 1 (all of it).
    private var rumbleTarget = 0.0, rumbleNow = 0.0
    private var rumbleCo = Co()
    /// Each filter's memory: two values per channel, the rumble cut's first.
    private var z: [Double] = []
    private var rate = 0.0, channels = 0
    /// Nothing has run yet, so settings land at once.
    private var fresh = true
    private var pending = false
    private var blocksLeft = 0

    /// Nothing to do, now or on the way: the caller can leave the samples alone.
    private(set) var passes = true
    /// The filters are still sounding from what went through them, though the input may have stopped.
    private(set) var ringing = false

    /// The settings to play. Nil, or one that's switched off or flat, leaves the sound alone.
    func set(_ eq: Equalizer?) {
        let live = eq?.active == true ? eq : nil
        for i in 0..<EqualizerFilter.bands {
            var t = target[i]
            if let live, i < live.bands.count, abs(live.bands[i].db) > 0.001 {
                t = Setting(hz: live.bands[i].hz, db: live.bands[i].db, q: live.bands[i].q)
            } else {
                t.db = 0
            }
            // A band coming up from nothing starts where it's going; one going down to nothing stays where it is.
            if now[i].db == 0 { now[i].hz = t.hz; now[i].q = t.q }
            if t.db == 0 { t.hz = now[i].hz; t.q = now[i].q }
            target[i] = t
        }
        rumbleTarget = live?.cutRumble == true ? 1 : 0
        if fresh {
            now = target
            rumbleNow = rumbleTarget
            if rate > 0 { coefficients() }
        } else if !settled {
            pending = true
        }
        passes = idle
    }

    /// Forgets what went through: for a jump to another place in the sound. Settings land at once after it.
    func reset() {
        for i in z.indices { z[i] = 0 }
        fresh = true
        pending = false
        blocksLeft = 0
        now = target
        rumbleNow = rumbleTarget
        if rate > 0 { coefficients() }
        ringing = false
        passes = idle
    }

    private var settled: Bool {
        rumbleNow == rumbleTarget && !zip(now, target).contains { $0.db != $1.db || $0.hz != $1.hz || $0.q != $1.q }
    }

    private var idle: Bool { rumbleNow == 0 && rumbleTarget == 0 && !now.contains { $0.db != 0 } && !target.contains { $0.db != 0 } }

    private func coefficients() {
        for i in 0..<EqualizerFilter.bands where now[i].db != 0 {
            co[i] = Co.band(Equalizer.shape(i), now[i].hz, now[i].db, now[i].q, rate)
        }
        rumbleCo = Co.highPass(Equalizer.rumbleHz, Equalizer.rumbleQ, rate)
    }

    /// One step of the glide: gain moves evenly in dB, frequency and width evenly by ratio.
    private func step() {
        let k = 1 / Double(blocksLeft)
        for i in 0..<EqualizerFilter.bands {
            let t = target[i]
            guard now[i].db != t.db || now[i].hz != t.hz || now[i].q != t.q else { continue }
            if blocksLeft == 1 {
                now[i] = t
            } else {
                now[i].db += (t.db - now[i].db) * k
                now[i].hz *= pow(t.hz / now[i].hz, k)
                now[i].q *= pow(t.q / now[i].q, k)
            }
            if now[i].db != 0 { co[i] = Co.band(Equalizer.shape(i), now[i].hz, now[i].db, now[i].q, rate) }
        }
        blocksLeft -= 1
    }

    /// Filters `frames` frames of interleaved samples in place.
    func process(_ samples: UnsafeMutablePointer<Float>, frames: Int, channels ch: Int, rate r: Double) {
        guard frames > 0, ch > 0, r > 0 else { return }
        if ch != channels {
            channels = ch
            z = [Double](repeating: 0, count: (EqualizerFilter.bands + 1) * ch * 2)
        }
        if r != rate {
            rate = r
            coefficients()
        }
        fresh = false
        if pending {
            pending = false
            blocksLeft = max(1, Int((EqualizerFilter.glide * rate / Double(EqualizerFilter.block)).rounded(.up)))
        }
        var at = 0
        z.withUnsafeMutableBufferPointer { z in
            while at < frames {
                let n = min(EqualizerFilter.block, frames - at)
                let rumbleFrom = rumbleNow
                if blocksLeft > 0 {
                    rumbleNow = blocksLeft == 1 ? rumbleTarget : rumbleNow + (rumbleTarget - rumbleNow) / Double(blocksLeft)
                    step()
                    // A band that has come down to nothing forgets what went through it.
                    for i in 0..<EqualizerFilter.bands where now[i].db == 0 {
                        for j in ((i + 1) * ch * 2)..<((i + 2) * ch * 2) { z[j] = 0 }
                    }
                }
                let start = samples + at * ch
                if rumbleFrom > 0 || rumbleNow > 0 {
                    let c = rumbleCo, rise = (rumbleNow - rumbleFrom) / Double(n)
                    for channel in 0..<ch {
                        var z1 = z[channel * 2], z2 = z[channel * 2 + 1], mix = rumbleFrom
                        var p = start + channel
                        for _ in 0..<n {
                            let v = Double(p.pointee), y = c.b0 * v + z1
                            z1 = c.b1 * v - c.a1 * y + z2
                            z2 = c.b2 * v - c.a2 * y
                            mix += rise
                            p.pointee = Float(v + (y - v) * mix)
                            p += ch
                        }
                        z[channel * 2] = z1
                        z[channel * 2 + 1] = z2
                    }
                    if rumbleNow == 0 { for j in 0..<(ch * 2) { z[j] = 0 } }
                }
                for i in 0..<EqualizerFilter.bands where now[i].db != 0 {
                    let c = co[i], base = (i + 1) * ch * 2
                    for channel in 0..<ch {
                        var z1 = z[base + channel * 2], z2 = z[base + channel * 2 + 1]
                        var p = start + channel
                        for _ in 0..<n {
                            let v = Double(p.pointee), y = c.b0 * v + z1
                            z1 = c.b1 * v - c.a1 * y + z2
                            z2 = c.b2 * v - c.a2 * y
                            p.pointee = Float(y)
                            p += ch
                        }
                        z[base + channel * 2] = z1
                        z[base + channel * 2 + 1] = z2
                    }
                }
                at += n
            }
            // Memory this small is silence: dropped, so a filter left alone stops for good (and never slows down on
            // numbers too small to hold).
            var most = 0.0
            for v in z { most = max(most, abs(v)) }
            if most < 1e-9 { for j in z.indices { z[j] = 0 } }
            ringing = most >= 1e-9
        }
        passes = idle
    }
}
