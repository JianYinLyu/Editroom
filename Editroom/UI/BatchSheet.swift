import SwiftUI
import UniformTypeIdentifiers

struct BatchSheet: View {
    @ObservedObject var queue: BatchQueue
    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false
    @State private var retry: Int?
    @State private var folder: URL?

    private func setting<T>(_ path: WritableKeyPath<BatchOptions,T>) -> Binding<T> {
        Binding(get: { queue.options[keyPath: path] }, set: { value in
            var next = queue.options
            next[keyPath: path] = value
            queue.configure(next)
        })
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { queue.add(panel.urls) }
    }

    private func destination(_ i: Int? = nil) {
        queue.stop()
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            retry = i
            folder = url
            confirm = true
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Label("Batch mastering", systemImage: "square.stack").font(.title2.bold())
                Spacer()
                Button("Add audio", action: add)
                Button("Done") { dismiss() }
            }.disabled(queue.busy)
            controls.disabled(queue.busy)
            Divider()
            if queue.rows.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "music.note.list").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Add audio files to preview the masters before export.")
                    Button("Add audio", action: add).buttonStyle(.borderedProminent)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(queue.rows.enumerated()), id: \.element.id) { i, row in
                            BatchLine(queue: queue, row: row, i: i) { destination(i) }
                                .padding(.vertical, 10)
                            Divider()
                        }
                    }
                }.disabled(queue.busy)
            }
            if let notice = queue.notice { Text(notice).foregroundStyle(Theme.alert) }
            footer
        }
        .padding(20).frame(width: 880, height: 570)
        .interactiveDismissDisabled(queue.busy)
        .onDisappear { queue.stop() }
        .alert("Export reviewed WAV files?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}
            Button("Export") { if let folder { queue.publish(to: folder, only: retry) } }
        } message: {
            Text("\(retry == nil ? queue.ready.count : 1) WAV · \(folder?.path ?? "")")
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Picker("Mode", selection: setting(\.album)) {
                    Text("Singles").tag(false)
                    Text("Album").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 186)
                Stepper(String(format: "%.1f LUFS", queue.options.target),
                        value: setting(\.target), in: -70...0, step: 0.5)
                Stepper(String(format: "%.1f dBTP", queue.options.ceiling),
                        value: setting(\.ceiling), in: -30...0, step: 0.5)
                Picker("WAV", selection: setting(\.depth)) {
                    ForEach(WAVDepth.allCases, id: \.self) { Text($0.label).tag($0) }
                }.frame(width: 173)
            }
            if queue.options.album {
                HStack {
                    Text("Shared gain. Gap affects measurement only.").foregroundStyle(.secondary)
                    Stepper(String(format: "%.1f s", queue.options.gap), value: setting(\.gap), in: 0...10, step: 0.5)
                        .fixedSize()
                    Spacer()
                    if let result = queue.rows.first?.result {
                        Text(String(format: "%.2f → %.2f LUFS · %+.2f dB", result.startLUFS, result.endLUFS, result.gain))
                            .monospacedDigit()
                    }
                }
            } else {
                Text("Each track has its own target. Changing the main target resets all track targets.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var footer: some View {
        HStack {
            if queue.busy {
                ProgressView().controlSize(.small)
                Text(queue.status)
                Spacer()
                Button("Cancel") { queue.cancel() }
            } else {
                let count = queue.rows.filter { $0.destination != nil && !$0.outdated }.count
                Text("Exported") + Text("  \(count) / \(queue.rows.count)")
                Spacer()
                Button("Analyze & preview") { queue.analyze() }
                    .disabled(!queue.pending.contains { queue.rows[$0].suggestion == nil } ||
                        (queue.options.album && queue.rows.first?.suggestion != nil))
                Button("Export WAV") { destination() }.buttonStyle(.borderedProminent)
                    .disabled(queue.ready.isEmpty)
            }
        }
    }
}

private struct BatchLine: View {
    @ObservedObject var queue: BatchQueue
    let row: BatchQueue.Row
    let i: Int
    let retry: () -> Void

    private func field<T>(_ path: WritableKeyPath<BatchTrack,T>) -> Binding<T> {
        Binding(get: { row.item[keyPath: path] }, set: { value in
            var next = row.item
            next[keyPath: path] = value
            queue.edit(i, next)
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(String(format: "%02d", i + 1)).monospacedDigit().foregroundStyle(.secondary)
                if queue.options.album {
                    Button { queue.move(i, to: i - 1) } label: { Image(systemName: "chevron.up") }.disabled(i == 0)
                    Button { queue.move(i, to: i + 1) } label: { Image(systemName: "chevron.down") }
                        .disabled(i + 1 == queue.rows.count)
                }
                Text(verbatim: row.item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    .help(row.item.url.path).fontWeight(.medium)
                Spacer()
                Picker("Tone", selection: field(\.tone)) {
                    Text("Master bus").tag(Optional<BuiltInTone>.none)
                    ForEach(BuiltInTone.allCases) { tone in Text(tone.rawValue.localized).tag(Optional(tone)) }
                }.labelsHidden().frame(width: 120)
                if queue.options.album {
                    Stepper(String(format: "%+.1f dB", row.item.trim), value: field(\.trim), in: -12...12, step: 0.5)
                        .frame(width: 107)
                } else {
                    Stepper(String(format: "%.1f LUFS", row.item.target), value: field(\.target), in: -70...0, step: 0.5)
                        .frame(width: 107)
                }
                if queue.playing == row.id {
                    Button("Stop") { queue.stop() }
                } else {
                    Button("Original") { queue.play(i, processed: false) }
                    Button("Preview") { queue.play(i, processed: true) }.disabled(row.result == nil)
                }
                Button { queue.remove(i) } label: { Image(systemName: "xmark") }.help("Remove")
            }
            HStack {
                if let r = row.result {
                    Text(String(format: "%.2f → %.2f LUFS   ·   %.2f dBTP", r.before.lufs, r.after.lufs, r.after.truePeakDB))
                    if queue.options.album {
                        Text("Relative change") + Text(String(format: " %+.2f LU", r.relativeChange))
                    }
                    if r.confirmed != r.requested {
                        Text("Target LUFS") + Text(String(format: " %.1f → %.1f", r.requested, r.confirmed))
                    }
                } else if row.problem == nil && row.suggestion == nil {
                    Text("Pending analysis")
                }
                Spacer()
                if let url = row.destination {
                    Button((row.outdated ? "Previous export" : "Exported").localized) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }.help(url.path)
                }
            }.font(.caption).monospacedDigit().foregroundStyle(.secondary)
            if let suggested = row.suggestion {
                HStack {
                    Text("Heavy limiting expected").foregroundStyle(Theme.alert)
                    Button("Preserve quality") { queue.analyze(only: i, choice: .quality(suggested)) }
                    Text(String(format: "%.1f LUFS", suggested))
                    Button("Prioritize target") { queue.analyze(only: i, choice: .target) }
                    Button("Back to adjustments") { queue.edit(i, row.item) }
                }
            }
            if let problem = row.problem {
                HStack {
                    Text(problem).foregroundStyle(Theme.alert).lineLimit(2)
                    Spacer()
                    Button("Retry") {
                        if row.result == nil { queue.analyze(only: i) } else { retry() }
                    }
                }
            }
        }.controlSize(.small)
    }
}
