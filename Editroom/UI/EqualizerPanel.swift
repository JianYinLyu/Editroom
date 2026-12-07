import AppKit
import Combine
import SwiftUI

extension EditorModel {
    func equalizer(_ target: EqualizerTarget) -> Equalizer? {
        switch target {
        case .track(let id): project.audioTracks.first { $0.id == id }?.eq
        case .output: project.outputEQ
        }
    }

    /// "A2" for a track, "Output" for the whole mix. Nil for a track that's gone.
    func equalizerName(_ target: EqualizerTarget) -> String? {
        switch target {
        case .track(let id): project.audioTracks.firstIndex { $0.id == id }.map { "A\($0 + 1)" }
        case .output: "Output"
        }
    }

    /// One undo step, or part of a drag (`commitLive` ends it).
    func changeEqualizer(_ target: EqualizerTarget, live: Bool = false, _ change: (inout Equalizer?) -> Void) {
        let body: (inout Project) -> Void = { p in
            switch target {
            case .track(let id): p.updateTrack(id) { change(&$0.eq) }
            case .output: change(&p.outputEQ)
            }
        }
        if live { self.live(autoCommit: false, body) } else { mutate(body) }
    }

    /// A preset from the menu. None switches the equalizer off and keeps its settings.
    func pickEqualizer(_ target: EqualizerTarget, _ preset: Equalizer.Preset?) {
        changeEqualizer(target) { eq in
            if let preset { eq = preset.equalizer } else { eq?.on = false }
        }
    }

    /// Custom… in the menu: the settings as they are, switched on, with the panel open.
    func customEqualizer(_ target: EqualizerTarget) {
        changeEqualizer(target) { $0?.on = true }
        equalizerDirect = true
        editingEQ = target
    }

    /// The sound key: opens the panel at its list of effects, or closes it.
    func toggleEqualizerPanel(_ target: EqualizerTarget) {
        equalizerDirect = false
        if editingEQ == target {
            editingEQ = nil
        } else if let closed = equalizerClosed, closed.target == target, Date().timeIntervalSince(closed.at) < 0.3 {
            // The press that closed the panel (a click anywhere outside it does) isn't a press to open it again.
        } else {
            editingEQ = target
        }
    }
}

/// The sound key before an audio track's gain and beside the output level: lit when an effect changes the sound.
/// A track's opens the list of its effects; the output has the one, so its key opens the equalizer.
struct SoundKey: View {
    @ObservedObject var model: EditorModel
    let target: EqualizerTarget
    @State private var hovering = false

