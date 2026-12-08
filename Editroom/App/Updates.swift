import AppKit

@MainActor
enum Updates {
    static func openReleases() {
        NSWorkspace.shared.open(URL(string: "https://github.com/JianYinLyu/Editroom/releases")!)
    }
}
