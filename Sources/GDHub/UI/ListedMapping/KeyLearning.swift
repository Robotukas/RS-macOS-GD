import Foundation

/// "Learn its key…" (docs/plans/omega-plan.md, O7b; mockup D v2): what the engine's mirror says while the app waits for the key a learnable control
/// sends, and the words the hint line says of the result. Pure: the model feeds it the entries and acts on what it answers.
///
/// What counts (the next entry that does, in order; a stick, a trigger's movement and every release are skipped):
/// - a key no control owns (`EngineInputEntry.usage`, down): a normal key is the one learned; a modifier is refused ("It sent ⇧ (a modifier)...").
/// - a control's press: a G-key's is refused (it has its own key already); a learned control's is that control's key (so a key that belongs to
///   another learnable control moves to this one); any other pad button or trigger is "no key: it still copies a button".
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
            return LearnedKeys.isKeyUsage(usage) ? .learned(usage: usage) : .keepWaiting
        }
        if (description.ownFunctionControls ?? []).contains(e.control) {
            return .refused("It sent \(label(e.control))'s key. Choose another key for it in \(app).")
        }
        if description.learnableGroup(of: e.control) != nil, let u = learned.usage(of: e.control), LearnedKeys.isKeyUsage(u) {
            return .learned(usage: u)                                     // a control that has a key already: its key moves here
        }
        return .refused("It sent no key: it still copies a button. Give it a key in \(app) first.")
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
}
