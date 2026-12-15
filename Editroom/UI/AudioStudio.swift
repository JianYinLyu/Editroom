import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct StudioSwitcher: View {
    @ObservedObject var model: EditorModel
    var body: some View {
        Picker("Workspace", selection: $model.audioStudio) {
            Text("Video editing").tag(false)
            Text("Audio Studio").tag(true)
        }
        .labelsHidden().pickerStyle(.segmented).fixedSize()
        .onChange(of: model.audioStudio) { _, _ in model.sourcePreview.clear() }
    }
}

/// Only one PreviewSurface drives the shared clock, even when the picture is hidden.
@MainActor
final class StudioPicture: NSObject, ObservableObject, NSWindowDelegate {
    @Published private(set) var floating = false
    private var panel: NSPanel?

    func show(_ model: EditorModel) {
        guard !floating else { return }
        let w = NSPanel(contentRect: NSRect(x: 0,y: 0,width: 480,height: 300),
                        styleMask: [.titled,.closable,.resizable,.utilityWindow], backing: .buffered, defer: false)
        w.title = model.title
        w.isReleasedWhenClosed = false
        w.isFloatingPanel = true
        w.minSize = NSSize(width: 220,height: 145)
        w.delegate = self
        w.contentView = NSHostingView(rootView: StudioVideo(model: model))
        w.center()
        panel = w
        floating = true
        w.orderFront(nil)
    }
    func close() { panel?.close() }
    func windowWillClose(_ notification: Notification) {
        panel?.contentView = nil
        panel = nil
        floating = false
    }
    func checkScreen() {
        guard let panel else { return }
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(panel.frame) }) { panel.center() }
    }
}

struct StudioVideo: View {
    @ObservedObject var model: EditorModel
    var body: some View {
        PreviewSurfaceView(model: model)
            .aspectRatio(model.project.aspect, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black)
    }
}

struct AudioStudio: View {
    @ObservedObject var model: EditorModel
    @StateObject private var batch = BatchQueue()
    @State private var showBatch = false
    @StateObject private var picture = StudioPicture()
    @StateObject var monitor = StudioMonitor()
    @State private var track: UUID?
    @State private var hidden = false
    @State private var videoWidth = 220.0

