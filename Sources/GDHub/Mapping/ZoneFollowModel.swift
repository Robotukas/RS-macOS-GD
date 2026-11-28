import Foundation
import CoreGraphics
import os

/// Follow, mirror lines and propagation (zones plan, part 2) as pure functions on zones and layouts, so every rule is
/// tested without a window or a device. Everything is generic: views are keyed by `Side.rawValue` and sized by
/// `images.info(for:)`; nothing here names a control id or switches on a `Side` case.
///
/// Fractions and pixels: a zone's numbers are fractions of its picture (r, w, h of the width). A follower on another
/// picture copies shape sizes in pixels (`r_f = r_l * W_l / W_f`) and a "keep the distance" move as the leader's fraction
/// applied to its own fractions; a reflection across a line is done in fractions (`2 * at - x`), exact.
enum ZoneFollowModel {
    static let log = Logger(subsystem: GDHubID.subsystem, category: "layout")

    // MARK: Pure arithmetic

    /// `a / b` as the factor that turns the leader's pixels into the follower's fractions; exactly 1 for equal lengths (the
    /// usual case, a pair on one picture), so nothing is rounded there.
    static func ratio(_ a: CGFloat, _ b: CGFloat) -> Double { a == b || b <= 0 ? 1 : Double(a / b) }

    /// The zone's centre in fractions of its picture: (cx, cy), or a polygon's area centroid.
    static func centre(of zone: Zone, size: CGSize) -> (x: Double, y: Double) {
        guard zone.shape == .polygon else { return (zone.cx, zone.cy) }
        let W = Double(size.width), H = Double(size.height)
        guard W > 0, H > 0 else { return (0, 0) }
        let c = ZoneGeometry.polygonCentre(ZoneGeometry.outline(of: zone, width: W, height: H))
        return (Double(c.x) / W, Double(c.y) / H)
    }

    /// The follower's zone: the leader's shape, size and turn, centred on `at` (fractions of the follower's picture).
    /// `flipX` mirrors left <-> right, `flipY` top <-> bottom: a circle is unchanged, a pill or rectangle's turn is negated
    /// when exactly one flip is set (two flips turn it by half a circle, which is the same shape), a polygon's points are
    /// reflected about its centroid (its centroid and area are kept; the point order is kept). Sizes (and polygon offsets
    /// from the centroid) are copied in pixels, so a pair on two pictures of different sizes is the same size on screen.
    static func derive(leader: Zone, leaderSize: CGSize, followerSize: CGSize, at: (x: Double, y: Double),
                       flipX: Bool, flipY: Bool) -> Zone {
        let kx = ratio(leaderSize.width, followerSize.width), ky = ratio(leaderSize.height, followerSize.height)
        switch leader.shape {
        case .circle:
            return .circle(cx: at.x, cy: at.y, r: leader.r * kx)
        case .pill, .rect:
            return Zone(shape: leader.shape, cx: at.x, cy: at.y, w: leader.w * kx, h: leader.h * kx,
                        rot: flipX != flipY ? -leader.rot : leader.rot)
        case .polygon:
            let c = centre(of: leader, size: leaderSize)
            let sx = flipX ? -1.0 : 1.0, sy = flipY ? -1.0 : 1.0
            return .polygon(leader.pts.map { p in
                p.count == 2 ? [at.x + sx * (p[0] - c.x) * kx, at.y + sy * (p[1] - c.y) * ky] : p
            })
        }
    }

    /// Where the follower's centre goes (fractions of its picture). On an axis the link follows (Position horizontal /
    /// both for x, vertical / both for y): with a mirror line on that axis (`lineV` / `lineH`: its position, in fractions) the
    /// exact reflection `2 * at - leader`; without one the follower's own coordinate plus the leader's move since
    /// `follow.anchor` (it keeps its distance). An axis the link does not follow keeps the follower's own coordinate.
    static func place(_ follow: ZoneFollow, leader: (x: Double, y: Double), follower: (x: Double, y: Double),
                      lineV: Double?, lineH: Double?) -> (x: Double, y: Double) {
        let from = follow.anchorPoint ?? leader          // no anchor yet: nothing has moved
        var x = follower.x, y = follower.y
        if follow.position.followsX { x = lineV.map { 2 * $0 - leader.x } ?? follower.x + (leader.x - from.x) }
        if follow.position.followsY { y = lineH.map { 2 * $0 - leader.y } ?? follower.y + (leader.y - from.y) }
        return (x, y)
    }

