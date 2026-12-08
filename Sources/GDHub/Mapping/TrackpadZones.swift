import Foundation

// TrackPad Shifters (docs/plans/omega-plan.md, O7f; mockup E v2 sections 4-5, docs/mockups/omega-trackpad.html): a button given the role TrackPad
// Shifter turns the controller's touchpad into its own zones while it is held. This file is the model: the zones, their rules, and the grids to
// start from. Foundation only, pure, engine-safe (the engine reads the zones through `ControlMapping.zones`; the app edits them through
// `ProfilesFile`). Nothing here names a device.

/// One zone of a TrackPad Shifter: a rectangle in the touchpad's normalised space (x from the left, y from the top, each 0...1) and what touching
/// it sends, a pick like a button's.
struct TrackpadZone: Equatable, Sendable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    /// What touching the zone sends: a pad output, Nothing, a key (a media key too), a mouse button or a wheel step (`ControlSet.acceptsOnZone`).
    var pick: ControlOutput

    init(x: Double, y: Double, w: Double, h: Double, pick: ControlOutput = .nothing) {
        self.x = x; self.y = y; self.w = w; self.h = h; self.pick = pick
    }

    var right: Double { x + w }
    var bottom: Double { y + h }

    /// The zone holds the point (the right and bottom edges belong to it only at the pad's own edge, so zones that share an edge never both hold a point).
    func contains(x px: Double, y py: Double) -> Bool {
        let inX = px >= x && (px < right || (right >= 1 - TrackpadZoneRules.epsilon && px <= 1))
        let inY = py >= y && (py < bottom || (bottom >= 1 - TrackpadZoneRules.epsilon && py <= 1))
        return inX && inY
    }

    /// The two rectangles share area (touching edges do not).
    func overlaps(_ o: TrackpadZone) -> Bool {
        let e = TrackpadZoneRules.epsilon
        return x < o.right - e && right > o.x + e && y < o.bottom - e && bottom > o.y + e
    }

    /// The same rectangle snapped to the stored precision (thousandths), so a file reads back as it was written.
    var snapped: TrackpadZone {
        TrackpadZone(x: TrackpadZoneRules.snap(x), y: TrackpadZoneRules.snap(y), w: TrackpadZoneRules.snap(w), h: TrackpadZoneRules.snap(h), pick: pick)
    }
}

/// The zones of one TrackPad Shifter and its one setting.
struct TrackpadZoneSet: Equatable, Sendable {
    var zones: [TrackpadZone] = []
    /// Show the zones on the Mac's screen (a small strip) while the shifter is held. On unless the owner turns it off (mockup E v2 question 3).
    var showOnScreen = true

    init(zones: [TrackpadZone] = [], showOnScreen: Bool = true) {
        self.zones = zones
        self.showOnScreen = showOnScreen
    }

    var isEmpty: Bool { zones.isEmpty }

    /// The zone under the point (normalised 0...1), by its index, or nil.
    func zone(atX x: Double, y: Double) -> Int? {
        zones.firstIndex { $0.contains(x: x, y: y) }
    }
}

/// Why a zone cannot be made or moved, in words for the editor.
enum TrackpadZoneRefusal: Error, Equatable, Sendable {
    case tooSmall, overlaps, outside, tooMany

    var words: String {
        switch self {
        case .tooSmall: return "Too small: drag a bigger zone."
        case .overlaps: return "Zones may not overlap: draw it where no zone is (delete one first)."
        case .outside: return "A zone has to be on the pad."
        case .tooMany: return "There are \(TrackpadZoneRules.maxZones) zones already, the most a shifter can have: delete one first."
        }
    }
}

/// The rules of the zones, and the grids the editor starts from.
enum TrackpadZoneRules {
    /// The most zones one TrackPad Shifter has.
    static let maxZones = 12
    /// The smallest zone, as fractions of the pad (mockup E v2's editor): 6 % of its width and 8 % of its height.
    static let minWidth = 0.06
    static let minHeight = 0.08
    /// Rectangles that touch are not overlapping: a difference below this is none (zones are stored in thousandths).
    static let epsilon = 0.0005
    /// The grids the editor offers to start from (mockup E v2: 2, 3, 4, 6, 8, 9 zones): columns by rows.
    static let presets: [(zones: Int, columns: Int, rows: Int)] = [(2, 2, 1), (3, 3, 1), (4, 2, 2), (6, 3, 2), (8, 4, 2), (9, 3, 3)]

