import Foundation

// What a control can send besides the game pad (docs/plans/app-profiles-plan.md, "K: keyboard and mouse on controls"): a key
// with modifiers, a mouse button, a wheel step, and for the two sticks the mouse pointer or W A S D / arrow keys. The values are
// pure data (no CoreGraphics, no AppKit): the mapping stores them as text (`ControlOutput.string`) and the engine's poster turns
// them into events.

/// ⇧ ⌃ ⌥ ⌘. The left and right keys are not told apart.
struct KeyModifiers: OptionSet, Hashable, Sendable {
    let rawValue: UInt8
    static let shift = KeyModifiers(rawValue: 1)
    static let control = KeyModifiers(rawValue: 2)
    static let option = KeyModifiers(rawValue: 4)
    static let command = KeyModifiers(rawValue: 8)

    /// The disk names, in the order a chord writes them.
    static let names: [(KeyModifiers, String)] = [(.shift, "shift"), (.control, "control"), (.option, "option"), (.command, "command")]
    /// The symbols, in the order macOS shows them (⌃ ⌥ ⇧ ⌘).
    private static let symbols: [(KeyModifiers, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]

    /// "⌃ ⌥ ⇧ ⌘" for the ones in the set, in that order; empty for none.
    var symbolText: String {
        Self.symbols.filter { contains($0.0) }.map(\.1).joined(separator: " ")
    }
}

/// One key (a HID usage on the keyboard page 7, or on the consumer page 12 for the media keys) with the modifiers held while it is
/// sent. A chord may be a modifier alone: usage 0 with at least one modifier (⇧ on its own). On disk: `7:<usage>` or `12:<usage>`,
/// then `+shift`, `+control`, `+option`, `+command` in that order (`7:26+shift+command`, `12:233`, `7:0+shift`).
struct KeyChord: Hashable, Sendable {
    static let keyboardPage: UInt8 = 7
    static let consumerPage: UInt8 = 12

    let page: UInt8
    /// The HID usage on `page`; 0 means "no key, the modifiers alone" (page 7 only).
    let usage: UInt16
    let modifiers: KeyModifiers

    /// Nil for a key this build does not know, for a modifier on a media key, and for no key with no modifier.
    init?(page: UInt8, usage: UInt16, modifiers: KeyModifiers = []) {
        switch page {
        case Self.keyboardPage:
            if usage == 0 { guard !modifiers.isEmpty else { return nil } }
            else { guard KeyTable.keyboardNames[usage] != nil else { return nil } }
        case Self.consumerPage:
            guard KeyTable.mediaNames[usage] != nil, modifiers.isEmpty else { return nil }
        default:
            return nil
        }
        self.page = page
        self.usage = usage
        self.modifiers = modifiers
    }

    /// A key on the keyboard page (a letter, a number, F5 …) with modifiers.
    static func key(_ usage: UInt16, _ modifiers: KeyModifiers = []) -> KeyChord? {
        KeyChord(page: keyboardPage, usage: usage, modifiers: modifiers)
    }

    /// The modifiers alone.
    static func modifiersOnly(_ modifiers: KeyModifiers) -> KeyChord? {
        KeyChord(page: keyboardPage, usage: 0, modifiers: modifiers)
    }

    var isModifierOnly: Bool { usage == 0 }
    var isMedia: Bool { page == Self.consumerPage }

    /// `7:26+shift+command`.
    var string: String {
        var s = "\(page):\(usage)"
        for (flag, name) in KeyModifiers.names where modifiers.contains(flag) { s += "+" + name }
        return s
    }

    /// Reads `string` back. Nil for anything else: an unknown page, usage or modifier name, a repeated modifier, extra parts.
    init?(string: String) {
        let parts = string.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard let head = parts.first else { return nil }
        let ids = head.split(separator: ":", omittingEmptySubsequences: false)
        guard ids.count == 2, let page = UInt8(ids[0]), let usage = UInt16(ids[1]) else { return nil }
        var modifiers: KeyModifiers = []
        for name in parts.dropFirst() {
            guard let flag = KeyModifiers.names.first(where: { $0.1 == name })?.0, !modifiers.contains(flag) else { return nil }
            modifiers.insert(flag)
        }
        self.init(page: page, usage: usage, modifiers: modifiers)
        // One spelling only: `string` writes the modifiers in the fixed order, so a reordered text is not a stored form.
        guard self.string == string else { return nil }
    }

    /// The key's name alone, in plain words: "W", "Tab", "Space", "Volume up". Empty for a modifier alone.
    /// A static table for a British ISO Mac keyboard; showing the name from the current layout (`UCKeyTranslate`) is the screen's job.
    var keyName: String {
        if page == Self.consumerPage { return KeyTable.mediaNames[usage] ?? "" }
        return KeyTable.keyboardNames[usage] ?? ""
    }