    // MARK: Zones

    /// The zone shifted by fractions of its picture.
    static func shifted(_ zone: Zone, dx: Double, dy: Double) -> Zone {
        var z = zone
        if zone.shape == .polygon {
            z.pts = zone.pts.map { $0.count == 2 ? [$0[0] + dx, $0[1] + dy] : $0 }
        } else {
            z.cx += dx
            z.cy += dy
        }
        return z
    }

    /// The zone with its centre moved to `to` (fractions).
    static func moved(_ zone: Zone, size: CGSize, to: (x: Double, y: Double)) -> Zone {
        let c = centre(of: zone, size: size)
        return shifted(zone, dx: to.x - c.x, dy: to.y - c.y)
    }

    /// A polygon turned clockwise on screen by `angle` radians about its centroid, in pixels (so the shape keeps its
    /// proportions on a picture that is not square). Centroid and area are kept. Other shapes: unchanged (they have `rot`).
    static func turned(_ zone: Zone, by angle: Double, imageSize: CGSize) -> Zone {
        let W = Double(imageSize.width), H = Double(imageSize.height)
        guard zone.shape == .polygon, W > 0, H > 0, angle.isFinite else { return zone }
        let c = ZoneGeometry.polygonCentre(ZoneGeometry.outline(of: zone, width: W, height: H))
        let cs = cos(angle), sn = sin(angle)
        var out = zone
        out.pts = zone.pts.map { p in
            guard p.count == 2 else { return p }
            let dx = p[0] * W - Double(c.x), dy = p[1] * H - Double(c.y)
            return [(Double(c.x) + dx * cs - dy * sn) / W, (Double(c.y) + dx * sn + dy * cs) / H]
        }
        return out
    }

    /// A follower's zone after a hand move, with the axes the link reflects locked: the new zone keeps its shape and the
    /// moved centre on a free axis, and the start's centre on a locked one.
    static func lockingMove(_ moved: Zone, from start: Zone, size: CGSize, lockX: Bool, lockY: Bool) -> Zone {
        guard lockX || lockY else { return moved }
        let a = centre(of: start, size: size), b = centre(of: moved, size: size)
        return shifted(moved, dx: lockX ? a.x - b.x : 0, dy: lockY ? a.y - b.y : 0)
    }
}

// MARK: - Lines

extension ControlLayout {
    /// The id of a picture's implicit Middle line.
    static func middleLineID(_ side: Side) -> String { "\(side.rawValue).middle" }

    static func implicitMiddle(_ side: Side) -> MirrorLine {
        MirrorLine(id: middleLineID(side), axis: .vertical, at: 0.5, name: "Middle")
    }

    /// The lines of a picture: its own list when the layout has one (even an empty one: no lines), else the implicit Middle.
    func lines(on side: Side) -> [MirrorLine] { mirrorLines?[side.rawValue] ?? [Self.implicitMiddle(side)] }

    /// The line with this id and the picture it is on.
    func mirrorLine(id: String) -> (side: Side, line: MirrorLine)? {
        for side in Side.allCases {
            if let l = lines(on: side).first(where: { $0.id == id }) { return (side, l) }
        }
        return nil
    }

    /// Writes a picture's implicit Middle out as a real line, so a first edit never makes it vanish. Any write to a
    /// picture's lines starts with this.
    mutating func ensureLines(on side: Side) {
        if mirrorLines?[side.rawValue] != nil { return }
        var all = mirrorLines ?? [:]
        all[side.rawValue] = [Self.implicitMiddle(side)]
        mirrorLines = all
    }

