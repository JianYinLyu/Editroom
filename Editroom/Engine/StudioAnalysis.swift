import AVFoundation
import Accelerate
import Combine

/// Analysis of the rendered stereo PCM, sampled at the transport position. No disk work on the UI thread.
actor StudioAnalysis {
    struct Frame {
        var bins = [Float](repeating: 0, count: 48)
        var rms = -96.0
        var peak = -96.0
    }
    private let file: RenderFile
    private let reader: AVAudioFile
    private let count = 4096
    private let window: [Float]
    private let fftSetup: FFTSetup
    init(_ file: RenderFile) throws {
        self.file = file
        reader = try AVAudioFile(forReading: file.url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard reader.processingFormat.channelCount == 2 else { throw MasterFailure.source }
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningNormalized, count: count, isHalfWindow: false)
        guard let transform = vDSP_create_fftsetup(12, FFTRadix(kFFTRadix2)) else {
            throw MasterFailure.source
        }
        fftSetup = transform
    }

    deinit { vDSP_destroy_fftsetup(fftSetup) }

    func levels() -> LoudnessMeter.Result? { LoudnessMeter.measure(file: file.url) }

    func frame(_ seconds: Double) throws -> Frame {
        let offset = max(0, AVAudioFramePosition(seconds * 48000) - Int64(count/2))
        guard offset < reader.length,
              let block = AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: AVAudioFrameCount(count)),
              let channels = block.floatChannelData else { return Frame() }
        reader.framePosition = offset
        try reader.read(into: block)
        let n = Int(block.frameLength)
        guard n > 0 else { return Frame() }
        var frame = Frame()
        var energy = 0.0
        var peak: Float = 0
        var spectrum = [Float](repeating: 0, count: count/2)
        for c in 0..<2 {
            var real = [Float](repeating: 0, count: count/2)
            var imag = real
            for i in 0..<n {
                let v = channels[c][i]
                peak = max(peak, abs(v))
                energy += Double(v*v)
                if i.isMultiple(of: 2) { real[i/2] = v * window[i] }
                else { imag[i/2] = v * window[i] }
            }
            real.withUnsafeMutableBufferPointer { re in
                imag.withUnsafeMutableBufferPointer { im in
                    var z = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                    vDSP_fft_zrip(fftSetup, &z, 1, 12, FFTDirection(FFT_FORWARD))
                }
            }
            for i in 1..<spectrum.count { spectrum[i] += real[i]*real[i] + imag[i]*imag[i] }
        }
        frame.rms = 10 * log10(max(1e-10, energy / Double(2*n)))
        frame.peak = 20 * log10(max(1e-5, Double(peak)))
        for i in frame.bins.indices {
            let lo = Int(32 * pow(625, Double(i)/48) * Double(count)/48000)
            let hi = max(lo+1, Int(32 * pow(625, Double(i+1)/48) * Double(count)/48000))
            let power = (spectrum[lo..<hi].max() ?? 0) * 2 / Float(count*count)
            frame.bins[i] = min(1, max(0, 1 + 10*log10(max(1e-10, power))/72))
        }
        return frame
    }
}

@MainActor
final class StudioMonitor: ObservableObject {
    enum Listen: String { case normal, original, processed }
    @Published var adjusting = false {
        didSet {
            if adjusting {
                mode = .normal
                offset = 0
            }
        }
    }
    @Published private(set) var mode = Listen.normal
    @Published private(set) var busy = false
    @Published private(set) var problem: String?
    @Published private var processed: LoudnessMeter.Result?
    var level: LoudnessMeter.Result? {
        guard let r = mode == .original ? original : processed else { return nil }
        return .init(lufs: r.lufs + offset, peakDB: r.peakDB + offset, truePeakDB: r.truePeakDB + offset)
    }
    @Published private(set) var canCompare = false
    @Published private(set) var frame = StudioAnalysis.Frame()
    private struct Reference {
        let key: Int
        let file: RenderFile
        let analyzer: StudioAnalysis
        let level: LoudnessMeter.Result?
    }
    private var cached: Reference?
    private(set) var dry: RenderFile?
    private var dryAnalysis: StudioAnalysis?
    private var wetAnalysis: StudioAnalysis?
    private var original: LoudnessMeter.Result?
    private weak var engine: PlaybackEngine?
    private var offset = 0.0

