import Foundation
import Combine

/// Built-ins change tone only. A saved master preset also carries the project's output settings.
enum BuiltInTone: String, CaseIterable, Identifiable {
    case neutral = "Neutral"
    case pop = "AI Pop"
    case cinematic = "Cinematic"
    case acoustic = "Acoustic"

    var id: String { rawValue }
    var effects: MasteringSettings {
        switch self {
        case .neutral: return MasteringSettings()
        case .pop: return MasteringSettings(bass: 1.5, warmth: 0.5, width: 118, density: 3.5, harshness: 72)
        case .cinematic: return MasteringSettings(bass: 6.5, warmth: 2.5, clarity: -2.5, width: 155, density: 1.5, harshness: 20)
        case .acoustic: return MasteringSettings(bass: -1, warmth: 4.5, clarity: 2, density: 0.5, harshness: 10)
        }
    }
}

enum ToneValue: Codable, Equatable {
    case track(MasteringSettings)
    case master(MasterBus)

    var isMaster: Bool {
        if case .master = self { return true }
        return false
    }
    var valid: Bool {
        switch self {
        case .track(let effects): return effects.valid
        case .master(let bus):
            return bus.effects.valid && (-30...0).contains(bus.ceiling)
                && (bus.target.map { (-70...0).contains($0) } ?? true)
        }
    }
}

extension Project {
    func toneValue(for track: UUID?) -> ToneValue? {
        guard let track else { return .master(mastering ?? MasterBus()) }
        guard let channel = audioTracks.first(where: { $0.id == track }) else { return nil }
        return .track(channel.processing ?? MasteringSettings())
    }

    mutating func applyTone(_ value: ToneValue, to track: UUID?) {
        guard value.valid else { return }
        switch (value, track) {
        case (.track(let effects), .some(let id)):
            guard let i = audioTracks.firstIndex(where: { $0.id == id }), !audioTracks[i].locked else { return }
            audioTracks[i].processing = effects == MasteringSettings() ? nil : effects
        case (.master(let bus), nil):
            mastering = bus == MasterBus() ? nil : bus
            autoTone = nil
        default: return
        }
    }

    mutating func applyTone(_ preset: BuiltInTone, to track: UUID?) {
        if let track {
            applyTone(.track(preset.effects), to: track)
        } else {
            var bus = mastering ?? MasterBus()
            bus.effects = preset.effects
            applyTone(.master(bus), to: nil)
        }
    }
}

struct TonePreset: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    var value: ToneValue
}

@MainActor
final class ToneLibrary: ObservableObject {
    static let shared = ToneLibrary(defaults: .standard)
    private let defaults: UserDefaults
    private static let key = "TheOne.tonePresets"
    private struct Archive: Codable {
        let version: Int
        let presets: [TonePreset]
    }
    @Published private(set) var presets: [TonePreset] = []
    private(set) var unavailable = false

    enum Issue: Error { case invalidName, duplicate, unavailable, invalidValue }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        guard defaults.object(forKey: Self.key) != nil else { return }
        guard let data = defaults.data(forKey: Self.key),
              let archive = try? JSONDecoder().decode(Archive.self, from: data),
              archive.version == 1, Set(archive.presets.map(\.id)).count == archive.presets.count,
              archive.presets.allSatisfy({ $0.value.valid }) else {
            unavailable = true
            return
        }
        presets = archive.presets
    }

    private func write(_ next: [TonePreset]) throws {
        guard !unavailable else { throw Issue.unavailable }
        let data = try JSONEncoder().encode(Archive(version: 1, presets: next))
        defaults.set(data, forKey: Self.key)
        presets = next
    }

    func save(name input: String, value: ToneValue, replacing id: UUID? = nil) throws {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 60, !name.contains(where: { $0.isNewline }) else { throw Issue.invalidName }
        guard value.valid else { throw Issue.invalidValue }
        func same(_ other: String) -> Bool { name.localizedCaseInsensitiveCompare(other) == .orderedSame }
        guard !BuiltInTone.allCases.contains(where: { same($0.rawValue) || same($0.rawValue.localized) }),
              !presets.contains(where: { $0.id != id && $0.value.isMaster == value.isMaster && same($0.name) })
        else { throw Issue.duplicate }
        var next = presets
        if let id {
            guard let i = next.firstIndex(where: { $0.id == id }), next[i].value.isMaster == value.isMaster
            else { throw Issue.invalidValue }
            next[i] = TonePreset(id: id, name: name, value: value)
        } else {
            next.append(TonePreset(id: UUID(), name: name, value: value))
        }
        try write(next)
    }

    func delete(_ id: UUID) throws {
        try write(presets.filter { $0.id != id })
    }
}
