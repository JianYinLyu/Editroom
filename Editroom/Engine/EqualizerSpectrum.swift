import Accelerate
import Foundation
import os

/// What moves behind an equalizer's curve while it plays: how loud the sound is at each frequency, low to high.
enum Spectrum {
    /// Points along the curve, evenly spaced by pitch from `low` to `high`.
    static let points = 96
    static let low = 20.0, high = 20000.0
    /// Nothing is quieter than this, in decibels.
    static let floor: Float = -120

    static func hz(_ point: Double) -> Double { low * pow(high / low, point / Double(points - 1)) }

    /// Decibels (a full-level tone is 0) from the power a tap measured.
    static func decibels(_ power: [Float]) -> [Float] { power.map { $0 > 1e-12 ? 10 * log10($0) : floor } }
}

/// Listens to a stream of sound as it's queued to play, and keeps what it measured by the moment each part is
/// heard: the sound is queued a little ahead, so what's measured now is shown when it's reached.
final class SpectrumTap: @unchecked Sendable {
    /// 4096 samples at a time (frequencies 12 Hz apart at 48 kHz, enough for the low end), measured 47 times a second.
    private static let size = 4096, hop = 1024
    /// How long what's measured is kept: longer than sound is ever queued ahead.
    private static let kept = 3.0

    // Only on the queue that feeds it.
    private var rate = 0.0
    private var samples: [Float] = []
    /// When the first of `samples` is heard.
    private var start = 0.0
    private var window: [Float] = []
    private var setup: FFTSetup?
    private var real = [Float](repeating: 0, count: SpectrumTap.size / 2), imaginary = [Float](repeating: 0, count: SpectrumTap.size / 2)
    private var windowed = [Float](repeating: 0, count: SpectrumTap.size)
    /// For each point: the bins it covers (`high` under `low`: fewer than one), and the place among the bins where
    /// it sits (under 0: above the highest).
    private var map: [(low: Int, high: Int, at: Float)] = []

    private let measured = OSAllocatedUnfairLock(initialState: [(time: Double, power: [Float])]())

    deinit { if let setup { vDSP_destroy_fftsetup(setup) } }

    /// Interleaved samples, the first of them heard at `time`.
    func feed(_ buffer: UnsafePointer<Float>, frames: Int, channels: Int, rate: Double, at time: Double) {
        guard frames > 0, channels > 0, rate > 0 else { return }
        if rate != self.rate {
            self.rate = rate
            samples.removeAll(keepingCapacity: true)
            plan()
        }
        // Not carrying on from what came before (a seek, a gap): start again.
        if !samples.isEmpty, abs(start + Double(samples.count) / rate - time) > 0.005 { samples.removeAll(keepingCapacity: true) }
        if samples.isEmpty { start = time }
        // Left and right together.
        let first = samples.count
        samples.append(contentsOf: repeatElement(0, count: frames))
        samples.withUnsafeMutableBufferPointer { out in
            let mono = out.baseAddress! + first
            var share = 1 / Float(channels)
            for c in 0..<channels { vDSP_vsma(buffer + c, vDSP_Stride(channels), &share, mono, 1, mono, 1, vDSP_Length(frames)) }
        }
        var from = 0
        while samples.count - from >= Self.size {
            measure(from, at: start + (Double(from) + Double(Self.size) / 2) / rate)
            from += Self.hop
        }
        if from > 0 {
            samples.removeFirst(from)
            start += Double(from) / rate
        }
    }

    /// What was measured goes: the sound it was is no longer queued.
    func clear() {
        samples.removeAll(keepingCapacity: true)
        measured.withLock { $0.removeAll() }
    }

    /// The power at each point as heard at `time`, nil when nothing was measured for then.
    func power(at time: Double) -> [Float]? {
        measured.withLock { all in all.last { $0.time <= time }.flatMap { time - $0.time < 0.1 ? $0.power : nil } }
    }

    private func plan() {
        if setup == nil { setup = vDSP_create_fftsetup(vDSP_Length(log2(Double(Self.size))), FFTRadix(kFFTRadix2)) }
        if window.isEmpty {
            window = [Float](repeating: 0, count: Self.size)
            vDSP_hann_window(&window, vDSP_Length(Self.size), Int32(vDSP_HANN_DENORM))
        }
        let bin = rate / Double(Self.size), last = Self.size / 2 - 1
        map = (0..<Spectrum.points).map { i in
            let low = Spectrum.hz(Double(i) - 0.5) / bin, high = Spectrum.hz(Double(i) + 0.5) / bin
            let at = Spectrum.hz(Double(i)) / bin
            guard at <= Double(last) else { return (0, -1, -1) }
            return (max(1, Int(low.rounded(.up))), min(last, Int(high.rounded(.down))), Float(max(1, at)))
        }
    }

    private func measure(_ from: Int, at time: Double) {
        guard let setup else { return }
        samples.withUnsafeBufferPointer { vDSP_vmul($0.baseAddress! + from, 1, window, 1, &windowed, 1, vDSP_Length(Self.size)) }
        var power = [Float](repeating: 0, count: Self.size / 2)
        real.withUnsafeMutableBufferPointer { re in
            imaginary.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                windowed.withUnsafeBytes {
                    vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(Self.size / 2))
                }
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(log2(Double(Self.size))), FFTDirection(kFFTDirection_Forward))
                vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(Self.size / 2))
            }
        }
        // A full-level tone comes out of the windowed transform as half the size: scaled so it reads 1.
        var scale = 1 / Float(Self.size / 2 * Self.size / 2)
        vDSP_vsmul(power, 1, &scale, &power, 1, vDSP_Length(Self.size / 2))
        power[0] = 0
        let points: [Float] = map.map { m in
            if m.at < 0 { return 0 }
            if m.high >= m.low { return power[m.low...m.high].max() ?? 0 }
            // Low down, where the points are closer than the bins: between the two it sits between.
            let i = Int(m.at), part = m.at - Float(i)
            return power[i] + (power[min(i + 1, power.count - 1)] - power[i]) * part
        }
        measured.withLock { all in
            all.removeAll { $0.time >= time || $0.time < time - Self.kept }
            all.append((time, points))
        }
    }
}
