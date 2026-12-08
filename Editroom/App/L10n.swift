import Foundation

extension String {
    /// Looks up this English string in `Localizable.xcstrings`, falling back to itself.
    var localized: String {
        Bundle.main.localizedString(forKey: self, value: self, table: nil)
    }
}
