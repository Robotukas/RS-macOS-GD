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
    /// A learnable control has a key learned (a paddle's menu is the full one only then; a G-key's is always, with the key of its own setting until one
    /// is learned): without one the row asks to learn it, with one it offers to learn it again (O7n).
    var hasLearnedKey = true
    /// The word that names the half of the touchpad this control is ("left"), for a touchpad half; nil for any other control (O7c).
    var touchHalf: String?
    /// The touch settings in force and where they are saved, for the Touch menu (O7d): the active profile's name, what has to be on in the controller's
    /// own app for the pad to report a finger ("Mobile Settings") and what that app is called.
    var profileName: String?
    var touchSetting: String?
    var vendorApp: String?
    /// The Button Shifter layer this menu edits (docs/plans/omega-plan.md, O7e; mockup F v2): 0 is Base, n is Shift n. In a layer `mapping` holds the
    /// layer's own picks as its `outputs` (no pick is "As in Base"), the menu is the full one with "As in Base" in place of "As the controller sends it",
    /// and it has no Shifter ▸.
    var layer = 0
    /// How many Button Shifters the controller has (0: none, no Shifter ▸), and the label of the control that is each one now.
    var shifters = 0
    var shifterOwners: [Int: String] = [:]
    /// The number of the Button Shifter this control is in Base, when it is one (a layer then only says so, and where to change it).
    var baseShifter: Int?
    /// The controller has TrackPad Shifters (docs/plans/omega-plan.md, O7f): Shifter ▸ has the row after its Button Shifters.
    var trackpadShifters = false
    /// This control is a TrackPad Shifter now: how many zones it has, and whether its strip is shown on the Mac's screen while it is held. nil: it is not one.
    var zoneCount: Int?
    var showZonesOnScreen = true

    static let asInBaseTitle = "As in Base"
    static let shifterTitle = "Shifter"
    static let trackpadShifterTitle = "TrackPad Shifter"
    static let editZonesTitle = "Edit its zones…"
    static let showZonesTitle = "Show zones on screen"

    private var inLayer: Bool { layer != 0 }
    private var isOwnFunction: Bool { ownFunctionKey != nil }
    private var isRemapped: Bool { mapping.isRemapped(control.id) }
    /// What the control sends now: its pick, or (not mapped) its own function / default. In a layer: its pick there, or nil ("As in Base").
    private var current: ControlOutput? {
        isRemapped ? mapping.outputs[control.id] : ((isOwnFunction || inLayer) ? nil : mapping.defaultOutput(control.id))
    }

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
        case .touch:
            return touchSpecs()
        case .stick:
            let specs = RemapMenuModel(controlID: control.id, label: control.label, kind: control.kind, mapping: mapping,
                                       keysAllowed: keysAllowed, recentKeys: recentKeys).itemSpecs()
            return inLayer ? stickSpecsInLayer(specs) : specs
        case .mappable:
            if inLayer, let n = baseShifter { return shifterNote(n) }
            if inLayer, zoneCount != nil { return trackpadShifterNote() }
            return mappableSpecs()
        }
    }

    /// The header: "G1 (sends the key 1 now)" for a control with a key of its own (or "(the key 1 is switched off)" once mapped), else "✕ sends". In a
    /// layer: "✕ in Shift 1 sends".
    var header: String {
        if inLayer { return "\(control.label) in Shift \(layer) sends" }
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
                if !isOwnFunction, !inLayer, fallback == .pad(p) { tags.append(Self.defaultTag) }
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
        // Shifter ▸ (O7e): in Base only, on a button of a controller that has Button Shifters (hidden, not greyed, for a layer, the sticks and the
        // touchpad's halves, which never get here or have a default of their own).
        if !inLayer, shifters > 0 || trackpadShifters, mapping.ownDefaults[control.id] == nil { out.append(shifterMenu()) }
        // A TrackPad Shifter's own rows: its zones, and whether they are shown on the Mac's screen while it is held (hidden, not greyed, on any other control).
        if !inLayer, let count = zoneCount {
            out.append(RemapMenuItemSpec(kind: .entry, title: Self.editZonesTitle, tags: [count == 0 ? "no zones yet" : (count == 1 ? "1 zone" : "\(count) zones")], pick: .editZones))
            out.append(RemapMenuItemSpec(kind: .entry, title: Self.showZonesTitle, isOn: showZonesOnScreen, pick: .zoneStrip(!showZonesOnScreen)))
        }

        if control.kind == .trigger { out.append(RemapMenuItemSpec(kind: .footer, title: RemapMenuModel.triggerNote, isEnabled: false)) }
        if !keysAllowed { out.append(RemapMenuItemSpec(kind: .warning, title: RemapMenuModel.permissionWarning, isEnabled: false)) }

        out.append(RemapMenuItemSpec(kind: .separator))
        out.append(RemapMenuItemSpec(kind: .entry, title: "Nothing", isOn: isRemapped && currentOutput == .nothing, pick: .output(.nothing)))
        // A touchpad half sends a pad output of its own until mapped: "As the controller sends it (touchpad click)".
        var defaultWords: String?
        if mapping.ownDefaults[control.id] != nil, case .pad(let p) = fallback {
            // In Trackpad mode a half that is not mapped is the trackpad's click: a left click (two fingers on the pad: a right click).
            defaultWords = mapping.touch?.mode == .trackpad ? TouchSettings.trackpadClickWords : names.menu(p).lowercased()
        }
        let resetTitle = inLayer ? Self.asInBaseTitle : Self.resetTitle(ownFunctionKey: ownFunctionKey, default: defaultWords)
        out.append(RemapMenuItemSpec(kind: .reset, title: resetTitle, isOn: !isRemapped, pick: .reset))
        // A learnable control with a learned key can be taught another one (the pick belongs to the control, not to the key).
        if canLearn, learnable { out.append(RemapMenuItemSpec(kind: .entry, title: hasLearnedKey ? Self.learnAgainTitle : Self.learnTitle, pick: .learnKey)) }
        return out
    }

    // MARK: Button Shifters and layers (O7e)

    /// Shifter ▸ Button Shifter 1 … Button Shifter n, each with the control that has it now in grey; the one this control is ticked; then, after a separator,
    /// TrackPad Shifter (ticked when this control is one).
    private func shifterMenu() -> RemapMenuItemSpec {
        var rows: [RemapMenuItemSpec] = []
        for n in 1...max(shifters, 1) where n <= shifters {
            let owner = shifterOwners[n].map { [$0] } ?? []
            rows.append(RemapMenuItemSpec(kind: .entry, title: "Button Shifter \(n)", tags: owner, isOn: current == .shifter(n), pick: .output(.shifter(n))))
        }
        // TrackPad Shifter (O7f), after a separator: any number of buttons may be one, each with zones of its own.
        if trackpadShifters {
            if !rows.isEmpty { rows.append(RemapMenuItemSpec(kind: .separator)) }
            rows.append(RemapMenuItemSpec(kind: .entry, title: Self.trackpadShifterTitle, isOn: current == .trackpadShifter, pick: .output(.trackpadShifter)))
        }
        var detail: RemapGlyph?
        if case .shifter(let n)? = current { detail = RemapGlyph(output: .shifter(n)) }
        if current == .trackpadShifter { detail = RemapGlyph(output: .trackpadShifter) }
        return RemapMenuItemSpec(kind: .submenu, title: Self.shifterTitle, isOn: detail != nil, detail: detail, children: rows)
    }

    /// A Button Shifter in a layer: it stays one in every layer and sends nothing; it is changed in Base.
    private func shifterNote(_ n: Int) -> [RemapMenuItemSpec] {
        [RemapMenuItemSpec(kind: .header, title: control.label, isEnabled: false),
         RemapMenuItemSpec(kind: .footer, title: Self.shifterNoteLine(label: control.label, n: n, layer: layer), isEnabled: false)]
    }

    /// A TrackPad Shifter in a layer: it is one in every layer and sends nothing; it is changed in Base.
    private func trackpadShifterNote() -> [RemapMenuItemSpec] {
        [RemapMenuItemSpec(kind: .header, title: control.label, isEnabled: false),
         RemapMenuItemSpec(kind: .footer, title: "\(control.label): TrackPad Shifter, in every layer. It sends nothing by itself. Change it in Base.", isEnabled: false)]
    }

    static func shifterNoteLine(label: String, n: Int, layer: Int) -> String {
        n == layer ? "\(label): holding it turns Shift \(layer) on. It has no pick in Shift \(layer). Change it in Base."
                   : "\(label): Button Shifter \(n), in every layer. It sends nothing by itself. Change it in Base."
    }

    /// The stick's menu in a layer: its own entry (the pad's stick) ticked only when the layer gives it explicitly, the pointer and the keys, and
    /// "As in Base" (always offered, ticked while the layer has no pick) in place of "Reset to default".
    private func stickSpecsInLayer(_ specs: [RemapMenuItemSpec]) -> [RemapMenuItemSpec] {
        var out = specs.filter { $0.kind != .reset }
        if let i = out.firstIndex(where: { $0.kind == .entry && $0.pick == .output(.nothing) }) {
            out[i].isOn = isRemapped && mapping.outputs[control.id] == .nothing
            out[i].tags = []
        }
        // The header says where the pick is made.
        if let h = out.firstIndex(where: { $0.kind == .header }) { out[h].title = "\(control.label) in Shift \(layer) sends" }
        if let last = out.last, last.kind != .separator { out.append(RemapMenuItemSpec(kind: .separator)) }
        out.append(RemapMenuItemSpec(kind: .reset, title: Self.asInBaseTitle, isOn: !isRemapped, pick: .reset))
        return out
    }

    // MARK: The Touch menu (O7d)

    /// The touch settings in force (the standard ones while the mapping carries none).
    private var touch: TouchSettings { mapping.touch ?? .standard }

    /// Touch (your fingers on the touchpad): the mode, and, only while it is Trackpad (hidden, not greyed, otherwise), the pointer speed, tap to click,
    /// two-finger scroll and natural scrolling; the note about the controller's own app, and where it is saved.
    private func touchSpecs() -> [RemapMenuItemSpec] {
        let t = touch
        var out = [RemapMenuItemSpec(kind: .header, title: TouchSettings.menuHeader, isEnabled: false)]
        for m in TouchSettings.Mode.allCases {
            out.append(RemapMenuItemSpec(kind: .entry, title: m.title, isOn: t.mode == m, pick: .touch(.mode(m))))
        }
        if t.mode == .trackpad {
            out.append(RemapMenuItemSpec(kind: .separator))
            out.append(RemapMenuItemSpec(kind: .submenu, title: "Pointer speed", isOn: false, detail: .text(t.speed.title), children:
                TouchSettings.Speed.allCases.map { RemapMenuItemSpec(kind: .entry, title: $0.title, isOn: t.speed == $0, pick: .touch(.speed($0))) }))
            out.append(RemapMenuItemSpec(kind: .entry, title: "Tap to click", isOn: t.tapToClick, pick: .touch(.tapToClick(!t.tapToClick))))
            out.append(RemapMenuItemSpec(kind: .entry, title: "Two-finger scroll", isOn: t.twoFingerScroll, pick: .touch(.twoFingerScroll(!t.twoFingerScroll))))
            out.append(RemapMenuItemSpec(kind: .submenu, title: "Natural scrolling", isOn: false, detail: .text(t.natural.title), children:
                TouchSettings.NaturalChoice.allCases.map { RemapMenuItemSpec(kind: .entry, title: $0.title, isOn: t.natural == $0, pick: .touch(.natural($0))) }))
            if !keysAllowed { out.append(RemapMenuItemSpec(kind: .warning, title: RemapMenuModel.permissionWarning, isEnabled: false)) }
        }
        out.append(RemapMenuItemSpec(kind: .separator))
        out.append(RemapMenuItemSpec(kind: .footer, title: Self.touchNote(setting: touchSetting, app: vendorApp, profile: profileName), isEnabled: false))
        return out
    }

    /// "Needs "Mobile Settings" on in SCUF's app. Saved in this profile (WoW)."
    static func touchNote(setting: String?, app: String?, profile: String?) -> String {
        var words: [String] = []
        if let setting { words.append("Needs \"\(setting)\" on in \(app ?? "the controller's own app").") }
        words.append(profile.map { "Saved in this profile (\($0))." } ?? "Saved in this profile.")
        return words.joined(separator: " ")
    }
}
