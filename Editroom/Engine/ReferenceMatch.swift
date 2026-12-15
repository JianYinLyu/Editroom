import AVFoundation
import Combine

/// Only the source location and settings are saved. Export uses the baked master bus.
struct ReferenceMatch: Codable, Equatable {
    var id = UUID()
    let url: URL
    let original: MasterBus?
    let curve: ReferenceCurve
    var amounts: MatchAmounts

    func result(current: MasterBus?) -> MasterBus? {
        var bus = current ?? MasterBus()
        bus.effects = curve.apply(original?.effects ?? MasteringSettings(), amounts: amounts)
        return bus == MasterBus() && original == nil ? nil : bus
    }
}

extension Project {
    mutating func setMatch(_ match: ReferenceMatch) {
        guard match.amounts.valid else { return }
        referenceMatch = match
        mastering = match.result(current: mastering)
    }

    mutating func finishMatch(restore: Bool) {
        guard let match = referenceMatch else { return }
        if restore {
            var bus = mastering ?? MasterBus()
            bus.effects = match.original?.effects ?? MasteringSettings()
            mastering = bus == MasterBus() && match.original == nil ? nil : bus
        } else {
            autoTone = nil
        }
        referenceMatch = nil
    }
}

/// Convert locally to the same PCM format as the monitoring bus. Never add to the timeline.
struct ReferenceAudio {
    let url: URL
    let file: RenderFile
    let report: AutoTone.Report

    static func read(_ url: URL) throws -> Self {
        let file = try MasterInput.decode(url)
        return try Self(url: url, file: file, report: AutoMaster.analyze(file, bus: MasterBus()))
    }
}

enum MasterInput {
    static func decode(_ url: URL) throws -> RenderFile {
        guard url.isFileURL else { throw MasterFailure.source }
        let asset = AVURLAsset(url: url)
        guard let audio = asset.tracks(withMediaType: .audio).first else { throw MasterFailure.source }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [audio], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false
        ])
        guard reader.canAdd(output) else { throw MasterFailure.source }
        reader.add(output)
        guard reader.startReading() else { throw MasterFailure.source }
        defer { reader.cancelReading() }
        let file = RenderFile()
        do {
            let writer = try MasterRender.writer(file)
            while let sample = autoreleasepool(invoking: { output.copyNextSampleBuffer() }) {
                try Task.checkCancellation()
                guard let buffer = CMSampleBufferGetDataBuffer(sample) else { throw MasterFailure.source }
                let bytes = CMBlockBufferGetDataLength(buffer)
                guard bytes > 0, bytes.isMultiple(of: 8) else { throw MasterFailure.source }
                var data = [Float](repeating: 0, count: bytes / 4)
                guard data.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(buffer, atOffset: 0,
                    dataLength: bytes, destination: $0.baseAddress!) }) == noErr else { throw MasterFailure.source }
                try MasterRender.write(data, to: writer)
            }
            guard reader.status == .completed else { throw reader.error ?? MasterFailure.source }
        }
        return file
    }
}

@MainActor
final class ReferenceMatcher: ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    private var job: Task<Void, Never>?
    private var generation = 0

    func cancel() {
        generation &+= 1
        job?.cancel()
        job = nil
        busy = false
        message = nil
    }

    func start(_ url: URL, model: EditorModel, monitor: StudioMonitor) {
        cancel()
        let token = generation
        let saved = model.project
        let key = PlaybackEngine.masterKey(saved, media: model.media)
        var input = saved
        input.finishMatch(restore: true)
        guard let built = CompositionBuilder.build(project: input, media: model.media,
              renderSize: CGSize(width: 16, height: 16), includeVideo: false, includeAudio: true),
              built.hasAudio else { message = "Not enough audio to analyze.".localized; return }
        let plan = MasterPlan(input)
        let original = input.mastering
        busy = true
        job = Task { [weak self, weak model, weak monitor] in
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .utility) {
                let reference = try ReferenceAudio.read(url)
                try Task.checkCancellation()
                let mix = RenderFile()
                try MasterRender.sum(built, plan: plan, into: mix)
                let source = try AutoMaster.analyze(mix, bus: plan.bus)
                return (reference, ReferenceCurve(source: source, reference: reference.report))
            }
            defer {
                if self?.generation == token { self?.busy = false; self?.job = nil }
            }
            do {
                let (audio, curve) = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                           onCancel: { worker.cancel() })
                guard let self, let model, let monitor, token == self.generation, !Task.isCancelled else { return }
                guard saved == model.project, key == PlaybackEngine.masterKey(saved, media: model.media) else {
                    self.message = "Project changed. Analyze again.".localized
                    return
                }
                let match = ReferenceMatch(url: url, original: original, curve: curve,
                                           amounts: saved.referenceMatch?.amounts ?? MatchAmounts())
                monitor.referenceAudio = audio
                model.mutate { $0.setMatch(match) }
            } catch {
                guard let self, token == self.generation, !Task.isCancelled else { return }
                self.message = error as? MasteringError == .insufficientSignal
                    ? "Not enough audio to analyze.".localized : "Analysis failed. Settings unchanged.".localized
            }
        }
    }
}
