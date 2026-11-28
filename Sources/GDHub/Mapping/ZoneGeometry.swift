import Foundation
import CoreGraphics

/// A control's zone worked out in the pixels of its view image, once per layout (the device keeps one per control and
/// rebuilds it only when the layout changes, never per 125 Hz frame).
///
/// Everything is in image pixels because x and y are fractions of different lengths: a circle is round only there.
/// For a control without a valid zone the numbers are exactly today's: a circle of `radius ?? defaultHotspotRadius`
/// times the image width at x * W, y * H, or, when `shape == "pill"`, a stadium 4r by 2r.
///
/// Generic on purpose: nothing here knows a control id or a particular view; views are keyed by `Side.rawValue` and
/// sized by `images.info(for:)`.
struct ZoneGeometry: Equatable {
    /// The zone that is drawn: the control's own when valid, else today's circle / pill rebuilt from x, y, radius, shape.
    let zone: Zone
    /// True when `zone` was rebuilt from x, y, radius and shape (the control has no valid zone of its own).
    let isLegacy: Bool
    /// The view image's width and height in pixels.
    let imageSize: CGSize
    /// The shape as a closed polygon (no repeated last point), in pixels. A circle has 48 points, a pill (stadium) two
    /// caps of 17 points, a rectangle four rounded corners, a polygon its own points.
    let outline: [CGPoint]
    /// Axis-aligned bounds of the shape in pixels: the frame of the hotspot, so frames, click areas, menu anchors and
    /// accessibility frames stay axis-aligned. For a circle exactly centre ± r, for an unturned pill exactly
    /// ± w/2 by ± h/2.
    let box: CGRect
    /// Circle / pill / rect: (cx * W, cy * H). Polygon: the area centroid, or the mean of the points when the area is
    /// below 1e-9 px².
    let centre: CGPoint
    /// Area in px² (of the outline polygon).
    let area: Double
    /// The centre as fractions of the image (what `x`, `y` are for a control without a zone); exactly x, y for a legacy
    /// control.
    let anchorX: Double
    let anchorY: Double
    /// What the geometry was built from; the cache keeps a geometry whose source did not change.
    fileprivate let source: Source

    var anchorFraction: (x: Double, y: Double) { (anchorX, anchorY) }

    /// Segments in a circle's outline, and per cap of a pill / per corner arc of a rectangle.
    static let circleSegments = 48
    static let capSegments = 16
    static let cornerSegments = 4
    /// A rectangle's corner radius as a fraction of its thickness. Shared with the drawing so the outline matches it.
    static let rectCorner = 0.15

    fileprivate struct Source: Hashable {
        var zone: Zone?
        var x: Double, y: Double
        var radius: Double
        var pill: Bool
        var width: Double, height: Double

        init(_ c: ControlLayout.Control, in layout: ControlLayout) {
            let info = layout.images.info(for: c.view)
            self.init(zone: c.validZone, x: c.x, y: c.y, radius: layout.radius(of: c), pill: c.isPill, width: info.width, height: info.height)
        }

        init(zone: Zone?, x: Double, y: Double, radius: Double, pill: Bool, width: Double, height: Double) {
            self.zone = zone; self.x = x; self.y = y; self.radius = radius; self.pill = pill; self.width = width; self.height = height
        }
    }

    init(control: ControlLayout.Control, in layout: ControlLayout) {
        self.init(source: Source(control, in: layout))
    }

    fileprivate init(source src: Source) {
        let legacy = src.zone == nil
        let z = src.zone ?? Self.legacyZone(x: src.x, y: src.y, radius: src.radius, pill: src.pill)
        let w = src.width, h = src.height
        let outline = Self.outline(of: z, width: w, height: h)
        var box = Self.bounds(of: outline)
        // Circles and pills have exact extents; the sampled outline can only fall short of them by a sliver.
        switch z.shape {
        case .circle:
            let r = z.r * w
            box = CGRect(x: z.cx * w - r, y: z.cy * h - r, width: 2 * r, height: 2 * r)
        case .pill:
            let pw = z.w * w, ph = z.h * w, rr = min(pw, ph) / 2, lx = max(pw / 2 - rr, 0)
            let hx = lx * abs(cos(z.rot)) + rr, hy = lx * abs(sin(z.rot)) + rr
            box = CGRect(x: z.cx * w - hx, y: z.cy * h - hy, width: 2 * hx, height: 2 * hy)
        case .rect, .polygon:
            break
        }
        let area = Self.area(of: outline)
        let centre: CGPoint
        let ax: Double, ay: Double
        if z.shape == .polygon {
            centre = Self.polygonCentre(outline)
            ax = w > 0 ? Double(centre.x) / w : 0
            ay = h > 0 ? Double(centre.y) / h : 0
        } else {
            centre = CGPoint(x: z.cx * w, y: z.cy * h)
            ax = z.cx; ay = z.cy
        }
        self.zone = z; self.isLegacy = legacy; self.imageSize = CGSize(width: w, height: h)
        self.outline = outline; self.box = box; self.centre = centre; self.area = area
        self.anchorX = ax; self.anchorY = ay; self.source = src
    }