    static func snap(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }

    /// A grid of `columns` by `rows` zones over the whole pad, left to right and top to bottom, with no gap and no overlap (the edges are snapped
    /// once, so neighbours share them exactly). The picks of `keeping`, by place in the list, are kept; the new ones send Nothing.
    static func grid(columns: Int, rows: Int, keeping old: [TrackpadZone] = []) -> [TrackpadZone] {
        guard columns >= 1, rows >= 1, columns * rows <= maxZones else { return [] }
        var out: [TrackpadZone] = []
        for r in 0..<rows {
            for c in 0..<columns {
                let x0 = snap(Double(c) / Double(columns)), x1 = snap(Double(c + 1) / Double(columns))
                let y0 = snap(Double(r) / Double(rows)), y1 = snap(Double(r + 1) / Double(rows))
                let k = out.count
                out.append(TrackpadZone(x: x0, y: y0, w: snap(x1 - x0), h: snap(y1 - y0), pick: k < old.count ? old[k].pick : .nothing))
            }
        }
        return out
    }

    /// The preset with `count` zones (2, 3, 4, 6, 8, 9), or nil.
    static func preset(zones count: Int, keeping old: [TrackpadZone] = []) -> [TrackpadZone]? {
        presets.first { $0.zones == count }.map { grid(columns: $0.columns, rows: $0.rows, keeping: old) }
    }

    /// May `zone` be one of `zones` (`ignoring` the one at that index, for a zone being moved)? nil when it may.
    static func refusal(of zone: TrackpadZone, among zones: [TrackpadZone], ignoring: Int? = nil) -> TrackpadZoneRefusal? {
        let e = epsilon
        guard zone.x >= -e, zone.y >= -e, zone.right <= 1 + e, zone.bottom <= 1 + e, zone.w.isFinite, zone.h.isFinite else { return .outside }
        guard zone.w >= minWidth - e, zone.h >= minHeight - e else { return .tooSmall }
        for (i, o) in zones.enumerated() where i != ignoring && zone.overlaps(o) { return .overlaps }
        if ignoring == nil, zones.count >= maxZones { return .tooMany }
        return nil
    }

    /// `zones` with `zone` added (snapped), or why not.
    static func adding(_ zone: TrackpadZone, to zones: [TrackpadZone]) -> Result<[TrackpadZone], TrackpadZoneRefusal> {
        let z = zone.snapped
        if let why = refusal(of: z, among: zones) { return .failure(why) }
        return .success(zones + [z])
    }

    /// The rectangle a drag from `a` to `b` (normalised points) draws, kept on the pad.
    static func rect(from a: (x: Double, y: Double), to b: (x: Double, y: Double), pick: ControlOutput = .nothing) -> TrackpadZone {
        let x0 = max(0, min(1, min(a.x, b.x))), x1 = max(0, min(1, max(a.x, b.x)))
        let y0 = max(0, min(1, min(a.y, b.y))), y1 = max(0, min(1, max(a.y, b.y)))
        return TrackpadZone(x: x0, y: y0, w: x1 - x0, h: y1 - y0, pick: pick)
    }

    /// An edge of a zone, for resizing.
    enum Edge: Equatable, Sendable { case left, right, top, bottom }

    /// What moving an edge did: the zones, and whether the edge was stopped (by the pad's edge, the least size or the next zone).
    struct Resized: Equatable, Sendable {
        var zones: [TrackpadZone]
        /// Why the edge went no further than asked, in words; nil when it went where it was asked.
        var stoppedBy: TrackpadZoneRefusal?
    }

