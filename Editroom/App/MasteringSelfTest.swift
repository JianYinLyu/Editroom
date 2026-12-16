#if ENABLE_SELFTEST
import AVFoundation
import Darwin

extension SelfTest {
    static func masteringChecks(_ input: URL, _ output: URL) async throws {
        await BaseVideo.load()
        let media = MediaStore()
        guard let sound = await media.importFile(input.appendingPathComponent("music.wav")),
              let picture = await media.importFile(input.appendingPathComponent("clip.mp4")) else {
            throw MasterFailure.source
        }
        if let path = ProcessInfo.processInfo.environment["THEONE_LEGACY_DOCUMENT"] {
            let raw = try Data(contentsOf: URL(fileURLWithPath: path))
            let old = try JSONDecoder().decode(SavedDocument.self, from: raw)
            let saved = try JSONEncoder().encode(old)
            let copy = try JSONDecoder().decode(SavedDocument.self, from: saved)
            guard copy.project == old.project, !copy.project.usesMastering, copy.project.autoTone == nil,
                  copy.project.referenceMatch == nil else { throw MasterFailure.verification }
            try saved.write(to: output.appendingPathComponent("roundtrip.room"))
            log("LEGACY ROUNDTRIP OK")
        }
        for video in [false, true] {
            for count in [1, 4, 8] {
                var p = Project()
                p.width = 640
                p.height = 360
                p.audioTracks = (0..<count).map { _ in Track(kind: .audio) }
                p.assets = [sound]
                for track in p.audioTracks {
                    var c = Clip(trackID: track.id, kind: .audio, assetID: sound.id, start: 0, duration: 12)
                    c.gainDB = -20 * log10(Double(count))
                    c.eq = Equalizer(1, -1, 1)
                    p.clips.append(c)
                }
                for i in p.audioTracks.indices { p.audioTracks[i].processing = BuiltInTone.acoustic.effects }
                if video {
                    p.assets.append(picture)
                    p.clips.append(Clip(trackID: p.videoTracks[0].id, kind: .video, assetID: picture.id, start: 0, duration: 12))
                }
                p.mastering = MasterBus(effects: BuiltInTone.pop.effects, target: -14)
                let name = (video ? "video" : "audio") + "-\(count)"
                log("BEGIN " + name)
                try await exercise(p, media, output, name, video)
            }
        }
        // Five new renders, no cache. The caller provides only local fixtures.
        for name in ["mix", "music", "song", "original"] {
            let url = input.appendingPathComponent(name + ".wav")
            guard FileManager.default.fileExists(atPath: url.path) else { log("SKIP " + name); continue }
            for i in 1...5 {
                let item = BatchTrack(url: url, target: -14)
                let dest = output.appendingPathComponent("repeat-\(name)-\(i).wav")
                let reading = try await Task.detached {
                    let result = try BatchMaster.render([item], BatchOptions())[0]
                    try BatchMaster.publish(result.file, to: dest)
                    return result.after
                }.value
                log("REPEAT \(name) \(i) \(reading.lufs) \(reading.truePeakDB)")
            }
        }
    }

    private static func exercise(_ p: Project, _ media: MediaStore, _ output: URL,
                                 _ name: String, _ video: Bool) async throws {
        let engine = PlaybackEngine()
        defer { engine.pause(); engine.unload() }
        let start = CACurrentMediaTime()
        let cpu = clock()
        engine.rebuild(project: p, media: media, at: 0, studio: true)
        while engine.preparingMaster && CACurrentMediaTime() - start < 90 {
            try await Task.sleep(for: .milliseconds(2))
        }
        let cold = CACurrentMediaTime() - start
        guard let render = engine.masterFile, !engine.preparingMaster,
              let bytes = try render.url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              let built = CompositionBuilder.build(project: p, media: media, renderSize: CGSize(width:16,height:16),
                                                   includeVideo:false, includeAudio:true) else { throw MasterFailure.source }
        let key = PlaybackEngine.masterKey(p, media: media)
        let hit = CACurrentMediaTime()
        let reused = try await media.masterCache.prepare(built, key: key, plan: MasterPlan(p, prioritizeTarget: true))
        let hot = CACurrentMediaTime() - hit
        guard reused === render else { log("Cache miss " + name); throw MasterFailure.verification }
        let playing = CACurrentMediaTime()
        engine.play(from: 0)
        while engine.currentTime < 0.05 && CACurrentMediaTime() - playing < 4 {
            try await Task.sleep(for: .milliseconds(5))
        }
        let startup = CACurrentMediaTime() - playing
        let first = engine.currentTime
        try await Task.sleep(for: .seconds(2))
        let elapsed = engine.currentTime - first
        guard first >= 0.05, elapsed >= 1.8, engine.isPlaying else { log("Playback stalled " + name); throw MasterFailure.verification }
        engine.pause()
        let jump = CACurrentMediaTime()
        for t in [9.0, 0.5, 7.25, 3.0, 10.0, 1.5] { engine.seek(to: t, fast: true) }
        engine.seek(to: 4)
        engine.audio.prime(at: 4)
        while !engine.audio.isPrimed(at: 4) && CACurrentMediaTime() - jump < 4 {
            try await Task.sleep(for: .milliseconds(2))
        }
        let seek = CACurrentMediaTime() - jump
        guard engine.audio.isPrimed(at: 4) else { log("Seek timeout " + name); throw MasterFailure.verification }
        var settings = ExportSettings()
        settings.format = video ? .mp4 : .wav
        let exporter = Exporter()
        let url = output.appendingPathComponent(name + (video ? ".mp4" : ".wav"))
        let writing = CACurrentMediaTime()
        exporter.start(project: p, media: media, settings: settings, url: url)
        while exporter.state == .running && CACurrentMediaTime() - writing < 120 {
            try await Task.sleep(for: .milliseconds(5))
        }
        let export = CACurrentMediaTime() - writing
        guard case .done = exporter.state else {
            log("P6 export \(exporter.state)")
            throw MasterFailure.verification
        }
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let percent = 100 * Double(clock() - cpu) / Double(CLOCKS_PER_SEC) / (CACurrentMediaTime() - start)
        log("PERF \(name) \(cold) \(hot) \(startup) \(elapsed) \(seek) \(export) \(percent) \(usage.ru_maxrss) \(bytes)")
    }
}
#endif
