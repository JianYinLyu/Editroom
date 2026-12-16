import AVFoundation
import AppKit

// Identical driver compiled against the pre-mastering revision and the candidate.
// Only the baseline creates the documents. Both runs consume those same documents.
@MainActor enum SelfTest {
    nonisolated static func runIfRequested() {
        let args = CommandLine.arguments
        guard args.count == 4, args[1] == "--selftest" else { return }
        Task { @MainActor in
            do {
                try await run(URL(fileURLWithPath: args[2]), URL(fileURLWithPath: args[3]))
                exit(0)
            } catch { print(error); exit(1) }
        }
    }

    static func run(_ input: URL, _ output: URL) async throws {
        await BaseVideo.load()
        let media = MediaStore()
        var project = Project()
        for name in ["music.wav", "bed.wav", "picture.mp4"] {
            guard let asset = await media.importFile(input.appendingPathComponent(name)) else { throw CocoaError(.fileReadCorruptFile) }
            project.assets.append(asset)
        }
        let first = project.audioTracks[0].id
        let second = project.audioTracks[1].id
        let sound = project.assets[0].id
        let bed = project.assets[1].id
        project.clips = [Clip(trackID: first, kind: .audio, assetID: sound, start: 0, duration: 4)]
        for name in ["plain", "eq", "duck", "crossfade"] {
            let path = input.appendingPathComponent(name + ".room")
            if output.lastPathComponent == "baseline" {
                if name == "eq" { project.clips[0].eq = Equalizer(3, -2, 4) }
                if name == "duck" {
                    project.clips[0].start = 1
                    project.clips[0].duration = 2
                    project.clips.append(Clip(trackID: second, kind: .audio, assetID: bed, start: 0, duration: 4))
                    project.audioTracks[1].duckUnder = first
                }
                if name == "crossfade" {
                    let v = project.videoTracks[0].id
                    let a = UUID(), b = UUID()
                    var incoming = Clip(trackID: v, kind: .video, assetID: project.assets[2].id, start: 2, duration: 2, sourceStart: 3, linkID: b)
                    var transition = Transition()
                    transition.duration = 1
                    incoming.transitionIn = transition
                    project.clips = [
                        Clip(trackID: v, kind: .video, assetID: project.assets[2].id, start: 0, duration: 2, linkID: a),
                        Clip(trackID: first, kind: .audio, assetID: sound, start: 0, duration: 2, linkID: a),
                        incoming,
                        Clip(trackID: first, kind: .audio, assetID: bed, start: 2, duration: 2, sourceStart: 3, linkID: b)
                    ]
                }
                try JSONEncoder().encode(SavedDocument(project: project)).write(to: path)
            }
            let doc = try JSONDecoder().decode(SavedDocument.self, from: Data(contentsOf: path))
            var p = doc.project
            if name == "crossfade", p.audioCrossfade(p.clips[3]).leadIn < 0.9 { throw CocoaError(.fileReadCorruptFile) }
            let data = try JSONEncoder().encode(doc)
            precondition((try? JSONDecoder().decode(SavedDocument.self, from: data))?.project == p)
            // Reconnect old IDs to the runtime by their original media paths.
            for i in p.clips.indices {
                if let id = p.clips[i].assetID, let asset = p.asset(id) {
                    p.clips[i].assetID = project.assets.first { $0.path == asset.path }?.id
                }
            }
            p.assets = project.assets
            guard let timeline = CompositionBuilder.build(project: p, media: media, renderSize: CGSize(width:16,height:16),
                                                         includeVideo:false, includeAudio:true) else { throw CocoaError(.fileReadCorruptFile) }
            let reader = try AVAssetReader(asset: timeline.composition)
            guard let mix = EqualizedMix(timeline, reader: reader), reader.startReading() else { throw CocoaError(.fileReadCorruptFile) }
            var pcm = Data()
            while let block = mix.next() {
                guard block.allSatisfy({ $0.isFinite }) else { throw CocoaError(.fileReadCorruptFile) }
                block.withUnsafeBytes { pcm.append(contentsOf: $0) }
            }
            guard reader.status == .completed, pcm.count == 4 * 48000 * 8 else { throw CocoaError(.fileReadCorruptFile) }
            try pcm.write(to: output.appendingPathComponent(name + ".pcm"))
            print(name, pcm.count)
        }
    }
}
