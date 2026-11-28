import Foundation
import CoreGraphics

/// What a drag of the Zones editor is doing, kept from the press to the release.
struct ZoneDrag: Equatable {
    var controlID: String
    var target: ZoneEditModel.Target
    /// The zone the drag started from (for an inserted point: with the new point already in it).
    var startZone: Zone
    /// Where the pointer went down, in the pixels of the view image.
    var startPixel: CGPoint
    /// Where it went down on screen (points), to tell a click from a drag.
    var startPoint: CGPoint
    /// True once the pointer moved more than `ZoneEditModel.Metrics.dragSlop` points: only then does the zone follow it.
    var moved = false
    /// The press inserted a point: it is written on release even when the pointer never moved.
    var inserted = false
}

/// The Zones editor's logic as pure functions on a zone, so every edit can be tested without a window.
///
/// Everything is in the pixels of the view image (a circle is round only there; x and y are fractions of different
/// lengths), except `Metrics` and the hit test, which work in screen points. Generic on purpose: nothing here knows a
/// control id or a view.
enum ZoneEditModel {
    /// Handle sizes in screen points, independent of the zoom.
    enum Metrics {
        static let handleRadius: CGFloat = 6
        static let handleHit: CGFloat = 9
        /// A handle that sits closer to the zone's centre than `handleHit` (a thin pill's thickness handle, a tiny circle's
        /// radius handle) is "crowded": a press inside the zone's body takes it only within this many points of the handle
        /// (less when the handle is nearer than twice that to the centre), so the centre of the zone always moves it.
        static let crowdedMargin: CGFloat = 3
        static let pointHit: CGFloat = 9
        static let addRadius: CGFloat = 5
        static let addHit: CGFloat = 8
        /// The red × beside the selected point: its offset (right, up), radius and hit radius.
        static let removeOffset = CGSize(width: 14, height: -14)
        static let removeRadius: CGFloat = 8
        static let removeHit: CGFloat = 10
        /// The turn handle floats this far above the zone's top edge.
        static let turnGap: CGFloat = 22
        /// Redraw outline: a click this close to the first point closes the outline.
        static let closeDistance: CGFloat = 8
        /// A press that moves less than this is a click.
        static let dragSlop: CGFloat = 3
        /// A mirror line's tag: its height, the width of one character and the padding, and how far it is kept from the edge.
        static let tagHeight: CGFloat = 18
        static let tagCharWidth: CGFloat = 6.4
        static let tagPadding: CGFloat = 16
        static let tagInset: CGFloat = 3
        /// A press this close (points) to a tag still lands on it.
        static let tagSlack: CGFloat = 2
    }

    enum Handle: String, CaseIterable {
        case radius, length, thickness, turn
    }

    enum Target: Equatable {
        case move
        case handle(Handle)
        case point(Int)
    }

    // MARK: Handles

    /// Where each handle of the zone is, in image pixels. Circle: one on the edge for the radius. Pill / rectangle: length
    /// (end of the long axis), thickness (side) and turn (above the top edge, `turnGap` pixels clear of it), all turned
    /// with the zone. Polygon: the turn handle only, `turnGap` pixels above the top of its box and over its centroid (its
    /// points are the other handles).
    static func handlePositions(of g: ZoneGeometry, turnGap: Double) -> [Handle: CGPoint] {
        let z = g.zone, W = Double(g.imageSize.width), c = g.centre
        switch z.shape {
        case .circle:
            return [.radius: CGPoint(x: Double(c.x) + z.r * W, y: Double(c.y))]
        case .pill, .rect:
            let hw = z.w * W / 2, hh = z.h * W / 2
            func at(_ lx: Double, _ ly: Double) -> CGPoint {
                let cs = cos(z.rot), sn = sin(z.rot)
                return CGPoint(x: Double(c.x) + lx * cs - ly * sn, y: Double(c.y) + lx * sn + ly * cs)
            }
            return [.length: at(hw, 0), .thickness: at(0, hh), .turn: at(0, -(hh + turnGap))]
        case .polygon:
            return [.turn: CGPoint(x: c.x, y: g.box.minY - CGFloat(turnGap))]
        }
    }

    // MARK: Drags

