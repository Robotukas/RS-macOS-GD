import Foundation

/// The click menu of one control on a described controller's page (mockup D, docs/plans/omega-plan.md O7), as the rows of the same native menu the
/// Envision's Mapping mode uses (`RemapMenuItemSpec`): the header, Controller ▸ (named as the pad this controller drives names its buttons),
/// Keyboard ▸, Mouse ▸, Media ▸, Nothing and "As the controller sends it". A control GDHub cannot map on its own gets its note instead (hidden
/// rows, not greyed ones: nothing is offered that does nothing). A stick has the Envision's own stick menu. Pure.
struct ListedRemapMenuModel: Equatable {
    var control: ControlLayout.Control
    var role: ListedControlRoles.Role
    var mapping: ControlMapping
    var names: PadButtonNames
    /// The key an own-function control (a G-key) sends until mapped ("1"); nil for any other control.
    var ownFunctionKey: String?
    var keysAllowed = true
    var recentKeys: [KeyChord] = []
    /// "Learn its key…" can be chosen now (Mapping is on, the engine's mirror is up): the row is offered only then (hidden, not greyed).
    var canLearn = false

    static let resetTitle = "As the controller sends it"
    static let learnTitle = "Learn its key… (press it once)"
    static let learnAgainTitle = "Learn its key again…"
    static let defaultTag = "default"

    /// "As the controller sends it" for a control with a key of its own says which: "(types 1)"; for a control with a pad output of its own, which
    /// ("(touchpad click)").
    static func resetTitle(ownFunctionKey key: String?, default words: String? = nil) -> String {
        if let key { return "\(resetTitle) (types \(key))" }
        if let words { return "\(resetTitle) (\(words))" }
        return resetTitle
    }

    /// The pad's buttons as the Controller ▸ submenu groups them (the mockup's order): face buttons, shoulders, triggers and stick clicks, the
    /// system buttons, the D-pad.
    static let padGroups: [[PadOutput]] = [
        [.a, .b, .x, .y],
        [.lb, .rb, .lt, .rt, .l3, .r3],
        [.view, .menu, .guide] + PadOutput.padSpecific,
        [.dpad_up, .dpad_down, .dpad_left, .dpad_right],
    ]

    /// The control is one the description lists as able to learn a key.
    var learnable = false
    /// The word that names the half of the touchpad this control is ("left"), for a touchpad half; nil for any other control (O7c).
    var touchHalf: String?

    private var isOwnFunction: Bool { ownFunctionKey != nil }
    private var isRemapped: Bool { mapping.isRemapped(control.id) }
    /// What the control sends now: its pick, or (not mapped) its own function / default.
    private var current: ControlOutput? { isRemapped ? mapping.outputs[control.id] : (isOwnFunction ? nil : mapping.defaultOutput(control.id)) }

    func itemSpecs() -> [RemapMenuItemSpec] {
        switch role {
        case .note(let note):
            var out = [RemapMenuItemSpec(kind: .header, title: control.label, isEnabled: false)]
            out += note.lines.map { RemapMenuItemSpec(kind: .footer, title: $0, isEnabled: false) }
            if note.learn != nil, canLearn {
                out.append(RemapMenuItemSpec(kind: .separator))
                out.append(RemapMenuItemSpec(kind: .entry, title: Self.learnTitle, pick: .learnKey))
            }
            return out
        case .stick:
            return RemapMenuModel(controlID: control.id, label: control.label, kind: control.kind, mapping: mapping,
                                  keysAllowed: keysAllowed, recentKeys: recentKeys).itemSpecs()
        case .mappable:
            return mappableSpecs()
        }
    }

    /// The header: "G1 (sends the key 1 now)" for a control with a key of its own (or "(the key 1 is switched off)" once mapped), else "✕ sends".
    var header: String {
        if let half = touchHalf, ownFunctionKey == nil { return "\(control.label) (the click on the \(half) half)" }
        guard let key = ownFunctionKey else { return "\(control.label) sends" }
        return isRemapped ? "\(control.label) (\(RemapLabel.keyPhrase(key)) is switched off)" : "\(control.label) (sends the key \(key) now)"
    }

    private func mappableSpecs() -> [RemapMenuItemSpec] {
        var out = [RemapMenuItemSpec(kind: .header, title: header, isEnabled: false)]
        let currentOutput = current
        let fallback = mapping.defaultOutput(control.id)

        // Controller ▸
        var controller: [RemapMenuItemSpec] = []
        for (i, group) in Self.padGroups.enumerated() {
            if i > 0 { controller.append(RemapMenuItemSpec(kind: .separator)) }
            for p in group where names.offers(p) {
                var tags: [String] = []
                if !isOwnFunction, fallback == .pad(p) { tags.append(Self.defaultTag) }
                controller.append(RemapMenuItemSpec(kind: .entry, title: names.menu(p), tags: tags, isOn: currentOutput == .pad(p), pick: .output(.pad(p))))
            }
        }
        var currentPad: RemapGlyph?
        if case .pad(let p)? = currentOutput { currentPad = .text(names.short(p)) }
        out.append(RemapMenuItemSpec(kind: .submenu, title: "Controller", isOn: currentPad != nil, detail: currentPad, children: controller))

        // Keyboard ▸, Mouse ▸, Media ▸ (the Envision's own rows)
        let picks = RemapPickMenus(current: currentOutput ?? .builtIn, recentKeys: recentKeys)
        out.append(picks.keyboard())
        out.append(picks.mouse())
        out.append(picks.media())

        if control.kind == .trigger { out.append(RemapMenuItemSpec(kind: .footer, title: RemapMenuModel.triggerNote, isEnabled: false)) }
        if !keysAllowed { out.append(RemapMenuItemSpec(kind: .warning, title: RemapMenuModel.permissionWarning, isEnabled: false)) }

        out.append(RemapMenuItemSpec(kind: .separator))
        out.append(RemapMenuItemSpec(kind: .entry, title: "Nothing", isOn: isRemapped && currentOutput == .nothing, pick: .output(.nothing)))
        // A touchpad half sends a pad output of its own until mapped: "As the controller sends it (touchpad click)".
        var defaultWords: String?
        if mapping.ownDefaults[control.id] != nil, case .pad(let p) = fallback { defaultWords = names.menu(p).lowercased() }
        out.append(RemapMenuItemSpec(kind: .reset, title: Self.resetTitle(ownFunctionKey: ownFunctionKey, default: defaultWords), isOn: !isRemapped, pick: .reset))
        // A learnable control with a learned key can be taught another one (the pick belongs to the control, not to the key).
        if canLearn, learnable { out.append(RemapMenuItemSpec(kind: .entry, title: Self.learnAgainTitle, pick: .learnKey)) }
        return out
    }
}
