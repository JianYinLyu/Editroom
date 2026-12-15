import AVFoundation
import Combine

@MainActor
final class BatchQueue: ObservableObject {
    struct Row: Identifiable {
        var item: BatchTrack
        var id: UUID { item.id }
        var result: BatchResult?
        var problem: String?
        var suggestion: Double?
        var destination: URL?
        var outdated = false

        mutating func invalidate() {
            result = nil
            suggestion = nil
            problem = nil
            if destination != nil { outdated = true }
        }
    }

    @Published private(set) var rows = [Row]()
    @Published private(set) var options = BatchOptions()
    @Published private(set) var status = ""
    @Published private(set) var busy = false
    @Published private(set) var playing: UUID?
    @Published var notice: String?
    private var job: Task<Void, Never>?
    private var player: AVAudioPlayer?
    private var playback: Task<Void, Never>?
    private var token = UUID()

    var pending: [Int] { rows.indices.filter { rows[$0].result == nil } }
    var ready: [Int] { rows.indices.filter { rows[$0].result != nil && (rows[$0].destination == nil || rows[$0].outdated) } }

    func configure(_ value: BatchOptions) {
        guard !busy, value != options else { return }
        stop()
        let previous = options
        options = value
        for i in rows.indices {
            if !value.album && previous.target != value.target { rows[i].item.target = value.target }
            rows[i].invalidate()
        }
    }

    func add(_ urls: [URL]) {
        guard !busy, !urls.isEmpty else { return }
        if options.album { invalidateAlbum() }
        for url in urls {
            rows.append(Row(item: BatchTrack(url: url, target: options.target)))
        }
    }

    private func invalidateAlbum() {
        stop()
        for i in rows.indices { rows[i].invalidate() }
    }

    func edit(_ i: Int, _ value: BatchTrack) {
        guard !busy, rows.indices.contains(i) else { return }
        stop()
        rows[i].item = value
        if options.album { invalidateAlbum() } else { rows[i].invalidate() }
    }

    func move(_ i: Int, to j: Int) {
        guard !busy, rows.indices.contains(i), rows.indices.contains(j) else { return }
        rows.swapAt(i, j)
        if options.album { invalidateAlbum() }
    }

    func remove(_ i: Int) {
        guard !busy, rows.indices.contains(i) else { return }
        stop()
        rows.remove(at: i)
        if options.album { invalidateAlbum() }
    }

    func stop() {
        playback?.cancel()
        player?.stop()
        player = nil
        playing = nil
    }

    func play(_ i: Int, processed: Bool) {
        stop()
        let row = rows[i]
        guard let url = processed ? row.result?.file.url : row.item.url else { return }
        do {
            let audio = try AVAudioPlayer(contentsOf: url)
            guard audio.play() else { throw MasterFailure.source }
            player = audio
            playing = row.id
            playback = Task { [weak self] in
                while audio.isPlaying && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(150)) }
                if !Task.isCancelled { self?.stop() }
            }
        } catch { notice = error.localizedDescription }
    }

    func cancel() { job?.cancel() }

    private func run(_ action: @escaping @MainActor () async -> Void) {
        guard !busy else { return }
        stop()
        notice = nil
        busy = true
        job = Task {
            await action()
            if Task.isCancelled { notice = "Cancelled".localized }
            token = UUID()
            status = ""
            busy = false
            job = nil
        }
    }

    func analyze(only index: Int? = nil, choice: BatchMaster.Choice = .ask) {
        let ids = index.map { [$0] } ?? pending.filter { rows[$0].suggestion == nil }
        guard !busy, !ids.isEmpty else { return }
        let settings = options
        let groups = settings.album ? [Array(rows.indices)] : ids.map { [$0] }
        run { [self] in
            for group in groups {
                if Task.isCancelled { break }
                let tracks = group.map { rows[$0].item }
                for i in group { rows[i].problem = nil; rows[i].suggestion = nil }
                let generation = UUID()
                token = generation
                status = "Analyzing audio".localized
                let worker = Task.detached(priority: .userInitiated) { [weak self] in
                    try BatchMaster.render(tracks, settings, choice: choice) { [weak self] local, phase in
                        Task { @MainActor in
                            guard let self, self.token == generation else { return }
                            let name: String
                            switch phase {
                            case .analyzing: name = "Analyzing audio"
                            case .rendering: name = "Rendering"
                            case .verifying: name = "Verifying"
                            }
                            self.status = "\(name.localized) · \(group[local] + 1)/\(self.rows.count)"
                        }
                    }
                }
                do {
                    let results = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                        onCancel: { worker.cancel() })
                    try Task.checkCancellation()
                    for (i, output) in zip(group, results) { rows[i].result = output }
                } catch {
                    if Task.isCancelled { break }
                    let first = group[0]
                    if case let MasterFailure.conflict(_, suggested) = error {
                        rows[first].suggestion = suggested
                    } else if case let BatchProblem.track(local, _) = error {
                        rows[group[local]].problem = error.localizedDescription
                    } else { rows[first].problem = error.localizedDescription }
                }
            }
        }
    }

    func publish(to directory: URL, only index: Int? = nil) {
        let ids = ready.filter { index == nil || index == $0 }
        guard !busy, !ids.isEmpty else { return }
        // Resolve duplicate stems before writing. Existing files on disk are never renamed or replaced.
        var used = Set<String>()
        let names = rows.enumerated().map { i, row in
            let prefix = options.album ? String(format: "%02d - ", i + 1) : ""
            let stem = prefix + row.item.url.deletingPathExtension().lastPathComponent + " - Master"
            var name = stem + ".wav"
            var count = 1
            while !used.insert(name.lowercased()).inserted {
                count += 1
                name = stem + " (\(count)).wav"
            }
            return name
        }
        run { [self] in
            for i in ids {
                if Task.isCancelled { break }
                guard let result = rows[i].result else { continue }
                status = "\("Export".localized) · \(i + 1)/\(rows.count)"
                let url = directory.appendingPathComponent(names[i])
                let worker = Task.detached {
                    try BatchMaster.publish(result.file, to: url)
                }
                do {
                    try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                    rows[i].destination = url
                    rows[i].outdated = false
                    rows[i].problem = nil
                } catch {
                    if !Task.isCancelled { rows[i].problem = error.localizedDescription }
                }
            }
        }
    }
}