    /// Zone `index` with `edge` moved to `position` (normalised). The edge stops at the pad's edge, at the least size, and at the next zone in its
    /// way (zones never overlap): the result is always a valid set, and `stoppedBy` says why an edge did not reach where it was dragged.
    static func resizing(_ zones: [TrackpadZone], index: Int, edge: Edge, to position: Double) -> Resized {
        guard zones.indices.contains(index) else { return Resized(zones: zones, stoppedBy: nil) }
        var z = zones[index]
        var stopped: TrackpadZoneRefusal?
        let p = position.isFinite ? position : 0
        let others = zones.enumerated().filter { $0.offset != index }.map(\.element)
        func overlapsAlong(_ o: TrackpadZone, vertical: Bool) -> Bool {
            vertical ? (z.y < o.bottom - epsilon && z.bottom > o.y + epsilon) : (z.x < o.right - epsilon && z.right > o.x + epsilon)
        }
        switch edge {
        case .left:
            var v = max(0, p)
            if v != p { stopped = .outside }
            for o in others where overlapsAlong(o, vertical: true) && o.right <= z.x + epsilon && o.right > v { v = o.right; stopped = .overlaps }
            let most = z.right - minWidth
            if v > most { v = most; stopped = .tooSmall }
            z.w = z.right - v; z.x = v
        case .right:
            var v = min(1, p)
            if v != p { stopped = .outside }
            for o in others where overlapsAlong(o, vertical: true) && o.x >= z.right - epsilon && o.x < v { v = o.x; stopped = .overlaps }
            let least = z.x + minWidth
            if v < least { v = least; stopped = .tooSmall }
            z.w = v - z.x
        case .top:
            var v = max(0, p)
            if v != p { stopped = .outside }
            for o in others where overlapsAlong(o, vertical: false) && o.bottom <= z.y + epsilon && o.bottom > v { v = o.bottom; stopped = .overlaps }
            let most = z.bottom - minHeight
            if v > most { v = most; stopped = .tooSmall }
            z.h = z.bottom - v; z.y = v
        case .bottom:
            var v = min(1, p)
            if v != p { stopped = .outside }
            for o in others where overlapsAlong(o, vertical: false) && o.y >= z.bottom - epsilon && o.y < v { v = o.y; stopped = .overlaps }
            let least = z.y + minHeight
            if v < least { v = least; stopped = .tooSmall }
            z.h = v - z.y
        }
        var out = zones
        out[index] = z.snapped
        return Resized(zones: out, stoppedBy: stopped)
    }

    /// The set as a profile keeps it: at most `maxZones`, each valid and not overlapping the ones before it, snapped, with a pick a zone can have.
    static func normalised(_ set: TrackpadZoneSet) -> TrackpadZoneSet {
        var kept: [TrackpadZone] = []
        for zone in set.zones {
            var z = zone.snapped
            if !ControlSet.acceptsOnZone(z.pick) { z.pick = .nothing }
            guard kept.count < maxZones, refusal(of: z, among: kept, ignoring: nil) == nil else { continue }
            kept.append(z)
        }
        return TrackpadZoneSet(zones: kept, showOnScreen: set.showOnScreen)
    }
}

extension ControlSet {
    /// May a zone send `output`? What a button sends from the pad's side: a pad output, Nothing, a key (a media key too), a mouse button, a wheel step. Never
    /// a stick choice, a shifter or the controller's own function.
    static func acceptsOnZone(_ output: ControlOutput) -> Bool {
        switch output {
        case .pad, .nothing, .key, .mouse, .wheel: return true
        case .builtIn, .pointer, .stickKeys, .shifter, .trackpadShifter: return false
        }
    }

    /// Whether controller `owner` has TrackPad Shifters (its description's `capabilities.trackpadShifters`; nil = the Envision: none).
    static func hasTrackpadShifters(of owner: String?, descriptions: [DeviceDescription] = DeviceRegistry.all) -> Bool {
        guard let owner = Profile.stored(device: owner) else { return false }
        return descriptions.first { $0.id == owner }?.hasTrackpadShifters ?? false
    }

    /// May control `id` of controller `owner` be a TrackPad Shifter? Any button of the controller: not a stick, not a touchpad half (a control with a pad
    /// output of its own) and not an extra control (the touchpad's own).
    static func acceptsTrackpadShifter(_ id: String, owner: String?, extraControls: Set<String>? = nil, ownDefaults: [String: ControlOutput]? = nil) -> Bool {
        guard hasTrackpadShifters(of: owner) else { return false }
        if ControlMapping.stickIDs.contains(id) { return false }
        if (ownDefaults ?? Self.ownDefaults(of: owner))[id] != nil { return false }
        if (extraControls ?? Self.extraControls(of: owner)).contains(id) { return false }
        return ControlMapping.remappableIDs.contains(id)
    }
}