    var body: some View {
        let lit = model.equalizer(target).active || model.ducks(target)
        let open = model.editingEQ == target
        Button { model.toggleEqualizerPanel(target) } label: {
            Glyph(symbol: "slider.horizontal.3", size: 9.5, weight: .semibold)
                .foregroundStyle(lit ? Theme.onText.opacity(0.85) : (hovering || open ? Theme.text : Theme.textDim))
                .frame(width: 20, height: 20)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(lit ? Theme.text : (hovering || open ? Theme.hover : Theme.field)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(EqualizerAnchor(model: model, target: target))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(target == .output ? "Equalizer for the whole mix" : "Sound effects")
    }
}

extension EditorModel {
    /// The track turns down under another.
    func ducks(_ target: EqualizerTarget) -> Bool {
        guard case .track(let id) = target else { return false }
        return project.audioTracks.first { $0.id == id }?.duckUnder != nil
    }
}

/// Where an equalizer's panel opens from: sits behind its key and shows the panel while the model says it's open.
private struct EqualizerAnchor: NSViewRepresentable {
    let model: EditorModel
    let target: EqualizerTarget

    func makeNSView(context: Context) -> EqualizerAnchorView { EqualizerAnchorView(model: model, target: target) }
    func updateNSView(_ view: EqualizerAnchorView, context: Context) { view.follow(model, target) }
}

final class EqualizerAnchorView: NSView, NSPopoverDelegate {
    private var model: EditorModel
    private var target: EqualizerTarget
    private var watch: AnyCancellable?
    private var popover: NSPopover?
    /// The panel that's open, for the keys that still work with it in front.
    private static weak var open: NSPopover?

    /// Told of a panel's window as it opens (the UI check keeps it off the screen).
    static var opened: ((NSWindow) -> Void)?
    /// The open panel's view.
    static var panelView: NSView? { open?.isShown == true ? open?.contentViewController?.view : nil }

    /// The window is an equalizer's panel.
    static func isPanel(_ window: NSWindow) -> Bool {
        guard let open, open.isShown else { return false }
        return open.contentViewController?.view.window === window
    }

    init(model: EditorModel, target: EqualizerTarget) {
        self.model = model
        self.target = target
        super.init(frame: .zero)
        listen()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    // Clicks are the key's.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func follow(_ model: EditorModel, _ target: EqualizerTarget) {
        guard model !== self.model || target != self.target else { return }
        popover?.close()
        self.model = model
        self.target = target
        listen()
    }

    private func listen() {
        watch = model.$editingEQ.receive(on: DispatchQueue.main).sink { [weak self] in self?.show($0) }
    }

    private func show(_ editing: EqualizerTarget?) {
        guard editing == target else {
            popover?.close()
            return
        }
        guard popover == nil else { return }
        guard window != nil else {
            // Nowhere to open from: not left marked open.
            model.editingEQ = nil
            return
        }
        // Straight to the equalizer for the output (its one effect) and for Custom… in a menu.
        let start: SoundPanel.Page = target == .output || model.equalizerDirect ? .equalizer : .list
        model.equalizerDirect = false
        let pop = NSPopover()
        // A page of another height: the panel stays on its key, growing away from it.
        let host = NSHostingController(rootView: SoundPanel(model: model, target: target, start: start) { [weak self, weak pop] in
            DispatchQueue.main.async {
                guard let self, let pop, pop.isShown, let view = pop.contentViewController?.view else { return }
                pop.contentSize = view.fittingSize
                pop.show(relativeTo: self.bounds, of: self, preferredEdge: .minY)
            }
        })
        host.sizingOptions = [.preferredContentSize]
        pop.behavior = .transient
        pop.animates = false
        pop.appearance = NSAppearance(named: Theme.current.isLight ? .aqua : .darkAqua)
        pop.contentViewController = host
        pop.contentSize = host.view.fittingSize
        pop.delegate = self
        popover = pop
        Self.open = pop
        // Upwards: over the tracks above, or over the viewer for the output's (this view is flipped, so minY is its
        // top edge).
        pop.show(relativeTo: bounds, of: self, preferredEdge: .minY)
        if let shown = host.view.window { Self.opened?(shown) }
        // No field takes the keys as it opens: Space still plays.
        host.view.window?.makeFirstResponder(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        popover = nil
        model.commitLive()
        model.equalizerClosed = (target, Date())
        guard model.editingEQ == target else { return }
        model.editingEQ = nil
        // Hand focus back to the editor window, so keys and menus go where they should.
        if let window, NSApp.isActive {
            window.makeKey()
            if let timeline = TimelineCanvas.current, timeline.window === window { window.makeFirstResponder(timeline) }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Its track has gone (deleted, or its adding undone).
        if window == nil { popover?.close() }
    }
}

/// What a sound key opens: the list of a track's effects, and each effect's own page in its place.
struct SoundPanel: View {
    enum Page { case list, equalizer, duck }
    @ObservedObject var model: EditorModel
    let target: EqualizerTarget
    @State private var page: Page
    /// Another page is showing.
    private let turned: () -> Void

    init(model: EditorModel, target: EqualizerTarget, start: Page, turned: @escaping () -> Void = {}) {
        self.model = model
        self.target = target
        self.turned = turned
        _page = State(initialValue: start)
    }

    private var track: Track? {
        guard case .track(let id) = target else { return nil }
        return model.project.audioTracks.first { $0.id == id }
    }

    /// "A1", or "A1 · Dialogue" for a named track.
    private var name: String {
        [model.equalizerName(target), track?.name].compactMap { $0 }.joined(separator: " · ")
    }

    private func trackName(_ id: UUID) -> String? {
        model.project.audioTracks.enumerated().first { $0.element.id == id }.map { "A\($0.offset + 1)" + ($0.element.name.map { "  \($0)" } ?? "") }
    }

    var body: some View {
        pages.onChange(of: page) { _, _ in turned() }
    }

    @ViewBuilder private var pages: some View {
        switch page {
        case .equalizer:
            EqualizerPanel(model: model, target: target, back: target == .output ? nil : { page = .list })
        case .list:
            let eq = model.equalizer(target)
            framed {
                Text(name.uppercased()).font(Theme.label()).tracking(1.2).foregroundStyle(Theme.textFaint)
                    .frame(height: 16)
                VStack(spacing: 6) {
                    SoundRow(title: "Equalizer", value: eq.map { $0.on ? ($0.preset?.title ?? "Custom") : "None" } ?? "None", set: eq.active) {
                        page = .equalizer
                    }
                    SoundRow(title: "Duck Under", value: track?.duckUnder.flatMap(trackName).map { "\($0) · \(Int(-(track?.duckDB ?? 0))) dB" } ?? "None",
                             set: track?.duckUnder != nil) {
                        page = .duck
                    }
                }
            }
        case .duck:
            let amounts = [-6.0, -12, -18, -24]
            framed {
                HStack(spacing: 6) {
                    SoundBack { page = .list }
                    Text("DUCK UNDER · " + (model.equalizerName(target) ?? "").uppercased())
                        .font(Theme.label()).tracking(1.2).foregroundStyle(Theme.textFaint)
                    Spacer()
                }
                .frame(height: 16)
                if let track {
                    MenuField(label: track.duckUnder.flatMap(trackName) ?? "None") {
                        Toggle("None", isOn: Binding(get: { track.duckUnder == nil }, set: { _ in model.duck(track.id, under: nil) }))
                        Divider()
                        ForEach(model.project.audioTracks.filter { $0.id != track.id }) { other in
                            Toggle(trackName(other.id) ?? "", isOn: Binding(get: { track.duckUnder == other.id },
                                                                           set: { _ in model.duck(track.id, under: other.id) }))
                        }
                    }
                    .help("The track this one turns down under while it has sound")
                    Segments(options: amounts.map { "\(Int(-$0)) dB" }, selected: amounts.firstIndex { abs(track.duckDB - $0) < 0.01 } ?? -1) {
                        model.duck(track.id, under: track.duckUnder, amount: amounts[$0])
                    }
                    .opacity(track.duckUnder == nil ? 0.45 : 1)
                    .help("How far it turns down")
                }
            }
        }
    }

    private func framed<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(12)
            .frame(width: EqualizerPanel.width)
            .background(Theme.panel)
            .environment(\.colorScheme, Theme.scheme)
    }
}

/// One effect in a track's list: its name, what it's set to, and the way in.
private struct SoundRow: View {
    let title: String
    let value: String
    /// The effect changes the sound.
    let set: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 11.5)).foregroundStyle(Theme.text)
                Spacer(minLength: 4)
                Text(value).font(.system(size: 11.5)).foregroundStyle(set ? Theme.text : Theme.textFaint).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .bold)).foregroundStyle(Theme.textDim)
            }
            .padding(.horizontal, 11)
            .frame(height: 28)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Theme.hover : Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.ink.opacity(0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Back from an effect's page to the list.
private struct SoundBack: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(hovering ? Theme.text : Theme.textDim)
                .frame(width: 14, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Back to the track's effects")
    }
}

