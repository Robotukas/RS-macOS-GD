import SwiftUI

/// The coordinate maths one drawn view shares between the label layer and (in Z3) the zone editor: where the view image
/// sits inside the framed area and how fractions of the image map to points and back.
struct ViewGeometry: Equatable {
    /// Where the image's left edge is inside the framed area (the left gutter); the top is `originY` (0 for a drawn view).
    var originX: CGFloat
    var originY: CGFloat = 0
    /// The image as drawn, in points.
    var imgW: CGFloat
    var imgH: CGFloat

    init(originX: CGFloat, originY: CGFloat = 0, imgW: CGFloat, imgH: CGFloat) {
        self.originX = originX; self.originY = originY; self.imgW = imgW; self.imgH = imgH
    }

    init(origin: CGPoint, size: CGSize) { self.init(originX: origin.x, originY: origin.y, imgW: size.width, imgH: size.height) }

    var origin: CGPoint { CGPoint(x: originX, y: originY) }
    var size: CGSize { CGSize(width: imgW, height: imgH) }

    func toFrame(_ fx: Double, _ fy: Double) -> CGPoint {
        CGPoint(x: originX + fx * imgW, y: originY + fy * imgH)
    }

    func toFraction(_ p: CGPoint) -> (Double, Double) {
        ((p.x - originX) / imgW, (p.y - originY) / imgH)
    }

    /// Points per image pixel (the same for both axes: the image keeps its aspect ratio).
    func imageScale(_ info: ControlLayout.ImageInfo) -> CGFloat { info.width > 0 ? imgW / info.width : 1 }
}

/// What the drawn views work out from a control's zone, as pure functions so legacy equivalence and the new shapes can be
/// tested without a window. Nothing here builds a geometry: callers pass the device's cache (`device.zoneGeometry`).
enum ZoneDrawing {
    // MARK: Geometry and anchor

    /// The control's cached geometry; worked out on the spot only when the cache has no entry for it.
    static func geometry(of c: ControlLayout.Control, layout: ControlLayout, cache: [String: ZoneGeometry]) -> ZoneGeometry {
        cache[c.id] ?? layout.geometry(of: c)
    }

    /// `layout.anchor(of:)` from the cache: the zone's centre as fractions of the view image (exactly x, y when un-zoned).
    static func anchor(of c: ControlLayout.Control, layout: ControlLayout, cache: [String: ZoneGeometry]) -> (x: Double, y: Double) {
        if let g = cache[c.id] { return (g.anchorX, g.anchorY) }
        return layout.anchor(of: c)
    }

    // MARK: The side view

    /// The controls a side view draws: on that view and placed, largest zone first so a smaller zone is on top of it and
    /// wins a click in an overlap (an un-zoned control orders as it did by radius). Zones of equal area keep layout order.
    static func drawOrder(layout: ControlLayout, side: ControlLayout.Side, cache: [String: ZoneGeometry]) -> [ControlLayout.Control] {
        ordered(layout.controls, layout: layout, side: side, cache: cache)      // buttons only: the live hotspots and callouts never see a light
    }

    /// The same for the editor's pick and edit layer: the zone items, buttons and lights.
    static func zoneDrawOrder(layout: ControlLayout, side: ControlLayout.Side, cache: [String: ZoneGeometry]) -> [ControlLayout.Control] {
        ordered(layout.zoneItems, layout: layout, side: side, cache: cache)
    }

    private static func ordered(_ all: [ControlLayout.Control], layout: ControlLayout, side: ControlLayout.Side,
                                cache: [String: ZoneGeometry]) -> [ControlLayout.Control] {
        let items = all.filter { $0.view == side && $0.isPlaced }
            .enumerated().map { (index: $0.offset, control: $0.element, area: geometry(of: $0.element, layout: layout, cache: cache).area) }
        return items.sorted { a, b in
            if abs(a.area - b.area) > 1e-9 * max(a.area, b.area) { return a.area > b.area }
            return a.index < b.index
        }.map(\.control)
    }

