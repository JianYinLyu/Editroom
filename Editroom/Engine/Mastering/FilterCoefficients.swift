import Foundation

/// One filter's coefficients (RBJ cookbook), divided by a0: b0, b1, b2, a1, a2.
enum FilterCoefficients {
    static let flat: [Double] = [1, 0, 0, 0, 0]

    /// Filters need their frequency under half the sample rate; this keeps it clear of that edge.
    private static func angle(_ hz: Double, _ rate: Double) -> Double { 2 * Double.pi * min(hz, 0.45 * rate) / rate }

    static func bell(_ hz: Double, _ db: Double, _ q: Double, _ rate: Double) -> [Double] {
        let a = pow(10, db / 40), w = angle(hz, rate), al = sin(w) / (2 * q), c = cos(w), a0 = 1 + al / a
        return [(1 + al * a) / a0, -2 * c / a0, (1 - al * a) / a0, -2 * c / a0, (1 - al / a) / a0]
    }

    static func shelf(high: Bool, _ hz: Double, _ db: Double, _ q: Double, _ rate: Double) -> [Double] {
        let a = pow(10, db / 40), w = angle(hz, rate), c = (high ? -1 : 1) * cos(w), s = 2 * a.squareRoot() * sin(w) / (2 * q)
        let a0 = (a + 1) + (a - 1) * c + s, k: Double = high ? -1 : 1
        return [a * ((a + 1) - (a - 1) * c + s) / a0, k * 2 * a * ((a - 1) - (a + 1) * c) / a0,
                a * ((a + 1) - (a - 1) * c - s) / a0, k * -2 * ((a - 1) + (a + 1) * c) / a0, ((a + 1) + (a - 1) * c - s) / a0]
    }

    static func highPass(_ hz: Double, _ q: Double, _ rate: Double) -> [Double] {
        let w = angle(hz, rate), c = cos(w), al = sin(w) / (2 * q), a0 = 1 + al
        return [(1 + c) / 2 / a0, -(1 + c) / a0, (1 + c) / 2 / a0, -2 * c / a0, (1 - al) / a0]
    }
}
