import Foundation
import CoreGraphics

/// Follow, mirror lines and Align for zones: the device's write paths (zones plan, part 2). Each action is one undo step and
/// one write: it changes a copy of the layout, the followers are propagated once on that copy (`editLayout`), and `layout` is
/// assigned once. They do nothing outside Edit layout. The pure rules are `ZoneFollowModel`, `ZoneAlign` and
/// `ControlLayout.applyingFollows`.
extension EnvisionProDevice {
    private func discreteLayoutEdit(_ body: (inout ControlLayout) -> Set<String>) -> Bool {
        var changed = false
        discreteEdit { changed = editLayout(body) }
        return changed
    }

    // MARK: Follow

    /// Makes `id` follow `leader`, or changes how it follows (the Position and the mirror selects): its anchor is set to the
    /// leader's centre, its shape, size and turn become the leader's, and on the axes Position names it goes to the exact
    /// mirror place (or keeps its distance). False when the link is refused: not editing, an unknown or unplaced control, the
    /// same control, or a leader that follows `id` (a loop).
    @discardableResult
    func follow(_ id: String, leader: String, mirrorV: String? = nil, mirrorH: String? = nil,
                position: ZoneFollow.Position = .off) -> Bool {
        guard editor.isEditing, let l = layout, l.canFollow(id, leader: leader) else { return false }
        _ = discreteLayoutEdit { $0.setFollow(id, leader: leader, mirrorV: mirrorV, mirrorH: mirrorH, position: position); return [] }
        return true
    }

    /// Unlink: the zone stays where and as it is and is free again. One undo step.
    func unlink(_ id: String) {
        guard editor.isEditing, layout?.control(id: id)?.follow != nil else { return }
        _ = discreteLayoutEdit { $0.clearFollow(id); return [id] }
    }

    /// "Follow the first selected": every other id follows `ids[0]` with the same mirror selects and Position, in one step.
    /// Returns the ids that were refused (a loop, an unplaced zone, a zone that is the first itself). Mirror selects that are
    /// not on a follower's picture are dropped for that follower (only "picture edges" travels between pictures).
    @discardableResult
    func followFirst(_ ids: [String], mirrorV: String? = nil, mirrorH: String? = nil,
                     position: ZoneFollow.Position = .off) -> [String] {
        guard editor.isEditing, let first = ids.first else { return [] }
        var refused: [String] = []
        _ = discreteLayoutEdit { l in
            for id in ids.dropFirst() {
                if !l.setFollow(id, leader: first, mirrorV: mirrorV, mirrorH: mirrorH, position: position) { refused.append(id) }
            }
            return []
        }
        return refused
    }

    /// The zones the Follows menu offers for `id`: every other placed zone except its own followers.
    func followCandidates(for id: String) -> [ControlLayout.Control] { layout?.followCandidates(for: id) ?? [] }

    // MARK: Align

    /// Aligns the zones in `ids` (the first is the reference) as one step. Returns the followers that were left out because
    /// they follow an axis the action works on ("N followers kept: they follow X").
    @discardableResult
    func alignZones(_ ids: [String], _ action: ZoneAlignAction) -> [String] {
        guard editor.isEditing, let l = layout else { return [] }
        let r = ZoneAlign.apply(action, ids: ids, to: l)
        if r.changed { _ = discreteLayoutEdit { $0 = r.layout; return r.explicit } }
        return r.keptFollowers
    }

    // MARK: Mirror lines

    /// Adds a vertical or horizontal mirror line to a picture (writing its Middle out first) and returns its id; nil outside
    /// Edit layout. One undo step.
    @discardableResult
    func addMirrorLine(side: ControlLayout.Side, axis: MirrorLine.Axis) -> String? {
        guard editor.isEditing, layout != nil else { return nil }
        var id: String?
        let floor = mirrorLineHighWater[side.rawValue] ?? 0
        _ = discreteLayoutEdit { l in
            id = l.addMirrorLine(on: side, axis: axis, minimumNumber: floor)
            return []
        }
        if let id, let n = ControlLayout.lineNumber(of: id, on: side) { mirrorLineHighWater[side.rawValue] = max(floor, n) }
        return id
    }

    /// What a mirror line drag shows before the pointer is released: the layout with the line at `at` and the followers
    /// that use it re-placed, and the zones that differ from the layout now (for the layer's live zones). Writes nothing.
    func mirrorLinePreview(id: String, at: Double) -> (layout: ControlLayout, zones: [String: Zone])? {
        guard let old = layout else { return nil }
        var l = old
        guard l.moveMirrorLine(id: id, to: at) else { return nil }
        let r = l.applyingFollows(old: old)
        return (r, changedZones(from: old, to: r))
    }

    /// Writes the line at `at` (the release of a drag): one step, the followers that use it re-placed in the same write.
    func moveMirrorLine(id: String, at: Double) {
        guard editor.isEditing, layout?.mirrorLine(id: id) != nil else { return }
        _ = discreteLayoutEdit { $0.moveMirrorLine(id: id, to: at); return [] }
    }

    /// Removes a mirror line; the followers that used it lose that mirror in the same write. One step.
    func removeMirrorLine(id: String) {
        guard editor.isEditing, layout?.mirrorLine(id: id) != nil else { return }
        _ = discreteLayoutEdit { $0.removeMirrorLine(id: id); return [] }
    }

    // MARK: Live followers

    /// While a zone is dragged: the dragged zone and the zones of everything that follows it (and theirs), as the write
    /// would leave them, worked out on a copy; nothing is written. The layer draws these instead of the layout's and hides the
    /// hotspots of every id in it.
    func liveFollowers(for draggedId: String, zone: Zone) -> [String: Zone] {
        guard let old = layout, let i = old.controls.firstIndex(where: { $0.id == draggedId }) else { return [:] }
        var l = old
        l.controls[i].zone = zone.sanitized(previous: old.controls[i].validZone) ?? old.controls[i].validZone
        let r = l.applyingFollows(old: old, explicit: [draggedId])
        var out = changedZones(from: old, to: r)
        out[draggedId] = zone
        return out
    }

    /// The effective zone of every control whose zone differs between two layouts of the same controls.
    private func changedZones(from old: ControlLayout, to new: ControlLayout) -> [String: Zone] {
        var out: [String: Zone] = [:]
        for c in new.controls {
            guard let o = old.control(id: c.id) else { continue }
            let z = new.zone(for: c)
            if z != old.zone(for: o) { out[c.id] = z }
        }
        return out
    }
}