    /// Adds a line to a picture (a vertical one starts at 35 % of the width, a horizontal one at 40 % of the height) and
    /// returns its id `<side>.line<N>`, N one above the highest number on that picture and above `minimumNumber` (the
    /// device passes the highest it ever gave out, so a removed line's id is not given again within the session).
    @discardableResult
    mutating func addMirrorLine(on side: Side, axis: MirrorLine.Axis, minimumNumber: Int = 0) -> String {
        ensureLines(on: side)
        let prefix = "\(side.rawValue).line"
        let highest = (mirrorLines?[side.rawValue] ?? []).compactMap { l -> Int? in
            l.id.hasPrefix(prefix) ? Int(l.id.dropFirst(prefix.count)) : nil
        }.max() ?? 0
        let n = max(highest, minimumNumber) + 1
        let line = MirrorLine(id: prefix + String(n), axis: axis, at: axis == .vertical ? 0.35 : 0.4, name: "Line \(n)")
        mirrorLines?[side.rawValue]?.append(line)
        return line.id
    }

    /// The number in an id `<side>.line<N>` (for the device's high-water mark).
    static func lineNumber(of id: String, on side: Side) -> Int? {
        let prefix = "\(side.rawValue).line"
        return id.hasPrefix(prefix) ? Int(id.dropFirst(prefix.count)) : nil
    }

    /// Moves a line to `at` (a fraction of the picture, kept inside 0...1). False for an unknown line or a number that is not
    /// finite. The followers that use it are re-placed by `applyingFollows`.
    @discardableResult
    mutating func moveMirrorLine(id: String, to at: Double) -> Bool {
        guard at.isFinite, let found = mirrorLine(id: id) else { return false }
        ensureLines(on: found.side)
        guard let i = mirrorLines?[found.side.rawValue]?.firstIndex(where: { $0.id == id }) else { return false }
        mirrorLines?[found.side.rawValue]?[i].at = min(max(at, 0), 1)
        return true
    }

    /// Removes a line and clears it from every follower that used it, in the same write. Those followers' anchors are set
    /// to their leader's centre (they were not moved). The lines list stays, even when it is now empty. Returns the ids of
    /// the followers that used it, nil for an unknown line.
    @discardableResult
    mutating func removeMirrorLine(id: String) -> Set<String>? {
        guard let found = mirrorLine(id: id) else { return nil }
        ensureLines(on: found.side)
        mirrorLines?[found.side.rawValue]?.removeAll { $0.id == id }
        var users = Set<String>()
        for item in zoneItems where item.view == found.side {
            guard var f = item.follow else { continue }
            let usesV = f.mirrorV == id, usesH = f.mirrorH == id
            guard usesV || usesH else { continue }
            if usesV { f.mirrorV = nil }
            if usesH { f.mirrorH = nil }
            updateZoneItem(item.id) { $0.follow = f }
            users.insert(item.id)
            syncAnchor(of: item.id)
        }
        return users
    }

    /// The ids of the lines (on the follower's picture) a follower uses.
    func usedLines(by control: Control) -> [String] {
        [control.follow?.mirrorV, control.follow?.mirrorH].compactMap { $0 }.filter { $0 != ZoneFollow.pictureEdges }
    }

    /// Where a link's mirror lines are on the follower's picture (fractions), or nil for "none" (also a line that is not on
    /// that picture, or of the wrong direction). `pictureEdges` is a vertical line at 0.5 that no line can move.
    func resolvedMirrors(of link: ZoneFollow, on side: Side) -> (v: Double?, h: Double?) {
        let own = lines(on: side)
        var v: Double?, h: Double?
        if let id = link.mirrorV {
            v = id == ZoneFollow.pictureEdges ? 0.5 : own.first { $0.id == id && $0.axis == .vertical }?.at
        }
        if let id = link.mirrorH { h = own.first { $0.id == id && $0.axis == .horizontal }?.at }
        return (v, h)
    }

    /// `id` when it names something the follower's picture can mirror across for that axis, else nil.
    func usableMirror(_ id: String?, axis: MirrorLine.Axis, on side: Side) -> String? {
        guard let id else { return nil }
        if axis == .vertical, id == ZoneFollow.pictureEdges { return id }
        return lines(on: side).contains { $0.id == id && $0.axis == axis } ? id : nil
    }
}

// MARK: - Links

extension ControlLayout {
    /// The size of a picture's image in pixels.
    func pixelSize(of side: Side) -> CGSize {
        let i = images.info(for: side)
        return CGSize(width: i.width, height: i.height)
    }

