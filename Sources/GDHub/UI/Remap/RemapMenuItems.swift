import Foundation

/// What picking a menu item does.
enum RemapPick: Equatable {
    /// Make the control send this (`EnvisionProDevice.setOutput`).
    case output(ControlOutput)
    /// "Reset to default" for this control.
    case reset
    /// "Choose on the keyboard…": open the key window.
    case chooseKey
    /// "Learn its key…" (a controller's learnable control, docs/plans/omega-plan.md O7b): wait for the key the control sends and keep it.
    case learnKey
    /// A pick of the Touch menu (docs/plans/omega-plan.md, O7d): what the touchpad's touch does, saved in the profile.
    case touch(TouchChoice)
    /// "Edit its zones…" on a TrackPad Shifter (docs/plans/omega-plan.md, O7f): opens the zone editor.
    case editZones
    /// "Show zones on screen" on a TrackPad Shifter: its strip on the Mac's screen is shown while the shifter is held (true) or not.
    case zoneStrip(Bool)
}

/// One row of the native Mapping menu, in the order it is shown. Pure: `RemapMenuModel.itemSpecs` makes the list and
/// `RemapNSMenuBuilder` turns it into an `NSMenu`, so the order, the ticks, the tags, the submenus and the enabled flags are tested
/// without a window.
struct RemapMenuItemSpec: Equatable {
    enum Kind: Equatable {
        /// "<Label> sends": a disabled item.
        case header
        /// A disabled, wrapped line of explanation under the header.
        case note
        /// A disabled, wrapped line in the warning colour under the note: an old learn gave another control this key's signal.
        case conflict
        /// A choice: `pick` is set.
        case entry
        case separator
        /// "* With this pick the App drives the controller…": a disabled, wrapped line (developer only).
        case footnote
        case reset
        /// A row that opens a submenu to the side (`children`); ticked when the current pick is inside it.
        case submenu
        /// A disabled, wrapped line in grey under the rows it speaks of ("Keyboard, Media and Mouse: sent when pulled past half.").
        case footer
        /// A disabled, wrapped line in the warning colour: GDHub is not yet allowed to send keys.
        case warning
        /// A small disabled heading ("Keyboard and mouse").
        case section
    }

    var kind: Kind
    var title: String = ""
    /// Secondary text after the title: "default", "App drives *".
    var tags: [String] = []
    /// The tick (`NSMenuItem.state == .on`).
    var isOn = false
    var isEnabled = true
    var pick: RemapPick?
    /// A picture before the title (the mouse submenu's drawn mice).
    var glyph: RemapGlyph?
    /// A submenu row only: the current pick, in grey after the title ("Keyboard   ⇧W ▸").
    var detail: RemapGlyph?
    /// A submenu row only: its rows.
    var children: [RemapMenuItemSpec] = []
}

extension RemapMenuModel {
    /// The rows top to bottom. A remappable control: header, note, the conflict note, the built-in item and a separator (G2-G4, paddles and
    /// SAX keys), Controller ▸, Media ▸, Keyboard ▸, Mouse ▸, the trigger line, the permission warning, a separator, Nothing, Reset to default
    /// (only while remapped), and for a developer the footnote. A stick: header, the stick itself, a separator, a heading, Mouse pointer ▸,
    /// W A S D keys, Arrow keys, the permission warning, the note, Reset to default (only while remapped).
    func itemSpecs() -> [RemapMenuItemSpec] {
        var out: [RemapMenuItemSpec] = [RemapMenuItemSpec(kind: .header, title: header, isEnabled: false)]
        switch kind {
        case .unsupported:
            break
        case .stick:
            out += stickSpecs()
        case .remappable:
            out += remappableSpecs()
        }
        return out
    }

    // MARK: A button

    private func pickEntry(_ title: String, _ output: ControlOutput, glyph: RemapGlyph? = nil) -> RemapMenuItemSpec {
        RemapMenuItemSpec(kind: .entry, title: title, isOn: current == output, pick: .output(output), glyph: glyph)
    }

