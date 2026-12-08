import Foundation

// TrackPad Shifters on a described controller's page (docs/plans/omega-plan.md, O7f; mockup E v2 sections 4-5): making a button one, its zones, the zone
// editor that takes the drawing's place, and what Live view and the strip show of the zones while one is held.

extension ListedMappingModel {
    /// This controller's description has TrackPad Shifters.
    var hasTrackpadShifters: Bool { description.hasTrackpadShifters }

    /// Makes control `id` a TrackPad Shifter in the active profile: it sends nothing, in Base or in any layer, and the touchpad is its zones while it is held.
    /// Any number of buttons may be one (not a stick, not the touchpad's halves).
    func assignTrackpadShifter(to id: String) {
        guard !displayOnly, hasTrackpadShifters, roles.role(of: id) == .mappable, description.ownDefaultOutputs[id] == nil else { return }
        learnHint = nil
        _ = editProfiles { file in file.assignTrackpadShifter(to: id, in: self.activeID(in: file)) }
    }

    /// The zones of TrackPad Shifter `id` in the active profile, nil when the control is not one.
    func zoneSet(of id: String) -> TrackpadZoneSet? { mapping.zoneSet(of: id) }

    /// Saves the zones of TrackPad Shifter `control` into the active profile (the engine applies them at once).
    func saveZones(_ set: TrackpadZoneSet, of control: String) {
        guard !displayOnly else { return }
        _ = editProfiles { file in file.setZones(set, of: control, in: self.activeID(in: file)) }
    }

    // MARK: The zone editor

    /// "Edit its zones…" (the menu of a TrackPad Shifter): the editor takes the drawing's place, with the zones of the shifter, until Done.
    func editZones(for id: String) {
        guard isRemapping, !displayOnly, hasTrackpadShifters, mapping.isTrackpadShifter(id) else { return }
        beginZoneEditor(for: id)
    }

    /// "Show zones on screen" ticked or unticked: saved with the shifter's zones.
    func setZoneStrip(_ on: Bool, for id: String) {
        guard var set = mapping.zoneSet(of: id), set.showOnScreen != on else { return }
        set.showOnScreen = on
        saveZones(set, of: id)
    }

    func beginZoneEditor(for id: String) {
        guard let set = mapping.zoneSet(of: id) else { return }
        let label = layout.control(id: id)?.label ?? id
        let editor = TrackpadZoneEditor(control: id, controlLabel: label, profileName: activeProfile.name, zoneSet: set, names: names) { [weak self] saved in
            self?.saveZones(saved, of: id)
        }
        editor.keysNeedNoPermission = keysNeedNoPermission
        zoneEditor = editor
        cancelLearn()
    }

    /// Done (or Mapping ended, or the control stopped being a TrackPad Shifter): the editor closes and the drawing is back.
    func endZoneEditor() {
        guard zoneEditor != nil else { return }
        zoneEditor = nil
    }

    /// The profile changed under an open editor (a pick, another copy of the app, another profile switched in): the editor follows its shifter's zones,
    /// and closes when the control is not a TrackPad Shifter any more.
    func followZoneEditor() {
        guard let editor = zoneEditor else { return }
        guard let set = mapping.zoneSet(of: editor.control), hasTrackpadShifters else { endZoneEditor(); return }
        editor.keysNeedNoPermission = keysNeedNoPermission
        editor.adopt(set)
    }
}
