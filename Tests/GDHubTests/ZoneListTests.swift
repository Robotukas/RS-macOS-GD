import XCTest
import SwiftUI
import AppKit
import UniformTypeIdentifiers
@testable import GDHub

/// Zones, phase Z4: the list of zones not placed yet. `ZoneListModel` is checked as pure functions (payload, contents, when
/// the strip shows, what a drop does to a control); the device's drop, Back to the list and Undo run on a device that holds a
/// small layout, inside the unit tests' throw-away support folder (never the owner's real one; the device tests skip
/// themselves when that is not the folder in use).
@MainActor
final class ZoneListTests: XCTestCase {
    typealias Control = ControlLayout.Control
    typealias Model = ZoneListModel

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

    private func control(_ id: String, view: ControlLayout.Side = .front, x: Double = 0.5, y: Double = 0.5, placed: Bool? = nil,
                         order: Int = 1) -> Control {
        var c = Control(id: id, label: id.uppercased(), kind: .button, order: order, view: view, x: x, y: y)
        c.placed = placed
        return c
    }

    private func layout(_ controls: [Control]) throws -> ControlLayout {
        var l = try XCTUnwrap(ControlLayout.loadFromBundle())
        l.controls = controls
        return l
    }

    private func device(_ controls: [Control]) throws -> EnvisionProDevice {
        EnvisionProDevice(layout: try layout(controls), store: MappingStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("zone-list-\(UUID().uuidString).json")))
    }

    private func zonesDevice(_ controls: [Control]) throws -> EnvisionProDevice {
        let d = try device(controls)
        d.beginEditingLayout()
        XCTAssertTrue(d.editor.isEditing)
        d.editor.switchTarget(.zones)
        return d
    }

    /// The front view drawn at half its size with the label gutters left out of the maths (origin 30, 10).
    private let half = ViewGeometry(originX: 30, originY: 10, imgW: 335, imgH: 240)

    private func assertEqual(_ a: Double?, _ b: Double, _ m: String = "", line: UInt = #line) {
        XCTAssertEqual(a ?? .nan, b, accuracy: 1e-9, m, line: line)
    }

    /// A control with everything a first placement could have set.
    private func decorated(_ id: String) -> Control {
        var c = control(id, view: .sideRight, x: 0.7, y: 0.2, placed: false)
        c.radius = 0.09
        c.zone = .rect(cx: 0.7, cy: 0.2, w: 0.2, h: 0.1)
        c.labelSide = "left"
        c.labelDx = 0.1; c.labelDy = 0.2
        c.labelX = 1.2; c.labelY = 0.9; c.labelAnchor = .center
        c.leader = [[0.4, 0.4]]
        c.leaderTargetDx = 0.01; c.leaderTargetDy = 0.02
        c.leaderEndDx = 0.1; c.leaderEndDy = 0.2
        return c
    }

    // MARK: The payload

    func testPayloadRoundTripsAndForeignTextIsRefused() {
        XCTAssertEqual(Model.payload(for: "abc"), "gdhub.zone:abc")
        XCTAssertEqual(Model.controlID(fromPayload: Model.payload(for: "abc")), "abc")
        for text in ["hello", "", "gdhub.zone:", "gdhub.zone", "xgdhub.zone:abc", "GDHUB.ZONE:abc"] {
            XCTAssertNil(Model.controlID(fromPayload: text), text)
        }
    }

    // MARK: The list

    func testTheListHoldsOnlyUnplacedControlsInLayoutOrder() throws {
        let l = try layout([control("a", placed: false, order: 3), control("b", order: 1), control("c", placed: false, order: 2),
                            control("d", placed: true), control("e", placed: false)])
        XCTAssertEqual(Model.unplaced(l).map(\.id), ["a", "c", "e"], "layout order, not the learn order; placed controls stay out")
        XCTAssertTrue(Model.unplaced(try layout([control("a"), control("b", placed: true)])).isEmpty)
    }

    func testAllControlsUnplacedDrawsNothingAndListsEverything() throws {
        var l = try XCTUnwrap(ControlLayout.loadFromBundle())
        for i in l.controls.indices { l.controls[i].placed = false }
        let cache = ZoneGeometry.cache(for: l)
        for side in ControlLayout.Side.allCases {
            XCTAssertTrue(ZoneDrawing.drawOrder(layout: l, side: side, cache: cache).isEmpty, "nothing drawn on \(side.rawValue)")
        }
        XCTAssertEqual(Model.unplaced(l).map(\.id), l.controls.map(\.id), "every control waits in the list")
        XCTAssertTrue(ZoneOverlap.tooClose(l, geometry: cache).isEmpty)
    }

    func testTheStripShowsInZonesAndMappingOnlyWhileSomethingWaits() {
        for (count, zones, mapping, shown) in [(2, true, false, true), (2, false, true, true), (2, true, true, true),
                                               (2, false, false, false), (0, true, false, false), (0, false, true, false)] {
            XCTAssertEqual(Model.stripShown(unplacedCount: count, editingZones: zones, remapping: mapping), shown,
                           "count \(count), zones \(zones), mapping \(mapping)")
        }
        XCTAssertTrue(Model.zonesTitle(count: 3).hasPrefix("Zones to place (3)"))
        XCTAssertTrue(Model.mappingTitle(count: 3).hasPrefix("Not on the drawing yet (3)"))
    }

    func testTheDeviceListsUnplacedControlsAndShowsTheStripOnlyInTheRightModes() throws {
        let d = try device([control("a", placed: false), control("b"), control("c", placed: false)])
        XCTAssertEqual(d.unplacedControls.map(\.id), ["a", "c"])
        func shown() -> Bool {
            Model.stripShown(unplacedCount: d.unplacedControls.count, editingZones: d.isEditingZones, remapping: d.isRemapping)
        }
        XCTAssertFalse(shown(), "live view")
        XCTAssertTrue(d.beginRemapping())
        XCTAssertTrue(shown(), "Mapping")
        d.endRemapping()
        XCTAssertFalse(shown())
        d.beginEditingLayout()
        XCTAssertFalse(shown(), "Edit layout, Labels")
        d.editor.switchTarget(.zones)
        XCTAssertTrue(shown(), "Edit layout, Zones")
        d.dropZone(payload: Model.payload(for: "a"), side: .front, at: CGPoint(x: 100, y: 100), view: half)
        d.dropZone(payload: Model.payload(for: "c"), side: .front, at: CGPoint(x: 150, y: 100), view: half)
        XCTAssertFalse(shown(), "hidden once the list is empty")
    }

    // MARK: What a drop does to a control

    func testADropClearsEverythingThatDescribedAnEarlierPlacement() throws {
        let l = try layout([decorated("a")])
        let c = try XCTUnwrap(Model.dropped("a", onto: .back, atFraction: (0.3, 0.6), in: l))
        XCTAssertEqual(c.view, .back)
        assertEqual(c.x, 0.3); assertEqual(c.y, 0.6)
        XCTAssertNil(c.radius); XCTAssertNil(c.zone); XCTAssertNil(c.placed); XCTAssertTrue(c.isPlaced)
        XCTAssertNil(c.labelSide); XCTAssertNil(c.labelDx); XCTAssertNil(c.labelDy)
        XCTAssertNil(c.leader)
        XCTAssertNil(c.leaderTargetDx); XCTAssertNil(c.leaderTargetDy)
        XCTAssertNil(c.leaderEndDx); XCTAssertNil(c.leaderEndDy)
        XCTAssertEqual(c.id, "a"); XCTAssertEqual(c.label, "A"); XCTAssertEqual(c.order, 1)
        // It lands as today's default circle at the drop point.
        let g = l.geometry(of: c)
        XCTAssertEqual(g.zone.shape, .circle)
        assertEqual(g.zone.r, l.defaultHotspotRadius)
    }

    func testTheLabelGoesToTheNearerMarginAtTheDropHeight() throws {
        let l = try layout([control("a", placed: false)])        // front: 0.24 gutters both sides, columns -0.03 / 1.03
        let left = try XCTUnwrap(Model.dropped("a", onto: .front, atFraction: (0.3, 0.42), in: l))
        assertEqual(left.labelX, -0.03); assertEqual(left.labelY, 0.42); XCTAssertEqual(left.labelAnchor, .trailing)
        let right = try XCTUnwrap(Model.dropped("a", onto: .front, atFraction: (0.5, 0.8), in: l))
        assertEqual(right.labelX, 1.03); assertEqual(right.labelY, 0.8); XCTAssertEqual(right.labelAnchor, .leading)
        // A view with a gutter on one side only uses that side wherever it is dropped (side views).
        let onlyLeft = try XCTUnwrap(Model.dropped("a", onto: .sideLeft, atFraction: (0.9, 0.5), in: l))
        assertEqual(onlyLeft.labelX, try XCTUnwrap(l.labelColumns?["sideLeft"]).left); XCTAssertEqual(onlyLeft.labelAnchor, .trailing)
        let onlyRight = try XCTUnwrap(Model.dropped("a", onto: .sideRight, atFraction: (0.1, 0.5), in: l))
        assertEqual(onlyRight.labelX, try XCTUnwrap(l.labelColumns?["sideRight"]).right); XCTAssertEqual(onlyRight.labelAnchor, .leading)
    }

    func testTheMarginFallsBackToThePlainColumnsWithoutLabelColumns() throws {
        var l = try layout([control("a", placed: false)])
        l.labelColumns = nil
        let left = try XCTUnwrap(Model.dropped("a", onto: .front, atFraction: (0.2, 0.5), in: l))
        assertEqual(left.labelX, -0.03)
        let right = try XCTUnwrap(Model.dropped("a", onto: .front, atFraction: (0.8, 0.5), in: l))
        assertEqual(right.labelX, 1.03)
        // No gutters at all: the left margin (as the mockup does).
        l.labelGutters = nil
        let none = try XCTUnwrap(Model.dropped("a", onto: .front, atFraction: (0.8, 0.5), in: l))
        XCTAssertEqual(none.labelAnchor, .trailing)
    }

    func testADropIsKeptOnTheImage() throws {
        let l = try layout([control("a", placed: false)])
        let c = try XCTUnwrap(Model.dropped("a", onto: .front, atFraction: (-0.2, 1.4), in: l))
        assertEqual(c.x, 0); assertEqual(c.y, 1)
    }

    func testADropIsRefusedForAPlacedControlAnUnknownIdOrANumberThatIsNotFinite() throws {
        let l = try layout([control("a", placed: false), control("b"), control("c", placed: true)])
        XCTAssertNotNil(Model.dropped("a", onto: .front, atFraction: (0.5, 0.5), in: l))
        XCTAssertNil(Model.dropped("b", onto: .front, atFraction: (0.5, 0.5), in: l), "placed (nil)")
        XCTAssertNil(Model.dropped("c", onto: .front, atFraction: (0.5, 0.5), in: l), "placed (true)")
        XCTAssertNil(Model.dropped("nope", onto: .front, atFraction: (0.5, 0.5), in: l))
        XCTAssertNil(Model.dropped("a", onto: .front, atFraction: (.nan, 0.5), in: l))
        XCTAssertNil(Model.dropped("a", onto: .front, atFraction: (0.5, .infinity), in: l))
    }

    // MARK: The drop on the device

    func testDroppingAChipPlacesTheControlSelectsItAndIsOneUndoStep() throws {
        let d = try zonesDevice([control("a", view: .back, placed: false), control("b", x: 0.2, y: 0.2)])
        let before = try XCTUnwrap(d.layout)
        XCTAssertTrue(d.editor.undoStack.isEmpty)
        // 25 % across and 50 % down the half-size view, in the side view's own space.
        let point = CGPoint(x: half.originX + 0.25 * half.imgW, y: half.originY + 0.5 * half.imgH)
        XCTAssertTrue(d.dropZone(payload: Model.payload(for: "a"), side: .front, at: point, view: half))
        let a = try XCTUnwrap(d.layout?.control(id: "a"))
        XCTAssertTrue(a.isPlaced)
        XCTAssertEqual(a.view, .front)
        assertEqual(a.x, 0.25); assertEqual(a.y, 0.5)
        assertEqual(a.labelX, -0.03); assertEqual(a.labelY, 0.5); XCTAssertEqual(a.labelAnchor, .trailing)
        XCTAssertEqual(d.editor.zoneSelection, ["a"])
        XCTAssertEqual(d.selectedZoneControl?.id, "a")
        XCTAssertTrue(d.unplacedControls.isEmpty)
        XCTAssertNotNil(d.zoneGeometry["a"])
        XCTAssertEqual(d.editor.undoStack.count, 1, "one step")
        d.undoEdit()
        XCTAssertEqual(d.layout, before)
        XCTAssertEqual(d.unplacedControls.map(\.id), ["a"])
        XCTAssertTrue(d.editor.undoStack.isEmpty)
    }

    func testADropThatIsNotAChipOfTheListChangesNothing() throws {
        let d = try zonesDevice([control("a", placed: false), control("b", x: 0.2, y: 0.2)])
        let before = try XCTUnwrap(d.layout)
        let p = CGPoint(x: 100, y: 100)
        XCTAssertFalse(d.dropZone(payload: "hello", side: .front, at: p, view: half), "foreign text")
        XCTAssertFalse(d.dropZone(payload: nil, side: .front, at: p, view: half), "no text")
        XCTAssertFalse(d.dropZone(payload: Model.payload(for: "b"), side: .front, at: p, view: half), "a placed control")
        XCTAssertFalse(d.dropZone(payload: Model.payload(for: "zzz"), side: .front, at: p, view: half), "an unknown id")
        XCTAssertFalse(d.dropZone(payload: Model.payload(for: "a"), side: .front, at: p, view: ViewGeometry(originX: 0, imgW: 0, imgH: 0)))
        XCTAssertEqual(d.layout, before)
        XCTAssertTrue(d.editor.undoStack.isEmpty)
    }

    func testADropOutsideZonesOrDuringRedrawIsRefused() throws {
        let d = try zonesDevice([control("a", placed: false), control("b", x: 0.2, y: 0.2)])
        d.editor.switchTarget(.labels)
        XCTAssertFalse(d.dropZone(payload: Model.payload(for: "a"), side: .front, at: CGPoint(x: 100, y: 100), view: half), "Labels")
        d.editor.switchTarget(.zones)
        d.selectZone("b")
        d.beginRedraw()
        XCTAssertNotNil(d.editor.redraw)
        XCTAssertFalse(d.dropZone(payload: Model.payload(for: "a"), side: .front, at: CGPoint(x: 100, y: 100), view: half), "Redraw")
        let live = try device([control("a", placed: false)])
        XCTAssertFalse(live.dropZone(payload: Model.payload(for: "a"), side: .front, at: CGPoint(x: 100, y: 100), view: half), "not editing")
        XCTAssertTrue(live.layout?.control(id: "a")?.isPlaced == false)
    }

    func testTheViewTakesADropOnlyWhileAChipIsBeingDragged() throws {
        let d = try zonesDevice([control("a", placed: false), control("b", x: 0.2, y: 0.2)])
        let foreign = [NSItemProvider(object: "hello" as NSString)]
        XCTAssertFalse(d.canAcceptZoneDrop, "nothing dragged")
        XCTAssertFalse(d.acceptZoneDrop(providers: foreign, side: .front, at: CGPoint(x: 100, y: 100), view: half))
        d.editor.draggingZoneID = "b"
        XCTAssertFalse(d.canAcceptZoneDrop, "a placed control's chip cannot be")
        d.editor.draggingZoneID = "a"
        XCTAssertTrue(d.canAcceptZoneDrop)
        XCTAssertFalse(d.acceptZoneDrop(providers: [], side: .front, at: .zero, view: half), "nothing to read")
        XCTAssertNil(d.editor.draggingZoneID, "a drop ends the drag")
    }

    func testAChipDropIsReadAndPlacedWhenTheTextArrives() throws {
        let d = try zonesDevice([control("a", placed: false), control("b", x: 0.2, y: 0.2)])
        d.editor.draggingZoneID = "a"
        let chip = [NSItemProvider(object: Model.payload(for: "a") as NSString)]
        XCTAssertTrue(d.acceptZoneDrop(providers: chip, side: .back, at: CGPoint(x: half.originX + 0.9 * half.imgW, y: half.originY + 0.1 * half.imgH), view: half))
        let deadline = Date().addingTimeInterval(3)
        while d.layout?.control(id: "a")?.isPlaced == false, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let a = try XCTUnwrap(d.layout?.control(id: "a"))
        XCTAssertTrue(a.isPlaced)
        XCTAssertEqual(a.view, .back)
        assertEqual(a.x, 0.9); assertEqual(a.y, 0.1)
        assertEqual(a.labelX, 1.03); XCTAssertEqual(a.labelAnchor, .leading, "the right half: the right margin")
    }

    func testAForeignTextThatIsReadAfterAChipDragStartedChangesNothing() throws {
        let d = try zonesDevice([control("a", placed: false), control("b", x: 0.2, y: 0.2)])
        let before = try XCTUnwrap(d.layout)
        d.editor.draggingZoneID = "a"            // a stale chip drag, then text from elsewhere is dropped
        XCTAssertTrue(d.acceptZoneDrop(providers: [NSItemProvider(object: "just some text" as NSString)], side: .front, at: CGPoint(x: 100, y: 100), view: half))
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(d.layout, before)
    }

    // MARK: Back to the list

    func testBackToTheListUnplacesKeepsZoneAndLabelAndIsOneUndoStep() throws {
        var a = control("a", x: 0.4, y: 0.4)
        a.zone = .pill(cx: 0.4, cy: 0.4, w: 0.2, h: 0.08, rot: 0.3)
        a.labelX = -0.03; a.labelY = 0.4; a.labelAnchor = .trailing; a.leader = [[0.2, 0.4]]
        let d = try zonesDevice([a, control("b", x: 0.8, y: 0.8)])
        d.selectZone("a")
        let before = try XCTUnwrap(d.layout)
        XCTAssertEqual(d.selectedZoneControl?.id, "a")
        d.sendSelectedZoneBackToList()
        let now = try XCTUnwrap(d.layout?.control(id: "a"))
        XCTAssertEqual(now.placed, false)
        XCTAssertFalse(now.isPlaced)
        XCTAssertEqual(now.zone, a.zone, "the zone stays")
        XCTAssertEqual(now.labelX, a.labelX); XCTAssertEqual(now.labelY, a.labelY); XCTAssertEqual(now.leader, a.leader)
        XCTAssertEqual(now.view, a.view); XCTAssertEqual(now.x, a.x)
        XCTAssertTrue(d.editor.zoneSelection.isEmpty, "deselected")
        XCTAssertNil(d.selectedZoneControl)
        XCTAssertEqual(d.unplacedControls.map(\.id), ["a"])
        XCTAssertEqual(d.editor.undoStack.count, 1)
        XCTAssertEqual(d.layout?.control(id: "b"), before.control(id: "b"))
        d.undoEdit()
        XCTAssertEqual(d.layout, before, "Undo puts it back on the drawing")
        XCTAssertTrue(d.unplacedControls.isEmpty)
    }

    func testBackToTheListNeedsASelectedPlacedZone() throws {
        let d = try zonesDevice([control("a", x: 0.4, y: 0.4), control("b", placed: false)])
        let before = try XCTUnwrap(d.layout)
        d.sendSelectedZoneBackToList()
        XCTAssertEqual(d.layout, before, "nothing selected")
        d.selectZone("a")
        d.beginRedraw()
        d.sendSelectedZoneBackToList()
        XCTAssertEqual(d.layout, before, "not while an outline is being redrawn")
    }

    func testAZoneSentBackCanBeDroppedAgainWithItsLabelStartedFresh() throws {
        var a = control("a", x: 0.4, y: 0.4)
        a.zone = .rect(cx: 0.4, cy: 0.4, w: 0.1, h: 0.1)
        a.leader = [[0.2, 0.4]]
        let d = try zonesDevice([a, control("b", x: 0.8, y: 0.8)])
        d.selectZone("a")
        d.sendSelectedZoneBackToList()
        XCTAssertTrue(d.dropZone(payload: Model.payload(for: "a"), side: .back, at: CGPoint(x: half.originX + 0.7 * half.imgW, y: half.originY + 0.3 * half.imgH), view: half))
        let n = try XCTUnwrap(d.layout?.control(id: "a"))
        XCTAssertNil(n.zone); XCTAssertNil(n.leader)
        XCTAssertEqual(n.view, .back)
        XCTAssertEqual(d.editor.undoStack.count, 2, "back to the list, then the drop: a step each")
    }

    // MARK: Elsewhere

    func testGuidedLearnSaysSoWhenTheControlIsNotOnTheDrawing() throws {
        func instruction(placed: Bool?) -> String {
            var c = control("a", placed: placed)
            c.label = "Alpha"
            let s = LearnSession(controls: [c], mode: .guided, baseline: .idle, onAssign: { _ in }, onFinish: {})
            return s.instruction
        }
        XCTAssertEqual(instruction(placed: nil), "Press Alpha")
        XCTAssertEqual(instruction(placed: true), "Press Alpha")
        XCTAssertEqual(instruction(placed: false), "Press Alpha" + LearnSession.notPlacedNote)
        XCTAssertTrue(LearnSession.notPlacedNote.contains("not on the drawing yet"))
    }

    func testTheStripAnchorOfTheMenuIsKeptSeparatelyFromTheViews() {
        let presenter = RemapMenuPresenter()
        XCTAssertNil(presenter.anchor(at: .strip))
        let strip = RemapAnchorView(), side = RemapAnchorView()
        presenter.registerStrip(strip)
        presenter.register(side, side: .front)
        XCTAssertTrue(presenter.anchor(at: .strip) === strip)
        XCTAssertTrue(presenter.anchor(for: .front) === side)
        XCTAssertTrue(presenter.anchor(at: .side(.front)) === side)
        XCTAssertNil(presenter.anchor(for: .back))
    }

    // MARK: The zoom view

    /// While editing, the grid is hosted in its own `NSHostingView` inside an `NSScrollView` (`ZoomScrollView`). A drag
    /// session is AppKit's: it needs a registered drag destination under the pointer. SwiftUI's `onDrop` inside that hosting
    /// view must put one there, or a chip of the list could never be dropped on the grid.
    func testTheZoomViewsHostingViewHasADragDestinationForTheDrop() throws {
        let content = Color.clear.frame(width: 300, height: 200).contentShape(Rectangle())
            .onDrop(of: [UTType.plainText], isTargeted: nil) { _, _ in true }
        let zoom = ZoomScrollView(editor: LayoutEditor(), contentSize: CGSize(width: 300, height: 200), content: content)
        let host = NSHostingView(rootView: zoom.frame(width: 300, height: 200))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        let scroll = try XCTUnwrap(all(host).first { $0 is WheelZoomScrollView } as? WheelZoomScrollView)
        let doc = try XCTUnwrap(scroll.documentView)
        let destinations = all(doc).filter { !$0.registeredDraggedTypes.isEmpty }
        XCTAssertFalse(destinations.isEmpty, "no view under the grid's hosting view takes a drag")
        let types = Set(destinations.flatMap { $0.registeredDraggedTypes.map(\.rawValue) })
        // Plain text conforms to public.data, which is what SwiftUI registers.
        XCTAssertTrue(types.contains("public.data") || types.contains("public.utf8-plain-text") || types.contains("public.item"), "\(types)")
    }
}