    private var video: Bool { model.project.clips.contains { $0.kind != .audio } }
    private var key: Int { PlaybackEngine.masterKey(model.project, media: model.media) }
    private var analysisKey: Int {
        let p = model.project
        if let match = p.referenceMatch, p.usesMastering {
            var h = Hasher()
            h.combine(key)
            h.combine(match.id)
            return h.finalize()
        }
        if p.usesMastering { return key }
        var h = Hasher()
        h.combine(key)
        h.combine(p.referenceMatch?.id)
        h.combine(p.audioTracks)
        h.combine(p.duration)
        for clip in p.clips where clip.kind == .audio { h.combine(clip.eq) }
        return h.finalize()
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack {
                    Label("Audio Studio", systemImage: "waveform").font(.system(size: 15,weight: .semibold))
                    Spacer()
                    if monitor.adjusting {
                        Label("Live preview", systemImage: "speaker.wave.2.fill").foregroundStyle(Theme.accent)
                    } else if monitor.busy { ProgressView().controlSize(.small).help("Analyzing audio") }
                    Button {
                        model.pause()
                        if batch.rows.isEmpty {
                            let bus = model.project.mastering ?? MasterBus()
                            batch.configure(BatchOptions(target: bus.target ?? -14, ceiling: bus.ceiling, effects: bus.effects))
                        }
                        showBatch = true
                    } label: { Label("Batch mastering", systemImage: "square.stack") }
                    Button { importAudio() } label: { Label("Add audio",systemImage:"plus") }
                    if video {
                        Button { if picture.floating { picture.close() }; hidden.toggle() } label: {
                            Image(systemName: hidden ? "video.slash" : "video")
                        }.help("Show or hide picture")
                        Button {
                            hidden = false
                            if picture.floating { picture.close() } else { picture.show(model) }
                        } label: {
                            Image(systemName: picture.floating ? "pip.exit" : "pip.enter")
                        }.help("Float or dock picture")
                    }
                }.padding(.horizontal,16).frame(height:44)
                Hairline()
                HStack(spacing: 14) {
                    StudioScope(monitor: monitor)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if video && !hidden && !picture.floating {
                        VStack(spacing: 4) {
                            StudioVideo(model: model)
                            Slider(value: $videoWidth, in: 150...320)
                                .controlSize(.small).accessibilityLabel("Picture size")
                        }.frame(width: videoWidth)
                    } else if !picture.floating {
                        PreviewSurfaceView(model: model).frame(width: 1,height: 1).clipped()
                    }
                }.padding(.horizontal,16).padding(.vertical,10)
                if let problem = monitor.problem {
                    Text(problem).lineLimit(2).foregroundStyle(Theme.alert).font(.caption)
                }
                StudioTransport(model: model, monitor: monitor, clock: model.clock)
            }
            Hairline(vertical:true)
            VStack(spacing:0) {
                Picker("Channel", selection:$track) {
                    Text("Master bus").tag(nil as UUID?)
                    ForEach(model.project.audioTracks) { t in
                        Text(name(t)).tag(Optional(t.id))
                    }
                }.labelsHidden().padding(.horizontal,14).frame(height:44)
                Hairline()
                StudioControls(model: model, track: track, monitor: monitor).id(track)
            }.frame(width: 328).background(Theme.panel)
        }
        .foregroundStyle(Theme.text)
        .background(Theme.bg)
        .sheet(isPresented: $showBatch) { BatchSheet(queue: batch) }
        .task(id: analysisKey) { await monitor.follow(model, key: key) }
        .onChange(of: model.project.audioTracks.map(\.id)) { _, ids in
            if let track, !ids.contains(track) { self.track = nil }
        }
        .onChange(of: video) { _, hasVideo in if !hasVideo { picture.close() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            picture.checkScreen()
        }
        .onDisappear { picture.close(); monitor.stop() }
    }

    private func name(_ t: Track) -> String {
        let n = (model.project.audioTracks.firstIndex { $0.id == t.id } ?? 0) + 1
        return "A\(n)   " + (t.name ?? model.project.clips.first(where: { $0.trackID == t.id })
            .flatMap { clip in model.project.assets.first { $0.id == clip.assetID }?.name } ?? "")
    }

    private func importAudio() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.pause()
        model.importFiles([url], offerMatch: false) { [weak model] assets in
            if let asset = assets.first { model?.addAtPlayhead(.asset(asset.id)) }
        }
    }
}

private struct StudioTransport: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var monitor: StudioMonitor
    @ObservedObject var clock: Clock
    var body: some View {
        HStack(spacing: 10) {
            Button { model.togglePlay() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").frame(width: 18)
            }.disabled(model.project.duration <= 0)
            Text(Timecode.string(Double(clock.frame)/model.project.fps, fps: model.project.fps))
                .font(Theme.mono(12))
            IconButton(symbol: "repeat",active:model.loop,size:26,help:"Loop Playback (L)") { model.loop.toggle() }
            Spacer()
            Picker("Level matched", selection:Binding(get:{monitor.mode},set:{monitor.listen($0)})) {
                Text("A · Original").tag(StudioMonitor.Listen.original)
                Text("B · Processed").tag(StudioMonitor.Listen.processed)
                if monitor.canHearReference {
                    Text("C · Reference").tag(StudioMonitor.Listen.reference)
                }
                Text("Output").tag(StudioMonitor.Listen.normal)
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
                .disabled(!monitor.canCompare || monitor.adjusting).help("A/B matches loudness for listening only. Output plays at export level.")
        }.padding(.horizontal,14).frame(height:48).background(Theme.panel)
    }
}