    /// Today's zone for a control that has none: a circle of `radius`, or a pill twice as long as it is wide.
    static func legacyZone(x: Double, y: Double, radius r: Double, pill: Bool) -> Zone {
        pill ? .pill(cx: x, cy: y, w: 4 * r, h: 2 * r) : .circle(cx: x, cy: y, r: r)
    }

    // MARK: Outline

    /// The zone as a polygon in pixels of an image `width` by `height`.
    static func outline(of z: Zone, width W: Double, height H: Double) -> [CGPoint] {
        switch z.shape {
        case .polygon:
            return z.pts.compactMap { $0.count == 2 ? CGPoint(x: $0[0] * W, y: $0[1] * H) : nil }
        case .circle:
            let r = z.r * W, cx = z.cx * W, cy = z.cy * H, n = circleSegments
            return (0..<n).map { i in
                let a = Double(i) / Double(n) * 2 * .pi
                return CGPoint(x: cx + r * cos(a), y: cy + r * sin(a))
            }
        case .pill:
            let pw = z.w * W, ph = z.h * W, rr = min(pw, ph) / 2, lx = max(pw / 2 - rr, 0), n = capSegments
            var local: [CGPoint] = []
            for i in 0...n {                                   // right cap, top to bottom
                let a = -Double.pi / 2 + Double(i) / Double(n) * .pi
                local.append(CGPoint(x: lx + rr * cos(a), y: rr * sin(a)))
            }
            for i in 0...n {                                   // left cap, bottom to top
                let a = Double.pi / 2 + Double(i) / Double(n) * .pi
                local.append(CGPoint(x: -lx + rr * cos(a), y: rr * sin(a)))
            }
            return turned(local, by: z.rot, about: CGPoint(x: z.cx * W, y: z.cy * H))
        case .rect:
            let rw = z.w * W, rh = z.h * W, hw = rw / 2, hh = rh / 2, cr = min(rw, rh) * rectCorner, n = cornerSegments
            var local: [CGPoint] = []
            let corners: [(CGFloat, CGFloat, Double)] = [(hw - cr, -(hh - cr), -90), (hw - cr, hh - cr, 0),
                                                         (-(hw - cr), hh - cr, 90), (-(hw - cr), -(hh - cr), 180)]
            for (ox, oy, start) in corners {
                for i in 0...n {
                    let a = (start + Double(i) / Double(n) * 90) * .pi / 180
                    local.append(CGPoint(x: Double(ox) + cr * cos(a), y: Double(oy) + cr * sin(a)))
                }
            }
            return turned(local, by: z.rot, about: CGPoint(x: z.cx * W, y: z.cy * H))
        }
    }

    /// `local` points (relative to the centre) turned clockwise on screen by `angle` radians and moved to `centre`.
    private static func turned(_ local: [CGPoint], by angle: Double, about centre: CGPoint) -> [CGPoint] {
        let c = cos(angle), s = sin(angle)
        return local.map { CGPoint(x: centre.x + $0.x * c - $0.y * s, y: centre.y + $0.x * s + $0.y * c) }
    }