/// An equalizer's panel: a preset, the rumble cut, the curve with a dot to drag for each band, and the chosen
/// band's numbers.
struct EqualizerPanel: View {
    @ObservedObject var model: EditorModel
    let target: EqualizerTarget
    /// Back to the track's list of effects (the output has no list).
    var back: (() -> Void)?
    @State private var picked = 0

    static let width: CGFloat = 252

    private var stored: Equalizer? { model.equalizer(target) }

    /// Any change here makes the equalizer (it starts as none) and switches it on.
    private func edit(live: Bool = false, _ change: (inout Equalizer) -> Void) {
        model.changeEqualizer(target, live: live) { eq in
            var e = eq ?? Equalizer()
            e.on = true
            change(&e)
            eq = e
        }
    }

    private func editing(_ on: Bool) { if !on { model.commitLive() } }

    var body: some View {
        let eq = stored ?? Equalizer()
        let on = stored?.on ?? true
        let band = min(picked, eq.bands.count - 1)
        let b = eq.bands[band]
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if let back { SoundBack(action: back) }
                Text("EQUALIZER · " + (model.equalizerName(target) ?? "").uppercased())
                    .font(Theme.label()).tracking(1.2).foregroundStyle(Theme.textFaint)
                Spacer()
                EqualizerPower(on: on) {
                    model.changeEqualizer(target) { eq in
                        var e = eq ?? Equalizer()
                        e.on = !on
                        eq = e
                    }
                }
            }
            HStack(spacing: 6) {
                MenuField(label: stored.map { $0.on ? ($0.preset?.title ?? "Custom") : "None" } ?? "None") {
                    Toggle("None", isOn: Binding(get: { stored?.on != true }, set: { _ in model.pickEqualizer(target, nil) }))
                    Divider()
                    ForEach(Equalizer.Preset.allCases, id: \.self) { preset in
                        Toggle(preset.title, isOn: Binding(get: { stored?.on == true && stored?.preset == preset },
                                                           set: { _ in model.pickEqualizer(target, preset) }))
                    }
                }
                ToggleChip(title: "Cut Rumble", on: on && eq.cutRumble, help: "Takes out the rumble below the voice") {
                    edit { $0.cutRumble = !(on && eq.cutRumble) }
                }
                .padding(.trailing, -6)
            }
            EqualizerCurve(eq: eq, picked: band, playing: model.isPlaying, spectrum: { model.engine.audio.spectrum() }) {
                picked = $0
            } onEditing: { editing($0) } onDrag: { i, hz, db in
                edit(live: true) { e in
                    guard i < e.bands.count else { return }
                    e.bands[i] = Equalizer.Band(hz, db, e.bands[i].q)
                }
            }
            .frame(height: 104)
            .opacity(on ? 1 : 0.45)
            Segments(options: eq.bands.indices.map { Equalizer.label($0, of: eq.bands.count) }, selected: band) { picked = $0 }
            VStack(spacing: 0) {
                EqualizerRow(label: "Frequency", position: EqualizerUnits.position(hz: b.hz), text: EqualizerUnits.hz(b.hz)) {
                    editing($0)
                } onSlide: { n in
                    setBand(band, live: true) { $0.hz = EqualizerUnits.rounded(hz: EqualizerUnits.hz(position: n)) }
                } onType: { typed in
                    if let hz = EqualizerUnits.hz(typed) { setBand(band) { $0.hz = hz } }
                } onStep: { up, big in
                    let step = (b.hz < 1000 ? 10.0 : 100) * (big ? 10 : 1)
                    setBand(band) { $0.hz = ((b.hz / step).rounded(up ? .down : .up) + (up ? 1 : -1)) * step }
                }
                EqualizerRow(label: "Gain", position: (b.db - Equalizer.dbRange.lowerBound) / 24, text: formatDB(b.db)) {
                    editing($0)
                } onSlide: { n in
                    setBand(band, live: true) { $0.db = ((Equalizer.dbRange.lowerBound + n * 24) * 2).rounded() / 2 }
                } onType: { typed in
                    if let db = EqualizerUnits.number(typed) { setBand(band) { $0.db = db } }
                } onStep: { up, big in
                    let step = big ? 5.0 : 0.5
                    setBand(band) { $0.db = ((b.db / step).rounded(up ? .down : .up) + (up ? 1 : -1)) * step }
                }
                EqualizerRow(label: "Width", position: EqualizerUnits.position(octaves: EqualizerUnits.octaves(q: b.q)),
                             text: EqualizerUnits.octaves(EqualizerUnits.octaves(q: b.q))) {
                    editing($0)
                } onSlide: { n in
                    setBand(band, live: true) { $0.q = EqualizerUnits.q(octaves: (EqualizerUnits.octaves(position: n) * 10).rounded() / 10) }
                } onType: { typed in
                    if let oct = EqualizerUnits.number(typed), oct > 0 { setBand(band) { $0.q = EqualizerUnits.q(octaves: oct) } }
                } onStep: { up, big in
                    let step = big ? 1.0 : 0.1, oct = EqualizerUnits.octaves(q: b.q)
                    setBand(band) { $0.q = EqualizerUnits.q(octaves: max(0.1, ((oct / step).rounded(up ? .down : .up) + (up ? 1 : -1)) * step)) }
                }
            }
            HStack(spacing: 0) {
                TextAction(title: "Add Band", help: "Add a band, up to eight") {
                    edit { if let i = $0.addBand() { picked = i } }
                }
                .disabled(!eq.canAddBand)
                TextAction(title: "Remove Band", help: "Remove this band (the first four stay)") {
                    edit { $0.removeBand(band) }
                    picked = max(0, band - 1)
                }
                .disabled(!eq.canRemoveBand(band))
                Spacer(minLength: 0)
                TextAction(title: "Reset", help: "Back to no equalizer") {
                    model.changeEqualizer(target) { $0 = nil }
                    picked = 0
                }
                .disabled(stored == nil)
            }
            .padding(.horizontal, -9)
            .padding(.top, -2)
        }
        .padding(12)
        .frame(width: Self.width)
        .background(Theme.panel)
        .environment(\.colorScheme, Theme.scheme)
    }

    /// Sets one of the band's numbers, kept inside what a band can be.
    private func setBand(_ i: Int, live: Bool = false, _ change: (inout (hz: Double, db: Double, q: Double)) -> Void) {
        edit(live: live) { e in
            guard i < e.bands.count else { return }
            var v = (hz: e.bands[i].hz, db: e.bands[i].db, q: e.bands[i].q)
            change(&v)
            e.bands[i] = Equalizer.Band(v.hz, v.db, v.q)
        }
    }
}