private struct StudioScope: View {
    @ObservedObject var monitor: StudioMonitor
    var body: some View {
        VStack(alignment:.leading, spacing: 8) {
            HStack(spacing: 18) {
                metric("Integrated",monitor.level?.lufs, "LUFS")
                metric("True peak",monitor.level?.truePeakDB,"dBTP")
                metric("RMS",monitor.level == nil ? nil : monitor.frame.rms,"dB")
                metric("Crest",monitor.frame.peak < -90 ? nil : monitor.frame.peak-monitor.frame.rms,"dB")
            }
            Canvas { context, size in
                let width = size.width/48
                for i in 0...4 {
                    let y = (size.height-1)*CGFloat(i)/4
                    context.fill(Path(CGRect(x:0,y:y,width:size.width,height:1)),with:.color(Theme.stroke))
                }
                let gradient = Gradient(colors:[Theme.meterLow,Theme.accent])
                for (i, bin) in monitor.frame.bins.enumerated() {
                    let h = max(2,size.height*CGFloat(bin))
                    let rect = CGRect(x:CGFloat(i)*width,y:size.height-h,width:max(1,width-2),height:h)
                    context.fill(Path(roundedRect:rect,cornerRadius:1.5),
                                 with:.linearGradient(gradient,startPoint:CGPoint(x:0,y:size.height),endPoint:.zero))
                }
            }.overlay {
                if monitor.level == nil {
                    Text(monitor.busy ? "Analyzing audio".localized : "Add audio to the timeline".localized)
                        .font(.callout).foregroundStyle(Theme.textDim)
                }
            }
            HStack { Text("32 Hz"); Spacer(); Text("160"); Spacer(); Text("800"); Spacer(); Text("4k"); Spacer(); Text("20k") }
                .font(Theme.mono(10)).foregroundStyle(Theme.textDim)
        }
    }
    private func metric(_ title: LocalizedStringKey, _ value: Double?, _ units: String) -> some View {
        VStack(alignment:.leading, spacing:3) {
            Text(title).font(Theme.label(11)).foregroundStyle(Theme.textDim)
            Text(value.map { String(format:"%.1f",$0) } ?? "—")
                .font(Theme.mono(18,.semibold))
            Text(units).font(Theme.mono(10)).foregroundStyle(Theme.textFaint)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

private struct StudioControls: View {
    @ObservedObject var model: EditorModel
    let track: UUID?
    let monitor: StudioMonitor
    typealias Parameter = WritableKeyPath<MasteringSettings, Double>
    @State private var saved: [Parameter: Double] = [:]
    private var channel: Track? { model.project.audioTracks.first { $0.id == track } }
    private var bus: MasterBus { model.project.mastering ?? MasterBus() }
    private var effects: MasteringSettings {
        track == nil ? bus.effects : channel?.processing ?? MasteringSettings()
    }

    private func update(preview: Bool = false, _ edit: (inout MasteringSettings) -> Void) {
        var value = effects
        edit(&value)
        if value.density == 0 { value.multiband = false }
        if value.midDB == 0 { value.midHz = 1000 }
        if value.baseTone == MasteringSettings() { value.strength = 100 }
        let apply: (inout Project) -> Void = { [track] p in
            if let track {
                guard let i = p.audioTracks.firstIndex(where: { $0.id == track }), !p.audioTracks[i].locked else { return }
                p.audioTracks[i].processing = value == MasteringSettings() ? nil : value
            } else {
                var b = p.mastering ?? MasterBus()
                b.effects = value
                p.mastering = b == MasterBus() ? nil : b
            }
        }
        if preview {
            guard model.isPlaying else { return }
            if !monitor.adjusting { monitor.adjusting = true }
            var draft = model.project
            apply(&draft)
            model.engine.previewEffects(model.project, media: model.media, plan: MasterPlan(draft))
        } else {
            monitor.adjusting = false
            model.mutate(apply)
            if model.engine.monitoringLive { model.setNeedsRebuild() }
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if track == nil {
                    ReferencePanel(model: model, monitor: monitor)
                }
                if track != nil || model.project.referenceMatch == nil {
                    toneControls
                }
                if track == nil {
                    Hairline()
                    Picker("Target LUFS", selection: Binding(get: { bus.target }, set: { target in
                        model.mutate { p in
                            var b = p.mastering ?? MasterBus()
                            b.target = target
                            p.mastering = b == MasterBus() ? nil : b
                        }
                    })) {
                        ForEach(ExportSheet.loudnessTargets, id: \.0) { item in
                            Text(item.0.localized).tag(item.1)
                        }
                    }
                    PeakPicker(model: model) {}
                }
            }.padding(14).controlSize(.small).disabled(channel?.locked == true)
        }
    }

    @ViewBuilder private var toneControls: some View {
        TonePresetMenu(model: model, track: track) { saved.removeAll() }
            .disabled(monitor.adjusting)
        if effects.baseTone == MasteringSettings() {
            Text("Choose a tone or adjust a control to enable strength.")
                .font(.caption).foregroundStyle(Theme.textDim)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            control("Tone strength", \.strength, 0...200, 100, "%")
                .help("Scales tone controls within their limits. Loudness and peak settings stay fixed.")
        }
        if track == nil { AutoTonePanel(model: model, monitor: monitor) }
        HStack {
            Text("Tone").font(.headline)
            Spacer()
            Button("Reset") {
                saved.removeAll()
                if track == nil { model.mutate { $0.mastering = nil; $0.autoTone = nil } }
                else { update { $0 = MasteringSettings() } }
            }
        }
        control("Bass", \.bass, -12...12, 3)
        control("Warmth", \.warmth, -6...6, 2)
        control("Clarity", \.clarity, -12...12, 3)
        control("Midrange", \.midDB, -12...12, 3)
        if effects.midDB != 0 { control("Frequency", \.midHz, 20...20000, 1000, "Hz") }
        control("Stereo width", \.width, 0...200, 125, "%")
        Hairline()
        control("Density", \.density, -6...12, 3)
        Toggle("Multiband", isOn: Binding(get: { effects.multiband }, set: { enabled in
            update { $0.multiband = enabled }
        })).disabled(effects.density == 0).frame(maxWidth: .infinity, alignment: .leading)
        control("Reduce harshness", \.harshness, 0...100, 50, "%")
    }

    private func control(_ name: LocalizedStringKey, _ path: Parameter, _ range: ClosedRange<Double>,
                         _ start: Double, _ unit: String = "dB") -> some View {
        let value = effects[keyPath: path]
        let neutral = MasteringSettings()[keyPath: path]
        return StudioSlider(name: name, value: value, range: range, unit: unit, active: value != neutral, isStrength: path == \.strength) {
            if value != neutral { saved[path] = value }
            update { $0[keyPath: path] = value == neutral ? saved[path] ?? start : neutral }
        } preview: { number in
            update(preview: true) { $0[keyPath: path] = number }
        } cancel: {
            monitor.adjusting = false
            if model.engine.monitoringLive { model.setNeedsRebuild() }
        } commit: { number in
            update { $0[keyPath: path] = number }
        }
    }
}

struct PeakPicker: View {
    @ObservedObject var model: EditorModel
    let changed: () -> Void
    var body: some View {
        Picker("True peak", selection: Binding(get: { model.project.mastering?.ceiling ?? -1 }, set: { limit in
            model.mutate { p in
                var b = p.mastering ?? MasterBus()
                b.ceiling = limit
                p.mastering = b == MasterBus() ? nil : b
            }
            changed()
        })) {
            ForEach([-0.5,-1,-1.5,-2,-3,-6], id: \.self) { db in
                Text(String(format: "%.1f dBTP", db)).tag(db)
            }
        }
    }
}

struct StudioSlider: View {
    let name: LocalizedStringKey
    let value: Double
    let range: ClosedRange<Double>
    let unit: String
    let active: Bool
    let isStrength: Bool
    let toggle: (() -> Void)?
    let preview: (Double) -> Void
    let cancel: () -> Void
    let commit: (Double) -> Void
    @State private var draft: Double?
    @State private var dragging = false

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                if !isStrength && unit != "Hz", let toggle {
                    Button(action: toggle) {
                        Image(systemName: "power").foregroundStyle(active ? Theme.accent : Theme.textDim)
                    }.buttonStyle(.plain).accessibilityLabel(name)
                }
                Text(name)
                Spacer()
                Text(String(format: unit == "dB" ? "%+.1f " : "%.0f ", draft ?? value) + unit).font(Theme.mono(11))
            }
            Slider(value: Binding(get: { draft ?? value }, set: { next in
                let number = unit == "dB" ? (next * 2).rounded() / 2 : next.rounded()
                guard number != draft else { return }
                draft = number
                preview(number)
            }), in: range, onEditingChanged: { dragging = $0 })
                .accessibilityLabel(name)
                .onDisappear { if draft != nil { cancel() } }
                .onChange(of: dragging ? nil : draft) { _, number in
                    if let number { draft = nil; commit(number) }
                }
            if isStrength {
                HStack(spacing: 6) {
                    strengthButton("Natural", 50)
                    strengthButton("Standard", 100)
                    strengthButton("Strong", 200)
                }.padding(.top, 3)
            }
        }
    }

    private func strengthButton(_ label: LocalizedStringKey, _ number: Double) -> some View {
        Button {
            if value != number { commit(number) }
        } label: {
            HStack(spacing: 4) {
                Text(label)
                Text(verbatim: "\(Int(number))%").monospacedDigit()
            }.frame(maxWidth: .infinity)
        }
        .foregroundStyle((draft ?? value) == number ? Theme.accent : Theme.text)
        .disabled(dragging)
    }
}