    static func bounds(of pts: [CGPoint]) -> CGRect {
        guard let f = pts.first else { return .zero }
        var x0 = f.x, y0 = f.y, x1 = f.x, y1 = f.y
        for p in pts { x0 = min(x0, p.x); y0 = min(y0, p.y); x1 = max(x1, p.x); y1 = max(y1, p.y) }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Area of a polygon (absolute value of the shoelace sum / 2).
    static func area(of pts: [CGPoint]) -> Double { abs(signedArea(pts)) }

    private static func signedArea(_ pts: [CGPoint]) -> Double {
        guard pts.count >= 3 else { return 0 }
        var s = 0.0
        var j = pts.count - 1
        for i in pts.indices {
            s += Double(pts[j].x) * Double(pts[i].y) - Double(pts[i].x) * Double(pts[j].y)
            j = i
        }
        return s / 2
    }

    /// The area centroid of a polygon; the mean of its points when its area is below 1e-9 px² (a line or a point).
    static func polygonCentre(_ pts: [CGPoint]) -> CGPoint {
        guard !pts.isEmpty else { return .zero }
        let a = signedArea(pts)
        if abs(a) < 1e-9 {
            let n = Double(pts.count)
            return CGPoint(x: pts.reduce(0.0) { $0 + Double($1.x) } / n, y: pts.reduce(0.0) { $0 + Double($1.y) } / n)
        }
        // Relative to the first point, which keeps the sums small for a zone far from the origin.
        let o = pts[0]
        var cx = 0.0, cy = 0.0
        var j = pts.count - 1
        for i in pts.indices {
            let xi = Double(pts[i].x - o.x), yi = Double(pts[i].y - o.y), xj = Double(pts[j].x - o.x), yj = Double(pts[j].y - o.y)
            let f = xj * yi - xi * yj
            cx += (xi + xj) * f; cy += (yi + yj) * f
            j = i
        }
        return CGPoint(x: Double(o.x) + cx / (6 * a), y: Double(o.y) + cy / (6 * a))
    }

    // MARK: Tests on points and zones

    /// True when the pixel point is inside the zone (a circle is tested exactly, anything else by its outline).
    func contains(_ p: CGPoint) -> Bool {
        guard box.insetBy(dx: -1e-9, dy: -1e-9).contains(p) else { return false }
        if zone.shape == .circle {
            let r = zone.r * Double(imageSize.width)
            return hypot(Double(p.x - centre.x), Double(p.y - centre.y)) <= r * (1 + 1e-9)
        }
        return Self.insideOutline(p, outline)
    }

    /// Even-odd test of a point against a polygon.
    static func insideOutline(_ p: CGPoint, _ poly: [CGPoint]) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in poly.indices {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    /// True when the two zones share any area: an edge of one crosses an edge of the other, or one has a vertex (or its
    /// centre) inside the other. Zones on different views are not comparable; callers only pair zones of one view.
    func overlaps(_ other: ZoneGeometry) -> Bool {
        guard box.intersects(other.box) else { return false }
        if edgesCross(other) { return true }
        if outline.contains(where: { other.contains($0) }) || other.outline.contains(where: { contains($0) }) { return true }
        // Two identical outlines have no crossing edges and every vertex on the boundary.
        return (contains(centre) && other.contains(centre)) || (other.contains(other.centre) && contains(other.centre))
    }

    /// True when `other` lies wholly inside this zone: every one of its points is inside and no edges cross.
    func fullyContains(_ other: ZoneGeometry) -> Bool {
        let slack = 1e-6
        guard box.insetBy(dx: -slack, dy: -slack).contains(other.box), !other.outline.isEmpty else { return false }
        guard other.outline.allSatisfy({ contains($0) }) else { return false }
        return !edgesCross(other)
    }

    /// True when an edge of this outline properly crosses an edge of the other (touching at an end does not count).
    private func edgesCross(_ other: ZoneGeometry) -> Bool {
        let a = outline, b = other.outline
        guard a.count >= 2, b.count >= 2 else { return false }
        var i0 = a.count - 1
        for i in a.indices {
            let p1 = a[i0], p2 = a[i]
            i0 = i
            // Skip edges that cannot reach the other box.
            if max(p1.x, p2.x) < other.box.minX || min(p1.x, p2.x) > other.box.maxX
                || max(p1.y, p2.y) < other.box.minY || min(p1.y, p2.y) > other.box.maxY { continue }
            var j0 = b.count - 1
            for j in b.indices {
                let q1 = b[j0], q2 = b[j]
                j0 = j
                if Self.segmentsCross(p1, p2, q1, q2) { return true }
            }
        }
        return false
    }

    private static func segmentsCross(_ p1: CGPoint, _ p2: CGPoint, _ q1: CGPoint, _ q2: CGPoint) -> Bool {
        func orient(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Double {
            Double((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x))
        }
        let o1 = orient(p1, p2, q1), o2 = orient(p1, p2, q2), o3 = orient(q1, q2, p1), o4 = orient(q1, q2, p2)
        return o1 * o2 < 0 && o3 * o4 < 0
    }

    // MARK: Cache

    /// One geometry per control id. A control whose zone, x, y, radius, shape and image did not change keeps its old
    /// geometry, so a label drag (which changes the layout on every pointer move) rebuilds nothing here.
    static func cache(for layout: ControlLayout?, reusing old: [String: ZoneGeometry] = [:]) -> [String: ZoneGeometry] {
        guard let layout else { return [:] }
        var out: [String: ZoneGeometry] = [:]
        let items = layout.zoneItems
        out.reserveCapacity(items.count)
        for c in items {
            let src = Source(c, in: layout)
            if let prior = old[c.id], prior.source == src { out[c.id] = prior } else { out[c.id] = ZoneGeometry(source: src) }
        }
        return out
    }
}

extension Zone {
    /// The zone after the owner picks another shape in the editor: fitted to the box of the current outline, centred on it.
    /// Circle r = max(w, h) / 2; pill w = max(w, 1.6 h), h = min(w, h); rectangle = the box; polygon = five points on the
    /// box's ellipse, one at the top. The result is not turned: it fits the axis-aligned box.
    static func converted(to shape: Shape, from g: ZoneGeometry) -> Zone {
        let W = Double(g.imageSize.width), H = Double(g.imageSize.height)
        let b = g.box
        let bw = Double(b.width), bh = Double(b.height)
        let cx = Double(b.midX) / W, cy = Double(b.midY) / H
        switch shape {
        case .circle:
            return .circle(cx: cx, cy: cy, r: max(bw, bh) / 2 / W)
        case .pill:
            return .pill(cx: cx, cy: cy, w: max(bw, bh * 1.6) / W, h: min(bw, bh) / W)
        case .rect:
            return .rect(cx: cx, cy: cy, w: bw / W, h: bh / W)
        case .polygon:
            let rx = bw / 2, ry = bh / 2, mx = Double(b.midX), my = Double(b.midY)
            return .polygon((0..<5).map { i in
                let a = -Double.pi / 2 + Double(i) / 5 * 2 * .pi
                return [(mx + rx * cos(a)) / W, (my + ry * sin(a)) / H]
            })
        }
    }
}

/// Which zones of one layout are "too close": on the same view, both placed, overlapping, and neither wholly inside the
/// other (a stick and its press are nested by design and never flagged). Generic: it keys views by `Side.rawValue` and
/// never names a control.
enum ZoneOverlap {
    /// Pairs of control ids in layout order. Pass the device's cache to avoid rebuilding the geometry.
    static func tooClose(_ layout: ControlLayout, geometry: [String: ZoneGeometry]? = nil) -> [(String, String)] {
        let geo = geometry ?? ZoneGeometry.cache(for: layout)
        var order: [String] = []
        var byView: [String: [ControlLayout.Control]] = [:]
        for c in layout.controls where c.placed != false {      // buttons only: a light sits under or beside a button by nature, never "too close"
            let key = c.view.rawValue
            if byView[key] == nil { order.append(key) }
            byView[key, default: []].append(c)
        }
        var out: [(String, String)] = []
        for key in order {
            let list = byView[key] ?? []
            for i in list.indices {
                for j in list.indices where j > i {
                    guard let a = geo[list[i].id], let b = geo[list[j].id] else { continue }
                    if a.overlaps(b), !a.fullyContains(b), !b.fullyContains(a) { out.append((list[i].id, list[j].id)) }
                }
            }
        }
        return out
    }
}

extension ControlLayout {
    /// The zone this control is drawn with: its own when valid, else today's circle (or pill) from x, y, radius, shape.
    /// Fractions, as in `Zone`.
    func zone(for control: Control) -> Zone {
        control.validZone ?? ZoneGeometry.legacyZone(x: control.x, y: control.y, radius: radius(of: control), pill: control.isPill)
    }

    /// The control's zone in image pixels, worked out now. The device caches these (`zoneGeometry`); use that in views.
    func geometry(of control: Control) -> ZoneGeometry { ZoneGeometry(control: control, in: self) }

    /// The point everything that used to read `x`, `y` should use, as fractions of the view image: the zone's centre.
    /// Exactly `(x, y)` for a control without a zone. Cheap: only a polygon needs any arithmetic.
    func anchor(of control: Control) -> (x: Double, y: Double) {
        guard let z = control.validZone, z.shape == .polygon else {
            let z = control.validZone
            return (z?.cx ?? control.x, z?.cy ?? control.y)
        }
        let info = images.info(for: control.view)
        let c = ZoneGeometry.polygonCentre(ZoneGeometry.outline(of: z, width: info.width, height: info.height))
        return (info.width > 0 ? Double(c.x) / info.width : 0, info.height > 0 ? Double(c.y) / info.height : 0)
    }
}
