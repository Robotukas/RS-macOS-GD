import Foundation

/// The keys used lately, for the Keyboard submenu (up to five are shown). Kept in UserDefaults as the chords' disk text, newest first.
/// Only keys on the keyboard page count (a media key has its own submenu).
enum RecentKeys {
    static let defaultsKey = "recentKeyChords"
    /// How many are kept; the menu shows at most `shown` of them besides the current key.
    static let kept = 6
    static let shown = 5

    /// `chord` first, the same chord (and any media key) removed from the rest, at most `kept` long.
    static func adding(_ chord: KeyChord, to list: [KeyChord]) -> [KeyChord] {
        guard !chord.isMedia else { return list }
        return Array(([chord] + list.filter { $0 != chord && !$0.isMedia }).prefix(kept))
    }

    /// What the Keyboard submenu lists under the current key: the recent keys but the current one, at most `shown`.
    static func menuList(_ list: [KeyChord], current: KeyChord?) -> [KeyChord] {
        Array(list.filter { $0 != current && !$0.isMedia }.prefix(shown))
    }

    static func load(from defaults: UserDefaults = .standard) -> [KeyChord] {
        let texts = defaults.stringArray(forKey: defaultsKey) ?? []
        return texts.compactMap { KeyChord(string: $0) }.filter { !$0.isMedia }
    }

    static func save(_ list: [KeyChord], to defaults: UserDefaults = .standard) {
        defaults.set(list.map(\.string), forKey: defaultsKey)
    }

    /// Remembers `chord` as the newest recent key.
    static func remember(_ chord: KeyChord, in defaults: UserDefaults = .standard) {
        save(adding(chord, to: load(from: defaults)), to: defaults)
    }
}
