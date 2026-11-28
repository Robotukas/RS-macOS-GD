import Foundation
import CoreGraphics

/// The Zones editor's selection (several zones, or one mirror line), the Follow box's actions and the mirror line actions
/// (zones plan, part 2, Z7). The model is `ZoneFollowModel` and `ZoneAlign`; the writes are `EnvisionProDevice+ZoneFollow`'s.
/// Every action here is one undo step.
extension EnvisionProDevice {
    // MARK: Selection

    /// The selected zones that are on a view, in the order they were picked (the first is the reference). Empty outside
    /// the Zones part of Edit layout.
    var selectedZoneIDs: [String] {
        guard isEditingZones, let l = layout else { return [] }
        var seen = Set<String>()
        return editor.zoneSelection.filter { l.zoneItem(id: $0)?.isPlaced == true && seen.insert($0).inserted }
    }

    var selectedZoneControls: [ControlLayout.Control] { selectedZoneIDs.compactMap { layout?.zoneItem(id: $0) } }

    /// The selected mirror line and the picture it is on.
    var selectedLineInfo: (side: ControlLayout.Side, line: MirrorLine)? {
        guard isEditingZones, let id = editor.selectedLine, let found = layout?.mirrorLine(id: id) else { return nil }
        return found
    }

    /// Shift-click on a zone: adds it to the selection (at the end), or takes it out when it is in. A selected line is let go.
    func toggleZoneSelection(_ id: String) {
        guard editor.isEditing, editor.redraw == nil, layout?.zoneItem(id: id)?.isPlaced == true else { return }
        var ids = selectedZoneIDs
        if let i = ids.firstIndex(of: id) { ids.remove(at: i) } else { ids.append(id) }
        setZoneSelection(ids)
    }

    /// "Add to selection" (the accessibility action): adds the zone, keeping the order.
    func addToZoneSelection(_ id: String) {
        guard editor.isEditing, editor.redraw == nil, layout?.zoneItem(id: id)?.isPlaced == true else { return }
        var ids = selectedZoneIDs
        if !ids.contains(id) { ids.append(id) }
        setZoneSelection(ids)
    }

    /// Replaces the selection with these zones in this order; a line is let go.
    func setZoneSelection(_ ids: [String]) {
        var seen = Set<String>()
        let unique = ids.filter { seen.insert($0).inserted }
        if editor.zoneSelection != unique { editor.zoneSelection = unique }
        if unique.count != 1 { editor.selectedPoint = nil }
        editor.selectedLine = nil
        editor.zoneNote = nil
    }

    /// Selects one mirror line (nil: none). The zones are let go: a line and zones are never selected together.
    func selectLine(_ id: String?) {
        guard editor.isEditing, editor.redraw == nil else { return }
        if let id, layout?.mirrorLine(id: id) == nil { return }
        if id != nil {
            if !editor.zoneSelection.isEmpty { editor.zoneSelection = [] }
            editor.selectedPoint = nil
        }
        if editor.selectedLine != id { editor.selectedLine = id }
        editor.zoneNote = nil
    }

    /// Drops what the layout no longer has: selected zones that are not on a view any more and a selected line that is gone
    /// (after an undo, Back to the list, a removed line).
    func pruneZoneSelection() {
        guard let l = layout else { return }
        let keep = editor.zoneSelection.filter { l.zoneItem(id: $0)?.isPlaced == true }
        if keep != editor.zoneSelection { editor.zoneSelection = keep }
        if keep.count != 1, editor.selectedPoint != nil { editor.selectedPoint = nil }
        if let line = editor.selectedLine, l.mirrorLine(id: line) == nil { editor.selectedLine = nil }
    }

    // MARK: Menu Align

    /// The Layout menu's Align (and the Align menu of the Zones row): with Zones showing it moves the selected zones, never
    /// the labels; otherwise it is the label align.
    func performAlign(_ action: LayoutEditor.AlignAction) {
        if isEditingZones { alignSelectedZones(ZoneAlignAction(action)) } else { editor.perform(action) }
    }

    /// Whether the menu's Align would have enough to work on now.
    func canPerformAlign(_ action: LayoutEditor.AlignAction) -> Bool {
        guard editor.isEditing else { return false }
        if isEditingZones { return canAlignZones(ZoneAlignAction(action)) }
        return editor.selection.count >= action.minimumSelection
    }

