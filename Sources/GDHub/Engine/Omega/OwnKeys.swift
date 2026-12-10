import Foundation

/// The key each control of a controller sends by itself, as the engine can type it (docs/plans/omega-plan.md, O7e): a G-key's digit (the keyboard-page
/// source of its row in the description's `signals`) and the key learned for a learnable control (page 7). Where a Button Shifter layer leaves a
/// control that has a pick in some layer "as the controller sends it", the controller's own function of it is switched off (`KeyMute`) and the engine
/// types this key instead (`OutputRouter`), so G1 still types 1 in Base while it is something else under a shifter.
///
/// **O7m (the engine holds the receiver's keyboard interface exclusively):** the receiver's own keys no longer reach anything but the engine, so the
/// router types the own key of **every** control that is left "as sent" (not only where a layer leaves a bound one), and the factory Consumer keys of
/// G2 and G4 (volume down and up, `media`) when that is how the press arrived. Pure; engine-safe.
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

    /// G-key control id -> its factory Consumer key as a media key (G2 volume down, G4 volume up on the Omega), for the sources of any page that
    /// is the consumer page and that `KeyChord` knows as a media key.
    static func media(sources: [GKeySource]) -> [String: KeyChord] {
        var out: [String: KeyChord] = [:]
        for s in sources where s.page == Int(KeyChord.consumerPage) {
            if let chord = KeyChord(page: KeyChord.consumerPage, usage: UInt16(truncatingIfNeeded: s.usage)) { out["g\(s.gKey)"] = chord }
        }
        return out
    }
}

/// O7m: while the engine holds the receiver's keyboard interface exclusively, a keyboard-page usage that no learned control and no G-key owns (a key the
/// owner just gave a button in SCUF's app, before Learn; a modifier) would be lost, since the receiver no longer delivers it to anyone else. This sends
/// it as itself through the poster (the driver's keyboard, as every pick), held while the usage is held, so nothing goes dead before Learn.
///
/// It is told, by the pad and on its queue, the unowned usages that are down in the pad's effective key state (after the O7l debounce, and only while this
/// controller drives), and the poster's gates apply as to any press (permission or driver route, GDHub in front, a Developer run, the editing grace).
/// Pure of IOKit.
final class UnownedKeyForwarder {
    private let poster: OutputPosting
    private var down: Set<Int> = []

    init(poster: OutputPosting) { self.poster = poster }

    /// The poster's name for a usage's press.
    static func source(of usage: Int) -> String { "unowned.\(usage)" }

    /// The chord that types `usage` as itself: a key GDHub knows, or a modifier on its own (the left and right ones are not told apart). nil for a
    /// usage with no name (an error code, a key GDHub has no table for).
    static func chord(forUsage usage: Int) -> KeyChord? {
        let modifiers: [Int: KeyModifiers] = [0xE0: .control, 0xE1: .shift, 0xE2: .option, 0xE3: .command,
                                              0xE4: .control, 0xE5: .shift, 0xE6: .option, 0xE7: .command]
        if let m = modifiers[usage] { return KeyChord.modifiersOnly(m) }
        guard usage >= 4, usage <= 0xDF else { return nil }
        return KeyChord.key(UInt16(usage))
    }

    /// The unowned usages down now: new ones are pressed, ones that went are let go.
    func set(_ usages: Set<Int>) {
        guard usages != down else { return }
        for u in down.subtracting(usages).sorted() {
            guard let chord = Self.chord(forUsage: u) else { continue }
            poster.press(source: Self.source(of: u), output: .key(chord), down: false)
        }
        for u in usages.subtracting(down).sorted() {
            guard let chord = Self.chord(forUsage: u) else { continue }
            poster.press(source: Self.source(of: u), output: .key(chord), down: true)
        }
        down = usages
    }

    /// Lets go of everything it holds (the controller went away, stopped driving, slept; the interface is shared again).
    func reset() { set([]) }

    var held: Set<Int> { down }
}