    private func remappableSpecs() -> [RemapMenuItemSpec] {
        var out: [RemapMenuItemSpec] = []
        if let note { out.append(RemapMenuItemSpec(kind: .note, title: note, isEnabled: false)) }
        if let conflictNote { out.append(RemapMenuItemSpec(kind: .conflict, title: conflictNote, isEnabled: false)) }

        func padSpec(_ e: Entry) -> RemapMenuItemSpec {
            var tags: [String] = []
            if e.isDefault { tags.append(Self.defaultTag) }
            if developer, e.limit != nil { tags.append(Self.limitTag) }
            return RemapMenuItemSpec(kind: .entry, title: e.title, tags: tags, isOn: e.isCurrent, pick: .output(e.output))
        }

        // `groups`: the built-in group (only where the control has a built-in item), the pad groups, then Nothing.
        var padGroups = groups
        let nothing = padGroups.removeLast()
        var builtIn: [Entry] = []
        if padGroups.first?.first?.output == .builtIn { builtIn = padGroups.removeFirst() }
        if !builtIn.isEmpty {
            out += builtIn.map(padSpec)
            out.append(RemapMenuItemSpec(kind: .separator))
        }

        // Controller ▸ (today's pad groups, with separators)
        var controller: [RemapMenuItemSpec] = []
        for (i, group) in padGroups.enumerated() {
            if i > 0 { controller.append(RemapMenuItemSpec(kind: .separator)) }
            controller += group.map(padSpec)
        }
        var currentPad: RemapGlyph?
        if case .pad(let p) = current { currentPad = .text(p.shortName) }
        out.append(RemapMenuItemSpec(kind: .submenu, title: "Controller", isOn: currentPad != nil, detail: currentPad, children: controller))

        // Media ▸, Keyboard ▸, Mouse ▸ (the same rows on every controller's page: `RemapPickMenus`)
        let picks = RemapPickMenus(current: current, recentKeys: recentKeys)
        out.append(picks.media())
        out.append(picks.keyboard())
        out.append(picks.mouse())

        if isTrigger { out.append(RemapMenuItemSpec(kind: .footer, title: Self.triggerNote, isEnabled: false)) }
        if !keysAllowed { out.append(RemapMenuItemSpec(kind: .warning, title: Self.permissionWarning, isEnabled: false)) }

        // Nothing, Reset to default
        out.append(RemapMenuItemSpec(kind: .separator))
        out += nothing.map(padSpec)
        if let reset { out.append(RemapMenuItemSpec(kind: .reset, title: reset.title, pick: .reset)) }
        if developer, let footnote {
            out.append(RemapMenuItemSpec(kind: .separator))
            out.append(RemapMenuItemSpec(kind: .footnote, title: footnote, isEnabled: false))
        }
        return out
    }

    // MARK: A stick

    private func stickSpecs() -> [RemapMenuItemSpec] {
        var out: [RemapMenuItemSpec] = []
        // The stick itself (the game pad's stick, as today) is the default.
        var stick = RemapMenuItemSpec(kind: .entry, title: stickTitle, isOn: current == .nothing, pick: .output(.nothing))
        if fallback == .nothing { stick.tags = [Self.defaultTag] }
        out.append(stick)
        out.append(RemapMenuItemSpec(kind: .separator))
        out.append(RemapMenuItemSpec(kind: .section, title: Self.sectionTitle, isEnabled: false))
        var pointerDetail: RemapGlyph?
        var speedOn: PointerSpeed?
        if case .pointer(let s) = current { speedOn = s; pointerDetail = .text(s.word) }
        let speeds = PointerSpeed.allCases.map {
            RemapMenuItemSpec(kind: .entry, title: $0.title, isOn: $0 == speedOn, pick: .output(.pointer($0)))
        }
        out.append(RemapMenuItemSpec(kind: .submenu, title: "Mouse pointer", isOn: speedOn != nil, detail: pointerDetail, children: speeds))
        for set in StickKeySet.allCases { out.append(pickEntry(set.name, .stickKeys(set))) }
        if !keysAllowed { out.append(RemapMenuItemSpec(kind: .warning, title: Self.permissionWarning, isEnabled: false)) }
        if let note { out.append(RemapMenuItemSpec(kind: .footer, title: note, isEnabled: false)) }
        if let reset {
            out.append(RemapMenuItemSpec(kind: .separator))
            out.append(RemapMenuItemSpec(kind: .reset, title: reset.title, pick: .reset))
        }
        return out
    }