    /// The zone after the pointer went from `start` to `now` (image pixels) while dragging `target` of `zone`.
    /// Move shifts the whole zone by the difference. A handle takes the pointer's own position: radius = distance from the
    /// centre; length and thickness = twice the pointer's distance along the zone's own (turned) axes; turn = the angle of
    /// the pointer around the centre, the handle being "above"; a polygon's turn handle turns its points about the centroid by
    /// the angle gone since `start`. A point goes where the pointer is. The result is not
    /// sanitized: the device does that when it is written.
    static func apply(_ target: Target, to zone: Zone, imageSize: CGSize, start: CGPoint, now: CGPoint) -> Zone {
        let W = Double(imageSize.width), H = Double(imageSize.height)
        guard W > 0, H > 0 else { return zone }
        var out = zone
        switch target {
        case .move:
            let dx = Double(now.x - start.x), dy = Double(now.y - start.y)
            if zone.shape == .polygon {
                out.pts = zone.pts.map { $0.count == 2 ? [$0[0] + dx / W, $0[1] + dy / H] : $0 }
            } else {
                out.cx += dx / W
                out.cy += dy / H
            }
        case .handle(.turn) where zone.shape == .polygon:
            // The polygon turns by the angle the pointer has gone round its centroid since the press, applied to the points
            // as they were at the press (`zone` is the start zone), so the shape never drifts.
            let c = ZoneGeometry.polygonCentre(ZoneGeometry.outline(of: zone, width: W, height: H))
            let a = atan2(Double(now.y - c.y), Double(now.x - c.x)) - atan2(Double(start.y - c.y), Double(start.x - c.x))
            return ZoneFollowModel.turned(zone, by: a, imageSize: imageSize)
        case .handle(let h):
            let cx = zone.cx * W, cy = zone.cy * H
            let dx = Double(now.x) - cx, dy = Double(now.y) - cy
            switch h {
            case .radius where zone.shape == .circle:
                out.r = hypot(dx, dy) / W
            case .length where zone.shape == .pill || zone.shape == .rect:
                out.w = 2 * abs(dx * cos(zone.rot) + dy * sin(zone.rot)) / W
            case .thickness where zone.shape == .pill || zone.shape == .rect:
                out.h = 2 * abs(-dx * sin(zone.rot) + dy * cos(zone.rot)) / W
            case .turn where zone.shape == .pill || zone.shape == .rect:
                out.rot = atan2(dy, dx) + .pi / 2
            default:
                break
            }
        case .point(let i):
            guard zone.shape == .polygon, zone.pts.indices.contains(i) else { return zone }
            out.pts[i] = [Double(now.x) / W, Double(now.y) / H]
        }
        return out
    }

    // MARK: Polygon points

    /// A point inserted at the midpoint of the edge from point `i` to the next one (the last point's edge wraps to the
    /// first), and the index the new point has. nil for anything that is not a polygon or an index that is not there.
    static func inserted(into zone: Zone, after i: Int) -> (zone: Zone, index: Int)? {
        guard zone.shape == .polygon, zone.pts.indices.contains(i), zone.pts.allSatisfy({ $0.count == 2 }) else { return nil }
        let a = zone.pts[i], b = zone.pts[(i + 1) % zone.pts.count]
        var out = zone
        out.pts.insert([(a[0] + b[0]) / 2, (a[1] + b[1]) / 2], at: i + 1)
        return (out, i + 1)
    }

    /// The polygon without point `i`, and which point stays selected (none: the mockup clears the selection). nil when the
    /// zone is not a polygon, the point is not there, or only three points are left (at least three stay).
    static func removed(from zone: Zone, point i: Int) -> (zone: Zone, selection: Int?)? {
        guard zone.shape == .polygon, zone.pts.count > Zone.minPolygonPoints, zone.pts.indices.contains(i) else { return nil }
        var out = zone
        out.pts.remove(at: i)
        return (out, nil)
    }

    // MARK: Redraw outline

    enum RedrawClick: Equatable { case add, close, ignore }

    /// What a click does while an outline is being redrawn. `points` and `click` are image pixels; `scale` is screen
    /// points per pixel. A click within `Metrics.closeDistance` points of the first point closes the outline once three
    /// points are there; with fewer it is ignored (it would only stack a point on the first one).
    static func redrawClick(points: [CGPoint], click: CGPoint, scale: CGFloat) -> RedrawClick {
        guard let first = points.first else { return .add }
        let d = hypot(click.x - first.x, click.y - first.y) * scale
        if d <= Metrics.closeDistance { return points.count >= Zone.minPolygonPoints ? .close : .ignore }
        return .add
    }

    /// The polygon the clicked points make, or nil with fewer than three or a point that is not finite.
    static func polygon(from points: [CGPoint], imageSize: CGSize) -> Zone? {
        let W = Double(imageSize.width), H = Double(imageSize.height)
        guard points.count >= Zone.minPolygonPoints, W > 0, H > 0,
              points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        return .polygon(points.map { [Double($0.x) / W, Double($0.y) / H] })
    }

    // MARK: Picking

