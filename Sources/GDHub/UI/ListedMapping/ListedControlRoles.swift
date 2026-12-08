import Foundation

/// How Mapping mode treats each control of a described controller's drawing (docs/plans/omega-plan.md, O7; mockup D). Worked out from data and
/// nothing else: the description's `signals` rows of the identity the engine reads (which controls have a signal of their own there, which are
/// copies of another button, which share a signal), its `ownFunctionControls` and the layout. No control is named in this code.
///
/// - **mappable:** the control has its own signal in the identity in use: the full menu.
/// - **stick:** one of the two sticks: the Envision's stick menu (the pointer, W A S D, the arrow keys).
/// - **note:** a short note instead of a menu, because GDHub cannot map the control on its own: a button that copies another one (its words and
///   how to give it a key of its own), a button that sends the very same signal as another control, or one GDHub cannot see at all.
struct ListedControlRoles: Equatable {
    enum Role: Equatable {
        case mappable
        case stick
        case note(Note)
    }

    struct Note: Equatable {
        enum Kind: Equatable { case copies, sameSignal(as: String), unseen }
        var kind: Kind
        /// The lines, as the menu and the tooltip say them: the first is the tooltip.
        var lines: [String]
        var tooltip: String { lines.first ?? "" }
    }

    private let roles: [String: Role]
    /// For a control that sends a key of its own until mapped: that key's name ("g1" -> "1"), from the description's signal rows.
    let ownFunctionKeys: [String: String]

    init(description: DeviceDescription, layout: ControlLayout) {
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
        ownFunctionKeys = keys.filter { ownFunction.contains($0.key) }

        func label(_ id: String) -> String { layout.control(id: id)?.label ?? id }
        let position = read.flatMap { r in description.listen?.roleWords?[r.role] } ?? "this position"
        let app = description.vendorApp ?? "the controller's own app"
        let ownLabels = ownFunction.sorted().map(label)
        let asFor = ownLabels.isEmpty ? "" : " (as for \(ownLabels.count > 1 ? "\(ownLabels[0])–\(ownLabels[ownLabels.count - 1])" : ownLabels[0]))"

        var out: [String: Role] = [:]
        for c in layout.controls {
            if ControlMapping.stickIDs.contains(c.id) { out[c.id] = .stick; continue }
            if own.contains(c.id) { out[c.id] = .mappable; continue }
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

    /// A control of the layout; a control that is not on it has no menu.
    func role(of id: String) -> Role? { roles[id] }

    /// The controls that open a menu (everything but the notes).
    var mappableIDs: [String] { roles.filter { $0.value == .mappable || $0.value == .stick }.map(\.key).sorted() }
}