    func stop() {
        cached = nil
        reset()
    }

    private func reset() {
        try? engine?.monitor(nil)
        engine = nil
        mode = .normal
        canCompare = false
        processed = nil
        original = nil
        dry = nil
        dryAnalysis = nil
        wetAnalysis = nil
        offset = 0
        frame = .init()
        problem = nil
        busy = false
    }

    func listen(_ choice: Listen) {
        guard let engine, let original, let level = processed, canCompare else { return }
        let matched = min(original.lufs, level.lufs, original.lufs - original.truePeakDB - 1)
        let gain = choice == .normal ? 0 : matched - (choice == .original ? original.lufs : level.lufs)
        do {
            try engine.monitor(choice == .original ? dry : nil, gain: Float(pow(10, gain/20)))
            mode = choice
            offset = gain
        } catch { problem = error.localizedDescription }
    }

    func follow(_ model: EditorModel, key: Int) async {
        guard !Task.isCancelled else { return }
        reset()
        let p = model.project
        guard p.duration > 0, p.audioTracks.contains(where: { p.isAudible($0) }),
              let built = CompositionBuilder.build(project: p, media: model.media,
                  renderSize: CGSize(width: 16,height: 16), includeVideo: false, includeAudio: true),
              built.hasAudio else { return }
        engine = model.engine
        busy = true
        do {
            var base = p
            for i in base.audioTracks.indices { base.audioTracks[i].processing = nil }
            // Include clip EQ, gain, mute, solo and duration in the reference key even on bypass.
            base.mastering = MasterBus()
            let referenceKey = PlaybackEngine.masterKey(base, media: model.media)
            if cached?.key != referenceKey {
                cached = nil
                let plan = MasterPlan(base)
                let worker = Task.detached(priority: .utility) {
                    let file = RenderFile()
                    try MasterRender.sum(built, plan: plan, into: file)
                    return file
                }
                let raw = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                 onCancel: { worker.cancel() })
                try Task.checkCancellation()
                let analyzer = try StudioAnalysis(raw)
                let reading = await analyzer.levels()
                try Task.checkCancellation()
                cached = Reference(key: referenceKey, file: raw, analyzer: analyzer, level: reading)
            }
            guard let reference = cached else { return }
            dry = reference.file
            original = reference.level
            dryAnalysis = reference.analyzer
            if p.usesMastering {
                while model.engine.primaryRender(for: key) == nil {
                    try Task.checkCancellation()
                    if let error = model.engine.masterError { problem = error; busy = false; return }
                    try await Task.sleep(for: .milliseconds(60))
                }
                guard let processed = model.engine.primaryRender(for: key) else { return }
                let analyzer = try StudioAnalysis(processed)
                let b = await analyzer.levels()
                try Task.checkCancellation()
                wetAnalysis = analyzer
                self.processed = b
                canCompare = original != nil && b != nil
            } else {
                processed = original
                wetAnalysis = dryAnalysis
            }
            busy = false
            var last = -1.0
            var previous: Listen?
            while !Task.isCancelled {
                let time = model.playhead
                let choice = mode
                if last != time || previous != choice {
                    if var sample = try await (choice == .original ? dryAnalysis : wetAnalysis)?.frame(time) {
                        try Task.checkCancellation()
                        if mode == choice {
                            sample.rms += offset
                            sample.peak += offset
                            sample.bins = sample.bins.map { max(0, $0 + Float(offset / 72)) }
                            previous = choice
                            frame = sample
                            last = time
                        }
                    }
                }
                try await Task.sleep(for: .milliseconds(model.isPlaying ? 60 : 240))
            }
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription; busy = false }
        }
    }
}
