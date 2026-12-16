import Foundation

enum Failure: Error { case check(String) }
var checks = 0
func check(_ condition: Bool, _ message: String) throws {
    guard condition else { throw Failure.check(message) }
    checks += 1
}
func rejects(_ expected: MasteringError, _ action: () throws -> Void) throws {
    do {
        try action()
        throw Failure.check("expected \(expected)")
    } catch let error as MasteringError { try check(error == expected, "unexpected error \(error)") }
}
func signal(_ count: Int, _ sample: (Double) -> (Double, Double)) -> [Float] {
    var pcm = [Float]()
    for i in 0..<count {
        let (l, r) = sample(Double(i) / 48000)
        pcm.append(Float(l))
        pcm.append(Float(r))
    }
    return pcm
}
func peak(_ x: [Float]) -> Float { x.reduce(0) { max($0, abs($1)) } }
func tone(_ hz: Double, _ amplitude: Double = 0.2) -> [Float] {
    signal(48000) { t in
        let v = amplitude * sin(t * hz * 2 * Double.pi)
        return (v, v)
    }
}
func rms(_ x: [Float]) -> Double {
    let window = x.suffix(x.count / 2)
    return sqrt(window.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(window.count))
}

let full = MasteringSettings(
    bass: 2, warmth: 3, clarity: -1, width: 135, density: 6,
    harshness: 80, multiband: true, midDB: 1)