/// How the panel shows a band's numbers, and reads them back from what's typed.
enum EqualizerUnits {
    private static let hzLow = log(Equalizer.hzRange.lowerBound), hzHigh = log(Equalizer.hzRange.upperBound)
    /// Width is shown in octaves: wider is a bigger number, which Q isn't.
    private static let octLow = log(octaves(q: Equalizer.qRange.upperBound)), octHigh = log(octaves(q: Equalizer.qRange.lowerBound))

    static func position(hz: Double) -> Double { (log(hz) - hzLow) / (hzHigh - hzLow) }
    static func hz(position n: Double) -> Double { exp(hzLow + min(max(n, 0), 1) * (hzHigh - hzLow)) }
    /// To the hertz below 1 kHz, to ten above.
    static func rounded(hz: Double) -> Double { hz < 1000 ? hz.rounded() : (hz / 10).rounded() * 10 }

    static func octaves(q: Double) -> Double { 2 / log(2) * asinh(1 / (2 * q)) }
    static func q(octaves: Double) -> Double { 1 / (2 * sinh(log(2) / 2 * octaves)) }
    static func position(octaves: Double) -> Double { (log(octaves) - octLow) / (octHigh - octLow) }
    static func octaves(position n: Double) -> Double { exp(octLow + min(max(n, 0), 1) * (octHigh - octLow)) }