    /// The control whose zone is under a pixel of `side`: the smallest zone that contains it (an equal one: the one drawn
    /// on top), from the cached geometry, among the zone items (buttons and lights). Unplaced ones are not on the view and
    /// never picked.
    static func pick(at pixel: CGPoint, side: ControlLayout.Side, layout: ControlLayout, cache: [String: ZoneGeometry]) -> String? {
        ZoneDrawing.zoneDrawOrder(layout: layout, side: side, cache: cache)
            .last { ZoneDrawing.geometry(of: $0, layout: layout, cache: cache).contains(pixel) }?.id
    }

    enum Hit: Equatable {
        /// The red × beside the selected point.
        case removeButton
        case handle(Handle)
        case point(Int)
        /// The + after point `i`.
        case insert(Int)
        /// The tag of a mirror line.
        case line(String)
        case zone(String)
        case none
    }

    // MARK: Mirror line tags

    /// A mirror line's tag as drawn and as hit: the text and its frame in the side view's frame (screen points).
    struct LineTag: Equatable {
        var id: String
        var axis: MirrorLine.Axis
        var text: String
        var frame: CGRect
    }

    /// The tag text: the arrow of its direction, its name, and "(used)" when the selected zone mirrors across it.
    static func lineTagText(_ line: MirrorLine, used: Bool) -> String {
        (line.axis == .vertical ? "\u{2194} " : "\u{2195} ") + line.name + (used ? " (used)" : "")
    }

    static func lineTagSize(_ text: String) -> CGSize {
        CGSize(width: max(34, CGFloat(text.count) * Metrics.tagCharWidth + Metrics.tagPadding), height: Metrics.tagHeight)
    }