    /// The zones (buttons and lights) that follow `id` directly.
    func followers(of id: String) -> [Control] { zoneItems.filter { $0.follow?.of == id } }

    /// Every control that follows `id`, directly or through others. Loop-safe (a visited set).
    func descendants(of id: String) -> Set<String> {
        var kids: [String: [String]] = [:]
        for c in zoneItems { if let f = c.follow { kids[f.of, default: []].append(c.id) } }
        var seen = Set<String>(), queue = [id]
        while let n = queue.popLast() {
            for k in kids[n] ?? [] where seen.insert(k).inserted { queue.append(k) }
        }
        seen.remove(id)
        return seen
    }

    /// Whether a zone may have this leader at all: a light may follow a light or a button, a button never follows a light
    /// (lights are not offered to buttons as leaders).
    private static func mayLead(_ leader: Control, for follower: Control) -> Bool { follower.isLight || !leader.isLight }

    /// Whether `id` may follow `leader` now: both exist and are on a view, they are not the same zone, a button is not
    /// following a light, and the leader does not itself follow `id` through any chain (that would be a loop).
    func canFollow(_ id: String, leader: String) -> Bool {
        guard id != leader, let c = zoneItem(id: id), let l = zoneItem(id: leader), c.isPlaced, l.isPlaced,
              Self.mayLead(l, for: c) else { return false }
        return !descendants(of: id).contains(leader)
    }

    /// What the Follows menu lists for `id`: every other placed zone except its own followers (all descendants); a button is
    /// never offered a light.
    func followCandidates(for id: String) -> [Control] {
        let blocked = descendants(of: id)
        let me = zoneItem(id: id)
        return zoneItems.filter { c in
            c.id != id && c.isPlaced && !blocked.contains(c.id) && (me.map { Self.mayLead(c, for: $0) } ?? true)
        }
    }

    /// Sets the anchor of the follower `id` to its leader's centre now (the follower is not moved).
    mutating func syncAnchor(of id: String) {
        guard let f = zoneItem(id: id)?.follow, let leader = zoneItem(id: f.of) else { return }
        let a = anchor(of: leader)
        updateZoneItem(id) { $0.follow?.anchor = [a.x, a.y] }
    }

    /// Makes `id` follow `leader` (or changes its Position / mirror selects): the anchor is set to the leader's centre, so
    /// nothing moves by the link itself, and a mirror that is not on the follower's picture is dropped. The zone is then
    /// re-derived and placed by `applyingFollows` (the link differs). False (nothing changes) when `canFollow` says no.
    @discardableResult
    mutating func setFollow(_ id: String, leader: String, mirrorV: String? = nil, mirrorH: String? = nil,
                            position: ZoneFollow.Position = .off) -> Bool {
        guard canFollow(id, leader: leader), let side = zoneItem(id: id)?.view else { return false }
        let link = ZoneFollow(of: leader, mirrorV: usableMirror(mirrorV, axis: .vertical, on: side),
                              mirrorH: usableMirror(mirrorH, axis: .horizontal, on: side), position: position)
        updateZoneItem(id) { $0.follow = link }
        syncAnchor(of: id)
        return true
    }

    /// Unlink: the zone stays as it is and becomes free again. False when it followed nobody.
    @discardableResult
    mutating func clearFollow(_ id: String) -> Bool {
        guard zoneItem(id: id)?.follow != nil else { return false }
        updateZoneItem(id) { $0.follow = nil }
        return true
    }

    /// The axes a follower's zone is reflected on (locked against a hand move): an axis the link follows that has a mirror
    /// line. `(false, false)` for a control that follows nobody.
    func reflectedAxes(of control: Control) -> (x: Bool, y: Bool) {
        guard let f = control.follow, zoneItem(id: f.of) != nil else { return (false, false) }
        let m = resolvedMirrors(of: f, on: control.view)
        return (f.position.followsX && m.v != nil, f.position.followsY && m.h != nil)
    }

    /// The axes a follower takes from its leader (not necessarily with a mirror line): what Align leaves alone.
    func followedAxes(of control: Control) -> (x: Bool, y: Bool) {
        guard let f = control.follow, zoneItem(id: f.of) != nil else { return (false, false) }
        return (f.position.followsX, f.position.followsY)
    }

