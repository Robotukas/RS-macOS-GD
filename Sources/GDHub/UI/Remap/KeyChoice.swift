import Foundation

// The key window's logic ("Choose on the keyboard…", mockup docs/mockups/keyboard-mouse.html v2-v8): which modifiers are lit, which key is
// chosen, what a typed key means, and the on-screen British ISO Mac keyboard as a table. Pure: the window (`KeyWindow.swift`) only draws it.

/// What has been chosen in the key window: the lit modifiers and at most one key.
struct KeyChoice: Equatable {
    var modifiers: KeyModifiers = []
    /// The key's HID usage on the keyboard page, or nil while no key is chosen.
    var usage: UInt16?

    init() {}

    /// The window opens on the control's current key, if it has one.
    init(chord: KeyChord?) {
        guard let chord, !chord.isMedia else { return }
        modifiers = chord.modifiers
        usage = chord.isModifierOnly ? nil : chord.usage
    }

    /// Something is chosen: Clear and Use show.
    var hasAny: Bool { usage != nil || !modifiers.isEmpty }

    /// What Use sets: the key with the lit modifiers, or the lit modifiers alone; nil while nothing is chosen.
    var chord: KeyChord? {
        if let usage { return KeyChord.key(usage, modifiers) }
        return modifiers.isEmpty ? nil : KeyChord.modifiersOnly(modifiers)
    }

    /// The big line: the chord as symbols ("⇧ W", "⌃ ⇧"); nil while nothing is chosen.
    var display: String? {
        guard let chord else { return nil }
        return chord.name
    }

    /// Under the modifiers when no key is chosen yet.
    var waitText: String? {
        guard usage == nil, !modifiers.isEmpty else { return nil }
        return "+ a key, or Use for \(modifiers.symbolText) alone"
    }

    /// A click on ⇧ ⌃ ⌥ ⌘ (either side): it lights, or goes dark.
    mutating func toggle(_ modifier: KeyModifiers) {
        if modifiers.contains(modifier) { modifiers.remove(modifier) } else { modifiers.insert(modifier) }
    }

    /// A click on a key.
    mutating func choose(usage: UInt16) { self.usage = usage }

    mutating func clear() {
        modifiers = []
        usage = nil
    }

    /// A modifier key went down on the real keyboard: it lights, as if it had been clicked (it never goes dark by itself).
    mutating func modifiersPressed(_ held: KeyModifiers) { modifiers.formUnion(held) }

    /// A key typed on the real keyboard (macOS let it through). The modifiers held with it light; with none held, the lit ones stay.
    /// Returns a short note when the key is not one this window offers (the numeric keypad, Caps Lock …), else nil.
    @discardableResult
    mutating func typed(virtualKeyCode: UInt16, held: KeyModifiers) -> String? {
        guard let u = KeyUsages.usage(forVirtualKeyCode: virtualKeyCode), KeyboardLayout.sendableUsages.contains(u) else {
            return Self.notOffered
        }
        if !held.isEmpty { modifiers = held }
        usage = u
        return nil
    }

    static let notOffered = "That key is not one GDHub can send."
    /// fn is drawn like the Mac's own keyboard but is not sent.
    static let fnNote = "fn is not sent: on the Mac it only changes what the other keys do."
    static let capsNote = "Caps Lock is not sent."
}

/// Macintosh virtual key code -> HID usage, the reverse of `KeyCodes.virtualKeyCode(usage:)` for the keys `KeyTable` knows. Where two
/// usages share a code (the # key and the backslash), the lower usage wins.
enum KeyUsages {
    static func usage(forVirtualKeyCode code: UInt16) -> UInt16? { table[code] }

    private static let table: [UInt16: UInt16] = {
        var t: [UInt16: UInt16] = [:]
        for usage in KeyTable.keyboardNames.keys.sorted() {
            guard let code = KeyCodes.virtualKeyCode(usage: usage), t[code] == nil else { continue }
            t[code] = usage
        }
        return t
    }()
}

/// One key of the on-screen keyboard. Positions are in "quarter keys" across (a letter key is 4 wide; the board is 60 wide) and rows down
/// (a row is 1 high; the arrow keys are half a row).
struct KeyboardKey: Equatable, Identifiable {
    enum Action: Equatable {
        /// A key on the keyboard page.
        case key(UInt16)
        /// ⇧ ⌃ ⌥ ⌘ (left and right the same).
        case modifier(KeyModifiers)
        /// Drawn like the Mac's, not sent.
        case fn
        case capsLock
    }

    var id: String
    /// What the key cap says.
    var cap: String
    var action: Action
    var x: Double
    var y: Double
    var width: Double
    var height: Double = 1
}

enum KeyboardLayout {
    /// The board is this many quarter keys wide.
    static let width = 60.0
    /// The main board's height in rows.
    static let rows = 6.0

