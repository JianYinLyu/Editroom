import SwiftUI
import AppKit

struct TonePresetMenu: View {
    @ObservedObject var model: EditorModel
    let track: UUID?
    let applied: () -> Void
    @ObservedObject private var library = ToneLibrary.shared
    @State private var selected: UUID?

    private var custom: [TonePreset] {
        library.presets.filter { $0.value.isMaster == (track == nil) }
    }

    private func matches(_ item: TonePreset, _ value: ToneValue?) -> Bool {
        switch (item.value, value) {
        case (.track(let a), .track(let b)): return a.baseTone == b.baseTone
        case (.master(let a), .master(let b)):
            return a.target == b.target && a.ceiling == b.ceiling && a.effects.baseTone == b.effects.baseTone
        default: return false
        }
    }

    private var title: String {
        let value = model.project.toneValue(for: track)
        if let match = custom.first(where: { $0.id == selected && matches($0, value) }) { return match.name }
        let effects: MasteringSettings
        switch value {
        case .master(let bus): effects = bus.effects
        case .track(let tone): effects = tone
        case nil: return "Custom tone".localized
        }
        return BuiltInTone.allCases.first(where: { $0.effects == effects.baseTone })?.rawValue.localized
            ?? custom.first(where: { matches($0, value) })?.name ?? "Custom tone".localized
    }

    var body: some View {
        HStack(spacing: 6) {
            Text("Tone preset")
            Menu {
                ForEach(BuiltInTone.allCases) { preset in
                    Button(preset.rawValue.localized) {
                        selected = nil
                        applied()
                        model.mutate { $0.applyTone(preset, to: track) }
                    }
                }
                if !custom.isEmpty {
                    Divider()
                    ForEach(custom) { item in
                        Button(item.name) {
                            selected = item.id
                            applied()
                            model.mutate { $0.applyTone(item.value, to: track) }
                        }
                    }
                }
            } label: { Text(verbatim: title).lineLimit(1) }
            .frame(maxWidth: .infinity)
            Button { editName(nil) } label: { Image(systemName: "plus") }
                .help("Save tone preset").accessibilityLabel("Save tone preset")
            Menu {
                Button("Save tone preset") { editName(nil) }
                if !custom.isEmpty {
                    Divider()
                    ForEach(custom) { item in
                        Menu(item.name) {
                            Button("Rename preset") { editName(item) }
                            Button("Replace with current settings") { confirm(item, deleting: false) }
                            Button("Delete preset", role: .destructive) { confirm(item, deleting: true) }
                        }
                    }
                }
            } label: { Image(systemName: "ellipsis") }
            .menuIndicator(.hidden).fixedSize().help("Manage presets").accessibilityLabel("Manage presets")
        }
        .controlSize(.regular)
        if library.unavailable {
            Text("Cannot read the preset library. Your saved data is unchanged.")
                .font(.caption).foregroundStyle(Theme.alert)
        }
    }

    private func editName(_ preset: TonePreset?) {
        guard let value = preset?.value ?? model.project.toneValue(for: track) else { return }
        let field = NSTextField(string: preset?.name ?? "")
        field.frame.size = NSSize(width: 280, height: 24)
        field.placeholderString = "Preset name".localized
        var hint = value.isMaster ? "Includes tone, target loudness and true peak ceiling.".localized
                                  : "Saves tone for use on any audio track.".localized
        while true {
            let alert = EditroomAlert()
            alert.messageText = preset == nil ? "Save tone preset".localized : "Rename preset".localized
            alert.informativeText = hint
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            alert.addButton(withTitle: "Save".localized)
            alert.addButton(withTitle: "Cancel".localized)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            do {
                try library.save(name: field.stringValue, value: value, replacing: preset?.id)
                if preset == nil { selected = library.presets.last?.id }
                return
            } catch ToneLibrary.Issue.invalidName {
                hint = "Enter a name with 1–60 characters.".localized
            } catch ToneLibrary.Issue.duplicate {
                hint = "That preset name is already in use.".localized
            } catch { showError(); return }
        }
    }

    private func confirm(_ item: TonePreset, deleting: Bool) {
        guard let current = model.project.toneValue(for: track) else { return }
        let alert = EditroomAlert()
        let action = deleting ? "Delete preset".localized : "Replace with current settings".localized
        alert.messageText = action + " — " + item.name
        alert.informativeText = "Previously applied settings stay in each project.".localized
        alert.addButton(withTitle: "Cancel".localized)
        alert.addButton(withTitle: action)
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        do {
            if deleting { try library.delete(item.id) }
            else {
                try library.save(name: item.name, value: current, replacing: item.id)
                selected = item.id
            }
        } catch { showError() }
    }

    private func showError() {
        let alert = EditroomAlert()
        alert.messageText = "Cannot update the preset library.".localized
        alert.addButton(withTitle: "OK".localized)
        alert.runModal()
    }
}