    /// Drops every follow link that points at its own control or lies in a cycle (A follows B follows A, any length), with one
    /// log line; returns how many were dropped. A link to an id that is not in the layout is kept (it counts as none and
    /// shows as "Follows (missing)" with Unlink).
    @discardableResult
    mutating func droppingBadFollows() -> Int {
        var leaderOf: [String: String] = [:]
        var isLight: [String: Bool] = [:]
        for c in zoneItems { isLight[c.id] = c.isLight }
        for c in zoneItems { if let f = c.follow { leaderOf[c.id] = f.of } }
        guard !leaderOf.isEmpty else { return 0 }
        var bad = Set<String>()
        // A button never follows a light (a link read from a file that says so is dropped).
        for (id, leader) in leaderOf where isLight[id] == false && isLight[leader] == true { bad.insert(id) }
        for start in leaderOf.keys {
            var cur = start
            var steps = 0
            while let next = leaderOf[cur], steps <= leaderOf.count {
                if next == start { bad.insert(start); break }
                cur = next
                steps += 1
            }
        }
        guard !bad.isEmpty else { return 0 }
        for id in bad { updateZoneItem(id) { $0.follow = nil } }
        ZoneFollowModel.log.error("dropped \(bad.count) follow link(s) to themselves, in a loop or from a button to a light: \(bad.sorted().joined(separator: ", "), privacy: .public)")
        return bad.count
    }
}

extension ControlLayout.Control {
    /// True when something a follower is made from differs: the zone, the numbers a legacy zone is made from, the picture,
    /// whether it is placed, or its own link.
    func followInputsDiffer(from o: ControlLayout.Control) -> Bool {
        zone != o.zone || x != o.x || y != o.y || radius != o.radius || shape != o.shape || view != o.view
            || isPlaced != o.isPlaced || follow != o.follow
    }
}

// MARK: - Propagation

