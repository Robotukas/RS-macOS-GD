import XCTest
import SwiftUI
@testable import GDHub

/// Zones, phase Z2: everything the drawing reads from a control's zone. The pure helpers in `ZoneDrawing` are checked
/// against the formulas the views used before zones (copied into `Today` below from the code as it was), for every
/// control of the bundled layout and of the owner's layout, at two view scales: with no zone drawn the screen is as before.
final class ZoneDrawingTests: XCTestCase {
    typealias Control = ControlLayout.Control

    private let tol = 1e-9

    // MARK: Fixtures

    private func ownerLayout() throws -> ControlLayout {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/layouts/owner-layout-2026-11-27.json")
        return try JSONDecoder().decode(ControlLayout.self, from: Data(contentsOf: url))
    }

    private func bundled() throws -> ControlLayout { try XCTUnwrap(ControlLayout.loadFromBundle()) }

    private func layouts() throws -> [(name: String, layout: ControlLayout)] { [("bundled", try bundled()), ("owner", try ownerLayout())] }

    private func viewGeometry(_ layout: ControlLayout, _ side: ControlLayout.Side, imgW: CGFloat) -> ViewGeometry {
        let info = layout.images.info(for: side)
        return ViewGeometry(originX: layout.gutters(for: side).left * imgW, imgW: imgW, imgH: imgW / info.aspectRatio)
    }

    /// Two scales: about the natural size of a side view, and an odd large one.
    private let widths: [CGFloat] = [320, 713.3]