    /// "Left stick": the stick's own entry, named as the layout names it (the header says "<Label> sends").
    private var stickTitle: String { String(header.dropLast(" sends".count)) }
}


/// The Media ▸, Keyboard ▸ and Mouse ▸ submenus of a control's Mapping menu: what the Envision's menu has always shown, made in one place so every
/// controller's page offers the same rows (docs/plans/omega-plan.md, O7). Pure.
struct RemapPickMenus: Equatable {
    /// What the control sends now (ticks the row and gives the submenu its grey detail).
    var current: ControlOutput
    /// The keys used lately (`RecentKeys`), newest first.
    var recentKeys: [KeyChord] = []

    private func pickEntry(_ title: String, _ output: ControlOutput, glyph: RemapGlyph? = nil) -> RemapMenuItemSpec {
        RemapMenuItemSpec(kind: .entry, title: title, isOn: current == output, pick: .output(output), glyph: glyph)
    }

    /// Media ▸: volume down, volume up, mute, play / pause, next, previous (the order of `mediaOrder`).
    func media() -> RemapMenuItemSpec {
        let mediaOrder: [UInt16] = [0xE9, 0xEA, 0xE2, 0xCD, 0xB5, 0xB6]
        let media = mediaOrder.compactMap { usage -> RemapMenuItemSpec? in
            guard let chord = KeyChord(page: KeyChord.consumerPage, usage: usage) else { return nil }
            return pickEntry(chord.keyName, .key(chord))
        }
        var mediaGlyph: RemapGlyph?
        if case .key(let c) = current, c.isMedia { mediaGlyph = RemapGlyph(output: current) }
        return RemapMenuItemSpec(kind: .submenu, title: "Media", isOn: mediaGlyph != nil, detail: mediaGlyph, children: media)
    }

    /// Keyboard ▸: the current key (ticked), the keys used lately, a separator, "Choose on the keyboard…".
    func keyboard() -> RemapMenuItemSpec {
        var keyboard: [RemapMenuItemSpec] = []
        var currentKey: KeyChord?
        if case .key(let c) = current, !c.isMedia { currentKey = c }
        if let currentKey { keyboard.append(pickEntry(currentKey.name, .key(currentKey))) }
        for chord in RecentKeys.menuList(recentKeys, current: currentKey) { keyboard.append(pickEntry(chord.name, .key(chord))) }
        if !keyboard.isEmpty { keyboard.append(RemapMenuItemSpec(kind: .separator)) }
        keyboard.append(RemapMenuItemSpec(kind: .entry, title: "Choose on the keyboard…", pick: .chooseKey))
        return RemapMenuItemSpec(kind: .submenu, title: "Keyboard", isOn: currentKey != nil,
                                 detail: currentKey.map { RemapGlyph.text($0.symbolText) }, children: keyboard)
    }

    /// Mouse ▸: the buttons, then the wheel steps, each with its small picture.
    func mouse() -> RemapMenuItemSpec {
        var mouse: [RemapMenuItemSpec] = MouseButton.allCases.map { pickEntry($0.name, .mouse($0), glyph: .mouse($0)) }
        mouse += WheelStep.allCases.map { pickEntry($0.name, .wheel($0), glyph: .wheel($0)) }
        var mouseGlyph: RemapGlyph?
        switch current {
        case .mouse, .wheel: mouseGlyph = RemapGlyph(output: current)
        default: break
        }
        return RemapMenuItemSpec(kind: .submenu, title: "Mouse", isOn: mouseGlyph != nil, detail: mouseGlyph, children: mouse)
    }
}