    static func hz(_ hz: Double) -> String {
        if hz < 999.5 { return "\(Int(hz.rounded())) Hz" }
        var s = String(format: "%.2f", hz / 1000)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s + " kHz"
    }

    static func octaves(_ octaves: Double) -> String { String(format: "%.1f oct", octaves) }

    static func number(_ text: String) -> Double? {
        Double(text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-").filter { "0123456789.-".contains($0) })
    }

    /// "120", "120 Hz", "3.2k" and "3.2 kHz" all work; a bare number too low to be hertz ("3.2") is kilohertz.
    static func hz(_ text: String) -> Double? {
        guard let n = number(text), n > 0 else { return nil }
        let kilo = text.lowercased().contains("k") || n < Equalizer.hzRange.lowerBound
        return kilo ? n * 1000 : n
    }
}

/// Switches the equalizer on and off: a bare power sign, bright while it's on.
private struct EqualizerPower: View {
    let on: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "power")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(on ? Theme.text : Theme.textFaint)
                .brightness(hovering ? 0.1 : 0)
                .frame(width: 18, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(on ? "Switch off" : "Switch on")
    }
}

/// The sound's frequencies, moving behind the curve while it plays: what's heard after this equalizer.
private struct EqualizerSpectrum: View {
    let playing: Bool
    let read: () -> [Float]?
    @State private var shown = Shown()

    /// What's drawn follows what's measured: up at once, down more slowly, so it reads rather than flickers.
    final class Shown {
        private var levels = [Float](repeating: Spectrum.floor, count: Spectrum.points)
        private var at: Date?

        func step(_ heard: [Float]?, at now: Date) -> [Float] {
            let gap = at.map { now.timeIntervalSince($0) } ?? 1
            at = now
            // The first after a pause: as it is.
            guard gap < 0.5 else {
                levels = heard ?? levels.map { _ in Spectrum.floor }
                return levels
            }
            let rise = Float(1 - exp(-gap / 0.03)), fall = Float(gap) * EqualizerSpectrum.fall
            for i in levels.indices {
                let to = heard.map { i < $0.count ? $0[i] : Spectrum.floor } ?? Spectrum.floor
                levels[i] = to > levels[i] ? levels[i] + (to - levels[i]) * rise : max(to, levels[i] - fall)
            }
            return levels
        }
    }

