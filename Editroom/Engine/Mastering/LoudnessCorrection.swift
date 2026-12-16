import Foundation

/// Estimate how much power still responds to gain after peak limiting.
/// Over a small interval, limited sections supply roughly constant power, while
/// the rest scales with input power. If gating changes, fall back to a dB step.
struct LoudnessCorrection {
    private var previous: (gain: Double, level: Double)?

    mutating func next(gain: Double, level: Double, target: Double) -> Double {
        defer { previous = (gain, level) }
        let error = target - level
        let fallback = gain + error
        guard let previous, abs(gain - previous.gain) > 0.01 else { return fallback }
        let input = 1 - pow(10, (previous.gain - gain) / 10)
        let output = 1 - pow(10, (previous.level - level) / 10)
        let slope = output / input
        guard slope > 0.01, slope < 1 else { return fallback }
        let ratio = 1 + (pow(10, error / 10) - 1) / slope
        guard ratio > 0, ratio.isFinite else { return fallback }
        let step = 10 * log10(ratio)
        let bound = min(6, abs(error) * 4)
        return gain + min(bound, max(-bound, step))
    }
}