    /// The tags of the lines of one picture, inside the frame (never outside it): a vertical line's tag sits inside the top
    /// edge of the image, at the line; a horizontal line's tag sits in the right gutter when the picture has one wide enough,
    /// else inside the image's right edge, at the line. `at` overrides one line's position (the line being dragged) and
    /// `used` lists the lines the selected zone mirrors across.
    static func lineTags(lines: [MirrorLine], view: ViewGeometry, frameSize: CGSize, used: Set<String>,
                         live: (id: String, at: Double)? = nil) -> [LineTag] {
        var placed: [LineTag] = []
        for line in lines {
            let at = live.flatMap { $0.id == line.id ? $0.at : nil } ?? line.at
            let text = lineTagText(line, used: used.contains(line.id))
            let size = lineTagSize(text)
            let inset = Metrics.tagInset
            var centre: CGPoint
            if line.axis == .vertical {
                centre = CGPoint(x: view.originX + CGFloat(at) * view.imgW, y: view.originY + inset + size.height / 2)
            } else {
                let gutter = frameSize.width - (view.originX + view.imgW)
                let x = gutter >= size.width + 2 * inset
                    ? view.originX + view.imgW + inset + size.width / 2
                    : view.originX + view.imgW - inset - size.width / 2
                centre = CGPoint(x: x, y: view.originY + CGFloat(at) * view.imgH)
            }
            // Keep the whole tag inside the frame.
            centre.x = min(max(centre.x, size.width / 2), max(frameSize.width - size.width / 2, size.width / 2))
            centre.y = min(max(centre.y, size.height / 2), max(frameSize.height - size.height / 2, size.height / 2))
            func frame(_ c: CGPoint) -> CGRect { CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height) }
            // Tags of one picture never overlap: a vertical line's tag moves down, a horizontal line's tag moves left, by its
            // own size plus a gap, until clear (or until the frame's edge stops it). Lines are taken in their order.
            let gap: CGFloat = 2
            var guardCount = 0
            while placed.contains(where: { $0.frame.intersects(frame(centre)) }) && guardCount < 200 {
                guardCount += 1
                if line.axis == .vertical {
                    let next = centre.y + size.height + gap
                    if next + size.height / 2 > frameSize.height { break }
                    centre.y = next
                } else {
                    let next = centre.x - size.width - gap
                    if next - size.width / 2 < 0 { break }
                    centre.x = next
                }
            }
            placed.append(LineTag(id: line.id, axis: line.axis, text: text, frame: frame(centre)))
        }
        return placed
    }

    /// What a press at `p` (screen points in the view's frame) lands on. The selected zone's own controls come first (the
    /// red ×, then its handles, its points, its + marks, the nearest one within reach), then the smallest zone under the
    /// point, else nothing.
    static func hit(at p: CGPoint, view: ViewGeometry, info: ControlLayout.ImageInfo, side: ControlLayout.Side,
                    layout: ControlLayout, cache: [String: ZoneGeometry],
                    selected: (id: String, geometry: ZoneGeometry)?, selectedPoint: Int?, lines: [LineTag] = []) -> Hit {
        let scale = view.imageScale(info)
        guard scale > 0 else { return .none }
        func frame(_ px: CGPoint) -> CGPoint { CGPoint(x: view.originX + px.x * scale, y: view.originY + px.y * scale) }
        func near(_ a: CGPoint, _ b: CGPoint, _ r: CGFloat) -> CGFloat? {
            let d = hypot(a.x - b.x, a.y - b.y)
            return d <= r ? d : nil
        }
        if let sel = selected {
            let g = sel.geometry
            if g.zone.shape == .polygon, let i = selectedPoint, g.outline.indices.contains(i) {
                let q = frame(g.outline[i])
                let x = CGPoint(x: q.x + Metrics.removeOffset.width, y: q.y + Metrics.removeOffset.height)
                if near(p, x, Metrics.removeHit) != nil { return .removeButton }
            }
            var best: (Hit, CGFloat)?
            func consider(_ h: Hit, _ d: CGFloat?) { if let d, best == nil || d < best!.1 { best = (h, d) } }
            let centre = frame(g.centre)
            let inBody = g.contains(CGPoint(x: (p.x - view.originX) / scale, y: (p.y - view.originY) / scale))
            for (h, pos) in handlePositions(of: g, turnGap: Double(Metrics.turnGap / scale)) {
                let at = frame(pos)
                guard let d = near(p, at, Metrics.handleHit) else { continue }
                // A crowded handle (inside its own reach of the centre) loses a press inside the body unless it is right on
                // the handle: otherwise the centre of a thin zone could only resize it. Outside the body the handle wins.
                let fromCentre = hypot(at.x - centre.x, at.y - centre.y)
                if fromCentre < Metrics.handleHit, inBody, d > min(Metrics.crowdedMargin, fromCentre / 2) { continue }
                consider(.handle(h), d)
            }
            if let b = best { return b.0 }
            if g.zone.shape == .polygon {
                for (i, pt) in g.outline.enumerated() { consider(.point(i), near(p, frame(pt), Metrics.pointHit)) }
                if let b = best { return b.0 }
                for (i, mid) in midpoints(of: g.outline).enumerated() { consider(.insert(i), near(p, frame(mid), Metrics.addHit)) }
                if let b = best { return b.0 }
            }
        }
        // The tags of the mirror lines come after the selected zone's own controls and before the zones, the nearest centre
        // winning where two overlap.
        let onTag = lines.filter { $0.frame.insetBy(dx: -Metrics.tagSlack, dy: -Metrics.tagSlack).contains(p) }
            .min { hypot($0.frame.midX - p.x, $0.frame.midY - p.y) < hypot($1.frame.midX - p.x, $1.frame.midY - p.y) }
        if let t = onTag { return .line(t.id) }
        let px = CGPoint(x: (p.x - view.originX) / scale, y: (p.y - view.originY) / scale)
        if let id = pick(at: px, side: side, layout: layout, cache: cache) { return .zone(id) }
        return .none
    }

    /// The name a hover shows: the light under the pointer `p` (screen points in the view's frame) when it is not selected (a
    /// selected light has its name written above it already), else nil.
    static func lightHoverName(at p: CGPoint, view: ViewGeometry, info: ControlLayout.ImageInfo, side: ControlLayout.Side,
                               layout: ControlLayout, cache: [String: ZoneGeometry], selected: Set<String>) -> String? {
        let scale = view.imageScale(info)
        guard scale > 0 else { return nil }
        let px = CGPoint(x: (p.x - view.originX) / scale, y: (p.y - view.originY) / scale)
        guard let id = pick(at: px, side: side, layout: layout, cache: cache), !selected.contains(id),
              let c = layout.zoneItem(id: id), c.isLight else { return nil }
        return c.label
    }

    /// Midpoint of every edge of a closed polygon: entry `i` lies between point `i` and the next one.
    static func midpoints(of pts: [CGPoint]) -> [CGPoint] {
        pts.indices.map { i in
            let a = pts[i], b = pts[(i + 1) % pts.count]
            return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        }
    }

    // MARK: The overlap line

    /// "Too close: A and B; C and D. They overlap, ..." for the pairs `ZoneOverlap.tooClose` found, or nil when none.
    /// `label` gives a control's label (never its id).
    static func tooCloseLine(_ pairs: [(String, String)], label: (String) -> String) -> String? {
        guard !pairs.isEmpty else { return nil }
        let list = pairs.map { "\(label($0.0)) and \(label($0.1))" }.joined(separator: "; ")
        return "Too close: \(list). They overlap, so both light together and a click there goes to the smaller zone."
    }
}
