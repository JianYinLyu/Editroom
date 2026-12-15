import AVFoundation
import Combine

/// Saved with the project so a later run never processes its own suggestion.
struct AutoToneSnapshot: Codable, Equatable {
    let original: MasterBus?
    let suggested: MasteringSettings
    let lufs: Double
    let peak: Double
    let clipped: Bool
}

extension Project {
    var beforeAutoTone: MasterBus? {
        guard let snapshot = autoTone else { return mastering }
        var bus = mastering ?? MasterBus()
        bus.effects = snapshot.original?.effects ?? MasteringSettings()
        return bus == MasterBus() && snapshot.original == nil ? nil : bus
    }

    mutating func applyAutoTone(_ report: AutoTone.Report) {
        let original = beforeAutoTone
        var result = original ?? MasterBus()
        result.effects = report.effects
        guard result != (original ?? MasterBus()) else { return }
        autoTone = AutoToneSnapshot(original: original, suggested: report.effects,
                                    lufs: report.level.lufs, peak: report.level.truePeakDB, clipped: report.clipped > 0)
        mastering = result
    }

    mutating func restoreAutoTone() {
        guard autoTone != nil else { return }
        mastering = beforeAutoTone
        autoTone = nil
    }
}

@MainActor
final class AutoMaster: ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    private var work: Task<Void, Never>?
    private var generation = 0

    func cancel() {
        generation &+= 1
        work?.cancel()
        work = nil
        busy = false
        message = nil
    }

    func start(_ model: EditorModel) {
        cancel()
        let token = generation
        let saved = model.project
        let key = PlaybackEngine.masterKey(saved, media: model.media)
        var input = saved
        input.mastering = saved.beforeAutoTone
        // Apply suggestions to the sound actually measured. Restore retains the original slider.
        if let effects = input.mastering?.effects { input.mastering?.effects = effects.effectiveTone }
        guard input.duration >= 3,
              let built = CompositionBuilder.build(project: input, media: model.media,
                  renderSize: CGSize(width: 16, height: 16), includeVideo: false, includeAudio: true),
              built.hasAudio else {
            message = "Not enough audio to analyze.".localized
            return
        }
        let plan = MasterPlan(input)
        busy = true
        work = Task { [weak self, weak model] in
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .utility) {
                let file = RenderFile()
                try MasterRender.sum(built, plan: plan, into: file)
                return try Self.analyze(file, bus: plan.bus)
            }
            defer {
                if self?.generation == token { self?.busy = false; self?.work = nil }
            }
            do {
                let report = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                    onCancel: { worker.cancel() })
                guard let self, let model, token == self.generation, !Task.isCancelled else { return }
                guard model.project == saved, PlaybackEngine.masterKey(saved, media: model.media) == key else {
                    self.message = "Project changed. Analyze again.".localized
                    return
                }
                guard report.effects != plan.bus.effects else {
                    self.message = "No correction needed. Settings unchanged.".localized
                    return
                }
                model.mutate { $0.applyAutoTone(report) }
            } catch {
                guard let self, token == self.generation, !Task.isCancelled else { return }
                self.message = error as? MasteringError == .insufficientSignal
                    ? "Not enough audio to analyze.".localized : "Analysis failed. Settings unchanged.".localized
            }
        }
    }

    nonisolated static func analyze(_ file: RenderFile, bus: MasterBus) throws -> AutoTone.Report {
        let input = try AVAudioFile(forReading: file.url, commonFormat: .pcmFormatFloat32, interleaved: true)
        guard input.processingFormat.channelCount == 2, input.processingFormat.sampleRate == 48000,
              let block = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 8192),
              let data = block.floatChannelData else { throw MasterFailure.source }
        var features = AutoTone()
        var failure: Error?
        let level = LoudnessMeter.measure(gainDB: 0, limitDB: nil) {
            guard input.framePosition < input.length else { return nil }
            do {
                try Task.checkCancellation()
                try input.read(into: block)
                guard block.frameLength > 0 else { throw MasterFailure.source }
                let samples = Array(UnsafeBufferPointer(start: data[0], count: 2 * Int(block.frameLength)))
                try features.add(samples)
                return samples
            } catch { failure = error; return nil }
        }
        if let failure { throw failure }
        try Task.checkCancellation()
        guard let level else { throw MasteringError.insufficientSignal }
        return try features.report(level, from: bus.effects, ceiling: bus.ceiling)
    }
}
