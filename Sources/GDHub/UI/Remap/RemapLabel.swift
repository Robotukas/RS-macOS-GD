import Foundation

/// What a label pill shows: the control's name and, for a remapped control, an arrow and what it sends now (mockup keyboard-mouse v6-v8):
/// a pad pick in words ("A → Y"), a key, mouse, media or stick pick as short symbols ("A → ⇧W", "RT → [mouse]", "Right stick → [pointer] ●●○"),
/// all on one line. A remapped G1 to G5 shows only the symbol (their labels sit too close for more; grey "⊘" for Nothing). The tooltip gives the
/// words ("A sends: ⇧ Shift + W").
struct RemapLabel: Equatable {
    /// How the layout is being shown.
    enum Mode: Equatable {
        case live
        case mapping
        /// Edit layout: always the plain label, so stored label geometry never depends on remaps.
        case editLayout
    }

    enum SuffixStyle: Equatable {
        /// Remapped to a pad button, a key, a mouse button …: orange.
        case remapped
        /// Remapped to Nothing: grey.
        case nothing
    }

    struct Suffix: Equatable {
        /// "→ Y" for a pad pick; "→" in front of a glyph.
        var text: String
        var style: SuffixStyle
        /// The symbol or picture after the arrow, for a key, mouse, media or stick pick.
        var glyph: RemapGlyph?

        init(text: String, style: SuffixStyle, glyph: RemapGlyph? = nil) {
            self.text = text
            self.style = style
            self.glyph = glyph
        }
    }

    /// The control's own label.
    var text: String
    var suffix: Suffix?
    /// A remapped G1 to G5: the label shows only the suffix's glyph (no name, no arrow).
    var symbolOnly = false
    /// The words for the tooltip ("A sends: ⇧ Shift + W"), also what VoiceOver says.
    var tooltip: String
    /// The label is a Button Shifter layer's and the control has no pick there ("As in Base", docs/plans/omega-plan.md, O7e): shown dimmed.
    var asInBase = false

    /// "G1 → Y", or just the label; for accessibility (a symbol pick reads as the tooltip's words).
    var fullText: String {
        guard let suffix else { return text }
        return suffix.glyph == nil ? "\(text) \(suffix.text)" : tooltip
    }

    var isRemapped: Bool { suffix != nil }

    /// The G keys (their labels are too close together for "G1 → …").
    static func isSymbolOnlyKey(_ id: String) -> Bool { ["g1", "g2", "g3", "g4", "g5"].contains(id) }

    /// - Parameters:
    ///   - names: what the pad this controller drives calls its buttons (the Xbox's by default; a PlayStation pad's ✕ ○ □ △ …).
    ///   - ownFunction: for a controller whose G-keys send a key of their own until mapped: control id -> that key's name ("g1" -> "1"). Its
    ///     tooltip says so, and says the key is switched off once the control is mapped.
    init(label: String, id: String, mapping: ControlMapping, mode: Mode, kind: ControlLayout.Kind? = nil,
         names: PadButtonNames = .xbox, ownFunction: [String: String] = [:]) {
        text = label
        suffix = nil
        let isTrigger = kind == .trigger || id == "lt" || id == "rt"
        tooltip = Self.tooltip(label: label, id: id, mapping: mapping, isTrigger: isTrigger, names: names, ownFunction: ownFunction)
        guard mode != .editLayout else { tooltip = label; return }
        guard mapping.isRemapped(id) else { return }
        // The G-keys, and any control that sends a key of its own (a learned one), show only the pick's symbol.
        let symbolKey = Self.isSymbolOnlyKey(id) || ownFunction[id] != nil
        let output = mapping.effectiveOutput(id)
        switch output {
        case .pad(let p):
            if symbolKey {
                // Mockup v7: the pick alone, in orange ("Y" at G1's place).
                suffix = Suffix(text: "→", style: .remapped, glyph: .text(names.short(p)))
                symbolOnly = true
            } else {
                suffix = Suffix(text: "→ \(names.short(p))", style: .remapped)
            }
        case .nothing:
            if symbolKey {
                suffix = Suffix(text: "→", style: .nothing, glyph: .nothing)
                symbolOnly = true
            } else {
                suffix = Suffix(text: "→ Nothing", style: .nothing)
            }
        case .builtIn: break      // the factory function of g2-g4: never stored as a remap
        case .key, .mouse, .wheel, .pointer, .stickKeys, .shifter, .trackpadShifter:
            if let glyph = RemapGlyph(output: output) {
                suffix = Suffix(text: "→", style: .remapped, glyph: glyph)
                symbolOnly = symbolKey
            }
        }
    }

    // MARK: The tooltip

    /// "<Label> sends: <words>": "A sends: ⇧ Shift + W", "Right stick sends: Mouse pointer, medium speed", "RT sends: Left click (when pulled past
    /// half)", "G1 sends: Nothing (default)" for an unchanged control.
    static func tooltip(label: String, id: String, mapping: ControlMapping, isTrigger: Bool,
                        names: PadButtonNames = .xbox, ownFunction: [String: String] = [:]) -> String {
        let isStick = ControlMapping.stickIDs.contains(id)
        let remapped = mapping.isRemapped(id)
        let output = mapping.effectiveOutput(id)
        // A control that sends a key of its own until mapped (an Omega G-key): what it sends, and what mapping it does to that key.
        if let key = ownFunction[id], !remapped {
            return "\(label) sends: the key \(key) (the controller's own setting). Map it to switch \(keyPhrase(key)) off."
        }
        var words: String
        switch output {
        case .pad(let p): words = names.menu(p)
        case .nothing: words = isStick ? label : "Nothing"
        case .builtIn: words = builtInWords(id)
        case .key(let c): words = c.words
        case .mouse(let b): words = b.name
        case .wheel(let w): words = w.name
        case .pointer(let s): words = "Mouse pointer, \(s.word) speed"
        case .stickKeys(let k): words = k.name
        case .shifter(let n):
            // A Button Shifter sends nothing itself: it turns layer n on while it is held (the symbol ⇧n is on the label, these words are the tooltip).
            return "\(label): \(shifterWords(n)). Hold it for layer \(n); it sends nothing by itself."
        case .trackpadShifter:
            // A TrackPad Shifter sends nothing itself: while it is held the touchpad is its own zones (the ListedMappingModel adds how many).
            return "\(label): \(trackpadShifterWords). Hold it and touch the pad's zones; it sends nothing by itself."
        }
        if output.isKeyboardOrMouse, isTrigger { words += " (when pulled past half)" }
        if !remapped { words += " (default)" }
        if let key = ownFunction[id], remapped { words += " · \(keyPhrase(key)) is switched off" }
        return "\(label) sends: \(words)"
    }

    /// "TrackPad Shifter".
    static let trackpadShifterWords = "TrackPad Shifter"

    /// "Button Shifter 3".
    static func shifterWords(_ n: Int) -> String { "Button Shifter \(n)" }

    /// "the digit 1" for a digit, "the key Q" for anything else.
    static func keyPhrase(_ key: String) -> String { key.count == 1 && key.first!.isNumber ? "the digit \(key)" : "the key \(key)" }

    /// The built-in function in words: the volume keys, or the controller's own profile for a paddle or SAX key.
    private static func builtInWords(_ id: String) -> String {
        switch id {
        case "g2": return "Volume down, as built in"
        case "g3": return "Volume up, as built in"
        case "g4": return "Mute, as built in"
        default: return "Controller's profile"
        }
    }
}