    // MARK: Lights in the editor

    /// How the edit layer fills a light: its current colour at half strength, or (unlit) a dark fill at a quarter.
    struct LightEditFill: Equatable {
        /// nil: the dark fill of an unlit light.
        var color: LightRGB?
        var opacity: Double
    }

    static let litLightOpacity = 0.5
    static let unlitLightOpacity = 0.25

    /// The fill of a light in the edit layer from what it shows now (nil: it shows nothing).
    static func lightEditFill(_ paint: LightPaint?) -> LightEditFill {
        paint.map { LightEditFill(color: $0.color, opacity: litLightOpacity) } ?? LightEditFill(color: nil, opacity: unlitLightOpacity)
    }

    /// The placed lights of a view, in the editor's draw order.
    static func editLights(layout: ControlLayout, side: ControlLayout.Side, cache: [String: ZoneGeometry]) -> [ControlLayout.Control] {
        zoneDrawOrder(layout: layout, side: side, cache: cache).filter(\.isLight)
    }

    /// The lights whose name is written above them: the selected ones only (the others show it on hover).
    static func lightsNamed(_ lights: [ControlLayout.Control], selected: Set<String>) -> [ControlLayout.Control] {
        lights.filter { selected.contains($0.id) }
    }

    /// Where a selected light's name is centred, in the side view's coordinates: above the zone's box, and above the turn
    /// handle too when the zone has one (`turnGap` points over the top edge, a handle's radius more). Kept inside the view.
    static func lightNameCentre(zoneFrame f: CGRect, hasTurnHandle: Bool, frameSize: CGSize, nameSize: CGSize = CGSize(width: 0, height: 14)) -> CGPoint {
        let lift = hasTurnHandle ? ZoneEditModel.Metrics.turnGap + ZoneEditModel.Metrics.handleRadius + 4 : 4
        let y = max(f.minY - lift - nameSize.height / 2, nameSize.height / 2)
        let half = nameSize.width / 2
        let x = frameSize.width > 0 ? min(max(f.midX, half), max(frameSize.width - half, half)) : f.midX
        return CGPoint(x: x, y: y)
    }

    /// The accessibility label and id of a zone in the edit layer: "Profile light (G3), light" / `zones.light.<id>`, and
    /// "G3 zone" / `zones.zone.<id>` for a button.
    static func zoneAccessibility(_ c: ControlLayout.Control) -> (label: String, id: String) {
        c.isLight ? ("\(c.label), light", "zones.light.\(c.id)") : ("\(c.label) zone", "zones.zone.\(c.id)")
    }

    /// The hotspot's frame in the side view's coordinates: the zone's box times the image scale.
    static func hotspotFrame(_ g: ZoneGeometry, in view: ViewGeometry) -> CGRect {
        let s = view.imgW / max(g.imageSize.width, 1)
        return CGRect(x: view.originX + g.box.minX * s, y: view.originY + g.box.minY * s, width: g.box.width * s, height: g.box.height * s)
    }

    /// Where the remap menu's top left goes: the frame's left edge, 4 points under its bottom.
    static func menuAnchor(_ frame: CGRect) -> CGPoint { CGPoint(x: frame.minX, y: frame.maxY + 4) }

    // MARK: Labels and leaders

    /// Where a label with no stored position goes: the offset from the zone centre, by default straight below the zone's box.
    static func freePoint(_ c: ControlLayout.Control, anchor a: (x: Double, y: Double), geometry g: ZoneGeometry, view: ViewGeometry) -> CGPoint {
        let imageH = max(Double(g.imageSize.height), 1)
        let dx = c.labelDx ?? 0
        let dy = c.labelDy ?? (Double(g.box.maxY - g.centre.y) / imageH + 0.06)
        return view.toFrame(a.x + dx, a.y + dy)
    }