let sweep = signal(48017) { t in
    let v = 0.5 * sin(2 * Double.pi * (30 * t + 9900 * t * t))
    return (v, 0.3 * cos(2 * Double.pi * 3200 * t) + 0.5 * v)
}
let silent = [Float](repeating: 0, count: 96000)
let clean = tone(1000)
let anti = signal(48000) { t in
    let v = 0.5 * sin(t * 2 * Double.pi * 60)
    return (v, -v)
}
try check(try OfflineMaster.render(sweep, settings: .init()) == sweep, "neutral")
try check(try OfflineMaster.render(silent, settings: full) == silent, "zero input")
try check(try OfflineMaster.render(anti, settings: .init(width: 0)) == silent, "mono null")
try check(try OfflineMaster.render(clean, settings: .init(width: 200)) == clean, "mono width")
try check(try rms(OfflineMaster.render(anti, settings: .init(width: 110))) < rms(anti) * 0.6, "low side")
try check(try rms(OfflineMaster.render(tone(60), settings: .init(bass: 6))) > 0.25, "bass shelf")
try check(try rms(OfflineMaster.render(tone(16000), settings: .init(clarity: 6))) > 0.24, "clarity")
try check(try rms(OfflineMaster.render(clean, settings: .init(midDB: -6))) < 0.08, "bell")
try check(try rms(OfflineMaster.render(tone(6500, 0.9), settings: .init(harshness: 100))) < 0.55, "deess")
try check(try rms(OfflineMaster.render(clean, settings: .init(warmth: 4))) > rms(clean), "warmth")
let rendered = try OfflineMaster.render(sweep, settings: full)
for n in [1, 7, 64, 255, 4096, 48017] {
    try check(try OfflineMaster.render(sweep, settings: full, blockFrames: n) == rendered, "block \(n)")
}
var chain = try MasteringChain(full)
var tmp = sweep
try chain.process(&tmp)
let tail = try chain.flush()
try check(tail.count == 2 && chain.latencyFrames == 1, "saturation delay")
try check(try chain.flush().isEmpty, "flush once")
try chain.reset()
var fresh = sweep
try chain.process(&fresh)
try check(tmp == fresh, "reset")
for frames in [1, 7, 247, 248, 249, 1025, 48000] {
    var impulse = [Float](repeating: 0, count: frames * 2)
    impulse[impulse.count - 2] = 0.8
    let out = try OfflineMaster.render(impulse, settings: full)
    try check(out.count == impulse.count && abs(out[out.count - 2]) > 0.1, "last sample")
    var limiter = PeakLimiter(ceilingDB: -1.1)
    var limited = impulse
    limiter.process(&limited)
    limited += limiter.flush()
    try check(Array(limited.dropFirst(2 * limiter.latency)) == impulse, "limiter delay")
}
let twoTone = signal(96000) { t in
    let v = sin(t * 2 * Double.pi * 80) * 0.9 + sin(t * 2 * Double.pi * 7000) * 0.8
    return (v, v * 0.8)
}
let a = try OfflineMaster.render(twoTone, settings: .init(density: 9))
let b = try OfflineMaster.render(twoTone, settings: .init(density: 9, multiband: true))
try check(a != b && peak(a) < peak(twoTone) * pow(10, 9 * 0.86 / 20), "compression and multiband")
let reading = OfflineMaster.measure(clean)!
try check(abs(reading.lufs + 14) < 0.1, "1k calibration")
var spikes = clean
spikes[21000] = 4
spikes[spikes.count - 1] = -3
let result = try OfflineMaster.calibrate(spikes, target: -14)
try check(result.pcm.count == spikes.count && abs(result.reading.lufs + 14) <= 0.2, "target")
try check(result.reading.truePeakDB <= -1 && abs(result.pcm.last!) > 0.1, "peak and tail")
for _ in 1...4 {
    try check(try OfflineMaster.calibrate(spikes, target: -14).pcm == result.pcm, "repeatability")
}
try rejects(.invalidPCM) { _ = try OfflineMaster.render([1], settings: full) }
try rejects(.invalidPCM) { _ = try OfflineMaster.render([0, .nan], settings: full) }
try rejects(.invalidSettings) { _ = try MasteringChain(.init(width: 201)) }
try rejects(.insufficientSignal) { _ = try OfflineMaster.calibrate(silent, target: -14) }
try rejects(.insufficientSignal) { _ = try OfflineMaster.calibrate([0, 1], target: -14) }
try rejects(.targetUnreachable) { _ = try OfflineMaster.calibrate(clean, target: -9, ceiling: -30) }
// A 12 kHz tone offset by pi/4 has a true peak well above its sample peak.
let intersample = signal(48000) { t in
    let v = sin(2 * Double.pi * 12000 * t + Double.pi / 4)
    return (v, v)
}
let before = OfflineMaster.measure(intersample)!
try check(before.truePeakDB - before.peakDB > 2.8, "intersample detection")
let guarded = try OfflineMaster.limit(intersample)
try check(OfflineMaster.measure(guarded)!.truePeakDB <= -1, "limiting without LUFS")
try check(guarded.count == intersample.count, "limiting length")
try rejects(.invalidPCM) { _ = try OfflineMaster.limit([.infinity, 0]) }
try rejects(.invalidSettings) { _ = try OfflineMaster.limit(clean, ceiling: 1) }
try rejects(.invalidPCM) { _ = try OfflineMaster.render(clean, settings: full, blockFrames: 0) }
// Steady low tone surrounds a single transient. A hard gain step would exceed the adjacent-sample bound.
var transient = tone(100, 0.4)
transient[48000] = 3
let smoothed = try OfflineMaster.limit(transient)
var maxStep: Float = 0
for i in stride(from: 2, to: smoothed.count, by: 2) where i != 48000 && i != 48002 {
    maxStep = max(maxStep, abs(smoothed[i] - smoothed[i - 2]))
}
try check(maxStep < 0.01, "limiter gain discontinuity")
let multiband = try OfflineMaster.render(tone(180, 0.0001), settings: .init(density: 6, multiband: true))
try check(abs(rms(multiband) / rms(tone(180, 0.0001)) - pow(10, 6 * 0.86 / 20)) < 0.00001, "crossover null")
// Locate the impulse peak before any delay compensation.
var pulse = [Float](repeating: 0, count: 2048)
pulse[128] = 0.25
var delayed = try MasteringChain(.init(warmth: 3))
try delayed.process(&pulse)
try check(pulse.firstIndex(of: peak(pulse)) == 130, "measured warmth delay")
var ahead = PeakLimiter(ceilingDB: -1.25)
ahead.process(&pulse)
try check(pulse.firstIndex(of: peak(pulse)) == 626, "measured serial delay")
// Auto tone decisions must be independent of the CAF decoder's block boundaries.
func analyzeTone(_ samples: [Float], base: MasteringSettings = .init(), chunk: Int = 8192) throws -> AutoTone.Report {
    var analyzer = AutoTone()
    for i in stride(from: 0, to: samples.count, by: chunk) {
        try analyzer.add(Array(samples[i..<min(samples.count, i + chunk)]))
    }
    var read = false
    guard let level = LoudnessMeter.measure(gainDB: 0, limitDB: nil, next: {
        if read { return nil }
        read = true
        return samples
    }) else { throw MasteringError.insufficientSignal }
    return try analyzer.report(level, from: base, ceiling: -1)
}
try rejects(.insufficientSignal) { _ = try analyzeTone(tone(440)) }
try rejects(.insufficientSignal) { _ = try analyzeTone([Float](repeating: 0, count: 288000)) }
try rejects(.insufficientSignal) { _ = try analyzeTone(tone(440) + [Float](repeating: 0, count: 288000)) }
try rejects(.invalidPCM) { _ = try analyzeTone([Float.nan, 0]) }
let bassHeavy = signal(144000) { t in
    let x = sin(2 * .pi * 60 * t) * 0.25
    return (x, x)
}
let bassReport = try analyzeTone(bassHeavy)
let splitReport = try analyzeTone(bassHeavy, chunk: 994)
try check(bassReport.effects.bass == -1.5 && bassReport.effects.width == 100, "bass and mono compatibility")
try check(bassReport.effects == splitReport.effects, "stable block split")
let bright = try analyzeTone(signal(144000) { t in
    let x = 0.25 * sin(2 * .pi * 9000 * t)
    return (x, -x)
})
try check(bright.effects.width == 90 && bright.effects.clarity == -1.5, "anti-phase and bright spectrum")
try check(bright.effects.harshness == 0, "steady treble is not a transient")
let bursts = try analyzeTone(signal(144000) { t in
    let hz = Int(t * 20) % 10 == 0 ? 8000.0 : 450.0
    let x = 0.2 * sin(2 * .pi * hz * t)
    return (x, x)
})
try check(bursts.effects.harshness > 0, "high frequency bursts")
let clippedTone = try analyzeTone(signal(144000) { t in
    let x = 1.05 * sin(2 * .pi * 80 * t)
    return (x, x)
}, base: MasteringSettings(bass: -12, density: -6))
try check(clippedTone.clipped > 0 && clippedTone.effects.valid && clippedTone.effects.density == -6, "clipping guard")
// Strength is stored separately from the base controls and resolved once per chain.
var adjustable = full
let originalTone = try OfflineMaster.render(sweep, settings: full)
let legacyData = try JSONEncoder().encode(full)
try check(!String(decoding: legacyData, as: UTF8.self).contains("intensity"), "legacy settings encoded unchanged")
let legacyTone = try JSONDecoder().decode(MasteringSettings.self, from: legacyData)
try check(legacyTone.strength == 100, "old project strength")
adjustable.strength = 0
let bypassed = try OfflineMaster.render(sweep, settings: adjustable)
try check(bypassed == sweep && adjustable.baseTone == full, "zero strength, reversible bypass")
adjustable.strength = 50
let natural = adjustable.effectiveTone
try check(natural.bass == 1 && natural.width == 117.5 && natural.midHz == 1000 && natural.harshness == 40, "natural scaling")
var restart = try MasteringChain(adjustable)
var firstPass = sweep, secondPass = sweep
try restart.process(&firstPass)
try restart.reset()
try restart.process(&secondPass)
try check(firstPass == secondPass, "reset retains strength")
adjustable.strength = 200
let strong = adjustable.effectiveTone
try check(strong.valid && strong.harshness == 100 && strong.width == 170 && strong.density == 12, "strong scaling and clamps")
let stored = try JSONDecoder().decode(MasteringSettings.self, from: JSONEncoder().encode(adjustable))
try check(stored == adjustable && stored.strength == 200, "strength settings round trip")
adjustable.strength = 100
let recovered = try OfflineMaster.render(sweep, settings: adjustable)
try check(recovered == originalTone && adjustable == full, "return to standard without drift")
adjustable.strength = 201
try rejects(.invalidSettings) { _ = try MasteringChain(adjustable) }
adjustable.strength = -1
try rejects(.invalidSettings) { _ = try MasteringChain(adjustable) }

