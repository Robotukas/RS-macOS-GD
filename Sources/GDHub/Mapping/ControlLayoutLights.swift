import Foundation
import os

/// Lights in the layout: how they are stored, merged with the description, and the zone items the zone machinery works on.
///
/// A light is a `Control` with `kind == .light` that lives in `ControlLayout.lights`, never in `controls`, so everything that
/// walks `controls` (Learn, Mapping, Developer, hit testing, callouts, overlap) sees buttons only. The zone code (selecting,
/// dragging, shaping, following, aligning, the list of zones not placed yet) works on `zoneItems`, buttons and lights together.

/// Reads one array element without ever throwing, so a bad element is skipped and the rest of the array is still read.
struct LenientElement<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

extension ControlLayout {
    /// What the layout file holds for a light: its picture and place, its zone, whether it is placed and its follow link.
    /// No name and no order: both come from the description at merge time, so a light renamed there never leaves a stale name
    /// in the file. Anything else in an entry (`kind`, `label`, `order`, ...) is ignored.
    struct StoredLight: Codable {
        var id: String
        var view: Side?
        var x: Double?
        var y: Double?
        var placed: Bool?
        @LenientZone var zone: Zone? = nil
        @LenientFollow var follow: ZoneFollow? = nil

        init(_ c: Control) {
            id = c.id; view = c.view; x = c.x; y = c.y; placed = c.placed; zone = c.validZone; follow = c.follow
        }

        /// The light as a layout holds it before the merge gives it its name and order.
        var control: Control {
            var c = Control(id: id, label: "", kind: .light, order: 1000, view: view ?? .front, x: x ?? 0.5, y: y ?? 0.5)
            c.placed = placed
            c.zone = zone
            c.follow = follow
            return c
        }
    }

    private static let lightLog = Logger(subsystem: GDHubID.subsystem, category: "layout")

    /// The lights a layout may hold: ids that are not empty, not a control's id and not repeated (the first stays).
    static func cleanedLights(_ lights: [Control], controlIDs: Set<String>) -> [Control] {
        var seen = Set<String>()
        var out: [Control] = []
        for var l in lights {
            guard !l.id.isEmpty, !controlIDs.contains(l.id), seen.insert(l.id).inserted else {
                lightLog.error("a light with an empty, repeated or control id is dropped")
                continue
            }
            l.kind = .light
            out.append(l)
        }
        return out
    }

    // MARK: Merge

    /// This layout with the described lights merged in, in memory only (loading never writes the file): every described light
    /// that is not in `lights` is added unplaced on the description's picture; the described ones are put in the description's
    /// order with its name and order (1000 + index); a light the description does not know is kept (and written back) but is
    /// not a zone item; a described light whose id is also a control's is left out. Idempotent. Applied by every loader, never
    /// by `init(from:)`.
    func mergingDescribedLights(_ description: LightsDescription) -> ControlLayout {
        var out = self
        let controlIDs = Set(controls.map(\.id))
        let have = Dictionary((lights ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var merged: [Control] = []
        for (i, d) in description.lights.enumerated() where !controlIDs.contains(d.id) {
            var l = have[d.id] ?? Control(id: d.id, label: d.name, kind: .light, order: 1000 + i, view: d.view, x: 0.5, y: 0.5)
            l.placed = have[d.id] == nil ? false : l.placed
            l.label = d.name
            l.kind = .light
            l.order = 1000 + i
            merged.append(l)
        }
        let described = Set(merged.map(\.id))
        var unknown = Set<String>()
        for var l in lights ?? [] where !described.contains(l.id) && !controlIDs.contains(l.id) {
            l.label = l.id
            unknown.insert(l.id)
            merged.append(l)
        }
        out.lights = merged.isEmpty ? nil : merged
        out.undescribedLightIDs = unknown
        out.droppingBadFollows()
        return out
    }

    // MARK: Zone items

    /// The lights the description knows (everything in `lights` except the undescribed ones).
    var describedLights: [Control] { (lights ?? []).filter { !undescribedLightIDs.contains($0.id) } }

    /// What the zone machinery works on: the buttons, sticks and triggers, then the described lights.
    var zoneItems: [Control] { lights == nil ? controls : controls + describedLights }

    /// A control or a described light by id; a control wins when (in a layout that was not cleaned) both have the id.
    func zoneItem(id: String) -> Control? {
        if let c = control(id: id) { return c }
        guard lights != nil, !undescribedLightIDs.contains(id) else { return nil }
        return lights?.first { $0.id == id }
    }

    /// Changes a control or a described light in place. False for an id that is neither.
    @discardableResult
    mutating func updateZoneItem(_ id: String, _ change: (inout Control) -> Void) -> Bool {
        if let i = controls.firstIndex(where: { $0.id == id }) {
            change(&controls[i])
            return true
        }
        guard !undescribedLightIDs.contains(id), let j = lights?.firstIndex(where: { $0.id == id }) else { return false }
        change(&lights![j])
        return true
    }

    /// Writes zone items (as `zoneItems` listed them, changed) back to the array each came from.
    mutating func storeZoneItems(_ items: [Control]) {
        let n = controls.count
        for (k, item) in items.enumerated() {
            if k < n { controls[k] = item } else if let j = lights?.firstIndex(where: { $0.id == item.id }) { lights![j] = item }
        }
    }
}

extension ControlLayout.Control {
    /// True for a light the file has to hold: it is placed, has a zone or follows another zone. Every other light is what the
    /// merge makes of it (unplaced, no zone, no link), so leaving it out of the file changes nothing.
    var differsFromMergedDefault: Bool { isPlaced || validZone != nil || follow != nil }
}
