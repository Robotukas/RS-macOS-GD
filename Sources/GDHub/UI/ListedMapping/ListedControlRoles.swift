import Foundation

/// How Mapping mode treats each control of a described controller's drawing (docs/plans/omega-plan.md, O7; mockup D). Worked out from data and
/// nothing else: the description's `signals` rows of the identity the engine reads (which controls have a signal of their own there, which are
/// copies of another button, which share a signal), its `ownFunctionControls` and the layout. No control is named in this code.
///
/// - **mappable:** the control has its own signal in the identity in use: the full menu.
/// - **stick:** one of the two sticks: the Envision's stick menu (the pointer, W A S D, the arrow keys).
/// - **note:** a short note instead of a menu, because GDHub cannot map the control on its own: a button that copies another one (its words and
///   how to give it a key of its own), a button that sends the very same signal as another control, or one GDHub cannot see at all.
/// - **learnable** (docs/plans/omega-plan.md, O7b; mockup D v2): a control the description lists as one that can be given a keyboard key in the
///   controller's own app. With a learned key it is `mappable` with the key as its own function (a G-key's menu, label and tooltip); without one
///   it is a note that also offers "Learn its key…" (`Note.learn` names the group of controls that share the key).
struct ListedControlRoles: Equatable {
    enum Role: Equatable {
        case mappable
        case stick
        case note(Note)
        /// The control that stands for what the touchpad's touch does as a whole (docs/plans/omega-plan.md, O7d): a click on it opens the Touch
        /// menu (a mode and its settings, saved in the profile), not a menu of picks. The description names it (`touchMenuControl`).
        case touch
    }

    struct Note: Equatable {
        enum Kind: Equatable { case copies, sameSignal(as: String), unseen }
        var kind: Kind
        /// The lines, as the menu and the tooltip say them: the first is the tooltip.
        var lines: [String]
        /// The controls that share one key when this control can learn it ("Learn its key…" is offered), else nil.
        var learn: [String]? = nil
        var tooltip: String { lines.first ?? "" }
    }

    private let roles: [String: Role]
    /// For a control that sends a key of its own until mapped: that key's name ("g1" -> "1"), from the description's signal rows.
    let ownFunctionKeys: [String: String]
    /// How a learnable control's group is named in a hint ("Paddle outer left", "Touchpad" for its two halves): control id -> words.
    let learnLabels: [String: String]

    /// - Parameter learned: the keys learned for the description's learnable controls (a control with a key is mappable, as a G-key).
    init(description: DeviceDescription, layout: ControlLayout, learned: LearnedKeys = .empty) {
        let read = description.engineRead
        let rows = read.map { description.signalRows(forRole: $0.role) } ?? [:]
        let own = Set(rows.values.compactMap(\.control))
        var copies = Set<String>()
        var same: [String: String] = [:]                               // control -> the control whose signal it shares
        for row in rows.values {
            for c in row.maybe ?? [] where !own.contains(c) { copies.insert(c) }
            if let owner = row.control { for c in row.same ?? [] where !own.contains(c) { same[c] = owner } }
        }
        let ownFunction = Set(description.ownFunctionControls ?? [])
        var keys: [String: String] = [:]
        for source in GKeySources.derive(from: description) where source.page == 0x07 {
            if let chord = KeyChord(page: UInt8(source.page), usage: UInt16(source.usage)) { keys["g\(source.gKey)"] = chord.keyName }
        }
        var ownKeys = keys.filter { ownFunction.contains($0.key) }
        func label(_ id: String) -> String { layout.control(id: id)?.label ?? id }
        // The learnable controls: a group that has a key sends it as its own function; the words that name a group in a hint.
        var learnedControls = Set<String>()
        var learnLabels: [String: String] = [:]
        for group in description.learnableGroups {
            let words = Self.groupLabel(group.map(label))
            for c in group { learnLabels[c] = words }
            guard let u = learned.usage(ofGroup: group), LearnedKeys.isKeyUsage(u) else { continue }
            for c in group { ownKeys[c] = LearnedKeyNames.name(ofUsage: u); learnedControls.insert(c) }
        }
        ownFunctionKeys = ownKeys
        self.learnLabels = learnLabels
        let position = read.flatMap { r in description.listen?.roleWords?[r.role] } ?? "this position"
        let app = description.vendorApp ?? "the controller's own app"
        let ownLabels = ownFunction.sorted().map(label)
        let asFor = ownLabels.isEmpty ? "" : " (as for \(ownLabels.count > 1 ? "\(ownLabels[0])–\(ownLabels[ownLabels.count - 1])" : ownLabels[0]))"

        var out: [String: Role] = [:]
        for c in layout.controls {
            if c.id == description.touchMenuControl { out[c.id] = .touch; continue }
            if ControlMapping.stickIDs.contains(c.id) { out[c.id] = .stick; continue }
            if own.contains(c.id) || learnedControls.contains(c.id) { out[c.id] = .mappable; continue }
            if let group = description.learnableGroup(of: c.id) {
                let noun = learnLabels[c.id] ?? label(c.id)
                let line: String
                if copies.contains(c.id) {
                    line = "\(noun): copies another button now (the controller's own profile decides which). Give it a key in \(app), then Learn its key."
                } else if let other = same[c.id] {
                    let share = group.count == 2 ? "both halves share it" : (group.count > 2 ? "they all share it" : "")
                    line = "\(noun): in the \(position) its click is the same signal as \(label(other)). With a key from \(app), Learn its key"
                        + (share.isEmpty ? "." : " (\(share)).")
                } else {
                    line = "\(noun): GDHub cannot see it on its own. Give it a key in \(app), then Learn its key."
                }
                let kind: Note.Kind = copies.contains(c.id) ? .copies : (same[c.id].map { .sameSignal(as: $0) } ?? .unseen)
                out[c.id] = .note(Note(kind: kind, lines: [line], learn: group))
                continue
            }
            if copies.contains(c.id) {
                out[c.id] = .note(Note(kind: .copies, lines: [
                    "\(c.label): copies another button (the controller's own profile decides which). Not mapped on its own.",
                    "To use it on its own, give it a key in \(app)\(asFor); a listening row then shows what arrives."]))
            } else if let other = same[c.id] {
                out[c.id] = .note(Note(kind: .sameSignal(as: other), lines: [
                    "\(c.label): in the \(position) its click is the same signal as \(label(other)). Map \(label(other))."]))
            } else {
                out[c.id] = .note(Note(kind: .unseen, lines: ["\(c.label): GDHub cannot see this button."]))
            }
        }
        roles = out
    }

    /// The words that name `id`'s group in a hint: its own label, or what the labels of a group have in common ("Touchpad").
    static func groupLabel(_ labels: [String]) -> String {
        guard let first = labels.first else { return "" }
        guard labels.count > 1 else { return first }
        var common = first.split(separator: " ").map(String.init)
        for l in labels.dropFirst() {
            let words = l.split(separator: " ").map(String.init)
            var n = 0
            while n < common.count, n < words.count, common[n] == words[n] { n += 1 }
            common = Array(common.prefix(n))
        }
        return common.isEmpty ? first : common.joined(separator: " ")
    }

    /// A control of the layout; a control that is not on it has no menu.
    func role(of id: String) -> Role? { roles[id] }

    /// The controls that open a menu (everything but the notes).
    var mappableIDs: [String] { roles.filter { $0.value == .mappable || $0.value == .stick }.map(\.key).sorted() }
}