    private func assertPoint(_ a: CGPoint, _ b: CGPoint, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: tol, "\(what) x", file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: tol, "\(what) y", file: file, line: line)
    }

    private func control(_ id: String, view: ControlLayout.Side = .front, x: Double = 0.5, y: Double = 0.5, radius: Double? = nil,
                         zone: Zone? = nil, placed: Bool? = nil) -> Control {
        var c = Control(id: id, label: id, kind: .button, order: 1, view: view, x: x, y: y)
        c.radius = radius; c.zone = zone; c.placed = placed
        return c
    }

    // MARK: Today's formulas, copied from the code as it was before Z2

    private enum Today {
        /// ControllerSideView: the hotspot's centre and frame, and the menu anchor.
        static func hotspot(_ c: Control, _ layout: ControlLayout, _ v: ViewGeometry) -> (centre: CGPoint, w: CGFloat, h: CGFloat, menu: CGPoint) {
            let d = 2 * layout.radius(of: c) * v.imgW
            let hotspotW = c.isPill ? d * 2 : d
            let centre = CGPoint(x: v.originX + c.x * v.imgW, y: c.y * v.imgH)
            return (centre, hotspotW, d, CGPoint(x: centre.x - hotspotW / 2, y: centre.y + d / 2 + 4))
        }

        /// CalloutLayer.point / freePoint.
        static func point(_ c: Control, _ v: ViewGeometry) -> CGPoint {
            CGPoint(x: v.originX + c.x * v.imgW, y: v.originY + c.y * v.imgH)
        }

        static func freePoint(_ c: Control, _ layout: ControlLayout, _ v: ViewGeometry) -> CGPoint {
            let r = layout.radius(of: c)
            let dx = c.labelDx ?? 0
            let dy = c.labelDy ?? (r * v.imgW / v.imgH + 0.06)
            return CGPoint(x: v.originX + (c.x + dx) * v.imgW, y: v.originY + (c.y + dy) * v.imgH)
        }

        /// CalloutLayer.leaderPoints: where the leader leaves the control.
        static func leaderStart(_ c: Control, _ layout: ControlLayout, _ v: ViewGeometry, first: CGPoint) -> CGPoint {
            let centre = point(c, v)
            let r = layout.radius(of: c) * v.imgW
            let vec = CGVector(dx: first.x - centre.x, dy: first.y - centre.y)
            let len = max((vec.dx * vec.dx + vec.dy * vec.dy).squareRoot(), 1)
            return CGPoint(x: centre.x + vec.dx / len * r * 0.9, y: centre.y + vec.dy / len * r * 0.9)
        }

        /// CalloutLayer.computePlacements, one label column: y by control id.
        static func columnYs(_ controls: [Control], side: String, _ v: ViewGeometry, gap: CGFloat) -> [String: CGFloat] {
            let members = controls.filter { $0.labelSide == side }.sorted { $0.y < $1.y }
            guard !members.isEmpty else { return [:] }
            var ys = members.map { v.originY + $0.y * v.imgH }
            for i in 1..<ys.count where ys[i] < ys[i - 1] + gap { ys[i] = ys[i - 1] + gap }
            let bottom = v.originY + v.imgH - 10
            if let last = ys.last, last > bottom {
                ys[ys.count - 1] = bottom
                for i in stride(from: ys.count - 2, through: 0, by: -1) where ys[i] > ys[i + 1] - gap { ys[i] = ys[i + 1] - gap }
            }
            var out: [String: CGFloat] = [:]
            for (i, c) in members.enumerated() { out[c.id] = max(ys[i], 10) }
            return out
        }

        /// ControllerSideView: larger hotspots first.
        static func order(_ layout: ControlLayout, _ side: ControlLayout.Side) -> [Control] {
            layout.controls.filter { $0.view == side }.sorted { layout.radius(of: $0) > layout.radius(of: $1) }
        }
    }

    // MARK: Legacy equivalence (no zone drawn)

    func testLegacyHotspotFrameAndMenuAnchorEqualToday() throws {
        for (name, layout) in try layouts() {
            let cache = ZoneGeometry.cache(for: layout)
            for c in layout.controls {
                XCTAssertNil(c.zone, "\(name) \(c.id) has no zone")
                for w in widths {
                    let v = viewGeometry(layout, c.view, imgW: w)
                    let g = ZoneDrawing.geometry(of: c, layout: layout, cache: cache)
                    XCTAssertTrue(g.isLegacy)
                    let frame = ZoneDrawing.hotspotFrame(g, in: v)
                    let t = Today.hotspot(c, layout, v)
                    let what = "\(name) \(c.id) @\(w)"
                    XCTAssertEqual(frame.width, t.w, accuracy: tol, "\(what) width")
                    XCTAssertEqual(frame.height, t.h, accuracy: tol, "\(what) height")
                    assertPoint(CGPoint(x: frame.midX, y: frame.midY), t.centre, "\(what) position")
                    assertPoint(ZoneDrawing.menuAnchor(frame), t.menu, "\(what) menu anchor")
                }
            }
        }
    }

    func testLegacyFallsBackToLayoutGeometryWhenCacheIsEmpty() throws {
        let layout = try bundled()
        let cache = ZoneGeometry.cache(for: layout)
        for c in layout.controls {
            XCTAssertEqual(ZoneDrawing.geometry(of: c, layout: layout, cache: [:]), cache[c.id])
            let a = ZoneDrawing.anchor(of: c, layout: layout, cache: [:])
            let b = ZoneDrawing.anchor(of: c, layout: layout, cache: cache)
            XCTAssertEqual(a.x, b.x, accuracy: tol); XCTAssertEqual(a.y, b.y, accuracy: tol)
            XCTAssertEqual(b.x, c.x, accuracy: tol); XCTAssertEqual(b.y, c.y, accuracy: tol)
        }
    }

    func testLegacyFreePointEqualsToday() throws {
        for (name, layout) in try layouts() {
            let cache = ZoneGeometry.cache(for: layout)
            for original in layout.controls {
                // As stored, and with the default drop below the control (no label offsets).
                var bare = original
                bare.labelDx = nil; bare.labelDy = nil
                for c in [original, bare] {
                    for w in widths {
                        let v = viewGeometry(layout, c.view, imgW: w)
                        let g = ZoneDrawing.geometry(of: c, layout: layout, cache: cache)
                        let a = ZoneDrawing.anchor(of: c, layout: layout, cache: cache)
                        assertPoint(ZoneDrawing.freePoint(c, anchor: a, geometry: g, view: v), Today.freePoint(c, layout, v),
                                    "\(name) \(c.id) @\(w) free point")
                        assertPoint(v.toFrame(a.x, a.y), Today.point(c, v), "\(name) \(c.id) @\(w) point")
                    }
                }
            }
        }
    }

    func testLegacyLeaderStartEqualsToday() throws {
        for (name, layout) in try layouts() {
            let cache = ZoneGeometry.cache(for: layout)
            for c in layout.controls {
                for w in widths {
                    let v = viewGeometry(layout, c.view, imgW: w)
                    let centre = Today.point(c, v)
                    let g = ZoneDrawing.geometry(of: c, layout: layout, cache: cache)
                    let targets = [CGPoint(x: -60, y: centre.y + 33), CGPoint(x: v.imgW + 80, y: v.imgH + 40),
                                   CGPoint(x: centre.x + 0.3, y: centre.y - 0.2), centre,
                                   CGPoint(x: centre.x, y: centre.y - 90)]
                    for first in targets {
                        let got = ZoneDrawing.leaderStart(geometry: g, view: v, centre: centre, toward: first, legacyRadius: layout.radius(of: c))
                        assertPoint(got, Today.leaderStart(c, layout, v, first: first), "\(name) \(c.id) @\(w) leader start")
                    }
                }
            }
        }
    }

    func testLegacyColumnStackingEqualsToday() throws {
        for (name, layout) in try layouts() {
            let cache = ZoneGeometry.cache(for: layout)
            for side in ControlLayout.Side.allCases {
                let controls = layout.controls.filter { $0.view == side }
                for label in ["left", "right"] {
                    for w in widths {
                        for gap in [CGFloat(14), 20, 32] {
                            let v = viewGeometry(layout, side, imgW: w)
                            let members = controls.filter { $0.labelSide == label }
                            let got = ZoneDrawing.columnYs(members.map { (id: $0.id, anchorY: ZoneDrawing.anchor(of: $0, layout: layout, cache: cache).y) },
                                                           view: v, gap: gap)
                            let want = Today.columnYs(controls, side: label, v, gap: gap)
                            XCTAssertEqual(got.count, want.count, "\(name) \(side) \(label)")
                            for m in got { XCTAssertEqual(m.y, try XCTUnwrap(want[m.id]), accuracy: tol, "\(name) \(side) \(label) \(m.id) @\(w) gap \(gap)") }
                            // And the order is the same list, top to bottom.
                            XCTAssertEqual(got.map(\.id), members.sorted { $0.y < $1.y }.map(\.id))
                        }
                    }
                }
            }
        }
    }

    func testLegacyDrawOrderMatchesTodayAndKeepsHitPriorityOfOverlaps() throws {
        for (name, layout) in try layouts() {
            let cache = ZoneGeometry.cache(for: layout)
            for side in ControlLayout.Side.allCases {
                let now = ZoneDrawing.drawOrder(layout: layout, side: side, cache: cache)
                let before = Today.order(layout, side)
                XCTAssertEqual(Set(now.map(\.id)), Set(before.map(\.id)), "\(name) \(side) draws the same controls")
                // Circles order as they did by radius (a pill's area is not its radius: it is checked pairwise below).
                XCTAssertEqual(now.filter { !$0.isPill }.map(\.id), before.filter { !$0.isPill }.map(\.id), "\(name) \(side)")
                // Wherever two zones overlap, the same one is on top as before.
                for i in before.indices {
                    for j in before.indices where j > i {
                        let a = before[i], b = before[j]
                        guard let ga = cache[a.id], let gb = cache[b.id], ga.overlaps(gb) else { continue }
                        let ia = now.firstIndex { $0.id == a.id }!, ib = now.firstIndex { $0.id == b.id }!
                        XCTAssertLessThan(ia, ib, "\(name) \(a.id) stays under \(b.id)")
                    }
                }
            }
        }
    }

    func testEveryLegacyControlKeepsTheBaseLoupeZoom() throws {
        for (name, layout) in try layouts() {
            let cache = ZoneGeometry.cache(for: layout)
            for c in layout.controls {
                let info = layout.images.info(for: c.view)
                XCTAssertEqual(ZoneDrawing.loupeZoom(box: try XCTUnwrap(cache[c.id]).box, imageWidth: info.width), 3.2, accuracy: tol, "\(name) \(c.id)")
            }
        }
    }

    // MARK: Zones

    func testZonedCircleMovedAwayMovesAnchorFrameFreePointAndLeaderStart() throws {
        var layout = try bundled()
        let i = try XCTUnwrap(layout.controls.firstIndex { $0.id == "a" })
        var c = layout.controls[i]
        c.labelDx = nil; c.labelDy = nil
        c.zone = .circle(cx: 0.8, cy: 0.3, r: 0.05)       // the old x, y are far from here
        layout.controls[i] = c
        let cache = ZoneGeometry.cache(for: layout)
        let v = viewGeometry(layout, c.view, imgW: 500)
        let g = ZoneDrawing.geometry(of: c, layout: layout, cache: cache)
        XCTAssertFalse(g.isLegacy)

        let a = ZoneDrawing.anchor(of: c, layout: layout, cache: cache)
        XCTAssertEqual(a.x, 0.8, accuracy: tol); XCTAssertEqual(a.y, 0.3, accuracy: tol)
        let direct = layout.anchor(of: c)
        XCTAssertEqual(direct.x, 0.8, accuracy: tol); XCTAssertEqual(direct.y, 0.3, accuracy: tol)

        let frame = ZoneDrawing.hotspotFrame(g, in: v)
        assertPoint(CGPoint(x: frame.midX, y: frame.midY), v.toFrame(0.8, 0.3), "frame centre")
        XCTAssertEqual(frame.width, 2 * 0.05 * 500, accuracy: tol)
        assertPoint(ZoneDrawing.menuAnchor(frame), CGPoint(x: frame.minX, y: frame.maxY + 4), "menu")

        let fp = ZoneDrawing.freePoint(c, anchor: a, geometry: g, view: v)
        let info = layout.images.info(for: c.view)
        assertPoint(fp, v.toFrame(0.8, 0.3 + 0.05 * info.width / info.height + 0.06), "free point drops below the zone")
        XCTAssertNotEqual(fp.x, Today.freePoint(c, layout, v).x, "it no longer drops from the old x")

        // The leader leaves 0.9 radii from the new centre, toward the label.
        let centre = v.toFrame(a.x, a.y)
        let start = ZoneDrawing.leaderStart(geometry: g, view: v, centre: centre, toward: CGPoint(x: centre.x + 200, y: centre.y), legacyRadius: 0)
        assertPoint(start, CGPoint(x: centre.x + 0.9 * 0.05 * 500, y: centre.y), "leader start on the zoned circle")
    }

    func testLeaderStartTrimsToAPolygonOutline() throws {
        // A square 134 by 96 px on the 670 by 480 front image, centred on (0.5, 0.5).
        var layout = try bundled()
        let i = try XCTUnwrap(layout.controls.firstIndex { $0.id == "a" })
        layout.controls[i].zone = .polygon([[0.4, 0.4], [0.6, 0.4], [0.6, 0.6], [0.4, 0.6]])
        let c = layout.controls[i]
        let cache = ZoneGeometry.cache(for: layout)
        let g = ZoneDrawing.geometry(of: c, layout: layout, cache: cache)
        let v = ViewGeometry(originX: 0, imgW: 670, imgH: 480)       // scale 1: pixels are points
        let centre = v.toFrame(0.5, 0.5)
        assertPoint(centre, CGPoint(x: 335, y: 240), "centre")

        let right = ZoneDrawing.leaderStart(geometry: g, view: v, centre: centre, toward: CGPoint(x: 900, y: 240), legacyRadius: 0.045)
        assertPoint(right, CGPoint(x: 335 + 0.9 * 67, y: 240), "right edge is 67 px away")
        let up = ZoneDrawing.leaderStart(geometry: g, view: v, centre: centre, toward: CGPoint(x: 335, y: 0), legacyRadius: 0.045)
        assertPoint(up, CGPoint(x: 335, y: 240 - 0.9 * 48), "top edge is 48 px away")
        // Toward a corner direction (1, 1): the horizontal edge at 48 px is met first, at t = 48 * sqrt 2.
        let diag = ZoneDrawing.leaderStart(geometry: g, view: v, centre: centre, toward: CGPoint(x: 435, y: 340), legacyRadius: 0.045)
        let t = 48 * 2.0.squareRoot()
        assertPoint(diag, CGPoint(x: 335 + 0.9 * t / 2.0.squareRoot(), y: 240 + 0.9 * t / 2.0.squareRoot()), "diagonal")
        // A view scaled by half trims at half the distance.
        let half = ViewGeometry(originX: 10, imgW: 335, imgH: 240)
        let hc = half.toFrame(0.5, 0.5)
        let hr = ZoneDrawing.leaderStart(geometry: g, view: half, centre: hc, toward: CGPoint(x: 900, y: hc.y), legacyRadius: 0.045)
        assertPoint(hr, CGPoint(x: hc.x + 0.9 * 33.5, y: hc.y), "scaled view")
        // Never the legacy radius formula for a zoned control; a leader that points at the centre stays at the centre.
        XCTAssertNotEqual(right.x, centre.x + 0.9 * 0.045 * 670, accuracy: 1)
        assertPoint(ZoneDrawing.leaderStart(geometry: g, view: v, centre: centre, toward: centre, legacyRadius: 0.045), centre, "degenerate")
    }

    func testPolygonAnchorIsTheCentroidFromTheCacheAndFromTheLayout() throws {
        var layout = try bundled()
        let i = try XCTUnwrap(layout.controls.firstIndex { $0.id == "a" })
        layout.controls[i].zone = .polygon([[0.1, 0.1], [0.7, 0.1], [0.1, 0.4]])   // a right triangle: centroid at the thirds
        let c = layout.controls[i]
        let cache = ZoneGeometry.cache(for: layout)
        let a = ZoneDrawing.anchor(of: c, layout: layout, cache: cache)
        XCTAssertEqual(a.x, 0.3, accuracy: 1e-9); XCTAssertEqual(a.y, 0.2, accuracy: 1e-9)
        let b = layout.anchor(of: c)
        XCTAssertEqual(a.x, b.x, accuracy: 1e-12); XCTAssertEqual(a.y, b.y, accuracy: 1e-12)
        // The label column sorts by this centre, not by the stale y.
        let cols = ZoneDrawing.columnYs([(id: "a", anchorY: a.y), (id: "other", anchorY: 0.25)], view: viewGeometry(layout, .front, imgW: 500), gap: 1)
        XCTAssertEqual(cols.map(\.id), ["a", "other"])
    }

    func testAreaOrderPutsASmallZoneAfterABigOne() throws {
        var layout = try bundled()
        var small = control("small", x: 0.5, y: 0.5, radius: 0.01)
        var big = control("big", x: 0.5, y: 0.5, radius: 0.01)
        small.zone = .circle(cx: 0.5, cy: 0.5, r: 0.03)
        big.zone = .rect(cx: 0.5, cy: 0.5, w: 0.5, h: 0.3)
        let plain = control("plain", x: 0.1, y: 0.1, radius: 0.1)               // un-zoned, radius 0.1: bigger than `small`
        layout.controls = [small, plain, big]
        let order = ZoneDrawing.drawOrder(layout: layout, side: .front, cache: ZoneGeometry.cache(for: layout)).map(\.id)
        XCTAssertEqual(order, ["big", "plain", "small"], "largest first: the small zone is drawn last, on top")
        // Equal areas keep layout order.
        layout.controls = [control("p", x: 0.2, radius: 0.05), control("q", x: 0.4, radius: 0.05), control("r", x: 0.6, radius: 0.05)]
        XCTAssertEqual(ZoneDrawing.drawOrder(layout: layout, side: .front, cache: ZoneGeometry.cache(for: layout)).map(\.id), ["p", "q", "r"])
    }

    func testUnplacedControlsAreSkippedByTheSideViewAndByDevFocus() throws {
        var layout = try bundled()
        let cache0 = ZoneGeometry.cache(for: layout)
        XCTAssertTrue(ZoneDrawing.drawOrder(layout: layout, side: .front, cache: cache0).contains { $0.id == "a" })
        layout.controls[layout.controls.firstIndex { $0.id == "a" }!].placed = false
        layout.controls[layout.controls.firstIndex { $0.id == "dpad_up" }!].placed = false
        let drawn = ZoneDrawing.drawOrder(layout: layout, side: .front, cache: ZoneGeometry.cache(for: layout)).map(\.id)
        XCTAssertFalse(drawn.contains("a")); XCTAssertFalse(drawn.contains("dpad_up"))
        XCTAssertTrue(drawn.contains("b"))

        // Everything unplaced on a view: nothing drawn there.
        var gone = try bundled()
        for i in gone.controls.indices where gone.controls[i].view == .back { gone.controls[i].placed = false }
        XCTAssertTrue(ZoneDrawing.drawOrder(layout: gone, side: .back, cache: ZoneGeometry.cache(for: gone)).isEmpty)

        // Developer focus: a wanted control on the left side, its linked output on the front.
        let overlay = DevOverlay(highlights: ["lb": .wanted, "dpad_up": .linked], isRunning: true)
        let both = try bundled()
        XCTAssertEqual(DevFocus.sides(overlay: overlay, layout: both), [.sideLeft, .front])
        var linkedGone = both
        linkedGone.controls[linkedGone.controls.firstIndex { $0.id == "dpad_up" }!].placed = false
        XCTAssertEqual(DevFocus.sides(overlay: overlay, layout: linkedGone), [.sideLeft], "an unplaced linked control adds no view")
        var wantedGone = both
        wantedGone.controls[wantedGone.controls.firstIndex { $0.id == "lb" }!].placed = false
        XCTAssertEqual(DevFocus.sides(overlay: overlay, layout: wantedGone), [], "an unplaced wanted control shows the grid")
    }

    func testLoupeZoomIsLoweredForABigZone() throws {
        var layout = try bundled()
        let i = try XCTUnwrap(layout.controls.firstIndex { $0.id == "a" })
        layout.controls[i].zone = .rect(cx: 0.5, cy: 0.5, w: 0.6, h: 0.3)           // 402 px wide on a 670 px image
        let g = ZoneGeometry.cache(for: layout)["a"]!
        let info = layout.images.info(for: .front)
        let zoom = ZoneDrawing.loupeZoom(box: g.box, imageWidth: info.width)
        XCTAssertLessThan(zoom, 3.2)
        let onLoupe = g.box.width / info.width * 200 * zoom
        XCTAssertEqual(onLoupe, 180, accuracy: 1e-6, "the larger side takes nine tenths of the 200 pt loupe")
        XCTAssertLessThanOrEqual(onLoupe, 200)
        // A small zone keeps the base zoom; a degenerate box does too.
        XCTAssertEqual(ZoneDrawing.loupeZoom(box: CGRect(x: 0, y: 0, width: 20, height: 20), imageWidth: 670), 3.2)
        XCTAssertEqual(ZoneDrawing.loupeZoom(box: .zero, imageWidth: 670), 3.2)
    }

    // MARK: ZoneShape

    private func shapeBounds(_ zone: Zone?, x: Double = 0.5, y: Double = 0.5, radius: Double? = 0.05, pill: Bool = false) throws -> (CGRect, CGRect, Path) {
        var layout = try bundled()
        var c = control("z", x: x, y: y, radius: radius, zone: zone)
        if pill { c.shape = "pill" }
        layout.controls = [c]
        let g = layout.geometry(of: c)
        let frame = CGRect(x: 30, y: 40, width: g.box.width * 0.5, height: g.box.height * 0.5)
        let path = ZoneShape(geometry: g).path(in: frame)
        return (frame, path.cgPath.boundingBoxOfPath, path)
    }

    func testZoneShapeFillsItsBoxFrame() throws {
        let zones: [Zone?] = [nil, .circle(cx: 0.3, cy: 0.6, r: 0.04), .pill(cx: 0.5, cy: 0.5, w: 0.2, h: 0.06, rot: 0.5),
                              .pill(cx: 0.5, cy: 0.5, w: 0.2, h: 0.06), .rect(cx: 0.4, cy: 0.4, w: 0.2, h: 0.1, rot: 1.0),
                              .polygon([[0.1, 0.1], [0.5, 0.2], [0.3, 0.6], [0.05, 0.4], [0.02, 0.2]])]
        for z in zones {
            let (frame, bounds, _) = try shapeBounds(z)
            XCTAssertEqual(bounds.minX, frame.minX, accuracy: 0.6, "\(String(describing: z?.shape))")
            XCTAssertEqual(bounds.minY, frame.minY, accuracy: 0.6, "\(String(describing: z?.shape))")
            XCTAssertEqual(bounds.width, frame.width, accuracy: 0.6, "\(String(describing: z?.shape))")
            XCTAssertEqual(bounds.height, frame.height, accuracy: 0.6, "\(String(describing: z?.shape))")
        }
    }

    func testLegacyPillIsTodaysCapsuleAndLegacyCircleIsTheEllipse() throws {
        let (frame, _, pillPath) = try shapeBounds(nil, pill: true)
        XCTAssertEqual(pillPath, Capsule().path(in: frame))
        let (cframe, _, circlePath) = try shapeBounds(nil)
        XCTAssertEqual(circlePath, Path(ellipseIn: cframe))
        XCTAssertEqual(cframe.width, cframe.height, accuracy: 1e-9)
    }

    func testViewGeometryMapsFractionsBothWays() {
        let v = ViewGeometry(originX: 20, imgW: 400, imgH: 300)
        assertPoint(v.toFrame(0.25, 0.5), CGPoint(x: 120, y: 150), "toFrame")
        let f = v.toFraction(CGPoint(x: 120, y: 150))
        XCTAssertEqual(f.0, 0.25, accuracy: tol); XCTAssertEqual(f.1, 0.5, accuracy: tol)
        XCTAssertEqual(v.origin, CGPoint(x: 20, y: 0)); XCTAssertEqual(v.size, CGSize(width: 400, height: 300))
    }
}
