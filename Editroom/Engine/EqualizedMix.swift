import AVFoundation
import Accelerate

/// A timeline's sound with its equalizers on, for an export or a loudness measurement: each track that has an
/// equalizer is read on its own and filtered, the others are read together as they always were, and the sum goes
/// through the whole mix's equalizer. 48 kHz interleaved stereo floats, as long as the plain mix is.
final class EqualizedMix {
    private struct Source {
        let output: AVAssetReaderAudioMixOutput
        let filter: EqualizerFilter?
        /// Read and filtered, not yet given out.
        var ready: [Float] = []
        var ended = false
    }

    private var sources: [Source] = []
    private let whole: EqualizerFilter?
    /// Each read gives out at least this many frames (while there are that many).
    private static let chunk = 4096

    /// Any of its outputs, to stand for the sound where one is asked for.
    var output: AVAssetReaderOutput { sources[0].output }

    /// Adds its outputs to `reader`, which the caller starts. Nil if the reader won't take them.
    init?(_ built: BuiltTimeline, reader: AVAssetReader) {
        let all = built.composition.tracks(withMediaType: .audio)
        var groups: [(tracks: [AVAssetTrack], eq: Equalizer?)] = []
        var taken = Set<CMPersistentTrackID>()
        for (id, eq) in built.equalizers.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            let ids = built.audioTracks[id] ?? []
            let tracks = all.filter { ids.contains($0.trackID) }
            guard !tracks.isEmpty else { continue }
            taken.formUnion(ids)
            groups.append((tracks, eq))
        }
        let rest = all.filter { !taken.contains($0.trackID) }
        if !rest.isEmpty { groups.append((rest, nil)) }
        guard !groups.isEmpty else { return nil }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        for group in groups {
            let output = AVAssetReaderAudioMixOutput(audioTracks: group.tracks, audioSettings: settings)
            let mix = AVMutableAudioMix()
            mix.inputParameters = built.audioMix?.inputParameters.filter { p in group.tracks.contains { $0.trackID == p.trackID } } ?? []
            output.audioMix = mix
            output.audioTimePitchAlgorithm = .spectral
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { return nil }
            reader.add(output)
            var filter: EqualizerFilter?
            if let eq = group.eq {
                filter = EqualizerFilter()
                filter?.set(eq)
            }
            sources.append(Source(output: output, filter: filter))
        }
        if let eq = built.outputEqualizer {
            whole = EqualizerFilter()
            whole?.set(eq)
        } else {
            whole = nil
        }
    }

    private func pull(_ i: Int) {
        guard let sample = sources[i].output.copyNextSampleBuffer() else {
            sources[i].ended = true
            return
        }
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
        let length = CMBlockBufferGetDataLength(block)
        var data = [Float](repeating: 0, count: length / 4)
        guard !data.isEmpty else { return }
        data.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
        if let filter = sources[i].filter {
            data.withUnsafeMutableBufferPointer { filter.process($0.baseAddress!, frames: $0.count / 2, channels: 2, rate: 48000) }
        }
        sources[i].ready += data
    }

    /// The next stretch of the mix; nil once it has all been given.
    func next() -> [Float]? {
        // Always from the output furthest behind: one reader gives its outputs' sound in step, and holds back one
        // that's read far ahead of the others.
        while let i = sources.indices.filter({ !sources[$0].ended }).min(by: { sources[$0].ready.count < sources[$1].ready.count }),
              sources[i].ready.count < Self.chunk * 2 {
            pull(i)
        }
        let going = sources.filter { !$0.ended }.map(\.ready.count).min()
        // Once every output has ended, what's left of the longest: each started together, so the mix is as long as
        // the longest of them, as the plain mix is.
        let count = going ?? sources.map(\.ready.count).max() ?? 0
        guard count > 0 else { return nil }
        var out = [Float](repeating: 0, count: count)
        for i in sources.indices {
            let have = min(count, sources[i].ready.count)
            if have > 0 {
                sources[i].ready.withUnsafeBufferPointer { src in
                    out.withUnsafeMutableBufferPointer { vDSP_vadd(src.baseAddress!, 1, $0.baseAddress!, 1, $0.baseAddress!, 1, vDSP_Length(have)) }
                }
                sources[i].ready.removeFirst(have)
            }
            // A track that has ended while others go on: its equalizer plays out over the silence after it.
            if have < count, let filter = sources[i].filter, filter.ringing {
                var tail = [Float](repeating: 0, count: count - have)
                tail.withUnsafeMutableBufferPointer { filter.process($0.baseAddress!, frames: $0.count / 2, channels: 2, rate: 48000) }
                tail.withUnsafeBufferPointer { src in
                    out.withUnsafeMutableBufferPointer {
                        vDSP_vadd(src.baseAddress!, 1, $0.baseAddress! + have, 1, $0.baseAddress! + have, 1, vDSP_Length(count - have))
                    }
                }
            }
        }
        if let whole {
            out.withUnsafeMutableBufferPointer { whole.process($0.baseAddress!, frames: $0.count / 2, channels: 2, rate: 48000) }
        }
        return out
    }
}
