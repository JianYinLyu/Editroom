import Foundation

/// A track's equalizer, or the whole mix's: four to eight bands and a rumble cut.
/// The first band is a low shelf, the fourth a high shelf, and every other one a bell.
struct Equalizer: Codable, Hashable {
    struct Band: Codable, Hashable {
        var hz: Double
        var db: Double
        /// How narrow the band is: higher is narrower.
        var q: Double

        init(_ hz: Double, _ db: Double, _ q: Double) {
            self.hz = min(max(hz.isFinite ? hz : 1000, Equalizer.hzRange.lowerBound), Equalizer.hzRange.upperBound)
            self.db = min(max(db.isFinite ? db : 0, Equalizer.dbRange.lowerBound), Equalizer.dbRange.upperBound)
            self.q = min(max(q.isFinite ? q : 1, Equalizer.qRange.lowerBound), Equalizer.qRange.upperBound)
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(try c.decodeIfPresent(Double.self, forKey: .hz) ?? 1000, try c.decodeIfPresent(Double.self, forKey: .db) ?? 0,
                      try c.decodeIfPresent(Double.self, forKey: .q) ?? 1)
        }
    }

    enum Shape { case lowShelf, bell, highShelf }

    enum Preset: String, CaseIterable {
        case voice, musicBed, phone, warm, bright, cutRumble

        var title: String {
            switch self {
            case .voice: "Voice"
            case .musicBed: "Music Bed"
            case .phone: "Phone"
            case .warm: "Warm"
            case .bright: "Bright"
            case .cutRumble: "Cut Rumble"
            }
        }

        /// The name agents use.
        var key: String { self == .musicBed ? "music_bed" : self == .cutRumble ? "cut_rumble" : rawValue }

        var equalizer: Equalizer {
            switch self {
            case .voice: Equalizer(cutRumble: true, [(120, -1.5, 0.7), (300, -2.5, 1.2), (3200, 3.5, 1), (9000, 2, 0.7)])
            case .musicBed: Equalizer(cutRumble: false, [(100, 1, 0.7), (400, -1, 1), (2500, -4, 0.9), (10000, 1.5, 0.7)])
            case .phone: Equalizer(cutRumble: true, [(250, -12, 0.7), (1200, 4, 0.8), (3000, 3, 1), (4500, -12, 0.7)])
            case .warm: Equalizer(cutRumble: false, [(150, 3, 0.7), (400, 1, 1), (3500, -1.5, 1), (9000, -3, 0.7)])
            case .bright: Equalizer(cutRumble: false, [(120, -1, 0.7), (500, -1, 1), (4000, 2, 1), (10000, 4, 0.7)])
            case .cutRumble: Equalizer(cutRumble: true, Equalizer.flatBands.map { ($0.hz, $0.db, $0.q) })
            }
        }
    }

    static let hzRange = 30.0...16000.0
    static let dbRange = -12.0...12.0
    static let qRange = 0.3...6.0
    static let bandRange = 4...8
    /// The rumble cut, which some presets carry: a high-pass at this frequency.
    static let rumbleHz = 80.0, rumbleQ = 0.71
    static let flatBands = [Band(120, 0, 0.7), Band(350, 0, 1), Band(3000, 0, 1), Band(9000, 0, 0.7)]

    /// Off keeps the settings and leaves the sound alone.
    var on = true
    var cutRumble = false
    var bands = Equalizer.flatBands

    init() {}

    private init(cutRumble: Bool, _ bands: [(Double, Double, Double)]) {
        self.cutRumble = cutRumble
        self.bands = bands.map { Band($0.0, $0.1, $0.2) }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        on = try c.decodeIfPresent(Bool.self, forKey: .on) ?? true
        cutRumble = try c.decodeIfPresent(Bool.self, forKey: .cutRumble) ?? false
        bands = try c.decodeIfPresent([Band].self, forKey: .bands) ?? Equalizer.flatBands
        tidy()
    }

    /// Between four and eight bands: missing ones come in flat, extra ones go.
    mutating func tidy() {
        if bands.count > Equalizer.bandRange.upperBound { bands.removeLast(bands.count - Equalizer.bandRange.upperBound) }
        while bands.count < Equalizer.bandRange.lowerBound { bands.append(Equalizer.flatBands[bands.count]) }
    }

    /// It changes the sound: on, with the rumble cut or a band off zero.
    var active: Bool { on && (cutRumble || bands.contains { abs($0.db) > 0.001 }) }

    /// The preset these settings are, if they're one.
    var preset: Preset? { Preset.allCases.first { $0.equalizer.bands == bands && $0.equalizer.cutRumble == cutRumble } }

    static func shape(_ index: Int) -> Shape { index == 0 ? .lowShelf : index == 3 ? .highShelf : .bell }

    /// Short names for the bands: words for the first four alone, numbers once there are more.
    static func label(_ index: Int, of count: Int) -> String {
        count > 4 ? "\(index + 1)" : ["Low", "Low Mid", "High Mid", "High"][min(max(index, 0), 3)]
    }

    var canAddBand: Bool { bands.count < Equalizer.bandRange.upperBound }

    /// Only an added band (the fifth on) can go.
    func canRemoveBand(_ index: Int) -> Bool { index >= Equalizer.bandRange.lowerBound && index < bands.count }

    /// A new flat bell in the middle of the widest gap between the bands. Returns its index.
    @discardableResult mutating func addBand() -> Int? {
        guard canAddBand else { return nil }
        let sorted = bands.map(\.hz).sorted()
        var best = (ratio: 0.0, hz: 1000.0)
        for (a, b) in zip(sorted, sorted.dropFirst()) where b / a > best.ratio { best = (b / a, (a * b).squareRoot()) }
        bands.append(Band(best.hz, 0, 1))
        return bands.count - 1
    }

    mutating func removeBand(_ index: Int) {
        guard canRemoveBand(index) else { return }
        bands.remove(at: index)
    }

    /// The gain in dB these settings give at a frequency, for the curve. The same maths as the sound.
    func gain(at hz: Double, rate: Double = 48000) -> Double {
        guard on else { return 0 }
        var db = 0.0
        if cutRumble { db += EqualizerFilter.Co.highPass(Equalizer.rumbleHz, Equalizer.rumbleQ, rate).gain(at: hz, rate) }
        for (i, band) in bands.enumerated() where abs(band.db) > 0.001 {
            db += EqualizerFilter.Co.band(Equalizer.shape(i), band.hz, band.db, band.q, rate).gain(at: hz, rate)
        }
        return db
    }
}

extension Optional where Wrapped == Equalizer {
    /// It changes the sound.
    var active: Bool { self?.active ?? false }
}

/// Whose equalizer: a track's, or the whole mix's.
enum EqualizerTarget: Hashable {
    case track(UUID)
    case output
}
