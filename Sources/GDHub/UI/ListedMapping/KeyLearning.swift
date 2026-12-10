import Foundation

/// "Learn its key…" (docs/plans/omega-plan.md, O7b; mockup D v2): what the engine's mirror says while the app waits for the key a learnable control
/// sends, and the words the hint line says of the result. Pure: the model feeds it the entries and acts on what it answers.
///
/// What counts (the next entry that does, in order; a stick, a trigger's movement and every release are skipped):
/// - a key no control owns (`EngineInputEntry.usage`, down): a normal key is the one learned; a modifier is refused ("It sent ⇧ (a modifier)...").
/// - a control's press: a learned control's is that control's key (so a key that belongs to another learnable control moves to this one); a G-key's
///   is refused unless it is the control being learned (O7n: a G-key's key, its own setting's digit or a learned one, is never taken over, and a G-key
///   being learned never takes another control's); any other pad button or trigger is "no key: it still copies a button".
struct KeyLearning: Equatable {
    /// The control whose key is being learned.
    let control: String
    let description: DeviceDescription
    /// The label of a control (the drawing's).
    let label: (String) -> String
    /// How the controller's own app is called in words ("SCUF's app").
    var app: String { description.vendorApp ?? "the controller's own app" }

    enum Step: Equatable {
        /// Nothing to do with Learn: keep waiting.
        case keepWaiting
        /// This usage is the key of the control's group.
        case learned(usage: Int)
        /// Stop with these words.
        case refused(String)
    }

    static func == (a: KeyLearning, b: KeyLearning) -> Bool { a.control == b.control && a.description == b.description }

    /// The step the entries take (the first that is not "keep waiting").
    func step(_ entries: [EngineInputEntry], learned: LearnedKeys) -> Step {
        for e in entries {
            let s = step(e, learned: learned)
            if s != .keepWaiting { return s }
        }
        return .keepWaiting
    }

    func step(_ e: EngineInputEntry, learned: LearnedKeys) -> Step {
        guard e.down == true, e.finger == nil, !e.isZone else { return .keepWaiting }   // releases, sticks, the movement of a trigger, a finger on the touchpad, a TrackPad Shifter's zone
        if let usage = e.usage {
            if LearnedKeys.isModifierUsage(usage) {
                return .refused("It sent \(LearnedKeyNames.name(ofUsage: usage)) (a modifier). Choose a normal key in \(app).")
            }
            guard LearnedKeys.isKeyUsage(usage) else { return .keepWaiting }
            if let why = clash(usage: usage, learned: learned) { return .refused(why) }
            return .learned(usage: usage)
        }
        // A control's press: a control that has a key (a learned one, or a G-key's own).
        if let group = description.learnableGroup(of: e.control), let u = learned.usage(of: e.control), LearnedKeys.isKeyUsage(u) {
            if group == description.learnableGroup(of: control) { return .learned(usage: u) }   // its own key again
            if involvesGKey(e.control) { return .refused(keyOf(e.control, usage: u)) }          // a G-key's key is never taken over (O7n)
            if involvesGKey(control) { return .refused(keyOf(e.control, usage: u)) }
            return .learned(usage: u)                                     // another control that has a key already: its key moves here
        }
        if (description.ownFunctionControls ?? []).contains(e.control) {
            return .refused("It sent \(label(e.control))'s key. Choose another key for it in \(app).")
        }
        return .refused("It sent no key: it still copies a button. Give it a key in \(app) first.")
    }

    // MARK: Clashes (O7n)

    /// The control being learned, or the one that was pressed, is a G-key the description lets Learn.
    private func involvesGKey(_ id: String) -> Bool { description.learnableGKey(of: id) != nil }

    /// "F13 is Paddle outer left's key already. Choose another key for it in SCUF's app."
    private func keyOf(_ owner: String, usage: Int) -> String {
        "\(LearnedKeyNames.name(ofUsage: usage)) is \(label(owner))'s key already. Choose another key for it in \(app)."
    }

    /// Why a key that arrived as a key no control owns cannot be this control's, or nil. Normally such a key has no owner (an owned key arrives as its
    /// control's press, above); this is the same rule for a key that is a G-key's current one or another control's learned one all the same, so Learn
    /// never gives one key to two controls where a G-key is one of them:
    /// - the key is another G-key's current key: its learned key, or the description's default (the digits 1...5 while that G-key has none);
    /// - the key is learned for another control and this control or that one is a G-key.
    func clash(usage: Int, learned: LearnedKeys) -> String? {
        let mine = description.learnableGKey(of: control)
        for s in GKeySources.derive(from: description, learned: learned) where s.page == KeyListDecoder.keyboardPage && s.usage == usage && s.gKey != mine {
            let other = "g\(s.gKey)"
            return learned.usage(of: other) == usage ? keyOf(other, usage: usage) : "It sent \(label(other))'s key. Choose another key for it in \(app)."
        }
        if let owner = description.learnableGroups.first(where: { learned.usage(ofGroup: $0) == usage }), owner != description.learnableGroup(of: control),
           involvesGKey(control) || owner.contains(where: involvesGKey) {
            return keyOf(owner[0], usage: usage)
        }
        return nil
    }

    // MARK: The words

    static let timeoutText = "Nothing arrived in 10 s."

    static func waitingText(_ name: String) -> String { "Press \(name) once…" }

    /// "Learned: Paddle inner left sends the key F13."
    static func learnedText(_ name: String, usage: Int) -> String {
        "Learned: \(name) sends the key \(LearnedKeyNames.name(ofUsage: usage))."
    }

    /// "F13 was Paddle outer left's; now Paddle inner left's"
    static func movedText(usage: Int, from old: String, to name: String) -> String {
        "\(LearnedKeyNames.name(ofUsage: usage)) was \(old)'s; now \(name)'s"
    }

    // MARK: Learn all (guided) and Re-learn a control… (O7i-2)

    /// "Learn 2 of 6 · Paddle inner left — press it once…"
    static func walkWaitingText(index: Int, count: Int, name: String) -> String {
        "Learn \(index + 1) of \(count) · \(name) — press it once…"
    }

    /// What the description calls the controls that can learn a key ("a paddle or side button").
    private static func learnableWords(_ d: DeviceDescription) -> String { d.learnableWords ?? "a control that has a key to learn" }

    /// The hint while Re-learn is on and nothing waits: "Click a paddle or side button to learn its key again".
    static func relearnText(_ d: DeviceDescription) -> String { "Click \(learnableWords(d)) to learn its key again" }

    /// A click in Re-learn on a control that has no key to learn.
    static func nothingToLearnText(_ name: String, description d: DeviceDescription) -> String {
        "\(name) has no key to learn. Click \(learnableWords(d))."
    }

    /// The end of Learn all: "Learn all done: 3 learned, 1 skipped, 2 kept."
    static func walkSummaryText(learned: Int, skipped: Int, kept: Int) -> String {
        "Learn all done: \(learned) learned, \(skipped) skipped, \(kept) kept."
    }
}
