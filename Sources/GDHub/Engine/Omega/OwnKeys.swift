import Foundation

/// The key each control of a controller sends by itself, as the engine can type it (docs/plans/omega-plan.md, O7e): a G-key's digit (the keyboard-page
/// source of its row in the description's `signals`) and the key learned for a learnable control (page 7). Where a Button Shifter layer leaves a
/// control that has a pick in some layer "as the controller sends it", the controller's own function of it is switched off (`KeyMute`) and the engine
/// types this key instead (`OutputRouter`), so G1 still types 1 in Base while it is something else under a shifter. Pure; engine-safe.
enum OwnKeys {
    /// control id -> the key. A usage that is no key GDHub can type (a modifier, a code with no name) is left out.
    static func make(sources: [GKeySource], learned: [(control: String, usage: Int)]) -> [String: KeyChord] {
        var out: [String: KeyChord] = [:]
        for s in sources where s.page == Int(KeyChord.keyboardPage) {
            if let chord = KeyChord.key(UInt16(truncatingIfNeeded: s.usage)) { out["g\(s.gKey)"] = chord }
        }
        for l in learned where LearnedKeys.isKeyUsage(l.usage) {
            if let chord = KeyChord.key(UInt16(truncatingIfNeeded: l.usage)) { out[l.control] = chord }
        }
        return out
    }
}
