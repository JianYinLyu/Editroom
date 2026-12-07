import AVFoundation
import Foundation

/// The equalizer's checks, run at the end of the self-test. They make their own sound (three steady tones), so
/// what an equalizer did to a file can be measured tone by tone.
extension SelfTest {
    private static let toneHz = [100.0, 1000.0, 8000.0]

    /// A WAV of the three tones, each at `level`.
    private static func toneFile(_ url: URL, rate: Double, channels: Int, seconds: Double, level: Float = 0.05) -> Bool {
        let n = Int(rate * seconds)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: AVAudioChannelCount(channels), interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)), let data = buffer.floatChannelData else { return false }
        buffer.frameLength = AVAudioFrameCount(n)
        for c in 0..<channels {
            for i in 0..<n {
                let t = Double(i) / rate
                data[c][i] = level * Float(toneHz.reduce(0) { $0 + sin(2 * Double.pi * $1 * t) })
            }
        }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                                       AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        try? FileManager.default.removeItem(at: url)
        guard let file = try? AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false) else { return false }
        return (try? file.write(from: buffer)) != nil
    }

    /// A sound file's left channel and its sample rate.
    private static func sound(_ url: URL) -> (samples: [Float], rate: Double)? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, let data = buffer.floatChannelData else { return nil }
        return (Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))), file.processingFormat.sampleRate)
    }

    /// How loud one frequency is in a run of samples, in dB (a full-scale sine is 0). `step` and `offset` pick one
    /// channel out of interleaved samples.
    private static func level(_ s: [Float], hz: Double, rate: Double, from: Int, count: Int, step: Int = 1, offset: Int = 0) -> Double {
        guard count > 0, (from + count - 1) * step + offset < s.count else { return -240 }
        let w = 2 * Double.pi * hz / rate
        var re = 0.0, im = 0.0
        for i in 0..<count {
            let v = Double(s[(from + i) * step + offset])
            re += v * cos(w * Double(i))
            im -= v * sin(w * Double(i))
        }
        return 20 * log10(max(2 * (re * re + im * im).squareRoot() / Double(count), 1e-12))
    }

    /// The three tones' levels in a file, over one second starting half a second in.
    private static func tones(_ url: URL) -> [Double]? {
        guard let (s, rate) = sound(url), s.count >= Int(rate * 1.5) else { return nil }
        return toneHz.map { level(s, hz: $0, rate: rate, from: Int(rate / 2), count: Int(rate)) }
    }

    /// An export that can't hang the run: past `limit` seconds it's cancelled and counts as failed.
    private static func timedExport(_ project: Project, _ media: MediaStore, _ settings: ExportSettings, to url: URL, limit: Double = 240) async -> Bool {
        try? FileManager.default.removeItem(at: url)
        let exporter = Exporter()
        let began = Date()
        exporter.start(project: project, media: media, settings: settings, url: url)
        while exporter.state == .running {
            if Date().timeIntervalSince(began) > limit {
                exporter.cancel()
                log("EXPORT FAIL \(url.lastPathComponent): not done after \(Int(limit)) s (at \(Int(exporter.progress * 100))%)")
                return false
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        if case .done = exporter.state { return true }
        log("EXPORT FAIL \(url.lastPathComponent): \(exporter.state)")
        return false
    }

    /// Float samples as playback hands them to the equalizers.
    private static func floatBuffer(_ samples: [Float], channels: Int, rate: Double, at frame: Int) -> CMSampleBuffer? {
        var asbd = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
                                               mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                             extensions: nil, formatDescriptionOut: &format) == noErr, let format else { return nil }
        let bytes = samples.count * 4
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &block) == kCMBlockBufferNoErr, let block else { return nil }
        let copied = samples.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }
        var out: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format,
                                                                   sampleCount: samples.count / channels,
                                                                   presentationTimeStamp: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(rate)),
                                                                   packetDescriptions: nil, sampleBufferOut: &out) == noErr else { return nil }
        return out
    }

    private static func floats(_ buffer: CMSampleBuffer) -> [Float] {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { return [] }
        var out = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
        guard !out.isEmpty else { return [] }
        _ = out.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
        return out
    }

    private static func signed(_ v: [Double]) -> String { v.map { String(format: "%+.2f", $0) }.joined(separator: " ") }

    static func equalizerChecks(project main: Project, media: MediaStore, outDir: URL) async -> Bool {
        var ok = true
        func report(_ name: String, _ good: Bool, _ detail: String) {
            log("\(name) \(good ? "OK" : "FAIL") \(detail)")
            ok = ok && good
        }
        typealias Band = Equalizer.Band

        // A track's settings and the whole mix's, used all the way down: five bands and the rumble cut, and four bands.
        var trackEQ = Equalizer()
        trackEQ.cutRumble = true
        trackEQ.bands = [Band(120, 5, 0.7), Band(900, -6, 1.2), Band(2500, 2, 1), Band(7000, 4, 0.7), Band(1000, 3, 4)]
        var outEQ = Equalizer()
        outEQ.bands = [Band(150, -3, 0.7), Band(1000, 2.5, 0.8), Band(4000, -2, 1), Band(9000, -4, 0.7)]
        let trackGain = toneHz.map { trackEQ.gain(at: $0) }, outGain = toneHz.map { outEQ.gain(at: $0) }
        func near(_ a: [Double], _ b: [Double], _ by: Double) -> Bool { a.count == b.count && !zip(a, b).contains { abs($0 - $1) > by } }

        // Saved and opened again; a project without one; values out of range; too few and too many bands.
        do {
            var p = Project()
            p.audioTracks[0].eq = trackEQ
            p.outputEQ = outEQ
            let back = (try? JSONEncoder().encode(p)).flatMap { try? JSONDecoder().decode(Project.self, from: $0) }
            let same = back?.audioTracks[0].eq == trackEQ && back?.outputEQ == outEQ && back?.audioTracks[1].eq == nil && back == p
            let plain = (try? JSONEncoder().encode(Project())).flatMap { String(data: $0, encoding: .utf8) } ?? "\"eq\""
            let noKeys = !plain.contains("\"outputEQ\"") && !plain.contains("\"eq\"")
            let old = try? JSONDecoder().decode(Project.self, from: Data(plain.utf8))
            let none = old != nil && old?.outputEQ == nil && old?.audioTracks.contains { $0.eq != nil } == false && old?.usesEqualizer == false
            func decode(_ json: String) -> Equalizer? { try? JSONDecoder().decode(Equalizer.self, from: Data(json.utf8)) }
            let wild = decode(#"{"bands":[{"hz":5,"db":40,"q":100},{"hz":99999,"db":-40,"q":0.01},{"hz":1000}]}"#)
            let clamped = wild?.on == true && wild?.cutRumble == false && wild?.bands.count == 4 && wild?.bands[0] == Band(30, 12, 6)
                && wild?.bands[1] == Band(16000, -12, 0.3) && wild?.bands[2] == Band(1000, 0, 1) && wild?.bands[3] == Equalizer.flatBands[3]
            let many = decode("{\"bands\":[" + (1...10).map { "{\"hz\":\($0 * 100),\"db\":1,\"q\":1}" }.joined(separator: ",") + "]}")
            let capped = many?.bands.count == 8 && many?.bands.last?.hz == 800
            let empty = decode("{}") == Equalizer()
            report("EQ ROUNDTRIP", same && noKeys && none && clamped && capped && empty,
                   "same=\(same) noKeys=\(noKeys) none=\(none) clamped=\(clamped) capped=\(capped) empty=\(empty)")
        }

        // The filters give the gain the curve draws, at every sample rate, on both channels, fed in uneven pieces.
        do {
            var worst = 0.0, where_ = ""
            for rate in [44100.0, 48000, 96000, 192000] {
                let n = Int(rate)
                for hz in [50.0, 100, 1000, 5000, 12000] {
                    var s = [Float](repeating: 0, count: n * 2)
                    for i in 0..<n {
                        let v = Float(0.25 * sin(2 * Double.pi * hz * Double(i) / rate))
                        s[2 * i] = v
                        s[2 * i + 1] = v * 0.5
                    }
                    let before = (0..<2).map { level(s, hz: hz, rate: rate, from: n / 2, count: n / 2, step: 2, offset: $0) }
                    let f = EqualizerFilter()
                    f.set(trackEQ)
                    var at = 0, piece = 0
                    s.withUnsafeMutableBufferPointer { p in
                        while at < n {
                            let c = min([1024, 37, 4096, 480][piece % 4], n - at)
                            f.process(p.baseAddress! + at * 2, frames: c, channels: 2, rate: rate)
                            at += c
                            piece += 1
                        }
                    }
                    for ch in 0..<2 {
                        let got = level(s, hz: hz, rate: rate, from: n / 2, count: n / 2, step: 2, offset: ch) - before[ch]
                        let off = abs(got - trackEQ.gain(at: hz, rate: rate))
                        if off > worst { worst = off; where_ = "\(Int(hz)) Hz at \(Int(rate))" }
                    }
                }
            }
            let exact = worst < 0.05

            // The lowest, narrowest, loudest bands at the highest rate: right, never wild, and silent again after.
            var low = Equalizer()
            low.bands[0] = Band(30, 12, 6)
            low.bands[1] = Band(30, 12, 6)
            let rate = 192000.0, n = Int(rate) * 3, tail = Int(rate) * 4
            var s = [Float](repeating: 0, count: n + tail)
            for i in 0..<n { s[i] = Float(0.02 * sin(2 * Double.pi * 30 * Double(i) / rate)) }
            let before = level(s, hz: 30, rate: rate, from: n - Int(rate), count: Int(rate))
            let f = EqualizerFilter()
            f.set(low)
            s.withUnsafeMutableBufferPointer { f.process($0.baseAddress!, frames: n + tail, channels: 1, rate: rate) }
            let lowGain = level(s, hz: 30, rate: rate, from: n - Int(rate), count: Int(rate)) - before
            let end = s[(n + tail - Int(rate) / 4)...].map { abs($0) }.max() ?? 1
            let steady = s.allSatisfy { $0.isFinite && abs($0) < 4 } && abs(lowGain - low.gain(at: 30, rate: rate)) < 0.1 && end < 1e-5 && !f.ringing

            // A change of settings glides to where it's going and never jumps past either setting on the way.
            var up = Equalizer(), down = Equalizer()
            up.bands[1] = Band(1000, 6, 1)
            down.bands[1] = Band(1000, -6, 1)
            let g = EqualizerFilter()
            g.set(up)
            var t = [Float](repeating: 0, count: 72000)
            for i in t.indices { t[i] = Float(0.25 * sin(2 * Double.pi * 1000 * Double(i) / 48000)) }
            let plain = level(t, hz: 1000, rate: 48000, from: 48000, count: 24000)
            t.withUnsafeMutableBufferPointer { p in
                g.process(p.baseAddress!, frames: 24000, channels: 1, rate: 48000)
                g.set(down)
                g.process(p.baseAddress! + 24000, frames: 48000, channels: 1, rate: 48000)
            }
            let landed = level(t, hz: 1000, rate: 48000, from: 48000, count: 24000) - plain
            let most = t[24000...].map { abs($0) }.max() ?? 9
            let glides = abs(landed + 6) < 0.05 && most < 0.25 * 2 * 1.05

            // Nothing to do means the samples are left alone.
            let idle = EqualizerFilter()
            var offEQ = trackEQ
            offEQ.on = false
            var passes = idle.passes
            idle.set(Equalizer())
            passes = passes && idle.passes
            idle.set(offEQ)
            passes = passes && idle.passes
            idle.set(trackEQ)
            passes = passes && !idle.passes
            report("EQ RESPONSE", exact && steady && glides && passes,
                   String(format: "worst %.3f dB (%@) low=%@ (%+.2f dB, tail %.1e) glide=%@ (%+.2f dB, peak %.3f) passes=%@", worst, where_,
                          "\(steady)", lowGain, Double(end), "\(glides)", landed, Double(most), "\(passes)"))
        }

        // Presets, bands coming and going, labels; picking from the menu, and each change one undo step.
        do {
            let all = Equalizer.Preset.allCases
            let presets = all.allSatisfy { $0.equalizer.preset == $0 && $0.equalizer.active && $0.equalizer.bands.count == 4 }
                && all.map(\.key) == ["voice", "music_bed", "phone", "warm", "bright", "cut_rumble"]
                && all.map(\.title) == ["Voice", "Music Bed", "Phone", "Warm", "Bright", "Cut Rumble"]
                && Equalizer.Preset.cutRumble.equalizer.bands == Equalizer.flatBands && Equalizer.Preset.cutRumble.equalizer.gain(at: 40) < -10
            var off = Equalizer.Preset.voice.equalizer
            off.on = false
            let none: Equalizer? = nil
            let idle = !Equalizer().active && Equalizer().preset == nil && !off.active && off.gain(at: 3200) == 0 && off.preset == .voice && !none.active
            var e = Equalizer()
            let first = e.addBand()
            let added = first == 4 && abs(e.bands[4].hz - (350.0 * 3000).squareRoot()) < 0.01 && e.bands[4].db == 0 && e.bands[4].q == 1 && !e.active
            while e.addBand() != nil {}
            let full = e.bands.count == 8 && !e.canAddBand && Set(e.bands.map(\.hz)).count == 8
            let fixed = !e.canRemoveBand(0) && !e.canRemoveBand(3) && e.canRemoveBand(4) && !e.canRemoveBand(8)
            e.removeBand(2)
            let stays = e.bands.count == 8
            e.removeBand(7)
            let goes = e.bands.count == 7 && e.canAddBand
            let labels = (0..<4).map { Equalizer.label($0, of: 4) } == ["Low", "Low Mid", "High Mid", "High"] && Equalizer.label(1, of: 5) == "2"
                && Equalizer.shape(0) == .lowShelf && Equalizer.shape(3) == .highShelf && Equalizer.shape(1) == .bell && Equalizer.shape(4) == .bell

            let m = EditorModel()
            let id = m.project.audioTracks[0].id, target = EqualizerTarget.track(id)
            m.pickEqualizer(target, .voice)
            let picked = m.equalizer(target)?.preset == .voice && m.project.usesEqualizer
            m.pickEqualizer(target, nil)
            let kept = m.equalizer(target)?.on == false && m.equalizer(target)?.bands == Equalizer.Preset.voice.equalizer.bands && !m.project.usesEqualizer
            m.undo()
            let onAgain = m.equalizer(target)?.on == true
            m.undo()
            let gone = m.equalizer(target) == nil
            for db in [1.0, 2, 3] {
                m.changeEqualizer(.output, live: true) { eq in
                    var e = eq ?? Equalizer()
                    e.bands[1].db = db
                    eq = e
                }
            }
            m.commitLive()
            let dragged = m.project.outputEQ?.bands[1].db == 3
            m.undo()
            let oneStep = m.project.outputEQ == nil && m.equalizer(target) == nil
            let names = m.equalizerName(target) == "A1" && m.equalizerName(.output) == "Output"
            m.editingEQ = target
            m.removeTrack(id)
            let closes = m.editingEQ == nil && m.equalizerName(target) == nil
            let model = picked && kept && onAgain && gone && dragged && oneStep && names && closes
            report("EQ PRESETS", presets && idle && added && full && fixed && stays && goes && labels && model,
                   "presets=\(presets) idle=\(idle) added=\(added) full=\(full) fixed=\(fixed) remove=\(stays)/\(goes) labels=\(labels) picked=\(picked) kept=\(kept) undo=\(onAgain)/\(gone) drag=\(dragged)/\(oneStep) names=\(names) closes=\(closes)")
        }

        // The panel's moving picture of the sound: a tone reads at its own level and frequency, each moment is kept
        // for when it's heard, an equalizer's cut shows, and a seek starts it again.
        do {
            func tone(_ hz: Double, _ db: Double, rate: Double, channels: Int, seconds: Double) -> [Float] {
                let level = pow(10, db / 20)
                return (0..<Int(rate * seconds)).flatMap { i -> [Float] in
                    let turn: Double = 2 * Double.pi * hz * Double(i) / rate
                    return [Float](repeating: Float(level * sin(turn)), count: channels)
                }
            }
            func feed(_ tap: SpectrumTap, _ samples: [Float], rate: Double, channels: Int, at time: Double, through filter: EqualizerFilter? = nil) {
                var samples = samples
                let frames = samples.count / channels
                var done = 0
                while done < frames {
                    let n = min(1000, frames - done)
                    samples.withUnsafeMutableBufferPointer { p in
                        let part = p.baseAddress! + done * channels
                        filter?.process(part, frames: n, channels: channels, rate: rate)
                        tap.feed(part, frames: n, channels: channels, rate: rate, at: time + Double(done) / rate)
                    }
                    done += n
                }
            }
            func point(_ hz: Double) -> Int {
                let along: Double = log2(hz / Spectrum.low) / log2(Spectrum.high / Spectrum.low)
                return Int((along * Double(Spectrum.points - 1)).rounded())
            }
            func peak(_ levels: [Float]?, near hz: Double) -> Float {
                guard let levels else { return Spectrum.floor }
                let at = point(hz), from = max(0, at - 1), to = min(Spectrum.points - 1, at + 1)
                return levels[from...to].max() ?? Spectrum.floor
            }
            var read: [String] = []
            var good = true
            for (rate, channels) in [(48000.0, 2), (44100.0, 1)] {
                let tap = SpectrumTap()
                feed(tap, tone(1000, -12, rate: rate, channels: channels, seconds: 0.5), rate: rate, channels: channels, at: 10)
                let levels = tap.power(at: 10.3).map(Spectrum.decibels)
                let at = peak(levels, near: 1000), away = max(peak(levels, near: 100), peak(levels, near: 8000))
                good = good && abs(at + 12) < 1 && away < -80
                read.append(String(format: "%.0fk %+.1f dB (elsewhere %.0f)", rate / 1000, at, away))
            }
            let tap = SpectrumTap()
            feed(tap, tone(100, -20, rate: 48000, channels: 2, seconds: 0.5), rate: 48000, channels: 2, at: 10)
            let low = peak(tap.power(at: 10.3).map(Spectrum.decibels), near: 100)
            // Kept by when it's heard: nothing before it starts or long after it ends.
            let timed = tap.power(at: 9.9) == nil && tap.power(at: 11) == nil && tap.power(at: 10.2) != nil
            // Somewhere else (a seek): what follows isn't joined to what came before, and what's ahead of it goes.
            feed(tap, tone(4000, -6, rate: 48000, channels: 2, seconds: 0.5), rate: 48000, channels: 2, at: 3)
            let after = tap.power(at: 3.3).map(Spectrum.decibels)
            let sought = abs(peak(after, near: 4000) + 6) < 1 && peak(after, near: 100) < -80 && tap.power(at: 10.2) == nil
            // After an equalizer: its cut shows.
            let filter = EqualizerFilter()
            var cut = Equalizer()
            cut.on = true
            cut.bands[1] = Band(1000, -9, 1)
            filter.set(cut)
            let shaped = SpectrumTap()
            feed(shaped, tone(1000, -12, rate: 48000, channels: 2, seconds: 1), rate: 48000, channels: 2, at: 0, through: filter)
            let heard = peak(shaped.power(at: 0.9).map(Spectrum.decibels), near: 1000)
            shaped.clear()
            let cleared = shaped.power(at: 0.9) == nil
            report("EQ SPECTRUM", good && abs(low + 20) < 1.5 && timed && sought && abs(heard + 21) < 1 && cleared,
                   read.joined(separator: ", ") + String(format: ", 100 Hz %+.1f, timed=%@ seek=%@ cut %+.1f want -21.0 cleared=%@",
                                                        low, "\(timed)", "\(sought)", heard, "\(cleared)"))
        }

        // The rest goes through real exports of the made-up tones, in three file formats.
        let folder = outDir.appendingPathComponent("eq_media")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var made: [MediaAsset] = []
        for (name, rate, channels) in [("eq_tone_48k_mono", 48000.0, 1), ("eq_tone_44k_stereo", 44100, 2), ("eq_tone_96k_stereo", 96000, 2)] {
            let url = folder.appendingPathComponent(name + ".wav")
            if toneFile(url, rate: rate, channels: channels, seconds: 8), let a = await media.importFile(url) { made.append(a) }
        }
        guard made.count == 3 else {
            for name in ["EQ EXPORT", "EQ HARD EXPORT", "EQ LOUDNESS", "EQ RANGE", "EQ MUTED", "EQ OUTPUT", "EQ PLAYBACK"] {
                report(name, false, "the tone files didn't import (\(made.count) of 3)")
            }
            return ok
        }
        let tone48 = made[0], tone44 = made[1], tone96 = made[2]
        var wav = ExportSettings()
        wav.format = .wav
        func file(_ name: String) -> URL { outDir.appendingPathComponent(name) }
        /// Exports to a WAV and gives back its sound (nil if the export failed or hung).
        func render(_ p: Project, _ name: String, _ settings: ExportSettings? = nil) async -> [Float]? {
            guard await timedExport(p, media, settings ?? wav, to: file(name)) else { return nil }
            return sound(file(name))?.samples
        }
        func tonesIn(_ s: [Float]?) -> [Double]? {
            guard let s, s.count >= 72000 else { return nil }
            return toneHz.map { level(s, hz: $0, rate: 48000, from: 24000, count: 48000) }
        }
        func shift(_ a: [Float]?, from b: [Float]?) -> [Double]? {
            guard let x = tonesIn(a), let y = tonesIn(b) else { return nil }
            return zip(x, y).map { $0 - $1 }
        }
        func apart(_ a: [Float]?, _ b: [Float]?) -> Double {
            guard let a, let b, a.count == b.count, !a.isEmpty else { return .infinity }
            return Double(zip(a, b).map { abs($0 - $1) }.max() ?? 0)
        }

        // One clip of the tones on A1, and the same with a second, quieter one on A2.
        var one = Project()
        one.assets = made
        let a1 = one.audioTracks[0].id, a2 = one.audioTracks[1].id
        one.clips = [Clip(trackID: a1, kind: .audio, assetID: tone48.id, start: 0, duration: 6)]
        var two = one
        var quiet = Clip(trackID: a2, kind: .audio, assetID: tone44.id, start: 0, duration: 6)
        quiet.gainDB = -6
        two.clips.append(quiet)
        func with(_ p: Project, track: Equalizer? = nil, output: Equalizer? = nil, _ more: (inout Project) -> Void = { _ in }) -> Project {
            var q = p
            q.audioTracks[0].eq = track
            q.outputEQ = output
            more(&q)
            return q
        }
        let plainOne = await render(one, "eq_plain.wav")

        // No equalizer, one switched off and a flat one all export exactly as before; one that's on moves each tone
        // by what its curve says.
        var offEQ = trackEQ
        offEQ.on = false
        do {
            let off = await render(with(one, track: offEQ, output: offEQ), "eq_off.wav")
            let flat = await render(with(one, track: Equalizer(), output: Equalizer()), "eq_flat.wav")
            let on = await render(with(one, track: trackEQ), "eq_track.wav")
            let untouched = apart(plainOne, off) == 0 && apart(plainOne, flat) == 0
            let moved = shift(on, from: plainOne)
            let right = moved.map { near($0, trackGain, 0.3) } ?? false
            let length = on?.count == plainOne?.count && plainOne?.count == 288000
            report("EQ EXPORT", untouched && right && length,
                   "untouched=\(untouched) tones \(moved.map(signed) ?? "-") want \(signed(trackGain)) frames=\(on?.count ?? 0)/\(plainOne?.count ?? 0)")
        }

        // A hard timeline: the self-test's own cut (a 400% clip, a dissolve, fades) with tone clips at 150% and 300%,
        // a speed ramp, three file formats and tracks that start and stop at different times. It must finish, and
        // come out exactly as long with the equalizers as without.
        var hard = main
        hard.assets += made
        let h3 = hard.addTrack(.audio), h4 = hard.addTrack(.audio), h5 = hard.addTrack(.audio)
        var late = Clip(trackID: h3, kind: .audio, assetID: tone96.id, start: 3.1, duration: 1.2)
        late.fadeOut = 0.4
        let ramped = Clip(trackID: h5, kind: .audio, assetID: tone48.id, start: 0.9, duration: 3, sourceStart: 1)
        hard.clips += [Clip(trackID: h3, kind: .audio, assetID: tone44.id, start: 0.3, duration: 2, sourceStart: 0.5, speed: 1.5), late,
                       Clip(trackID: h4, kind: .audio, assetID: tone96.id, start: 1.7, duration: 1.5, sourceStart: 1, speed: 3), ramped]
        hard.setRamp(ids: [ramped.id], speed: 4, points: (0, 0.25, 0.75, 1), start: 1, end: 1)
        hard.sanitize()
        var hardEQ = hard
        hardEQ.audioTracks[0].eq = Equalizer.Preset.voice.equalizer
        if let i = hardEQ.audioTracks.firstIndex(where: { $0.id == h3 }) { hardEQ.audioTracks[i].eq = trackEQ }
        if let i = hardEQ.audioTracks.firstIndex(where: { $0.id == h5 }) { hardEQ.audioTracks[i].eq = Equalizer.Preset.phone.equalizer }
        hardEQ.outputEQ = Equalizer.Preset.warm.equalizer
        func seconds(_ url: URL) async -> Double { (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0 }
        do {
            let began = Date()
            let plain = await render(hard, "eq_hard_plain.wav"), eq = await render(hardEQ, "eq_hard.wav")
            let wavTime = Date().timeIntervalSince(began)
            let sameWAV = plain != nil && plain?.count == eq?.count
            let changed = apart(plain, eq) > 0.001
            let mp4 = ExportSettings()
            let movies = await timedExport(hard, media, mp4, to: file("eq_hard_plain.mp4")), moviesEQ = await timedExport(hardEQ, media, mp4, to: file("eq_hard.mp4"))
            let lp = await seconds(file("eq_hard_plain.mp4")), le = await seconds(file("eq_hard.mp4"))
            let sameMP4 = movies && moviesEQ && abs(lp - le) < 0.05 && abs(le - hardEQ.duration) < 0.05
            report("EQ HARD EXPORT", sameWAV && changed && sameMP4,
                   String(format: "uses=%@ wav frames %d/%d changed=%@ (%.1f s for both) mp4 %.3f/%.3f s of %.3f", "\(hardEQ.usesEqualizer)",
                          eq?.count ?? 0, plain?.count ?? 0, "\(changed)", wavTime, le, lp, hardEQ.duration))
        }

        // The same cut to a loudness target: on target, under the ceiling, and still the same length.
        do {
            var parts: [String] = [], good = true
            for (name, format) in [("eq_loud.wav", ExportSettings.Format.wav), ("eq_loud.mp4", .mp4)] {
                var s = ExportSettings()
                s.format = format
                s.loudness = -14
                let done = await timedExport(hardEQ, media, s, to: file(name))
                let m = LoudnessMeter.measure(file: file(name))
                let length = await seconds(file(name))
                let sounding = hardEQ.clips.filter { $0.kind == .audio || $0.kind == .video }.map(\.end).max() ?? hardEQ.duration
                let whole = abs(length - (format == .wav ? sounding : hardEQ.duration)) < (format == .wav ? 0.002 : 0.05)
                let onTarget = m.map { abs($0.lufs + 14) < 0.6 && $0.truePeakDB <= -0.95 } ?? false
                good = good && done && whole && onTarget
                parts.append(String(format: "%@ %.2f LUFS, true peak %.2f, %.3f s", name, m?.lufs ?? 0, m?.truePeakDB ?? 0, length))
            }
            report("EQ LOUDNESS", good, parts.joined(separator: "; "))
        }

        // In to out: the range's length, with the equalizer in it.
        do {
            var ranged = wav
            ranged.rangeOnly = true
            func range(_ p: Project) -> Project {
                var q = p
                q.inPoint = 2
                q.outPoint = 4.5
                return q
            }
            let plain = await render(range(one), "eq_range_plain.wav", ranged)
            let eq = await render(range(with(one, track: trackEQ)), "eq_range.wav", ranged)
            let moved = shift(eq, from: plain)
            let good = eq?.count == 120000 && plain?.count == 120000 && (moved.map { near($0, trackGain, 0.3) } ?? false)
            report("EQ RANGE", good, "frames=\(eq?.count ?? 0) of 120000, tones \(moved.map(signed) ?? "-") want \(signed(trackGain))")
        }

        // A muted track's equalizer changes nothing, and doesn't stop the export.
        do {
            let plain = await render(with(two) { $0.audioTracks[0].muted = true }, "eq_muted_plain.wav")
            let eq = await render(with(two, track: trackEQ) { $0.audioTracks[0].muted = true }, "eq_muted.wav")
            let off = apart(plain, eq)
            // The other track, heard alone, is the quieter clip: about 6 dB under the single clip.
            let heard = shift(plain, from: plainOne).map { near($0, [-6, -6, -6], 0.5) } ?? false
            report("EQ MUTED", off < 0.001 && heard, String(format: "apart %.6f heard=%@ frames=%d", off, "\(heard)", eq?.count ?? 0))
        }

        // The whole mix's equalizer alone: every track is read together, as before, and the sum is shaped.
        let plainTwo = await render(two, "eq_two_plain.wav")
        do {
            let eq = await render(with(two, output: outEQ), "eq_output.wav")
            let moved = shift(eq, from: plainTwo)
            let good = eq?.count == plainTwo?.count && (moved.map { near($0, outGain, 0.3) } ?? false)
            report("EQ OUTPUT", good, "tones \(moved.map(signed) ?? "-") want \(signed(outGain)) frames=\(eq?.count ?? 0)")
        }

        // Playback and export agree: the same samples through the equalizers the way playback runs them (a track's,
        // then the whole mix's, buffer by buffer) move each tone as far as the exported file's moved.
        do {
            let exported = shift(await render(with(one, track: trackEQ, output: outEQ), "eq_both.wav"), from: plainOne)
            let frames = 96000
            var source = [Float](repeating: 0, count: frames * 2)
            for i in 0..<frames {
                let t = Double(i) / 48000
                let v = 0.05 * Float(toneHz.reduce(0) { $0 + sin(2 * Double.pi * $1 * t) })
                source[2 * i] = v
                source[2 * i + 1] = v
            }
            let track = EqualizerFilter(), output = EqualizerFilter()
            track.set(trackEQ)
            output.set(outEQ)
            var played: [Float] = []
            var at = 0, built = true
            while at < frames {
                let n = min(1024, frames - at)
                guard let buffer = floatBuffer(Array(source[(at * 2)..<((at + n) * 2)]), channels: 2, rate: 48000, at: at) else {
                    built = false
                    break
                }
                AudioStream.equalize(buffer, [track, output])
                played += floats(buffer)
                at += n
            }
            var heard: [Double]?
            if built, played.count == source.count {
                heard = toneHz.map {
                    level(played, hz: $0, rate: 48000, from: 24000, count: 48000, step: 2) - level(source, hz: $0, rate: 48000, from: 24000, count: 48000, step: 2)
                }
            }
            let want = zip(trackGain, outGain).map { $0 + $1 }
            let agree = heard.flatMap { h in exported.map { near(h, $0, 0.25) } } ?? false
            let right = heard.map { near($0, want, 0.05) } ?? false
            // What a panel shows of it as it plays: a track's is measured after its own equalizer, the output's after both.
            func shown(_ after: Int, _ equalizers: [Equalizer]) -> [Double]? {
                let filters = equalizers.map { eq -> EqualizerFilter in
                    let filter = EqualizerFilter()
                    filter.set(eq)
                    return filter
                }
                let tap = SpectrumTap()
                var at = 0
                while at < frames {
                    let n = min(1024, frames - at)
                    guard let buffer = floatBuffer(Array(source[(at * 2)..<((at + n) * 2)]), channels: 2, rate: 48000, at: at) else { return nil }
                    AudioStream.equalize(buffer, filters, heard: (after, tap, Double(at) / 48000))
                    at += n
                }
                guard let levels = tap.power(at: 1.9).map(Spectrum.decibels) else { return nil }
                return toneHz.map { hz -> Double in
                    let along: Double = log2(hz / Spectrum.low) / log2(Spectrum.high / Spectrum.low)
                    let p = Int((along * Double(Spectrum.points - 1)).rounded())
                    let from = max(0, p - 1), to = min(Spectrum.points - 1, p + 1)
                    return Double(levels[from...to].max() ?? Spectrum.floor)
                }
            }
            func moved(_ a: [Double]?, _ b: [Double]?) -> [Double]? { a.flatMap { a in b.map { b in zip(a, b).map { $0 - $1 } } } }
            let flat = shown(0, [Equalizer(), Equalizer()])
            let own = moved(shown(0, [trackEQ, outEQ]), flat), both = moved(shown(1, [trackEQ, outEQ]), flat)
            let seen = (own.map { near($0, trackGain, 0.5) } ?? false) && (both.map { near($0, want, 0.5) } ?? false)
            report("EQ PLAYBACK", agree && right && seen,
                   "played \(heard.map(signed) ?? "-") exported \(exported.map(signed) ?? "-") want \(signed(want)); "
                   + "shown track \(own.map(signed) ?? "-") want \(signed(trackGain)), output \(both.map(signed) ?? "-")")
        }
        return ok
    }
}
