import XCTest
import SwiftUI
@testable import GDHub

/// Zones, phase Z3: the editor's logic. `ZoneEditModel` is checked as pure functions on a zone and a drag in pixels; the
/// device's actions (shape, reset, points, Redraw, Undo) and the layer's press / drag / release run on a device that holds a
/// small layout. Every file lands in the unit tests' throw-away support folder (`MappingStore.testSupportDirectory`), never
/// in the owner's real one; the tests skip themselves when that is not the folder in use.
@MainActor
final class ZoneEditorTests: XCTestCase {
    typealias Control = ControlLayout.Control
    typealias Model = ZoneEditModel

    override func setUpWithError() throws {
        try XCTSkipUnless(Self.folderIsThrowAway, "the layout folder is not the unit tests' throw-away folder")
        Self.wipeLayoutFiles()
    }

    override func tearDown() { if Self.folderIsThrowAway { Self.wipeLayoutFiles() } }

    private static var folderIsThrowAway: Bool {
        ControlLayout.userLayoutURL.standardizedFileURL.path.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path)
    }

    private static func wipeLayoutFiles() {
        let fm = FileManager.default
        for u in [ControlLayout.userLayoutURL, ControlLayout.preEditSnapshotURL, ControlLayout.backupsDirectory] {
            try? fm.removeItem(at: u)
        }
    }

    // MARK: Helpers

    /// Front view of the bundled layout: 670 x 480.
    private let W = 670.0, H = 480.0
    private var size: CGSize { CGSize(width: W, height: H) }
    /// The view drawn at its natural size (one point per pixel) and at half of it.
    private var natural: ViewGeometry { ViewGeometry(originX: 0, imgW: 670, imgH: 480) }
    private var half: ViewGeometry { ViewGeometry(originX: 30, originY: 10, imgW: 335, imgH: 240) }

    private func control(_ id: String, view: ControlLayout.Side = .front, x: Double = 0.5, y: Double = 0.5, radius: Double? = nil,
                         zone: Zone? = nil, placed: Bool? = nil, order: Int = 1) -> Control {
        var c = Control(id: id, label: id.uppercased(), kind: .button, order: order, view: view, x: x, y: y)
        c.radius = radius; c.zone = zone; c.placed = placed
        return c
    }

    private func layout(_ controls: [Control]) throws -> ControlLayout {
        var l = try XCTUnwrap(ControlLayout.loadFromBundle())
        l.controls = controls
        return l
    }

    private func device(_ controls: [Control]) throws -> EnvisionProDevice {
        EnvisionProDevice(layout: try layout(controls), store: MappingStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("zone-editor-\(UUID().uuidString).json")))
    }

    /// A device that is editing with Zones showing and `id` selected.
    private func zonesDevice(_ controls: [Control], selected id: String? = nil) throws -> EnvisionProDevice {
        let d = try device(controls)
        d.beginEditingLayout()
        XCTAssertTrue(d.editor.isEditing)
        d.editor.switchTarget(.zones)
        if let id { d.selectZone(id) }
        return d
    }

    private func geometry(_ z: Zone) throws -> ZoneGeometry {
        let l = try layout([control("z", zone: z)])
        return l.geometry(of: l.controls[0])
    }

    private func square() -> Zone { .polygon([[0.1, 0.1], [0.2, 0.1], [0.2, 0.2], [0.1, 0.2]]) }

    private func assertEqual(_ a: Double, _ b: Double, _ m: String = "", line: UInt = #line) {
        XCTAssertEqual(a, b, accuracy: 1e-9, m, line: line)
    }

    // MARK: Move and resize in pixel space

    func testMoveShiftsEveryShapeByThePixelDifference() {
        let from = CGPoint(x: 100, y: 100), to = CGPoint(x: 110, y: 124)
        let c = Model.apply(.move, to: .circle(cx: 0.5, cy: 0.5, r: 0.05), imageSize: size, start: from, now: to)
        assertEqual(c.cx, 0.5 + 10 / W); assertEqual(c.cy, 0.5 + 24 / H); assertEqual(c.r, 0.05)
        let p = Model.apply(.move, to: .pill(cx: 0.4, cy: 0.4, w: 0.2, h: 0.1, rot: 0.3), imageSize: size, start: from, now: to)
        assertEqual(p.cx, 0.4 + 10 / W); assertEqual(p.cy, 0.4 + 24 / H); assertEqual(p.rot, 0.3)
        let g = Model.apply(.move, to: square(), imageSize: size, start: from, now: to)
        XCTAssertEqual(g.pts.count, 4)
        assertEqual(g.pts[2][0], 0.2 + 10 / W); assertEqual(g.pts[2][1], 0.2 + 24 / H)
    }

    func testRadiusIsTheDistanceFromTheCentreInPixels() {
        let z = Zone.circle(cx: 0.5, cy: 0.5, r: 0.05)          // centre (335, 240) px
        let a = Model.apply(.handle(.radius), to: z, imageSize: size, start: .zero, now: CGPoint(x: 385, y: 240))
        assertEqual(a.r, 50 / W)
        let b = Model.apply(.handle(.radius), to: z, imageSize: size, start: .zero, now: CGPoint(x: 365, y: 280))   // 30, 40
        assertEqual(b.r, 50 / W)
        XCTAssertEqual(b.cx, z.cx); XCTAssertEqual(b.cy, z.cy)
    }

    func testLengthThicknessAndTurnOfARotatedPillAndRectangleWorkInPixelSpace() throws {
        for z in [Zone.pill(cx: 0.4, cy: 0.6, w: 0.2, h: 0.08, rot: .pi / 6), .rect(cx: 0.4, cy: 0.6, w: 0.2, h: 0.08, rot: .pi / 6)] {
            let g = try geometry(z)
            let pos = Model.handlePositions(of: g, turnGap: 20)
            let c = g.centre
            let length = try XCTUnwrap(pos[.length]), thick = try XCTUnwrap(pos[.thickness]), turn = try XCTUnwrap(pos[.turn])
            // The handles sit on the turned axes: length 0.1 W along the turn, thickness 0.04 W across it, turn 20 px above the top.
            XCTAssertEqual(Double(length.x - c.x), 0.1 * W * cos(.pi / 6), accuracy: 1e-9)
            XCTAssertEqual(Double(length.y - c.y), 0.1 * W * sin(.pi / 6), accuracy: 1e-9)
            XCTAssertEqual(Double(thick.x - c.x), -0.04 * W * sin(.pi / 6), accuracy: 1e-9)
            XCTAssertEqual(Double(thick.y - c.y), 0.04 * W * cos(.pi / 6), accuracy: 1e-9)
            XCTAssertEqual(Double(hypot(turn.x - c.x, turn.y - c.y)), 0.04 * W + 20, accuracy: 1e-9)

            // Dragging a handle where it already is changes nothing; twice as far from the centre doubles the size.
            func at(_ p: CGPoint, k: Double) -> CGPoint { CGPoint(x: c.x + (p.x - c.x) * k, y: c.y + (p.y - c.y) * k) }
            let same = Model.apply(.handle(.length), to: z, imageSize: size, start: .zero, now: length)
            assertEqual(same.w, z.w); assertEqual(same.h, z.h)
            assertEqual(Model.apply(.handle(.length), to: z, imageSize: size, start: .zero, now: at(length, k: 2)).w, 0.4)
            let t2 = Model.apply(.handle(.thickness), to: z, imageSize: size, start: .zero, now: at(thick, k: 2))
            assertEqual(t2.h, 0.16); assertEqual(t2.w, 0.2)
            // The turn follows the pointer's angle: the handle where it is keeps the turn; straight right of the centre = 90°,
            // straight below = 180°.
            assertEqual(Model.apply(.handle(.turn), to: z, imageSize: size, start: .zero, now: turn).rot, .pi / 6)
            assertEqual(Model.apply(.handle(.turn), to: z, imageSize: size, start: .zero, now: CGPoint(x: c.x + 50, y: c.y)).rot, .pi / 2)
            assertEqual(Model.apply(.handle(.turn), to: z, imageSize: size, start: .zero, now: CGPoint(x: c.x, y: c.y + 50)).rot, .pi)
        }
    }

    func testHandlesOfCirclesAndPolygons() throws {
        let c = try geometry(.circle(cx: 0.5, cy: 0.5, r: 0.05))
        let pos = Model.handlePositions(of: c, turnGap: 20)
        XCTAssertEqual(pos.count, 1)
        XCTAssertEqual(Double(try XCTUnwrap(pos[.radius]).x), 335 + 33.5, accuracy: 1e-9)
        // A polygon's points are its handles; it has the turn handle too (zones part 2), 20 px above its box, over its centroid.
        let sq = try geometry(square())
        let sqPos = Model.handlePositions(of: sq, turnGap: 20)
        XCTAssertEqual(Array(sqPos.keys), [.turn])
        XCTAssertEqual(Double(try XCTUnwrap(sqPos[.turn]).x), Double(sq.centre.x), accuracy: 1e-9)
        XCTAssertEqual(Double(try XCTUnwrap(sqPos[.turn]).y), Double(sq.box.minY) - 20, accuracy: 1e-9)
        // A handle applied to the wrong shape changes nothing.
        let same = Model.apply(.handle(.length), to: .circle(cx: 0.5, cy: 0.5, r: 0.05), imageSize: size, start: .zero, now: CGPoint(x: 9, y: 9))
        XCTAssertEqual(same, .circle(cx: 0.5, cy: 0.5, r: 0.05))
    }

    // MARK: Polygon points

    func testPolygonPointDragInsertAndRemove() {
        let moved = Model.apply(.point(1), to: square(), imageSize: size, start: .zero, now: CGPoint(x: 134, y: 24))
        XCTAssertEqual(moved.pts[1][0], 134 / W, accuracy: 1e-12); XCTAssertEqual(moved.pts[1][1], 24 / H, accuracy: 1e-12)
        XCTAssertEqual(moved.pts[0], square().pts[0])
        XCTAssertEqual(Model.apply(.point(9), to: square(), imageSize: size, start: .zero, now: .zero), square(), "no such point")

        // + after point 3 (the last edge wraps to point 0): the new point is the midpoint and has index 4.
        let ins = Model.inserted(into: square(), after: 3)
        XCTAssertEqual(ins?.index, 4)
        XCTAssertEqual(ins?.zone.pts.count, 5)
        assertEqual(ins?.zone.pts[4][0] ?? -1, 0.1); assertEqual(ins?.zone.pts[4][1] ?? -1, 0.15)
        let mid = Model.inserted(into: square(), after: 0)
        XCTAssertEqual(mid?.index, 1)
        assertEqual(mid?.zone.pts[1][0] ?? -1, 0.15); assertEqual(mid?.zone.pts[1][1] ?? -1, 0.1)
        XCTAssertNil(Model.inserted(into: .circle(cx: 0, cy: 0, r: 1), after: 0))
        XCTAssertNil(Model.inserted(into: square(), after: 4))

        // Removing: down to three, never below; the selection is cleared.
        let four = Model.removed(from: square(), point: 2)
        XCTAssertEqual(four?.zone.pts.count, 3)
        XCTAssertNil(four?.selection)
        XCTAssertNil(Model.removed(from: four!.zone, point: 0), "at least three stay")
        XCTAssertNil(Model.removed(from: square(), point: 4))
        XCTAssertNil(Model.removed(from: .circle(cx: 0, cy: 0, r: 1), point: 0))
    }

    // MARK: Redraw

    func testRedrawClosesOnAClickNearTheFirstPointOnceThreePointsAreThere() {
        let pts = [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100), CGPoint(x: 150, y: 200)]
        // Scale 2 points per pixel: 4 px = 8 pt closes, 5 px = 10 pt adds a corner.
        XCTAssertEqual(Model.redrawClick(points: pts, click: CGPoint(x: 104, y: 100), scale: 2), .close)
        XCTAssertEqual(Model.redrawClick(points: pts, click: CGPoint(x: 105, y: 100), scale: 2), .add)
        XCTAssertEqual(Model.redrawClick(points: pts, click: CGPoint(x: 100, y: 100), scale: 1), .close)
        XCTAssertEqual(Model.redrawClick(points: [], click: CGPoint(x: 5, y: 5), scale: 1), .add)
        XCTAssertEqual(Model.redrawClick(points: Array(pts.prefix(2)), click: CGPoint(x: 100, y: 101), scale: 1), .ignore, "not with fewer than three")
        XCTAssertEqual(Model.redrawClick(points: Array(pts.prefix(2)), click: CGPoint(x: 300, y: 300), scale: 1), .add)

        XCTAssertNil(Model.polygon(from: Array(pts.prefix(2)), imageSize: size))
        XCTAssertNil(Model.polygon(from: pts + [CGPoint(x: CGFloat.nan, y: 0)], imageSize: size))
        let z = Model.polygon(from: pts, imageSize: size)
        XCTAssertEqual(z?.shape, .polygon)
        XCTAssertEqual(z?.pts.count, 3)
        assertEqual(z?.pts[1][0] ?? -1, 200 / W); assertEqual(z?.pts[2][1] ?? -1, 200 / H)
    }

    func testRedrawOnTheDeviceAddsClosesAndCancels() throws {
        let d = try zonesDevice([control("a", zone: .circle(cx: 0.5, cy: 0.5, r: 0.05))], selected: "a")
        d.beginRedraw()
        XCTAssertEqual(d.editor.redraw?.id, "a")
        XCTAssertFalse(d.canCloseRedraw)
        d.redrawClick(atPixel: CGPoint(x: 100, y: 100), scale: 1)
        d.redrawClick(atPixel: CGPoint(x: 300, y: 100), scale: 1)
        XCTAssertFalse(d.closeRedraw(), "two points do not close")
        d.redrawClick(atPixel: CGPoint(x: 100, y: 101), scale: 1)        // near the first, fewer than three: ignored
        XCTAssertEqual(d.editor.redraw?.points.count, 2)
        d.redrawClick(atPixel: CGPoint(x: 200, y: 300), scale: 1)
        XCTAssertTrue(d.canCloseRedraw)
        d.redrawClick(atPixel: CGPoint(x: 103, y: 98), scale: 1)         // near the first: closes
        XCTAssertNil(d.editor.redraw)
        let z = try XCTUnwrap(d.layout?.control(id: "a")?.zone)
        XCTAssertEqual(z.shape, .polygon)
        XCTAssertEqual(z.pts.count, 3, "the close click is not a corner")
        assertEqual(z.pts[2][0], 200 / W)
        XCTAssertEqual(d.editor.undoStack.count, 1)

        // Return closes too; Esc (cancel) keeps the zone as it was.
        d.beginRedraw()
        for p in [CGPoint(x: 10, y: 10), CGPoint(x: 90, y: 10), CGPoint(x: 50, y: 80), CGPoint(x: 5, y: 60)] { d.redrawClick(atPixel: p, scale: 1) }
        XCTAssertTrue(d.closeRedraw())
        XCTAssertEqual(d.layout?.control(id: "a")?.zone?.pts.count, 4)
        let before = d.layout
        d.beginRedraw()
        d.redrawClick(atPixel: CGPoint(x: 10, y: 10), scale: 1)
        d.cancelRedraw()
        XCTAssertNil(d.editor.redraw)
        XCTAssertEqual(d.layout, before)
    }

    func testRedrawClicksOnAnotherViewAreIgnored() throws {
        let d = try zonesDevice([control("a", zone: .circle(cx: 0.5, cy: 0.5, r: 0.05))], selected: "a")
        d.beginRedraw()
        d.zonePress(at: CGPoint(x: 50, y: 50), side: .back, view: natural)
        d.zoneReleased(at: CGPoint(x: 50, y: 50), side: .back, view: natural)
        XCTAssertEqual(d.editor.redraw?.points.count, 0)
        d.zonePress(at: CGPoint(x: 50, y: 50), side: .front, view: natural)
        d.zoneReleased(at: CGPoint(x: 50, y: 50), side: .front, view: natural)
        XCTAssertEqual(d.editor.redraw?.points.count, 1)
        XCTAssertFalse(d.editor.zoneSelection.isEmpty, "a click while redrawing never deselects")
    }

    // MARK: Picking and hits

    func testPickGoesToTheSmallestZoneAndTheTopOneOfEqualZones() throws {
        let l = try layout([control("big", radius: 0.2, order: 1), control("small", radius: 0.05, order: 2),
                            control("twinA", x: 0.1, y: 0.1, radius: 0.03, order: 3), control("twinB", x: 0.1, y: 0.1, radius: 0.03, order: 4),
                            control("back", view: .back, radius: 0.05, order: 5)])
        let cache = ZoneGeometry.cache(for: l)
        XCTAssertEqual(Model.pick(at: CGPoint(x: 335, y: 240), side: .front, layout: l, cache: cache), "small")
        XCTAssertEqual(Model.pick(at: CGPoint(x: 335 + 100, y: 240), side: .front, layout: l, cache: cache), "big")
        XCTAssertEqual(Model.pick(at: CGPoint(x: 67, y: 48), side: .front, layout: l, cache: cache), "twinB")
        XCTAssertNil(Model.pick(at: CGPoint(x: 5, y: 470), side: .front, layout: l, cache: cache))
        XCTAssertEqual(Model.pick(at: CGPoint(x: 335, y: 240), side: .back, layout: l, cache: cache), "back", "only this view's zones")
        // A control that is not placed is never picked.
        var l2 = l
        l2.controls[1].placed = false
        XCTAssertEqual(Model.pick(at: CGPoint(x: 335, y: 240), side: .front, layout: l2, cache: ZoneGeometry.cache(for: l2)), "big")
    }

    func testPressesLandOnTheSelectedZonesControlsBeforeAnyZone() throws {
        let l = try layout([control("big", radius: 0.2, order: 1), control("small", radius: 0.05, order: 2),
                            control("poly", zone: square(), order: 3)])
        let cache = ZoneGeometry.cache(for: l)
        let info = l.images.info(for: .front)
        func hit(_ p: CGPoint, _ view: ViewGeometry, selected: String? = nil, point: Int? = nil) -> Model.Hit {
            let sel = selected.flatMap { id in l.control(id: id).map { (id, l.geometry(of: $0)) } }
            return Model.hit(at: p, view: view, info: info, side: .front, layout: l, cache: cache, selected: sel, selectedPoint: point)
        }
        XCTAssertEqual(hit(CGPoint(x: 335, y: 240), natural), .zone("small"))
        XCTAssertEqual(hit(CGPoint(x: 435, y: 240), natural), .zone("big"))
        XCTAssertEqual(hit(CGPoint(x: 5, y: 470), natural), .none)
        // The big circle's radius handle is at its right edge (335 + 134, 240), 4 points from the press.
        XCTAssertEqual(hit(CGPoint(x: 465, y: 240), natural, selected: "big"), .handle(.radius))
        XCTAssertEqual(hit(CGPoint(x: 474, y: 240), natural, selected: "big"), .handle(.radius), "reach is wider than the dot")
        XCTAssertEqual(hit(CGPoint(x: 465, y: 240), natural, selected: "small"), .zone("big"), "another zone's handle is not a handle")
        // Half size and an offset origin: the same handle, in points.
        XCTAssertEqual(hit(CGPoint(x: 30 + 469 / 2 + 3, y: 10 + 120), half, selected: "big"), .handle(.radius))
        XCTAssertEqual(hit(CGPoint(x: 30 + 335 / 2, y: 10 + 120), half), .zone("small"))
        // Handle reach is in screen points, whatever the zoom: 12 points past the handle is a miss at either scale.
        XCTAssertEqual(hit(CGPoint(x: 469 + 12, y: 240), natural, selected: "big"), .none)
        XCTAssertEqual(hit(CGPoint(x: 30 + 469 / 2 + 12, y: 10 + 120), half, selected: "big"), .none)

        // The polygon: point 0 at (67, 48), its + after it at (100.5, 48), the red × 14 right and up from the selected point.
        XCTAssertEqual(hit(CGPoint(x: 69, y: 50), natural, selected: "poly"), .point(0))
        XCTAssertEqual(hit(CGPoint(x: 100, y: 49), natural, selected: "poly"), .insert(0))
        XCTAssertEqual(hit(CGPoint(x: 100, y: 70), natural, selected: "poly"), .zone("poly"))
        XCTAssertEqual(hit(CGPoint(x: 81, y: 34), natural, selected: "poly", point: 0), .removeButton)
        XCTAssertEqual(hit(CGPoint(x: 81, y: 34), natural, selected: "poly"), .none, "no × without a selected point")
    }

    func testTheOverlapLineNamesTheLabelsOfEachPair() {
        let labels = ["a": "A", "b": "B", "c": "C", "d": "D"]
        XCTAssertNil(Model.tooCloseLine([], label: { labels[$0] ?? $0 }))
        XCTAssertEqual(Model.tooCloseLine([("a", "b")], label: { labels[$0] ?? $0 }),
                       "Too close: A and B. They overlap, so both light together and a click there goes to the smaller zone.")
        XCTAssertEqual(Model.tooCloseLine([("a", "b"), ("c", "d")], label: { labels[$0] ?? $0 }),
                       "Too close: A and B; C and D. They overlap, so both light together and a click there goes to the smaller zone.")
    }

    func testTheDeviceCachesTheTooClosePairsUntilTheLayoutChanges() throws {
        let d = try zonesDevice([control("a", x: 0.5, y: 0.5, radius: 0.05, order: 1), control("b", x: 0.54, y: 0.5, radius: 0.05, order: 2),
                                 control("c", x: 0.1, y: 0.1, radius: 0.02, order: 3)])
        XCTAssertEqual(d.zoneTooClose.map { "\($0.0)\($0.1)" }, ["ab"])
        d.setZone(.circle(cx: 0.9, cy: 0.9, r: 0.02), for: "b")
        XCTAssertTrue(d.zoneTooClose.isEmpty, "recomputed after the layout changed")
    }

    // MARK: Device actions

    func testShapeChangeKeepsPlaceAndSizeAndPolygonStartsWithFivePointsOneAtTheTop() throws {
        let d = try zonesDevice([control("a", radius: 0.05)], selected: "a")
        XCTAssertNil(d.layout?.control(id: "a")?.zone)
        d.setZoneShape(.circle)                                              // the current shape: nothing happens
        XCTAssertNil(d.layout?.control(id: "a")?.zone)
        XCTAssertTrue(d.editor.undoStack.isEmpty)

        d.setZoneShape(.polygon)
        let poly = try XCTUnwrap(d.layout?.control(id: "a")?.zone)
        XCTAssertEqual(poly.shape, .polygon)
        XCTAssertEqual(poly.pts.count, 5)
        assertEqual(poly.pts[0][0], 0.5); assertEqual(poly.pts[0][1], 0.5 - 0.05 * W / H)   // the top of the ellipse
        d.setZoneShape(.rect)
        let rect = try XCTUnwrap(d.layout?.control(id: "a")?.zone)
        XCTAssertEqual(rect.shape, .rect)
        XCTAssertEqual(d.zoneGeometry["a"]?.zone.shape, .rect)
        d.setZoneShape(.pill)
        d.setZoneShape(.circle)
        XCTAssertEqual(d.layout?.control(id: "a")?.zone?.shape, .circle)
        XCTAssertEqual(d.editor.undoStack.count, 4, "each button press is one step, even within the autosave's 0.4 s")
    }

    func testResetZoneSetsTheZoneToNilAndIsUndoable() throws {
        let d = try zonesDevice([control("a", zone: .rect(cx: 0.3, cy: 0.3, w: 0.2, h: 0.1)), control("b")], selected: "a")
        d.selectZone("b")
        d.resetSelectedZone()                                                // b has no zone: nothing to reset
        XCTAssertTrue(d.editor.undoStack.isEmpty)
        d.selectZone("a")
        d.resetSelectedZone()
        XCTAssertNil(d.layout?.control(id: "a")?.zone)
        XCTAssertEqual(d.zoneGeometry["a"]?.isLegacy, true)
        d.undoEdit()
        XCTAssertEqual(d.layout?.control(id: "a")?.zone?.shape, .rect)
    }

    func testRemovePointFlowAndTheLimit() throws {
        let d = try zonesDevice([control("a", zone: square())], selected: "a")
        XCTAssertFalse(d.canRemoveSelectedPoint, "no point is selected")
        d.selectPoint(7)
        XCTAssertNil(d.editor.selectedPoint, "there is no point 7")
        d.selectPoint(1)
        XCTAssertTrue(d.canRemoveSelectedPoint)
        XCTAssertTrue(d.removeSelectedPoint())
        XCTAssertEqual(d.layout?.control(id: "a")?.zone?.pts.count, 3)
        XCTAssertNil(d.editor.selectedPoint, "the selection is cleared")
        d.selectPoint(0)
        XCTAssertFalse(d.canRemoveSelectedPoint, "three points stay")
        XCTAssertFalse(d.removeSelectedPoint())
        XCTAssertEqual(d.layout?.control(id: "a")?.zone?.pts.count, 3)
        d.undoEdit()
        XCTAssertEqual(d.layout?.control(id: "a")?.zone?.pts.count, 4)
        XCTAssertEqual(d.editor.undoStack.count, 0)
    }

    func testInsertPointSelectsTheNewPoint() throws {
        let d = try zonesDevice([control("a", zone: square())], selected: "a")
        XCTAssertTrue(d.insertPoint(after: 1))
        XCTAssertEqual(d.layout?.control(id: "a")?.zone?.pts.count, 5)
        XCTAssertEqual(d.editor.selectedPoint, 2)
        XCTAssertFalse(d.insertPoint(after: 9))
    }

    func testSwitchingBackToLabelsDropsRedrawSelectedPointAndDrag() throws {
        let d = try zonesDevice([control("a", zone: square())], selected: "a")
        d.selectPoint(1)
        d.editor.liveZone = ("a", square())
        d.beginRedraw()
        XCTAssertNotNil(d.editor.redraw)
        d.editor.switchTarget(.labels)
        XCTAssertNil(d.editor.redraw); XCTAssertNil(d.editor.selectedPoint); XCTAssertNil(d.editor.liveZone)
        XCTAssertEqual(d.editor.editTarget, .labels)
        XCTAssertFalse(d.isEditingZones)
        XCTAssertNil(d.selectedZoneControl)
    }

    // MARK: The layer's pointer

    func testDraggingAZoneWritesOnceOnReleaseAndIsOneUndoStep() throws {
        let d = try zonesDevice([control("a", radius: 0.05)])
        let start = CGPoint(x: 335, y: 240)
        d.zonePress(at: start, side: .front, view: natural)
        XCTAssertEqual(d.editor.zoneSelection, ["a"], "a press selects the zone it lands on")
        let before = d.layout
        for i in 1...20 {
            d.zoneDragged(to: CGPoint(x: 335 + Double(i) * 5, y: 240 + Double(i) * 2), side: .front, view: natural)
            XCTAssertEqual(d.layout, before, "the layout is not written while dragging")
        }
        XCTAssertEqual(d.editor.liveZone?.id, "a")
        assertEqual(d.editor.liveZone?.zone.cx ?? 0, 0.5 + 100 / W)
        XCTAssertTrue(d.editor.undoStack.isEmpty)
        d.zoneReleased(at: CGPoint(x: 435, y: 280), side: .front, view: natural)
        XCTAssertNil(d.editor.liveZone)
        XCTAssertEqual(d.editor.undoStack.count, 1, "one drag is one step")
        let z = try XCTUnwrap(d.layout?.control(id: "a")?.zone)
        assertEqual(z.cx, 0.5 + 100 / W); assertEqual(z.cy, 0.5 + 40 / H); assertEqual(z.r, 0.05)
        d.undoEdit()
        XCTAssertEqual(d.layout, before)
    }

    func testAClickOnAZoneSelectsItAndWritesNothing() throws {
        let d = try zonesDevice([control("a", radius: 0.05), control("b", x: 0.2, y: 0.2, radius: 0.02, order: 2)])
        d.zonePress(at: CGPoint(x: 335, y: 240), side: .front, view: natural)
        d.zoneDragged(to: CGPoint(x: 336, y: 241), side: .front, view: natural)          // within the slop
        d.zoneReleased(at: CGPoint(x: 336, y: 241), side: .front, view: natural)
        XCTAssertEqual(d.editor.zoneSelection, ["a"])
        XCTAssertNil(d.layout?.control(id: "a")?.zone)
        XCTAssertTrue(d.editor.undoStack.isEmpty)
        // A click on another zone selects that one; on empty space, none.
        d.zonePress(at: CGPoint(x: 134, y: 96), side: .front, view: natural)
        d.zoneReleased(at: CGPoint(x: 134, y: 96), side: .front, view: natural)
        XCTAssertEqual(d.editor.zoneSelection, ["b"])
        d.zonePress(at: CGPoint(x: 600, y: 450), side: .front, view: natural)
        d.zoneReleased(at: CGPoint(x: 600, y: 450), side: .front, view: natural)
        XCTAssertTrue(d.editor.zoneSelection.isEmpty)
        // An empty press that turns into a drag does not deselect.
        d.selectZone("a")
        d.zonePress(at: CGPoint(x: 600, y: 450), side: .front, view: natural)
        d.zoneReleased(at: CGPoint(x: 640, y: 450), side: .front, view: natural)
        XCTAssertEqual(d.editor.zoneSelection, ["a"])
    }

    func testDraggingAHandleResizesInThePixelsOfTheView() throws {
        let d = try zonesDevice([control("a", radius: 0.05)], selected: "a")
        // The view is drawn at half size inside its frame: the handle is at 30 + (335 + 33.5) / 2, 10 + 120.
        let handle = CGPoint(x: 30 + (335 + 33.5) / 2, y: 10 + 120)
        d.zonePress(at: handle, side: .front, view: half)
        d.zoneDragged(to: CGPoint(x: handle.x + 40, y: handle.y), side: .front, view: half)
        d.zoneReleased(at: CGPoint(x: handle.x + 40, y: handle.y), side: .front, view: half)
        // 40 points = 80 pixels further out: the radius is 33.5 + 80 = 113.5 px.
        assertEqual(d.layout?.control(id: "a")?.zone?.r ?? 0, 113.5 / W)
        XCTAssertEqual(d.editor.undoStack.count, 1)
    }

    func testAPlusInsertsAPointAndDragsIt() throws {
        let d = try zonesDevice([control("a", zone: square())], selected: "a")
        // The + after point 0 is at (100.5, 48).
        d.zonePress(at: CGPoint(x: 100.5, y: 48), side: .front, view: natural)
        XCTAssertEqual(d.editor.selectedPoint, 1)
        XCTAssertEqual(d.editor.liveZone?.zone.pts.count, 5, "the new point shows at once")
        XCTAssertEqual(d.layout?.control(id: "a")?.zone?.pts.count, 4)
        d.zoneDragged(to: CGPoint(x: 100.5, y: 20), side: .front, view: natural)
        d.zoneReleased(at: CGPoint(x: 100.5, y: 20), side: .front, view: natural)
        let z = try XCTUnwrap(d.layout?.control(id: "a")?.zone)
        XCTAssertEqual(z.pts.count, 5)
        assertEqual(z.pts[1][1], 20 / H)
        XCTAssertEqual(d.editor.undoStack.count, 1, "the insert and its drag are one step")

        // A + that is only clicked still inserts its point.
        let e = try zonesDevice([control("a", zone: square())], selected: "a")
        e.zonePress(at: CGPoint(x: 100.5, y: 48), side: .front, view: natural)
        e.zoneReleased(at: CGPoint(x: 100.5, y: 48), side: .front, view: natural)
        XCTAssertEqual(e.layout?.control(id: "a")?.zone?.pts.count, 5)
    }

    func testTheRedCrossRemovesTheSelectedPointAndIsInertAtThree() throws {
        let d = try zonesDevice([control("a", zone: square())], selected: "a")
        d.selectPoint(0)
        let cross = CGPoint(x: 67 + 14, y: 48 - 14)
        d.zonePress(at: cross, side: .front, view: natural)
        d.zoneReleased(at: cross, side: .front, view: natural)
        XCTAssertEqual(d.layout?.control(id: "a")?.zone?.pts.count, 3)
        d.selectPoint(0)
        let again = CGPoint(x: 67 + 14, y: 48 - 14)
        d.zonePress(at: again, side: .front, view: natural)
        d.zoneReleased(at: again, side: .front, view: natural)
        XCTAssertEqual(d.layout?.control(id: "a")?.zone?.pts.count, 3, "inert at three points")
    }

    // MARK: Undo bursts

    func testABurstOfWritesIsOneStepAndTheAutosaveClosesIt() throws {
        let l = try layout([control("a", view: .front), control("b", view: .back, order: 2)])
        let d = try device(l.controls)
        d.beginEditingLayout()
        let start = d.layout
        // "Align" across two views: two writes in one run of the loop.
        d.updateControl("a") { $0.labelX = 0.1 }
        d.updateControl("b") { $0.labelX = 0.1 }
        XCTAssertEqual(d.editor.undoStack.count, 1)
        d.updateControl("a") { $0.labelY = 0.4 }                             // still the same burst
        XCTAssertEqual(d.editor.undoStack.count, 1)
        d.autosaveLayoutNow()                                                 // the autosave fires: the burst is closed
        d.updateControl("a") { $0.labelX = 0.3 }
        XCTAssertEqual(d.editor.undoStack.count, 2)
        d.undoEdit()
        XCTAssertEqual(d.layout?.control(id: "a")?.labelX, 0.1)
        XCTAssertEqual(d.layout?.control(id: "a")?.labelY, 0.4)
        XCTAssertEqual(d.editor.undoStack.count, 1, "undo is not a step itself")
        d.updateControl("a") { $0.labelX = 0.35 }
        XCTAssertEqual(d.editor.undoStack.count, 2, "the first edit after an undo starts a new step")
        d.undoEdit(); d.undoEdit()
        XCTAssertEqual(d.layout, start)
        XCTAssertFalse(d.canUndoEdit)
        d.undoEdit()                                                          // nothing left: harmless
        XCTAssertEqual(d.layout, start)
    }

    func testAWriteThatChangesNothingIsNotAStep() throws {
        let d = try device([control("a")])
        d.beginEditingLayout()
        d.updateControl("a") { _ in }
        d.updateControl("a") { $0.labelX = nil }
        XCTAssertTrue(d.editor.undoStack.isEmpty)
    }

    func testNothingIsRecordedOutsideEditing() throws {
        let d = try device([control("a")])
        d.updateControl("a") { $0.labelX = 0.2 }
        XCTAssertTrue(d.editor.undoStack.isEmpty)
        d.undoEdit()
        XCTAssertEqual(d.layout?.control(id: "a")?.labelX, 0.2, "Undo does nothing when not editing")
    }

    func testResetLayoutIsUndoableAndKeepsTheStack() throws {
        let d = try device([control("a")])
        d.beginEditingLayout()
        d.updateControl("a") { $0.labelX = 0.2 }
        d.autosaveLayoutNow()
        let edited = d.layout
        d.resetLayout()
        XCTAssertEqual(d.layout, ControlLayout.loadFromBundle())
        XCTAssertEqual(d.editor.undoStack.count, 2, "the earlier edit stays and the reset is a step of its own")
        d.undoEdit()
        XCTAssertEqual(d.layout, edited)
    }

    func testResetLayoutRightAfterAnEditIsAStepOfItsOwn() throws {
        let d = try device([control("a")])
        d.beginEditingLayout()
        d.updateControl("a") { $0.labelX = 0.2 }                              // burst still open
        let edited = d.layout
        d.resetLayout()
        XCTAssertEqual(d.editor.undoStack.count, 2)
        d.undoEdit()
        XCTAssertEqual(d.layout, edited)
    }

    func testTheStackIsClearedWhenEditingBeginsAndEndsInAnyWay() throws {
        let l = try layout([control("a")])
        func edited() throws -> EnvisionProDevice {
            let d = try device(l.controls)
            d.beginEditingLayout()
            d.updateControl("a") { $0.labelX = 0.2 }
            XCTAssertEqual(d.editor.undoStack.count, 1)
            return d
        }
        let done = try edited()
        done.editor.switchTarget(.zones); done.selectZone("a")
        done.lockLayout()
        XCTAssertTrue(done.editor.undoStack.isEmpty)
        XCTAssertEqual(done.editor.editTarget, .labels)
        XCTAssertTrue(done.editor.zoneSelection.isEmpty)

        done.beginEditingLayout()
        XCTAssertTrue(done.editor.undoStack.isEmpty)
        done.updateControl("a") { $0.labelX = 0.4 }
        done.cancelEditingLayout()
        XCTAssertTrue(done.editor.undoStack.isEmpty)
        XCTAssertEqual(done.layout?.control(id: "a")?.labelX, 0.2, "Cancel put back what Done saved")

        let restored = try edited()
        XCTAssertTrue(l.saveAsUserLayout())
        restored.restoreLayout(from: ControlLayout.userLayoutURL)
        XCTAssertTrue(restored.editor.undoStack.isEmpty)
        XCTAssertFalse(restored.editor.isEditing)

        let recovered = try edited()
        l.writePreEditSnapshot()
        recovered.recoverInterruptedEditIfNeeded()
        XCTAssertTrue(recovered.editor.undoStack.isEmpty)
    }

    func testUndoAlsoUndoesLabelEditsAndZoneEditsInOrder() throws {
        let d = try zonesDevice([control("a", radius: 0.05)], selected: "a")
        let start = d.layout
        d.updateControl("a") { $0.labelX = 0.7 }
        d.autosaveLayoutNow()
        d.setZoneShape(.rect)
        d.undoEdit()
        XCTAssertNil(d.layout?.control(id: "a")?.zone)
        XCTAssertEqual(d.layout?.control(id: "a")?.labelX, 0.7)
        d.undoEdit()
        XCTAssertEqual(d.layout, start)
    }

    // MARK: Folders

    func testTheEditorNeverTouchesTheOwnersFolder() throws {
        let real = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("GDHub", isDirectory: true).standardizedFileURL.path
        let d = try zonesDevice([control("a", zone: square())], selected: "a")
        d.setZoneShape(.circle)
        d.autosaveLayoutNow()
        d.lockLayout()
        for u in [ControlLayout.userLayoutURL, ControlLayout.preEditSnapshotURL, ControlLayout.backupsDirectory, ControlLayout.beforeZonesURL] {
            XCTAssertFalse(u.standardizedFileURL.path.hasPrefix(real), "\(u.path)")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: ControlLayout.userLayoutURL.path))
    }
}