    /// The label a screen shows: the modifiers as symbols, then the key ("⇧ W", "⌘ Tab", "Space", "⇧", "Volume up").
    var name: String {
        [modifiers.symbolText, keyName].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// The keys a control may send, as the mockup's on-screen keyboard offers them (a British ISO Mac keyboard, F13-F19, Home, End,
/// Page Up/Down, forward delete, Insert), and the media keys.
enum KeyTable {
    /// Page 7 usage -> the key's name in words.
    static let keyboardNames: [UInt16: String] = {
        var t: [UInt16: String] = [:]
        for (i, c) in "ABCDEFGHIJKLMNOPQRSTUVWXYZ".enumerated() { t[UInt16(4 + i)] = String(c) }
        for (i, c) in "1234567890".enumerated() { t[UInt16(30 + i)] = String(c) }
        let others: [(UInt16, String)] = [
            (40, "Return"), (41, "Esc"), (42, "Delete"), (43, "Tab"), (44, "Space"),
            (45, "-"), (46, "="), (47, "["), (48, "]"), (49, "\\"), (50, "#"), (51, ";"), (52, "'"),
            (53, "§"), (54, ","), (55, "."), (56, "/"),
            (73, "Insert"), (74, "Home"), (75, "Page Up"), (76, "Forward delete"), (77, "End"), (78, "Page Down"),
            (79, "Right arrow"), (80, "Left arrow"), (81, "Down arrow"), (82, "Up arrow"),
            (100, "`"),
        ]
        for (u, n) in others { t[u] = n }
        for i in 0..<12 { t[UInt16(58 + i)] = "F\(i + 1)" }
        for i in 0..<7 { t[UInt16(104 + i)] = "F\(13 + i)" }
        return t
    }()

    /// Page 12 usage -> the media key's name. Volume up 0xE9, Volume down 0xEA, Mute 0xE2, Play/Pause 0xCD, Next 0xB5, Previous 0xB6.
    static let mediaNames: [UInt16: String] = [
        0xE9: "Volume up", 0xEA: "Volume down", 0xE2: "Mute", 0xCD: "Play/Pause", 0xB5: "Next track", 0xB6: "Previous track",
    ]

    /// Every key a chord can hold, keyboard page first, in usage order.
    static var allKeys: [KeyChord] {
        keyboardNames.keys.sorted().compactMap { KeyChord.key($0) }
            + mediaNames.keys.sorted().compactMap { KeyChord(page: KeyChord.consumerPage, usage: $0) }
    }
}

/// A mouse button. Back and forward are the side buttons (buttons 4 and 5 of a mouse).
enum MouseButton: String, CaseIterable, Hashable, Sendable {
    case left, right, middle, back, forward

    var name: String {
        switch self {
        case .left: return "Left click"
        case .right: return "Right click"
        case .middle: return "Middle click"
        case .back: return "Back"
        case .forward: return "Forward"
        }
    }

    /// The button number a mouse event carries (left 0, right 1, middle 2, back 3, forward 4).
    var number: Int {
        switch self {
        case .left: return 0
        case .right: return 1
        case .middle: return 2
        case .back: return 3
        case .forward: return 4
        }
    }
}

/// One notch of the wheel: up or down.
enum WheelStep: String, CaseIterable, Hashable, Sendable {
    case up, down

    var name: String { self == .up ? "Wheel up" : "Wheel down" }
}

/// How fast a stick moves the pointer at full deflection, in pixels a second (output-layer-plan 3.5, "speeds slow/medium/fast").
enum PointerSpeed: String, CaseIterable, Hashable, Sendable {
    case slow, medium, fast

    var pixelsPerSecond: Double {
        switch self {
        case .slow: return 900
        case .medium: return 1800
        case .fast: return 3000
        }
    }

    var name: String {
        switch self {
        case .slow: return "Mouse pointer (slow)"
        case .medium: return "Mouse pointer (medium)"
        case .fast: return "Mouse pointer (fast)"
        }
    }
}

/// The four keys a stick presses: W A S D or the arrows.
enum StickKeySet: String, CaseIterable, Hashable, Sendable {
    case wasd, arrows

    var name: String { self == .wasd ? "W A S D keys" : "Arrow keys" }

    /// The keyboard-page usages for up, left, down, right.
    var usages: (up: UInt16, left: UInt16, down: UInt16, right: UInt16) {
        switch self {
        case .wasd: return (up: 26, left: 4, down: 22, right: 7)
        case .arrows: return (up: 82, left: 80, down: 81, right: 79)
        }
    }
}