extension ControlLayout {
    /// This layout after the followers of whatever changed since `old` were brought up to date. The one place that moves
    /// followers; callers are explicit (`EnvisionProDevice.updateControl` and `editLayout`). It is never called from
    /// `didSet`, undo, Cancel, restore, reset or recovery: those put back a snapshot that is already consistent.
    ///
    /// - The changed set: controls whose effective zone, picture, placement or link differ from `old`, and the followers of
    ///   any mirror line that moved or was removed.
    /// - Their followers, and theirs, are walked in topological order (a leader before its followers; a visited set keeps a
    ///   loop from running away) and each is re-derived and re-placed once.
    /// - `explicit` are the controls the action itself changed (a dragged follower, an aligned zone): they are not
    ///   re-placed, they win; their `anchor` is re-synced to their leader's new centre. A dropped explicit follower still
    ///   takes its leader's shape at the drop point.
    /// - A follower is only moved by a leader that stayed on its picture and on the drawing. When the leader or the follower
    ///   itself was just dropped or changed picture, the follower is re-derived in shape at its own centre and only its
    ///   anchor is re-synced. A leader sent back to the list leaves its followers alone (they keep the link); unplaced
    ///   followers, and links to controls that are not in the layout, are skipped.
    func applyingFollows(old: ControlLayout, explicit: Set<String> = []) -> ControlLayout {
        // The zone items: buttons and described lights (a light may follow a light or a button).
        var items = zoneItems
        guard items.contains(where: { $0.follow != nil }) else { return self }

        var oldByID: [String: Control] = [:]
        for c in old.zoneItems where oldByID[c.id] == nil { oldByID[c.id] = c }
        var index: [String: Int] = [:]
        for (i, c) in items.enumerated() where index[c.id] == nil { index[c.id] = i }

        // What changed.
        var seeds = Set<String>()          // the effective zone, picture, placement or link differ
        var ownChanged = Set<String>()     // followers whose own link or line changed: they are re-placed themselves
        for c in items {
            guard let o = oldByID[c.id] else {
                seeds.insert(c.id)
                if c.follow != nil { ownChanged.insert(c.id) }
                continue
            }
            let linkChanged = c.follow != o.follow
            if linkChanged || c.view != o.view || c.isPlaced != o.isPlaced || zone(for: c) != old.zone(for: o) { seeds.insert(c.id) }
            if linkChanged && c.follow != nil { ownChanged.insert(c.id) }
        }
        if mirrorLines != old.mirrorLines {
            var movedLines: [String: Set<String>] = [:]        // picture -> ids of lines that moved or went away
            for side in Side.allCases {
                let now = lines(on: side)
                var gone = Set<String>()
                for l in old.lines(on: side) {
                    if let m = now.first(where: { $0.id == l.id }), m.at == l.at, m.axis == l.axis { continue }
                    gone.insert(l.id)
                }
                if !gone.isEmpty { movedLines[side.rawValue] = gone }
            }
            if !movedLines.isEmpty {
                for c in items {
                    guard let f = c.follow, let gone = movedLines[c.view.rawValue] else { continue }
                    if (f.mirrorV.map(gone.contains) ?? false) || (f.mirrorH.map(gone.contains) ?? false) { ownChanged.insert(c.id) }
                }
            }
        }
        if seeds.isEmpty && ownChanged.isEmpty { return self }

        // Who may need work: the followers of everything changed (transitively), the followers whose own link changed, and
        // the explicit followers that changed (their anchor is re-synced).
        var children: [String: [Int]] = [:]
        for (i, c) in items.enumerated() { if let f = c.follow { children[f.of, default: []].append(i) } }
        var candidates = Set<Int>()
        var queue = Array(seeds), seen = seeds
        while let id = queue.popLast() {
            for ci in children[id] ?? [] {
                candidates.insert(ci)
                if seen.insert(items[ci].id).inserted { queue.append(items[ci].id) }
            }
        }
        for id in ownChanged { if let i = index[id] { candidates.insert(i) } }
        for id in seeds where explicit.contains(id) { if let i = index[id], items[i].follow != nil { candidates.insert(i) } }
        guard !candidates.isEmpty else { return self }

        // Topological order: a leader before its followers.
        var memo: [Int: Int] = [:]
        var visiting = Set<Int>()
        func rank(_ i: Int) -> Int {
            if let r = memo[i] { return r }
            guard let link = items[i].follow, let li = index[link.of], candidates.contains(li), visiting.insert(i).inserted else { return 0 }
            let r = 1 + rank(li)
            visiting.remove(i)
            memo[i] = r
            return r
        }
        let order = candidates.sorted { (rank($0), $0) < (rank($1), $1) }

        let out = self
        var dirty = seeds
        var done = Set<Int>()
        for i in order where done.insert(i).inserted {
            let f = items[i]
            guard let link = f.follow, f.isPlaced, let li = index[link.of], li != i, items[li].isPlaced else { continue }
            let leader = items[li]
            let isExplicit = explicit.contains(f.id)
            let leaderChanged = dirty.contains(leader.id)
            guard leaderChanged || ownChanged.contains(f.id) || (isExplicit && seeds.contains(f.id)) else { continue }

            let ownPlacementChanged = oldByID[f.id].map { $0.view != f.view || $0.isPlaced != f.isPlaced } ?? true
            let leaderPlacementChanged = oldByID[leader.id].map { $0.view != leader.view || $0.isPlaced != leader.isPlaced } ?? true
            let lc = out.anchor(of: leader)
            let before = out.zone(for: f)

            if !(isExplicit && !ownPlacementChanged) {
                let size = out.pixelSize(of: f.view)
                var at = out.anchor(of: f)
                if !ownPlacementChanged && !leaderPlacementChanged && !isExplicit {
                    let m = out.resolvedMirrors(of: link, on: f.view)
                    at = ZoneFollowModel.place(link, leader: lc, follower: at, lineV: m.v, lineH: m.h)
                }
                let m = out.resolvedMirrors(of: link, on: f.view)
                let derived = ZoneFollowModel.derive(leader: out.zone(for: leader), leaderSize: out.pixelSize(of: leader.view),
                                                     followerSize: size, at: at, flipX: m.v != nil, flipY: m.h != nil)
                if let z = derived.sanitized(previous: f.validZone) { items[i].zone = z }
            }
            items[i].follow?.anchor = [lc.x, lc.y]
            if out.zone(for: items[i]) != before { dirty.insert(f.id) }
        }
        var result = self
        result.storeZoneItems(items)
        return result
    }
}