func referenceReport(_ power: Double, _ range: Double) -> AutoTone.Report {
    .init(level: bassReport.level, low: power, high: power, harshFraction: 0, spread: range,
          correlation: 0.5, crest: range, sideRatio: power, clipped: 0, effects: MasteringSettings())
}
let referenceCurve = ReferenceCurve(source: referenceReport(0.001, 18), reference: referenceReport(0.4, 4))
let noMatch = MatchAmounts(tone: 0, dynamics: 0, stereo: 0)
try check(referenceCurve.apply(full, amounts: noMatch) == full, "zero reference amounts are transparent")
let flat = MasteringSettings()
var expectedTone = flat
expectedTone.bass = 4
expectedTone.clarity = 3
try check(referenceCurve.apply(flat, amounts: .init(tone: 100, dynamics: 0, stereo: 0)) == expectedTone, "bounded tone only")
var expectedDynamics = flat
expectedDynamics.density = 3
try check(referenceCurve.apply(flat, amounts: .init(tone: 0, dynamics: 100, stereo: 0)) == expectedDynamics, "bounded dynamics only")
var expectedStereo = flat
expectedStereo.width = 124
try check(referenceCurve.apply(flat, amounts: .init(tone: 0, dynamics: 0, stereo: 100)) == expectedStereo, "bounded width only")
let silentBands = ReferenceCurve(source: referenceReport(0, 4), reference: referenceReport(0.4, 4))
try check(silentBands.apply(flat, amounts: .init()) == flat, "no compensation for missing bands")
try check(!MatchAmounts(tone: .nan).valid && !MatchAmounts(stereo: 101).valid, "reject invalid match amounts")
let matchMax = MatchAmounts(tone: 100, dynamics: 100, stereo: 100)
adjustable.strength = 200
try check(referenceCurve.apply(adjustable, amounts: matchMax).effectiveTone.valid, "strong reference limits")
// A 100 ms transient over a much quieter bed used to miss the target by 0.30–0.36 LU.
let loudBurst = signal(192000) { t in
    let x = 0.08838 * (pow(10.0, -24.0 / 20) + (t >= 2 && t < 2.1 ? 1 : 0)) * sin(880 * Double.pi * t)
    return (x, x)
}
for cap in [-0.85, -1.0, -1.25] {
    let calibrated = try OfflineMaster.calibrate(loudBurst, target: -14, ceiling: cap)
    try check(abs(calibrated.reading.lufs + 14) <= 0.05 && calibrated.passes <= 3, "transient calibration")
    try check(calibrated.reading.truePeakDB <= cap && calibrated.pcm.count == loudBurst.count, "transient peak and duration")
}
var flatResponse = LoudnessCorrection()
_ = flatResponse.next(gain: 0, level: -22, target: -14)
try check(flatResponse.next(gain: 1, level: -22, target: -14) == 9, "constant power fallback")
print("PASS \(checks) checks. Warmth 1 frame, limiter \(PeakLimiter(ceilingDB: -1).latency) frames.")
