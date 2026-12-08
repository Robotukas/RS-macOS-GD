import Foundation

/// The menu of one zone of a TrackPad Shifter (docs/plans/omega-plan.md, O7f; mockup E v2's editor): the same rows a button's menu has, made from the
/// same pieces (`RemapPickMenus`, `ListedRemapMenuModel.padGroups`): Controller ▸ (named as the pad this controller drives names its buttons), Keyboard ▸ with
/// "Choose on the keyboard…", Mouse ▸, Media ▸, Nothing. No Shifter ▸, no "As the controller sends it": a zone sends what it is given, and a new zone sends
/// Nothing. Pure, so the order, the ticks and the submenus are tested without a window.
struct TrackpadZoneMenuModel: Equatable {
    /// 0-based.
    var zone: Int
    var pick: ControlOutput
    var names: PadButtonNames
    var keysAllowed = true
    var recentKeys: [KeyChord] = []

    var header: String { "\(TrackpadZoneLabels.name(zone: zone)) sends" }

    func itemSpecs() -> [RemapMenuItemSpec] {
        var out = [RemapMenuItemSpec(kind: .header, title: header, isEnabled: false)]
        var controller: [RemapMenuItemSpec] = []
        for (i, group) in ListedRemapMenuModel.padGroups.enumerated() {
            if i > 0 { controller.append(RemapMenuItemSpec(kind: .separator)) }
            for p in group where names.offers(p) {
                controller.append(RemapMenuItemSpec(kind: .entry, title: names.menu(p), isOn: pick == .pad(p), pick: .output(.pad(p))))
            }
        }
        var currentPad: RemapGlyph?
        if case .pad(let p) = pick { currentPad = .text(names.short(p)) }
        out.append(RemapMenuItemSpec(kind: .submenu, title: "Controller", isOn: currentPad != nil, detail: currentPad, children: controller))
        let picks = RemapPickMenus(current: pick, recentKeys: recentKeys)
        out.append(picks.keyboard())
        out.append(picks.mouse())
        out.append(picks.media())
        if !keysAllowed { out.append(RemapMenuItemSpec(kind: .warning, title: RemapMenuModel.permissionWarning, isEnabled: false)) }
        out.append(RemapMenuItemSpec(kind: .separator))
        out.append(RemapMenuItemSpec(kind: .entry, title: "Nothing", isOn: pick == .nothing, pick: .output(.nothing)))
        return out
    }
}
