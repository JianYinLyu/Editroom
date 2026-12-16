import AppKit
import SwiftUI
import AVFoundation

@MainActor enum SelfTest {
    nonisolated static func runIfRequested() {
        let args = CommandLine.arguments
        guard args.count == 4, args[1] == "--selftest" else { return }
        Task { @MainActor in
            do {
                try await run(URL(fileURLWithPath: args[2]), URL(fileURLWithPath: args[3]))
                print("P2 OK")
                exit(0)
            } catch {
                print("P2 ERROR", error)
                exit(1)
            }
        }
    }

    static func run(_ inputs: URL, _ directory: URL) async throws {
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Offline mix regression")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        await BaseVideo.load()
        let editor = EditorModel()
        let media = editor.media
        guard let music = await media.importFile(inputs.appendingPathComponent("music.wav")),
              let voice = await media.importFile(inputs.appendingPathComponent("voice.wav")) else { throw MasterFailure.source }
        var p = Project()
        p.width = 320
        p.height = 180
        p.assets = [music,voice]
        p.clips = [Clip(trackID: p.audioTracks[0].id, kind: .audio, assetID: music.id, start: 0, duration: 6),
                   Clip(trackID: p.audioTracks[1].id, kind: .audio, assetID: voice.id, start: 0.5, duration: min(5,voice.duration))]
        p.audioTracks[0].gainDB = -6
        func roundTrip(_ input: Project) throws {
            let restored = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(input))
            precondition(input == restored)
        }
        try roundTrip(p)
        p.audioTracks[0].processing = MasteringSettings(warmth: 1, harshness: 75)
        p.mastering = MasterBus(effects: MasteringSettings(warmth: 0.5), target: -16)
        try roundTrip(p)
        try await checkLive(p, media)
        let engine = PlaybackEngine()
        func preview(_ project: Project, _ name: String) async throws {
            engine.rebuild(project: project, media: media, at: 0)
            for _ in 0..<3000 where engine.preparingMaster { try await Task.sleep(nanoseconds: 10_000_000) }
            print(name, engine.masterError ?? "ready")
            guard let file = engine.masterFile else { throw MasterFailure.source }
            try FileManager.default.copyItem(at: file.url, to: directory.appendingPathComponent(name + ".caf"))
        }
        var solo = p
        solo.audioTracks[1].solo = true
        engine.rebuild(project: solo, media: media, at: 0)
        try await preview(p, "preview")
        editor.audioStudio = true
        editor.mutate { $0 = p }
        editor.mutate { $0.mastering = nil }
        editor.audioStudio = false
        editor.undo()
        precondition(editor.project.mastering == p.mastering)
        editor.redo()
        precondition(editor.project.mastering == nil)
        editor.undo()
        editor.flushRebuild()
        print("Editor prepared", editor.project.duration, editor.engine.preparingMaster)
        editor.audioStudio = true
        let before = editor.project
        let monitor = StudioMonitor()
        let view = NSHostingView(rootView: AudioStudio(model: editor, monitor: monitor).frame(width: 1060, height: 520))
        view.frame = NSRect(x: 0, y: 0, width: 1060, height: 520)
        view.layoutSubtreeIfNeeded()
        for _ in 0..<600 {
            if monitor.problem != nil || (monitor.canCompare && monitor.frame.bins.contains { $0 > 0 }) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard monitor.canCompare, monitor.frame.bins.contains(where: { $0 > 0 }) else {
            print("Analysis failed", monitor.problem ?? "timeout")
            throw MasterFailure.verification
        }
        try await Task.sleep(for: .milliseconds(250))
        view.layoutSubtreeIfNeeded()
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("studio.png"))
        }
        monitor.listen(.original)
        let gainA = editor.engine.auditionGain
        guard monitor.mode == .original, let a = monitor.level else { throw MasterFailure.verification }
        monitor.listen(.processed)
        guard monitor.mode == .processed, let b = monitor.level, abs(a.lufs-b.lufs) < 0.01 else { throw MasterFailure.verification }
        let gainB = editor.engine.auditionGain
        guard min(gainA, gainB) < 1, max(gainA, gainB) == 1 else { throw MasterFailure.verification }
        monitor.listen(.normal)
        precondition(editor.engine.auditionGain == 1)
        print("Playback gains", gainA, gainB, editor.engine.auditionGain)
        precondition(editor.project == before)
        print("A B matched", a.lufs, b.lufs)
        guard let dry = monitor.dry else { throw MasterFailure.verification }
        editor.mutate { $0.mastering?.effects.bass = 3 }
        editor.flushRebuild()
        view.layoutSubtreeIfNeeded()
        for _ in 0..<600 {
            try await Task.sleep(for: .milliseconds(50))
            if !editor.engine.preparingMaster && monitor.canCompare && !monitor.busy { break }
        }
        guard monitor.dry === dry, monitor.canCompare, !editor.engine.preparingMaster else { throw MasterFailure.verification }
        print("Reused original after bass change")
        monitor.stop()
        engine.loopSpan = (1, 2)
        engine.seek(to: 1.5)
        engine.audio.prime(at: 1.5)
        for _ in 0..<100 where !engine.audio.isPrimed(at: 1.5) { try await Task.sleep(nanoseconds: 10_000_000) }
        guard engine.audio.isPrimed(at: 1.5) else { throw MasterFailure.source }
        engine.loopSpan = nil
        try await preview(solo, "solo")
        solo.audioTracks[0].processing = nil
        try await preview(solo, "voice")
        solo.audioTracks[1].solo = false
        solo.audioTracks[0].muted = true
        try await preview(solo, "muted")
        var musicOnly = p
        musicOnly.audioTracks[1].muted = true
        try await preview(musicOnly, "music")
        engine.unload()
        let exporter = Exporter()
        let sentinel = directory.appendingPathComponent("protected.wav")
        let original = Data("Keep this file".utf8)
        try original.write(to: sentinel)
        var cancelled = ExportSettings()
        cancelled.format = .wav
        exporter.start(project: p, media: media, settings: cancelled, url: sentinel)
        exporter.cancel()
        while exporter.state == .running { try await Task.sleep(nanoseconds: 10_000_000) }
        guard exporter.state == .idle, try Data(contentsOf: sentinel) == original else { throw MasterFailure.verification }
        var impossible = p
        impossible.mastering?.ceiling = -24
        exporter.start(project: impossible, media: media, settings: cancelled, url: sentinel)
        while exporter.state == .running { try await Task.sleep(nanoseconds: 10_000_000) }
        guard case let .failed(reason) = exporter.state, reason.contains("heavy limiting"),
              try Data(contentsOf: sentinel) == original else { throw MasterFailure.verification }
        var legacy = Project()
        legacy.assets = [music]
        var bed = Clip(trackID: legacy.audioTracks[0].id, kind: .audio, assetID: music.id, start: 0, duration: 4)
        bed.gainDB = -24
        legacy.clips = [bed, Clip(trackID: legacy.audioTracks[1].id, kind: .audio, assetID: music.id, start: 2, duration: 0.1)]
        var normalized = cancelled
        normalized.loudness = 0 // Impossible for this waveform under the true-peak ceiling.
        exporter.start(project: legacy, media: media, settings: normalized, url: sentinel)
        while exporter.state == .running { try await Task.sleep(for: .milliseconds(10)) }
        guard case .failed = exporter.state, try Data(contentsOf: sentinel) == original else { throw MasterFailure.verification }
        normalized.loudness = -14
        exporter.start(project: legacy, media: media, settings: normalized, url: sentinel)
        exporter.cancel()
        while exporter.state == .running { try await Task.sleep(for: .milliseconds(10)) }
        guard exporter.state == .idle, try Data(contentsOf: sentinel) == original else { throw MasterFailure.verification }
        for format in [ExportSettings.Format.wav, .mp4] {
            normalized.format = format
            try await export(legacy, normalized, "transient." + normalized.fileExtension)
            guard let reached = exporter.reached, abs(reached.lufs + 14) <= 0.2, reached.truePeakDB <= -1 else {
                throw MasterFailure.verification
            }
        }
        try FileManager.default.removeItem(at: sentinel)
        print("Cancellation and conflict preserved destination")
        for depth in WAVDepth.allCases {
            var settings = ExportSettings()
            settings.format = .wav
            settings.wavDepth = depth
            try await export(p, settings, "mix-\(depth.rawValue).wav")
        }
        try await export(p, ExportSettings(), "mix.mp4")
        func export(_ project: Project, _ settings: ExportSettings, _ name: String) async throws {
            let url = directory.appendingPathComponent(name)
            exporter.start(project: project, media: media, settings: settings, url: url)
            while exporter.state == .running { try await Task.sleep(nanoseconds: 50_000_000) }
            print(name, exporter.state, exporter.reached as Any)
            guard case .done = exporter.state else { throw MasterFailure.verification }
        }
        try checkToneLibrary(editor)
        try await checkAuto(editor, p, directory)
        try await checkReference(editor, p, inputs, directory)
        try await checkBatch(inputs, directory)
        // Closing the only panel can end a windowless test process on macOS.
        let picture = StudioPicture()
        picture.show(editor)
        precondition(picture.floating)
        picture.checkScreen()
        picture.close()
        precondition(!picture.floating)
        print("P3 spectrum, A/B, undo, panel OK", a.lufs, b.lufs)
    }

    static func checkBatch(_ inputs: URL, _ directory: URL) async throws {
        let fm = FileManager.default
        let quiet = inputs.appendingPathComponent("intro.wav")
        let main = inputs.appendingPathComponent("music.wav")
        let missing = directory.appendingPathComponent("missing.wav")
        let queue = BatchQueue()
        func waitForQueue(_ queue: BatchQueue) async throws {
            for _ in 0..<3000 where queue.busy { try await Task.sleep(for: .milliseconds(20)) }
            if queue.busy { throw MasterFailure.verification }
        }
        queue.add([quiet, main, missing])
        queue.analyze()
        queue.cancel()
        try await waitForQueue(queue)
        guard queue.pending.count == 3 else { throw MasterFailure.verification }
        queue.analyze()
        try await waitForQueue(queue)
        guard queue.ready == [0, 1], queue.rows[2].problem != nil else {
            print("P5 singles failure", queue.rows.map { $0.problem ?? "-" })
            throw MasterFailure.verification
        }
        for row in queue.rows.prefix(2) {
            guard let r = row.result, abs(r.after.lufs + 14) <= 0.2, r.after.truePeakDB <= -1 else {
                throw MasterFailure.verification
            }
            print("P5 single", r.before.lufs, r.after.lufs, r.after.truePeakDB)
        }
        let blocked = directory.appendingPathComponent("music - Master.wav")
        let sentinel = Data("preserve".utf8)
        try sentinel.write(to: blocked)
        queue.publish(to: directory)
        try await waitForQueue(queue)
        guard let finished = queue.rows[0].destination, queue.rows[1].problem != nil,
              try Data(contentsOf: blocked) == sentinel else { throw MasterFailure.verification }
        let first = try Data(contentsOf: finished)
        let alternate = directory.appendingPathComponent("retry")
        try fm.createDirectory(at: alternate, withIntermediateDirectories: false)
        queue.publish(to: alternate, only: 1)
        try await waitForQueue(queue)
        try fm.copyItem(at: main, to: missing)
        queue.analyze(only: 2)
        try await waitForQueue(queue)
        guard queue.ready == [2], queue.rows[1].destination != nil, try Data(contentsOf: finished) == first,
              !fm.fileExists(atPath: alternate.appendingPathComponent(finished.lastPathComponent).path)
            else { throw MasterFailure.verification }
        do {
            try BatchMaster.checkSpace(directory, bytes: Int64.max)
            throw MasterFailure.verification
        } catch BatchProblem.space {}
        queue.remove(2)
        queue.configure(BatchOptions(album: true, gap: 1.5))
        queue.analyze()
        try await waitForQueue(queue)
        guard let intro = queue.rows[0].result, let lead = queue.rows[1].result else {
            print("P5 album failure", queue.rows.map { $0.problem ?? "-" })
            throw MasterFailure.verification
        }
        let contrast = lead.after.lufs - intro.after.lufs
        print("P5 album", intro.startLUFS, intro.endLUFS, intro.gain, intro.after.lufs, lead.after.lufs, contrast)
        guard intro.gain == lead.gain, contrast > 9, abs(contrast - (lead.before.lufs - intro.before.lufs)) < 0.1,
              intro.after.truePeakDB <= -1, lead.after.truePeakDB <= -1 else { throw MasterFailure.verification }
        queue.publish(to: directory)
        try await waitForQueue(queue)
        guard queue.ready.isEmpty, queue.rows.allSatisfy({ !$0.outdated }) else { throw MasterFailure.verification }
        let view = NSHostingView(rootView: BatchSheet(queue: queue))
        view.frame = NSRect(x: 0, y: 0, width: 880, height: 570)
        view.layoutSubtreeIfNeeded()
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("batch.png"))
        }
        queue.move(0, to: 1)
        guard queue.pending.count == 2, queue.rows.allSatisfy({ $0.outdated }) else { throw MasterFailure.verification }
        var item = queue.rows[0].item
        item.trim = -2
        item.tone = .acoustic
        queue.edit(0, item)
        queue.configure(BatchOptions(album: true, gap: 0.5, depth: .float32))
        queue.analyze()
        try await waitForQueue(queue)
        guard queue.ready.count == 2, try Data(contentsOf: finished) == first else { throw MasterFailure.verification }
        let duplicates = BatchQueue()
        duplicates.add([main, main])
        duplicates.analyze()
        try await waitForQueue(duplicates)
        let pair = directory.appendingPathComponent("duplicates")
        try fm.createDirectory(at: pair, withIntermediateDirectories: false)
        duplicates.publish(to: pair)
        try await waitForQueue(duplicates)
        guard Set(duplicates.rows.compactMap { $0.destination }).count == 2 else { throw MasterFailure.verification }
        let risk = BatchQueue()
        risk.configure(BatchOptions(target: -14, ceiling: -24, depth: .pcm16))
        risk.add([main])
        risk.analyze()
        try await waitForQueue(risk)
        guard let suggested = risk.rows[0].suggestion, risk.ready.isEmpty else { throw MasterFailure.verification }
        risk.analyze(only: 0, choice: .target)
        try await waitForQueue(risk)
        guard risk.ready.isEmpty, risk.rows[0].problem != nil else { throw MasterFailure.verification }
        risk.configure(BatchOptions(target: -14, ceiling: -24, depth: .pcm24))
        risk.analyze(only: 0, choice: .quality(suggested))
        try await waitForQueue(risk)
        guard let safer = risk.rows[0].result, safer.requested == -14, safer.confirmed == suggested,
              safer.after.truePeakDB <= -24 else { throw MasterFailure.verification }
        print("P5 singles, album, retry, space, cancellation, conflicts, order, trim and peak guard passed")
    }

    static func checkReference(_ editor: EditorModel, _ mix: Project, _ inputs: URL, _ directory: URL) async throws {
        editor.rebuildSuspended = false
        editor.mutate { $0 = mix }
        editor.flushRebuild()
        let original = editor.project
        let matcher = ReferenceMatcher()
        let monitor = StudioMonitor()
        let url = directory.appendingPathComponent("reference.wav")
        try FileManager.default.copyItem(at: inputs.appendingPathComponent("reference.wav"), to: url)
        matcher.start(url, model: editor, monitor: monitor)
        matcher.cancel()
        guard editor.project == original else { throw MasterFailure.verification }
        matcher.start(url, model: editor, monitor: monitor)
        for _ in 0..<600 where matcher.busy { try await Task.sleep(for: .milliseconds(50)) }
        guard let match = editor.project.referenceMatch, editor.project.assets == original.assets,
              editor.project.mastering?.effects != original.mastering?.effects else {
            print("Reference failed", matcher.message as Any)
            throw MasterFailure.verification
        }
        editor.flushRebuild()
        let matched = editor.project
        let key = PlaybackEngine.masterKey(matched, media: editor.media)
        let follow = Task { await monitor.follow(editor, key: key) }
        defer { follow.cancel(); monitor.stop() }
        for _ in 0..<600 where !monitor.canHearReference && monitor.problem == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        guard monitor.canHearReference else {
            print("Monitor failed", monitor.problem as Any)
            throw MasterFailure.verification
        }
        monitor.listen(.original)
        guard monitor.mode == .original, let a = monitor.level else { throw MasterFailure.verification }
        monitor.listen(.processed)
        guard monitor.mode == .processed, let b = monitor.level else { throw MasterFailure.verification }
        monitor.listen(.reference)
        guard monitor.mode == .reference, let c = monitor.level, abs(a.lufs-b.lufs) < 0.01,
              abs(b.lufs-c.lufs) < 0.01, editor.project == matched else { throw MasterFailure.verification }
        monitor.listen(.normal)
        try FileManager.default.removeItem(at: url)
        var reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(matched))
        guard reopened == matched else { throw MasterFailure.verification }
        reopened.finishMatch(restore: false)
        guard reopened.mastering == matched.mastering, reopened.referenceMatch == nil else { throw MasterFailure.verification }
        var zero = match
        zero.amounts = MatchAmounts(tone: 0, dynamics: 0, stereo: 0)
        reopened = matched
        reopened.setMatch(zero)
        guard reopened.mastering == original.mastering else { throw MasterFailure.verification }
        reopened.finishMatch(restore: true)
        guard reopened == original else { throw MasterFailure.verification }
        print("P4 reference A/B/C, settings round trip, restore OK", a.lufs, b.lufs, c.lufs)
    }

    static func checkToneLibrary(_ editor: EditorModel) throws {
        let suite = "TheOne.preset-test." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw MasterFailure.verification }
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = ToneLibrary(defaults: defaults)
        var first = Project()
        let a = first.audioTracks[0].id
        first.mastering = MasterBus(target: -16, ceiling: -2)
        let baseline = first
        var settings = Set<MasteringSettings>()
        for tone in BuiltInTone.allCases {
            first.applyTone(tone, to: nil)
            guard first.mastering?.target == -16, first.mastering?.ceiling == -2,
                  first.mastering?.effects == tone.effects, tone.effects.valid else { throw MasterFailure.verification }
            settings.insert(tone.effects)
        }
        guard settings.count == 4 else { throw MasterFailure.verification }
        first.applyTone(.pop, to: a)
        first.audioTracks[0].processing?.strength = 50
        first.mastering?.effects.strength = 200
        guard let trackValue = first.toneValue(for: a), let busValue = first.toneValue(for: nil) else {
            throw MasterFailure.verification
        }
        try library.save(name: "  旁白  ", value: trackValue)
        try library.save(name: "原木", value: busValue)
        do { try library.save(name: "旁白", value: trackValue); throw MasterFailure.verification }
        catch ToneLibrary.Issue.duplicate {}
        do { try library.save(name: "  ", value: trackValue); throw MasterFailure.verification }
        catch ToneLibrary.Issue.invalidName {}
        do { try library.save(name: "AI Pop", value: busValue); throw MasterFailure.verification }
        catch ToneLibrary.Issue.duplicate {}
        let reopened = ToneLibrary(defaults: defaults)
        guard reopened.presets == library.presets, reopened.presets.count == 2 else { throw MasterFailure.verification }
        let savedTrack = reopened.presets[0], savedBus = reopened.presets[1]
        editor.rebuildSuspended = true
        defer { editor.rebuildSuspended = false }
        editor.mutate { $0 = baseline }
        let before = editor.project
        editor.mutate { $0.applyTone(.cinematic, to: nil) }
        editor.undo()
        guard editor.project == before else { throw MasterFailure.verification }
        editor.redo()
        guard editor.project.mastering?.effects == BuiltInTone.cinematic.effects else { throw MasterFailure.verification }
        editor.mutate { $0.mastering?.effects.strength = 200 }
        guard editor.project.mastering?.effects.effectiveTone.bass == 12,
              editor.project.mastering?.target == -16, editor.project.mastering?.ceiling == -2 else {
            throw MasterFailure.verification
        }
        editor.undo()
        guard editor.project.mastering?.effects.strength == 100 else { throw MasterFailure.verification }
        var other = Project()
        let b = other.audioTracks[1].id
        other.applyTone(savedBus.value, to: b)
        other.applyTone(savedTrack.value, to: nil)
        guard !other.usesMastering else { throw MasterFailure.verification }
        other.audioTracks[1].locked = true
        other.applyTone(savedTrack.value, to: b)
        guard !other.usesMastering else { throw MasterFailure.verification }
        other.audioTracks[1].locked = false
        other.applyTone(savedBus.value, to: nil)
        other.applyTone(savedTrack.value, to: b)
        guard other.mastering == first.mastering, other.audioTracks[1].processing == first.audioTracks[0].processing,
              other.audioTracks[0].processing == nil else { throw MasterFailure.verification }
        let data = try JSONEncoder().encode(other)
        try reopened.save(name: "更新的音色", value: savedBus.value, replacing: savedBus.id)
        try reopened.save(name: "更新的音色", value: .master(MasterBus()), replacing: savedBus.id)
        try reopened.delete(savedTrack.id)
        let after = ToneLibrary(defaults: defaults)
        guard after.presets.count == 1, after.presets[0].name == "更新的音色",
              after.presets[0].value == .master(MasterBus()),
              try JSONDecoder().decode(Project.self, from: data) == other else { throw MasterFailure.verification }
        try after.delete(savedBus.id)
        guard ToneLibrary(defaults: defaults).presets.isEmpty else { throw MasterFailure.verification }
        let unknown = Data(#"{"version":99,"presets":[]}"#.utf8)
        defaults.set(unknown, forKey: "TheOne.tonePresets")
        let future = ToneLibrary(defaults: defaults)
        do { try future.save(name: "新音色", value: busValue); throw MasterFailure.verification }
        catch ToneLibrary.Issue.unavailable {}
        guard defaults.data(forKey: "TheOne.tonePresets") == unknown else { throw MasterFailure.verification }
        print("P4 presets: four tones, scope, lock, undo, cross-project recall, rename, replace, delete and version guard passed")
    }

    static func checkAuto(_ editor: EditorModel, _ mix: Project, _ directory: URL) async throws {
        let auto = AutoMaster()
        func waitForAnalysis() async throws {
            for _ in 0..<3000 where auto.busy { try await Task.sleep(for: .milliseconds(20)) }
            if auto.busy { throw MasterFailure.verification }
        }
        editor.rebuildSuspended = true
        var source = mix
        source.mastering?.ceiling = -24
        editor.mutate { $0 = source }
        let original = editor.project
        auto.start(editor)
        auto.cancel()
        try await Task.sleep(for: .milliseconds(30))
        guard editor.project == original, !auto.busy else { throw MasterFailure.verification }
        auto.start(editor)
        editor.mutate { $0.audioTracks[0].gainDB = -4 }
        try await waitForAnalysis()
        guard editor.project.autoTone == nil, auto.message != nil else { throw MasterFailure.verification }
        editor.undo()
        auto.start(editor)
        try await waitForAnalysis()
        let adjusted = editor.project
        guard adjusted.autoTone != nil, adjusted.mastering?.effects.density == -1.5,
              adjusted.mastering?.target == original.mastering?.target,
              adjusted.audioTracks == original.audioTracks else {
            print("Auto tone failed", auto.message ?? "unexpected adjustments", adjusted.mastering as Any)
            throw MasterFailure.verification
        }
        editor.undo()
        guard editor.project == original else { throw MasterFailure.verification }
        editor.redo()
        auto.start(editor)
        try await waitForAnalysis()
        guard editor.project == adjusted else { throw MasterFailure.verification }
        editor.mutate { $0.mastering?.effects.bass = 6 }
        var reopened = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(editor.project))
        reopened.restoreAutoTone()
        guard reopened == original else { throw MasterFailure.verification }
        editor.mutate { $0.restoreAutoTone() }
        guard editor.project == original else { throw MasterFailure.verification }
        print("P4 cancellation, stale input, undo, redo, repeat, save and restore passed")
        if let path = ProcessInfo.processInfo.environment["THEONE_TEST_SONG"] {
            guard let asset = await editor.media.importFile(URL(fileURLWithPath: path)) else { throw MasterFailure.source }
            var song = Project()
            song.assets = [asset]
            song.clips = [Clip(trackID: song.audioTracks[0].id, kind: .audio, assetID: asset.id, start: 0, duration: asset.duration)]
            editor.mutate { $0 = song }
            auto.start(editor)
            try await waitForAnalysis()
            print("Song analysis", editor.project.autoTone as Any, auto.message as Any)
            guard editor.project.autoTone != nil || auto.message != nil else { throw MasterFailure.verification }
            editor.mutate {
                $0.applyTone(.cinematic, to: nil)
                $0.mastering?.effects.strength = 200
            }
            let view = NSHostingView(rootView: AudioStudio(model: editor).frame(width: 1060, height: 600))
            view.frame = NSRect(x: 0, y: 0, width: 1060, height: 600)
            view.layoutSubtreeIfNeeded()
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("auto.png"))
            }
        }
    }

    static func checkLive(_ input: Project, _ media: MediaStore) async throws {
        var p = input
        p.audioTracks[1].muted = true
        p.audioTracks[0].processing = nil
        p.mastering = MasterBus()
        guard let built = CompositionBuilder.build(project: p, media: media, renderSize: CGSize(width: 16, height: 16),
                                                   includeVideo: false, includeAudio: true) else { throw MasterFailure.source }
        let reader = try AVAssetReader(asset: built.composition)
        let live = LiveMaster(built, plan: MasterPlan(p), gain: 1)
        guard let feed = LiveReader(live, reader: reader, start: .zero), reader.startReading() else {
            throw MasterFailure.source
        }
        var frames = 0, blocks = 0
        var treble = [Double](repeating: 0, count: 6)
        var quadrature = treble
        var energy = [Double](repeating: 0, count: 6)
        let begin = CACurrentMediaTime()
        while let sample = feed.next() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            guard abs(pts.seconds * 48000 - Double(frames)) < 0.01,
                  let data = CMSampleBufferGetDataBuffer(sample) else { throw MasterFailure.verification }
            let n = CMSampleBufferGetNumSamples(sample)
            var pcm = [Float](repeating: 0, count: n * 2)
            _ = pcm.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            let power = pcm.reduce(0.0) { $0 + Double($1 * $1) }
            guard power.isFinite, power > 0 else { throw MasterFailure.verification }
            energy[min(5, frames / 48000)] += power
            for j in 0..<n {
                let frame = frames + j
                guard frame < 288000 else { throw MasterFailure.verification }
                let phase = 2 * Double.pi * 6500 * Double(frame) / 48000
                treble[frame / 48000] += Double(pcm[2*j]) * sin(phase)
                quadrature[frame / 48000] += Double(pcm[2*j]) * cos(phase)
            }
            frames += n
            blocks += 1
            let second = frames / 48000
            p.mastering?.effects.bass = second == 1 ? 12 : 0
            p.audioTracks[0].processing = MasteringSettings(warmth: second >= 3 ? Double(blocks % 13) - 6 : 0,
                                                           clarity: second == 2 ? 12 : 0)
            live.plan = MasterPlan(p)
        }
        for i in treble.indices { treble[i] = hypot(treble[i], quadrature[i]) }
        print("Live PCM", frames, blocks, energy, "6500 Hz", treble, "seconds", CACurrentMediaTime() - begin)
        guard frames == 288000, blocks > 500, energy[1] > 1.3 * energy[0],
              treble[2] > 1.4 * treble[0], feed.mix.failure == nil else { throw MasterFailure.verification }
        // Only the isolated release test host mutes its own renderers and enables transport checks.
        guard ProcessInfo.processInfo.environment["THEONE_TEST_TRANSPORT"] == "1" else { return }
        let engine = PlaybackEngine()
        defer { engine.pause(); engine.unload() }
        p.mastering = nil
        p.audioTracks[0].processing = nil
        // Isolate a single renderer when checking consecutive packet timestamps.
        p.clips = [p.clips[0]]
        p.audioTracks.removeLast(p.audioTracks.count - 1)
        engine.audio.setStudio(true)
        engine.rebuild(project: p, media: media, at: 0, studio: true)
        print("Begin transport")
        engine.play(from: 0)
        try await Task.sleep(for: .milliseconds(500))
        let start = engine.currentTime
        var previous = start
        for i in 0..<90 {
            var draft = p
            draft.mastering = MasterBus(effects: MasteringSettings(bass: Double(i % 21) - 10), target: -16)
            draft.audioTracks[0].processing = MasteringSettings(clarity: Double(i % 17) - 8)
            if i >= 30 {
                draft.mastering?.effects = BuiltInTone.cinematic.effects
                draft.mastering?.effects.strength = Double((i - 30) % 30) * 200 / 29
                draft.audioTracks[0].processing = BuiltInTone.acoustic.effects
                draft.audioTracks[0].processing?.strength = 200 - Double((i - 30) % 30) * 200 / 29
            }
            engine.previewEffects(p, media: media, plan: MasterPlan(draft))
            if i % 15 == 14 {
                p = draft
                engine.rebuild(project: p, media: media, at: engine.currentTime, studio: true)
            }
            try await Task.sleep(for: .milliseconds(20))
            guard engine.isPlaying, engine.monitoringLive, engine.currentTime >= previous - 0.002 else {
                print("Transport interrupted", i, previous, engine.currentTime)
                throw MasterFailure.verification
            }
            previous = engine.currentTime
        }
        guard previous - start > 1.6 else { throw MasterFailure.verification }
        try await Task.sleep(for: .milliseconds(1200))
        print("End transport")
        print("Transport, 90 updates, 6 commits", start, previous, engine.currentTime, engine.monitoringLive)
        guard engine.isPlaying, engine.monitoringLive, !engine.preparingMaster, engine.masterFile != nil, engine.currentTime > previous + 1 else {
            throw MasterFailure.verification
        }
        engine.pause()
        guard !engine.monitoringLive else { throw MasterFailure.verification }
    }
}