    /// Y positions (frame coordinates) of one label column: ordered by the controls' anchors, pushed apart by `gap`,
    /// pulled up from the bottom edge, never above 10. Today's stacking, keyed on the zone centre instead of `y`.
    static func columnYs(_ members: [(id: String, anchorY: Double)], view: ViewGeometry, gap: CGFloat) -> [(id: String, y: CGFloat)] {
        let sorted = members.sorted { $0.anchorY < $1.anchorY }
        guard !sorted.isEmpty else { return [] }
        var ys = sorted.map { view.originY + $0.anchorY * view.imgH }
        for i in 1..<ys.count where ys[i] < ys[i - 1] + gap { ys[i] = ys[i - 1] + gap }
        let bottom = view.originY + view.imgH - 10
        if let last = ys.last, last > bottom {
            ys[ys.count - 1] = bottom
            for i in stride(from: ys.count - 2, through: 0, by: -1) where ys[i] > ys[i + 1] - gap { ys[i] = ys[i + 1] - gap }
        }
        return sorted.enumerated().map { (id: $0.element.id, y: max(ys[$0.offset], 10)) }
    }

    /// Where a leader leaves the control. `centre` is the zone centre in frame coordinates and `first` the leader's next
    /// point. An un-zoned control keeps today's formula (0.9 of its radius, pills too); a zoned one starts at 0.9 of the
    /// distance from its centre to where the ray toward `first` meets its outline.
    static func leaderStart(geometry g: ZoneGeometry, view: ViewGeometry, centre: CGPoint, toward first: CGPoint, legacyRadius: Double) -> CGPoint {
        let v = CGVector(dx: first.x - centre.x, dy: first.y - centre.y)
        if g.isLegacy {
            let r = legacyRadius * view.imgW
            let len = max((v.dx * v.dx + v.dy * v.dy).squareRoot(), 1)
            return CGPoint(x: centre.x + v.dx / len * r * 0.9, y: centre.y + v.dy / len * r * 0.9)
        }
        let len = (v.dx * v.dx + v.dy * v.dy).squareRoot()
        guard len > 1e-9 else { return centre }
        let ux = v.dx / len, uy = v.dy / len
        guard let t = distanceToOutline(g, view: view, from: centre, direction: CGVector(dx: ux, dy: uy)) else { return centre }
        return CGPoint(x: centre.x + ux * t * 0.9, y: centre.y + uy * t * 0.9)
    }

    /// Distance along the unit `direction` from `centre` (frame coordinates) to the first point where the ray meets the
    /// zone's outline; nil when it never does.
    static func distanceToOutline(_ g: ZoneGeometry, view: ViewGeometry, from centre: CGPoint, direction d: CGVector) -> CGFloat? {
        let s = view.imgW / max(g.imageSize.width, 1)
        if g.zone.shape == .circle { return g.zone.r * g.imageSize.width * s }    // exact, the centre is the circle's
        let pts = g.outline.map { CGPoint(x: view.originX + $0.x * s, y: view.originY + $0.y * s) }
        guard pts.count >= 2 else { return nil }
        var best: CGFloat?
        var j = pts.count - 1
        for i in pts.indices {
            let a = pts[j], b = pts[i]
            j = i
            // centre + t d = a + u (b - a)
            let ex = b.x - a.x, ey = b.y - a.y
            let denom = d.dx * ey - d.dy * ex
            guard abs(denom) > 1e-12 else { continue }
            let ax = a.x - centre.x, ay = a.y - centre.y
            let t = (ax * ey - ay * ex) / denom
            let u = (ax * d.dy - ay * d.dx) / denom
            if t > 1e-9, u >= -1e-9, u <= 1 + 1e-9, best == nil || t < best! { best = t }
        }
        return best
    }

    // MARK: Loupe

    /// The loupe's zoom: `base`, lowered when the zone's box at that zoom would not fit in the loupe (the larger side may
    /// take up to nine tenths of it).
    static func loupeZoom(box: CGRect, imageWidth: Double, base: CGFloat = 3.2) -> CGFloat {
        let widest = max(box.width, box.height)
        guard widest > 0, imageWidth > 0 else { return base }
        return min(base, 0.9 * CGFloat(imageWidth) / widest)
    }
}