private struct AutoTonePanel: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var monitor: StudioMonitor
    @StateObject private var assistant = AutoMaster()

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                if assistant.busy {
                    ProgressView().controlSize(.small)
                    Text("Analyzing audio")
                    Spacer()
                    Button("Cancel") { assistant.cancel() }
                } else {
                    Button { assistant.start(model) } label: {
                        Label("Auto tone", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).tint(Theme.accent)
                        .disabled(monitor.adjusting || model.project.duration <= 0)
                    if model.project.autoTone != nil {
                        Button("Restore tone") {
                            assistant.cancel()
                            model.mutate { $0.restoreAutoTone() }
                        }.disabled(monitor.adjusting)
                    }
                }
            }.controlSize(.regular)
            if let message = assistant.message {
                Text(message).font(.caption).foregroundStyle(Theme.textDim)
            }
            if let snapshot = model.project.autoTone {
                Text(summary(snapshot)).font(.caption).foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Before adjustment".localized + String(format: "  %.1f LUFS   %.1f dBTP", snapshot.lufs, snapshot.peak))
                    .font(Theme.mono(10)).foregroundStyle(Theme.textDim)
            }
        }
        .onDisappear { assistant.cancel() }
        .onChange(of: monitor.adjusting) { _, editing in if editing { assistant.cancel() } }
    }

    private func summary(_ snapshot: AutoToneSnapshot) -> String {
        let old = snapshot.original?.effects.effectiveTone ?? MasteringSettings()
        let new = snapshot.suggested
        var changes: [String] = []
        func add(_ label: String, _ delta: Double, _ unit: String = "dB") {
            guard delta != 0 else { return }
            changes.append(label.localized + String(format: " %+.1f ", delta) + unit)
        }
        add(new.bass > old.bass ? "Light bass" : "Heavy bass", new.bass - old.bass)
        add(new.clarity > old.clarity ? "Soft highs" : "Bright highs", new.clarity - old.clarity)
        add("Sharp transients", new.harshness - old.harshness, "%")
        add("Low stereo correlation", new.width - old.width, "%")
        add(new.density > old.density ? "Wide dynamics" : (snapshot.clipped ? "Clipping risk" : "High peaks"),
            new.density - old.density)
        return "Suggested changes".localized + " · " + changes.joined(separator: "  ·  ")
    }
}
