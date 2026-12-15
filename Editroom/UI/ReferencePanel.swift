import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ReferencePanel: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var monitor: StudioMonitor
    @StateObject private var matcher = ReferenceMatcher()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if matcher.busy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Matching reference…")
                    Spacer()
                    Button("Cancel") { matcher.cancel() }
                }
            } else if let match = model.project.referenceMatch {
                HStack {
                    Image(systemName: "music.note")
                    Text(verbatim: match.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        .help(match.url.path)
                    Spacer()
                    Button("Choose again", action: choose)
                }
                Text("Compare A, B and C at matched loudness. Export uses B.")
                    .font(.caption).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
                slider("Tone", match, \.tone)
                slider("Dynamics", match, \.dynamics)
                slider("Stereo width", match, \.stereo)
                HStack {
                    Button("Restore original") { finish(true) }
                    Spacer()
                    Button("Keep match") { finish(false) }.buttonStyle(.borderedProminent).tint(Theme.accent)
                }
            } else {
                Button(action: choose) {
                    Label("Match reference song", systemImage: "music.note.list")
                        .frame(maxWidth: .infinity)
                }.disabled(model.project.duration <= 0 || monitor.adjusting)
            }
            if let message = matcher.message {
                Text(message).font(.caption).foregroundStyle(Theme.alert)
            }
        }
        .controlSize(.regular)
        .onDisappear { matcher.cancel() }
        .onChange(of: monitor.adjusting) { _, changing in if changing { matcher.cancel() } }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        matcher.start(url, model: model, monitor: monitor)
    }

    private func finish(_ restore: Bool) {
        matcher.cancel()
        model.mutate { $0.finishMatch(restore: restore) }
    }

    private func slider(_ name: LocalizedStringKey, _ match: ReferenceMatch,
                        _ path: WritableKeyPath<MatchAmounts, Double>) -> some View {
        StudioSlider(name: name, value: match.amounts[keyPath: path], range: 0...100, unit: "%",
                     active: true, isStrength: false, toggle: nil) { number in
            guard model.isPlaying else { return }
            if !monitor.adjusting { monitor.adjusting = true }
            var next = match
            next.amounts[keyPath: path] = number
            var draft = model.project
            draft.setMatch(next)
            model.engine.previewEffects(model.project, media: model.media, plan: MasterPlan(draft))
        } cancel: {
            monitor.adjusting = false
            if model.engine.monitoringLive { model.setNeedsRebuild() }
        } commit: { number in
            monitor.adjusting = false
            model.mutate { project in
                guard var next = project.referenceMatch, next.id == match.id else { return }
                next.amounts[keyPath: path] = number
                project.setMatch(next)
            }
            if model.engine.monitoringLive { model.setNeedsRebuild() }
        }
    }
}
