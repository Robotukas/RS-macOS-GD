import Foundation

/// The words and symbols that name a zone's pick on the zone editor's pad, in the drawing's Live view and on the on-screen strip (docs/plans/omega-plan.md,
/// O7f): a key's own symbol ("⇧ W", "Q"), a media key's name, a pad button's short name for the pad this controller drives, a mouse button's or a wheel
/// step's name, and "⊘" for Nothing. Pure.
enum TrackpadZoneLabels {
    /// The short text of a zone's pick.
    static func text(_ pick: ControlOutput, names: PadButtonNames) -> String {
        switch pick {
        case .pad(let p): return names.short(p)
        case .nothing, .builtIn: return "⊘"
        case .key(let c):
            if c.isMedia { return c.keyName }
            let symbol = c.symbolText
            return symbol.isEmpty ? c.name : symbol
        case .mouse(let b): return b.name
        case .wheel(let w): return w.name
        case .pointer, .stickKeys, .shifter, .trackpadShifter: return "⊘"
        }
    }

    /// The words of a zone's pick for a tooltip or a menu header: "Q", "Left click", "Nothing".
    static func words(_ pick: ControlOutput, names: PadButtonNames) -> String {
        switch pick {
        case .pad(let p): return names.menu(p)
        case .nothing, .builtIn, .pointer, .stickKeys, .shifter, .trackpadShifter: return "Nothing"
        case .key(let c): return c.name
        case .mouse(let b): return b.name
        case .wheel(let w): return w.name
        }
    }

    /// "Zone 3": how a zone is named in the editor, on a menu and in a hint (1-based).
    static func name(zone k: Int) -> String { "Zone \(k + 1)" }

    /// The pseudo control id of zone `k`, as the shared pick menus know it ("zone3").
    static func controlID(zone k: Int) -> String { "zone\(k + 1)" }

    /// The zone number (0-based) of a pseudo control id, or nil.
    static func zone(ofControlID id: String) -> Int? {
        guard id.hasPrefix("zone"), let n = Int(id.dropFirst(4)), n >= 1 else { return nil }
        return n - 1
    }
}
