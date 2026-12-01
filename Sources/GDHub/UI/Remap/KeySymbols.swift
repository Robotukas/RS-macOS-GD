import Foundation

// How a chord is written on screen (docs/plans/app-profiles-plan.md, "K", UI; mockup docs/mockups/keyboard-mouse.html v6-v8): short Mac
// key symbols on a label ("⇧W", "⌘⇥"), the words in a tooltip ("⇧ Shift + W"). Pure text, no AppKit.

extension KeyModifiers {
    /// The modifiers in the order macOS writes a shortcut (⌃ ⌥ ⇧ ⌘), each with its symbol and its words.
    static let macOrder: [(modifier: KeyModifiers, symbol: String, words: String)] = [
        (.control, "⌃", "⌃ Control"), (.option, "⌥", "⌥ Option"), (.shift, "⇧", "⇧ Shift"), (.command, "⌘", "⌘ Command"),
    ]

    /// "⌃⇧" for a label: the symbols with no space between, empty for none.
    var compactSymbols: String { Self.macOrder.filter { contains($0.modifier) }.map(\.symbol).joined() }

    /// "⌃ Control + ⇧ Shift" in the tooltip's words; empty for none.
    var words: String { Self.macOrder.filter { contains($0.modifier) }.map(\.words).joined(separator: " + ") }
}

extension KeyChord {
    /// The key's one-character (or short) symbol on a label: "␣" for Space, "⎋" Esc, "↩" Return, "⌫" Delete, "⇥" Tab, "⌦" forward delete,
    /// arrows as arrows; a letter, a digit, a punctuation mark or "F5" as itself. A modifier alone gives "".
    static let keySymbols: [UInt16: String] = [
        44: "␣", 41: "⎋", 40: "↩", 42: "⌫", 43: "⇥", 76: "⌦", 75: "⇞", 78: "⇟", 74: "↖", 77: "↘", 73: "Ins",
        79: "→", 80: "←", 81: "↓", 82: "↑",
    ]

    /// What a label shows after the arrow: the modifiers as symbols, then the key's symbol ("⇧W", "⌘⇥", "␣", "⇧" for the modifier alone).
    /// A media key has its own picture (`RemapGlyph`); this gives its name.
    var symbolText: String {
        if isMedia { return keyName }
        let key = isModifierOnly ? "" : (Self.keySymbols[usage] ?? keyName)
        return modifiers.compactSymbols + key
    }

    /// The tooltip's words: "⇧ Shift + W", "⌘ Command + Tab", "Space", "⇧ Shift" (a modifier alone), "Volume up".
    var words: String {
        var parts: [String] = []
        if !modifiers.isEmpty { parts.append(modifiers.words) }
        if !isModifierOnly { parts.append(keyName) }
        return parts.joined(separator: " + ")
    }
}