    /// The British ISO Mac keyboard as the mockup draws it: Esc and F1-F12; § 1-0 - = ⌫; Tab Q-] and the tall ISO Return; Caps A-' \;
    /// ⇧ ` Z-/ ⇧; fn ⌃ ⌥ ⌘ Space ⌘ ⌥ and the arrow cluster (← and → on the lower half, ↑ above ↓ between them).
    static let main: [KeyboardKey] = {
        var keys: [KeyboardKey] = []
        func usage(_ name: String) -> UInt16 {
            KeyTable.keyboardNames.first { $0.value == name }!.key
        }
        // One row of keys of the same width, from `x`; returns where the next one starts.
        @discardableResult
        func row(_ y: Double, from x: Double, caps: [(cap: String, name: String)], width w: Double = 4) -> Double {
            var x = x
            for c in caps {
                keys.append(KeyboardKey(id: "k\(usage(c.name))", cap: c.cap, action: .key(usage(c.name)), x: x, y: y, width: w))
                x += w
            }
            return x
        }
        func one(_ y: Double, _ x: Double, _ w: Double, _ cap: String, _ action: KeyboardKey.Action, id: String) {
            keys.append(KeyboardKey(id: id, cap: cap, action: action, x: x, y: y, width: w))
        }
        func chars(_ s: String) -> [(cap: String, name: String)] { s.map { (String($0), String($0)) } }
        // Row 0: Esc F1-F12
        one(0, 0, 6, "esc", .key(usage("Esc")), id: "esc")
        row(0, from: 6, caps: (1...12).map { ("F\($0)", "F\($0)") })
        // Row 1: § 1-0 - = ⌫
        var x = row(1, from: 0, caps: [("§", "§")] + chars("1234567890") + [("-", "-"), ("=", "=")])
        one(1, x, 8, "⌫", .key(usage("Delete")), id: "delete")
        // Row 2: Tab Q-] and the tall Return
        one(2, 0, 7, "tab", .key(usage("Tab")), id: "tab")
        x = row(2, from: 7, caps: chars("QWERTYUIOP") + [("[", "["), ("]", "]")])
        keys.append(KeyboardKey(id: "return", cap: "↩", action: .key(usage("Return")), x: x, y: 2, width: width - x, height: 2))
        // Row 3: Caps A-' \
        one(3, 0, 7, "caps", .capsLock, id: "caps")
        row(3, from: 7, caps: chars("ASDFGHJKL") + [(";", ";"), ("'", "'"), ("\\", "\\")])
        // Row 4: ⇧ ` Z-/ ⇧
        one(4, 0, 5, "⇧", .modifier(.shift), id: "shift-left")
        x = row(4, from: 5, caps: [("`", "`")] + chars("ZXCVBNM") + [(",", ","), (".", "."), ("/", "/")])
        one(4, x, width - x, "⇧", .modifier(.shift), id: "shift-right")
        // Row 5: fn ⌃ ⌥ ⌘ Space ⌘ ⌥ and the arrows
        one(5, 0, 4, "fn", .fn, id: "fn")
        one(5, 4, 4, "⌃", .modifier(.control), id: "control-left")
        one(5, 8, 4, "⌥", .modifier(.option), id: "option-left")
        one(5, 12, 5, "⌘", .modifier(.command), id: "command-left")
        one(5, 17, 22, "", .key(usage("Space")), id: "space")
        one(5, 39, 5, "⌘", .modifier(.command), id: "command-right")
        one(5, 44, 4, "⌥", .modifier(.option), id: "option-right")
        keys.append(KeyboardKey(id: "left", cap: "←", action: .key(usage("Left arrow")), x: 48, y: 5.5, width: 4, height: 0.5))
        keys.append(KeyboardKey(id: "up", cap: "↑", action: .key(usage("Up arrow")), x: 52, y: 5, width: 4, height: 0.5))
        keys.append(KeyboardKey(id: "down", cap: "↓", action: .key(usage("Down arrow")), x: 52, y: 5.5, width: 4, height: 0.5))
        keys.append(KeyboardKey(id: "right", cap: "→", action: .key(usage("Right arrow")), x: 56, y: 5.5, width: 4, height: 0.5))
        return keys
    }()

    /// "More keys": F13-F19, Home, End, Page Up, Page Down, ⌦ (forward delete), Insert.
    static let more: [KeyboardKey] = {
        func usage(_ name: String) -> UInt16 { KeyTable.keyboardNames.first { $0.value == name }!.key }
        let caps: [(cap: String, name: String)] = (13...19).map { ("F\($0)", "F\($0)") }
            + [("Home", "Home"), ("End", "End"), ("Page Up", "Page Up"), ("Page Down", "Page Down"), ("⌦", "Forward delete"), ("Insert", "Insert")]
        return caps.map { KeyboardKey(id: "more-\(usage($0.name))", cap: $0.cap, action: .key(usage($0.name)), x: 0, y: 0, width: 4) }
    }()

    /// Every usage the window can send: the keys on the board and in the "more" row.
    static var sendableUsages: Set<UInt16> {
        Set((main + more).compactMap { if case .key(let u) = $0.action { return u } else { return nil } })
    }
}