    /// Decibels a second.
    static let fall: Float = 36
    /// Tilted up by this much an octave round 1 kHz, as analyzers are, so music and voices lie about level.
    static let tilt = 4.5
    /// The bottom and top of the curve's box, in tilted decibels.
    static let range = -84.0 ... -12.0

    /// The outline of the levels across a box as wide as the curve's.
    static func path(_ levels: [Float], in size: CGSize) -> Path {
        let points: [CGPoint] = levels.indices.map { i in
            let hz = Spectrum.hz(Double(i))
            let db = Double(levels[i]) + tilt * log2(hz / 1000)
            let up = min(max((db - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
            return CGPoint(x: EqualizerCurve.x(hz, size), y: size.height * (1 - CGFloat(up)))
        }
        var path = Path()
        guard let first = points.first, let last = points.last else { return path }
        path.move(to: CGPoint(x: first.x, y: size.height))
        path.addLine(to: first)
        // Rounded from point to point.
        for i in 1..<points.count {
            let mid = CGPoint(x: (points[i - 1].x + points[i].x) / 2, y: (points[i - 1].y + points[i].y) / 2)
            path.addQuadCurve(to: mid, control: points[i - 1])
        }
        path.addLine(to: last)
        path.addLine(to: CGPoint(x: last.x, y: size.height))
        path.closeSubpath()
        return path
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !playing)) { timeline in
            Canvas { ctx, size in
                ctx.fill(Self.path(shown.step(read(), at: timeline.date), in: size), with: .color(Theme.text.opacity(0.13)))
            }
        }
        .opacity(playing ? 1 : 0)
        .animation(.easeOut(duration: 0.25), value: playing)
        .allowsHitTesting(false)
    }
}

/// The equalizer drawn as a curve, low to high, with a dot for each band: drag a dot sideways for its frequency,
/// up and down for its gain.
struct EqualizerCurve: View {
    let eq: Equalizer
    let picked: Int
    /// While it plays, the sound's level at each of `Spectrum.points` frequencies moves behind the curve.
    var playing = false
    var spectrum: (() -> [Float]?)?
    let pick: (Int) -> Void
    let onEditing: (Bool) -> Void
    let onDrag: (Int, Double, Double) -> Void
    @State private var dragging: Int?
    @State private var hovering: Int?

    /// Shown from −15 to +15 dB, so a dot at either end of the gain stays inside.
    private static let span = 15.0
    private static let inset: CGFloat = 8

    fileprivate static func x(_ hz: Double, _ size: CGSize) -> CGFloat { inset + CGFloat(EqualizerUnits.position(hz: hz)) * (size.width - inset * 2) }
    private static func y(_ db: Double, _ size: CGSize) -> CGFloat { size.height / 2 - CGFloat(db / span) * (size.height / 2 - 4) }

    /// Where a band's dot sits.
    static func place(of band: Equalizer.Band, in size: CGSize) -> CGPoint { CGPoint(x: x(band.hz, size), y: y(band.db, size)) }

    /// The band whose dot is nearest a point, if one is near enough to take hold of.
    static func band(at p: CGPoint, of eq: Equalizer, in size: CGSize) -> Int? {
        let hits = eq.bands.indices.map { i in (i, hypot(x(eq.bands[i].hz, size) - p.x, y(eq.bands[i].db, size) - p.y)) }
        return hits.min { $0.1 < $1.1 }.flatMap { $0.1 < 16 ? $0.0 : nil }
    }

    /// The frequency and gain a dot dragged to a point gets: whole steps, inside what a band can be.
    static func value(at p: CGPoint, in size: CGSize) -> (hz: Double, db: Double) {
        let n = Double((p.x - inset) / (size.width - inset * 2))
        let db = Double((size.height / 2 - p.y) / (size.height / 2 - 4)) * span
        return (EqualizerUnits.rounded(hz: EqualizerUnits.hz(position: n)),
                (min(max(db, Equalizer.dbRange.lowerBound), Equalizer.dbRange.upperBound) * 2).rounded() / 2)
    }