    /// Enough selected zones on the first one's picture for the action.
    func canAlignZones(_ action: ZoneAlignAction) -> Bool {
        let list = selectedZoneControls
        guard let first = list.first else { return false }
        return list.filter { $0.view == first.view }.count >= (action == .mirrorPositions ? 2 : action.minimumSelection)
    }

    /// Aligns the selected zones as one step and says what happened (kept followers, a refusal) in `editor.zoneNote`.
    @discardableResult
    func alignSelectedZones(_ action: ZoneAlignAction) -> String? {
        guard isEditingZones, let l = layout else { return nil }
        let r = ZoneAlign.apply(action, ids: selectedZoneIDs, to: l)
        if r.changed { discreteEdit { _ = editLayout { $0 = r.layout; return r.explicit } } }
        var parts: [String] = []
        if let refusal = r.refusal { parts.append(refusal) }
        if !r.keptFollowers.isEmpty {
            let leaders = r.keptFollowers.compactMap { l.zoneItem(id: $0)?.follow?.of }.map { l.zoneItem(id: $0)?.label ?? "(missing)" }
            var names: [String] = []
            for n in leaders where !names.contains(n) { names.append(n) }
            let n = r.keptFollowers.count
            parts.append("\(n) follower\(n == 1 ? "" : "s") kept: \(n == 1 ? "it follows" : "they follow") \(names.joined(separator: ", "))")
        }
        if parts.isEmpty && !r.changed { parts.append("Nothing to move.") }
        let note = parts.isEmpty ? nil : parts.map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " ")
        editor.zoneNote = note
        return note
    }

    // MARK: Follow box

    /// What the Follows menu lists for `id`: every other placed zone except its own followers (and loops), and the current
    /// leader even when it is off the view, so the menu can show it.
    func followLeaderChoices(for id: String) -> [(id: String, label: String)] {
        guard let l = layout else { return [] }
        var out = l.followCandidates(for: id).map { (id: $0.id, label: $0.label) }
        if let cur = l.zoneItem(id: id)?.follow?.of, !out.contains(where: { $0.id == cur }) {
            out.append((cur, l.zoneItem(id: cur)?.label ?? "(missing)"))
        }
        return out
    }

    /// The choices of a mirror select for the zone `id` (the follower): none, the vertical or horizontal lines of its picture,
    /// and, for left <-> right with a leader on another picture, "picture edges".
    func mirrorChoices(for id: String, axis: MirrorLine.Axis) -> [(id: String?, title: String)] {
        guard let l = layout, let c = l.zoneItem(id: id) else { return [(nil, "none")] }
        var out: [(id: String?, title: String)] = [(nil, "none")]
        out += l.lines(on: c.view).filter { $0.axis == axis }.map { (Optional($0.id), $0.name) }
        if axis == .vertical, let leader = c.follow.flatMap({ l.zoneItem(id: $0.of) }), leader.view != c.view {
            out.append((ZoneFollow.pictureEdges, "picture edges"))
        }
        return out
    }

    /// The summary of a link: "Follows X, mirrored ↔ across Middle, position both".
    func followSummary(for id: String) -> String? {
        guard let l = layout, let f = l.zoneItem(id: id)?.follow else { return nil }
        func name(_ lineID: String) -> String {
            lineID == ZoneFollow.pictureEdges ? "picture edges" : (l.mirrorLine(id: lineID)?.line.name ?? "(missing line)")
        }
        var s = "Follows \(l.zoneItem(id: f.of)?.label ?? "(missing)")"
        if let v = f.mirrorV { s += ", mirrored \u{2194} across \(name(v))" }
        if let h = f.mirrorH { s += ", mirrored \u{2195} across \(name(h))" }
        if f.position != .off { s += ", position \(f.position.rawValue)" }
        return s
    }

    /// "Followed by A (mirrored), B" for a zone that others follow.
    func followedByText(for id: String) -> String? {
        guard let l = layout else { return nil }
        let kids = l.followers(of: id)
        guard !kids.isEmpty else { return nil }
        let list = kids.map { k in k.label + ((k.follow?.mirrorV != nil || k.follow?.mirrorH != nil) ? " (mirrored)" : "") }
        return "Followed by " + list.joined(separator: ", ")
    }

    /// The Follows select: `nil` unlinks; another zone makes `id` follow it, keeping the mirror lines and Position it had
    /// when they still apply. A refused link (a loop) changes nothing.
    func changeLeader(of id: String, to leader: String?) {
        guard let l = layout, let c = l.zoneItem(id: id) else { return }
        guard let leader else { unlink(id); return }
        let f = c.follow
        var v = f?.mirrorV
        if v == ZoneFollow.pictureEdges, l.zoneItem(id: leader)?.view == c.view { v = nil }
        follow(id, leader: leader, mirrorV: v, mirrorH: f?.mirrorH, position: f?.position ?? .off)
    }

    /// One of the follower's mirror selects (`nil`: none).
    func changeMirror(of id: String, axis: MirrorLine.Axis, to line: String?) {
        guard let f = layout?.zoneItem(id: id)?.follow else { return }
        follow(id, leader: f.of, mirrorV: axis == .vertical ? line : f.mirrorV, mirrorH: axis == .horizontal ? line : f.mirrorH,
               position: f.position)
    }

    func changePosition(of id: String, to position: ZoneFollow.Position) {
        guard let f = layout?.zoneItem(id: id)?.follow else { return }
        follow(id, leader: f.of, mirrorV: f.mirrorV, mirrorH: f.mirrorH, position: position)
    }

    /// "Follow the first selected": the other selected zones follow the first, in one step. A link that was refused (a loop,
    /// a zone that is not on a view) is named in `editor.zoneNote`.
    @discardableResult
    func followFirstSelected(mirrorV: String? = nil, mirrorH: String? = nil, position: ZoneFollow.Position = .off) -> [String] {
        guard isEditingZones, let l = layout else { return [] }
        let ids = selectedZoneIDs
        guard ids.count >= 2 else { return [] }
        let refused = followFirst(ids, mirrorV: mirrorV, mirrorH: mirrorH, position: position)
        if refused.isEmpty {
            editor.zoneNote = nil
        } else {
            let names = refused.map { l.zoneItem(id: $0)?.label ?? $0 }.joined(separator: ", ")
            editor.zoneNote = "Not linked: \(names) (it already leads the first zone, or it is not on a view)."
        }
        return refused
    }

    // MARK: Mirror lines

    /// The picture a new line goes on: the selected line's, else the selected zone's, else the first picture shown.
    var newLineSide: ControlLayout.Side? {
        guard let l = layout else { return nil }
        if let info = selectedLineInfo { return info.side }
        return selectedZoneControls.first?.view ?? l.columns.flatMap { $0 }.first ?? ControlLayout.Side.allCases.first
    }

    /// + ↔ line / + ↕ line: adds a line to the selected zone's picture (else the first picture shown) and selects it.
    @discardableResult
    func addLine(axis: MirrorLine.Axis) -> String? {
        guard isEditingZones, editor.redraw == nil, let side = newLineSide, let id = addMirrorLine(side: side, axis: axis) else { return nil }
        selectLine(id)
        return id
    }

    /// Remove line: the selected line goes, its followers lose that mirror in the same write. One step.
    func removeSelectedLine() {
        guard let info = selectedLineInfo else { return }
        removeMirrorLine(id: info.line.id)
        editor.selectedLine = nil
    }

    /// The lines the selected zone mirrors across (drawn bright and tagged "(used)").
    var usedLineIDs: Set<String> {
        guard let c = selectedZoneControl, let l = layout else { return [] }
        return Set(l.usedLines(by: c))
    }

    // MARK: Live drag

    /// Sets what a zone drag shows: the dragged zone and its followers (`liveFollowers`), nothing written.
    func setLive(_ id: String, _ zone: Zone) {
        if editor.liveZone?.id != id || editor.liveZone?.zone != zone { editor.liveZone = (id, zone) }
        let live: [String: Zone]
        if let l = layout, l.followers(of: id).isEmpty { live = [id: zone] } else { live = liveFollowers(for: id, zone: zone) }
        if editor.liveZones != live { editor.liveZones = live }
    }

    func clearLive() {
        editor.liveZone = nil
        if !editor.liveZones.isEmpty { editor.liveZones = [:] }
        editor.liveLine = nil
    }
}