    private func nearest(_ p: CGPoint, _ size: CGSize) -> Int? { Self.band(at: p, of: eq, in: size) }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            Canvas { ctx, size in
                // 100 Hz, 1 kHz and 10 kHz, and the line of no change.
                for hz in [100.0, 1000, 10000] {
                    let x = Self.x(hz, size).rounded() + 0.5
                    ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) }, with: .color(Theme.ink.opacity(0.06)))
                }
                let mid = (size.height / 2).rounded() + 0.5
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: mid)); $0.addLine(to: CGPoint(x: size.width, y: mid)) }, with: .color(Theme.ink.opacity(0.1)))
                // The curve as it is when switched on, so it can be read (dimmed) while off.
                var shown = eq
                shown.on = true
                var curve = Path()
                var px: CGFloat = 0
                while px <= size.width {
                    let n = Double((px - Self.inset) / (size.width - Self.inset * 2))
                    let hz = exp(log(Equalizer.hzRange.lowerBound) + n * (log(Equalizer.hzRange.upperBound) - log(Equalizer.hzRange.lowerBound)))
                    let p = CGPoint(x: px, y: Self.y(min(max(shown.gain(at: min(max(hz, 10), 22000)), -Self.span), Self.span), size))
                    if px == 0 { curve.move(to: p) } else { curve.addLine(to: p) }
                    px += 2
                }
                var fill = curve
                fill.addLine(to: CGPoint(x: size.width, y: mid))
                fill.addLine(to: CGPoint(x: 0, y: mid))
                fill.closeSubpath()
                ctx.fill(fill, with: .color(Theme.text.opacity(0.07)))
                ctx.stroke(curve, with: .color(Theme.text), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                for (i, band) in eq.bands.enumerated() {
                    let c = CGPoint(x: Self.x(band.hz, size), y: Self.y(band.db, size))
                    let on = i == picked
                    let r: CGFloat = on || hovering == i ? 5 : 4
                    let dot = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                    // A ring of the background round each, as the sliders' knobs have.
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - r - 2, y: c.y - r - 2, width: r * 2 + 4, height: r * 2 + 4)), with: .color(Theme.bg))
                    ctx.fill(dot, with: .color(on ? Theme.text : Theme.textDim))
                }
            }
            .background { if let spectrum { EqualizerSpectrum(playing: playing, read: spectrum) } }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let p) = phase { hovering = nearest(p, size) } else { hovering = nil }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if dragging == nil {
                            guard let i = nearest(v.startLocation, size) else { return }
                            dragging = i
                            pick(i)
                            onEditing(true)
                            // A click on a dot chooses it; it moves once it's dragged.
                            return
                        }
                        guard let i = dragging, hypot(v.translation.width, v.translation.height) > 2 else { return }
                        let to = Self.value(at: v.location, in: size)
                        onDrag(i, to.hz, to.db)
                    }
                    .onEnded { _ in
                        if dragging != nil { onEditing(false) }
                        dragging = nil
                    }
            )
        }
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.bg))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.stroke, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// One of a band's numbers: its name, a slider, and the value to type.
private struct EqualizerRow: View {
    let label: String
    /// 0...1 along the slider.
    let position: Double
    let text: String
    let onEditing: (Bool) -> Void
    let onSlide: (Double) -> Void
    let onType: (String) -> Void
    let onStep: (Bool, Bool) -> Void

    @State private var draft = ""
    @State private var cancelled = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.text)
                .frame(width: 58, alignment: .leading)
            ThinSlider(value: position, onEditing: onEditing, onChange: onSlide)
            // Return or leaving the field applies what was typed; Esc puts the value back.
            TextField("", text: $draft)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .focused($focused)
                .onSubmit { focused = false }
                .onExitCommand {
                    cancelled = true
                    focused = false
                }
                .onChange(of: focused) { _, isFocused in
                    if isFocused {
                        cancelled = false
                    } else {
                        if !cancelled, draft != text { onType(draft) }
                        draft = text
                    }
                }
                .onChange(of: text) { _, new in if !focused { draft = new } }
                .onAppear { draft = text }
                .arrowSteps(focused) { up, big in
                    onStep(up, big)
                    cancelled = true
                    DispatchQueue.main.async { draft = text; cancelled = false }
                }
                .font(Theme.mono(11))
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 6)
                .frame(width: 68, height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.field))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.text.opacity(focused ? 0.85 : 0)))
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { focused = true })
        }
        .frame(height: 28)
    }
}
