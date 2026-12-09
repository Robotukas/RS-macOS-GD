import XCTest
import SwiftUI
@testable import GDHub

/// Zones, phase Z7: the editor state on top of the Z6 model: several selected zones (Shift-click, a box), a selected mirror
/// line, line tags that are hit before zones, live followers while a leader or a line is dragged, menu Align in Zones, the
/// Follow box's actions, and one undo step per action. Every file lands in the unit tests' throw-away support folder
/// (`MappingStore.testSupportDirectory`), never in the owner's real one; the tests skip themselves when that is not the
/// folder in use.
@MainActor
final class ZoneFollowEditorTests: XCTestCase {
    typealias Control = ControlLayout.Control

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

    /// The front view of the bundled layout: 670 x 480, drawn at its natural size (one point per pixel).
    private let W = 670.0, H = 480.0
    private var natural: ViewGeometry { ViewGeometry(originX: 0, imgW: 670, imgH: 480) }
    private let side = ControlLayout.Side.front

    private func control(_ id: String, view: ControlLayout.Side = .front, x: Double = 0.5, y: Double = 0.5, radius: Double? = 0.05,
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

    private func editing(_ l: ControlLayout, selected: [String] = []) -> EnvisionProDevice {
        let d = EnvisionProDevice(layout: l, store: MappingStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("zone-follow-editor-\(UUID().uuidString).json")))
        d.beginEditingLayout()
        XCTAssertTrue(d.editor.isEditing)
        d.editor.switchTarget(.zones)
        d.setZoneSelection(selected)
        return d
    }

    /// Three zones in a row-ish spread: a (201, 192), b (402, 192) and c (301.5, 336) in pixels.
    private func three() throws -> ControlLayout {
        try layout([control("a", x: 0.3, y: 0.4), control("b", x: 0.6, y: 0.4, order: 2), control("c", x: 0.45, y: 0.7, order: 3)])
    }

    private let pa = CGPoint(x: 201, y: 192), pb = CGPoint(x: 402, y: 192), pc = CGPoint(x: 301.5, y: 336)

    private func click(_ d: EnvisionProDevice, _ p: CGPoint, shift: Bool = false) {
        d.zonePress(at: p, side: side, view: natural, shift: shift)
        d.zoneReleased(at: p, side: side, view: natural)
    }

    private func zone(_ d: EnvisionProDevice, _ id: String) throws -> Zone {
        let l = try XCTUnwrap(d.layout)
        return l.zone(for: try XCTUnwrap(l.control(id: id)))
    }

    private func assertEqual(_ a: Double, _ b: Double, accuracy: Double = 1e-9, _ m: String = "", line: UInt = #line) {
        XCTAssertEqual(a, b, accuracy: accuracy, m, line: line)
    }

    // MARK: Selection: Shift-click

    func testShiftClickAddsAndRemovesAndSelectedZoneControlNeedsExactlyOne() throws {
        let d = editing(try three())
        click(d, pa)
        XCTAssertEqual(d.editor.zoneSelection, ["a"])
        XCTAssertEqual(d.selectedZoneControl?.id, "a")
        let before = d.layout
        click(d, pb, shift: true)
        XCTAssertEqual(d.editor.zoneSelection, ["a", "b"], "Shift adds, in the order picked")
        XCTAssertNil(d.selectedZoneControl, "several selected: no single control")
        XCTAssertEqual(d.selectedZoneIDs, ["a", "b"])
        click(d, pc, shift: true)
        XCTAssertEqual(d.editor.zoneSelection, ["a", "b", "c"])
        click(d, pa, shift: true)
        XCTAssertEqual(d.editor.zoneSelection, ["b", "c"], "Shift on a selected zone takes it out; the next one is the first")
        click(d, pb, shift: true)
        XCTAssertEqual(d.selectedZoneControl?.id, "c", "one left: today's tools again")
        XCTAssertEqual(d.layout, before, "selecting writes nothing")
        XCTAssertTrue(d.editor.undoStack.isEmpty)
        XCTAssertNil(d.editor.zoneDrag, "a Shift press starts no drag")
        // A plain click on a zone selects it alone.
        click(d, pa, shift: true)
        click(d, pb)
        XCTAssertEqual(d.editor.zoneSelection, ["b"])
    }

    func testAddToSelectionKeepsTheOrder() throws {
        let d = editing(try three(), selected: ["b"])
        d.addToZoneSelection("a")
        d.addToZoneSelection("a")
        XCTAssertEqual(d.editor.zoneSelection, ["b", "a"])
    }

    // MARK: Selection: the box

    func testABoxOnEmptySpaceSelectsTheZonesItTouchesWithAndWithoutShift() throws {
        let d = editing(try three(), selected: ["c"])
        let start = CGPoint(x: 150, y: 140), end = CGPoint(x: 450, y: 240)          // touches a and b, not c
        d.zonePress(at: start, side: side, view: natural, shift: false)
        XCTAssertNil(d.editor.zoneMarquee, "no box before the pointer moves past the slop")
        d.zoneDragged(to: CGPoint(x: 152, y: 141), side: side, view: natural)
        XCTAssertNil(d.editor.zoneMarquee)
        d.zoneDragged(to: end, side: side, view: natural)
        XCTAssertEqual(d.editor.zoneMarquee?.side, side)
        XCTAssertEqual(d.editor.zoneMarquee?.rect, CGRect(x: 150, y: 140, width: 300, height: 100))
        d.zoneReleased(at: end, side: side, view: natural)
        XCTAssertNil(d.editor.zoneMarquee)
        XCTAssertEqual(d.editor.zoneSelection, ["a", "b"], "without Shift the box replaces the selection")
        XCTAssertTrue(d.editor.undoStack.isEmpty)

        // With Shift it adds, after what was selected.
        d.setZoneSelection(["c"])
        d.zonePress(at: start, side: side, view: natural, shift: true)
        d.zoneDragged(to: end, side: side, view: natural)
        d.zoneReleased(at: end, side: side, view: natural)
        XCTAssertEqual(d.editor.zoneSelection, ["c", "a", "b"])
        // A box that touches nothing changes nothing.
        d.zonePress(at: CGPoint(x: 600, y: 440), side: side, view: natural, shift: false)
        d.zoneDragged(to: CGPoint(x: 640, y: 470), side: side, view: natural)
        d.zoneReleased(at: CGPoint(x: 640, y: 470), side: side, view: natural)
        XCTAssertEqual(d.editor.zoneSelection, ["c", "a", "b"])
    }

    func testNoBoxWhileRedrawing() throws {
        let d = editing(try three(), selected: ["a"])
        d.beginRedraw()
        XCTAssertNotNil(d.editor.redraw)
        d.zonePress(at: CGPoint(x: 500, y: 100), side: side, view: natural, shift: false)
        d.zoneDragged(to: CGPoint(x: 600, y: 200), side: side, view: natural)
        XCTAssertNil(d.editor.zoneMarquee)
        d.zoneReleased(at: CGPoint(x: 600, y: 200), side: side, view: natural)
        XCTAssertEqual(d.editor.zoneSelection, ["a"])
    }

    func testAnEmptyClickDeselectsOnlyWithoutShift() throws {
        let d = editing(try three(), selected: ["a", "b"])
        click(d, CGPoint(x: 600, y: 440), shift: true)
        XCTAssertEqual(d.editor.zoneSelection, ["a", "b"], "Shift keeps the selection")
        click(d, CGPoint(x: 600, y: 440))
        XCTAssertTrue(d.editor.zoneSelection.isEmpty)
    }

    // MARK: Selection: a line

    func testALineAndZonesAreNeverSelectedTogether() throws {
        let d = editing(try three(), selected: ["a", "b"])
        d.selectLine("front.middle")
        XCTAssertEqual(d.editor.selectedLine, "front.middle")
        XCTAssertTrue(d.editor.zoneSelection.isEmpty)
        XCTAssertEqual(d.selectedLineInfo?.line.name, "Middle")
        d.selectZone("c")
        XCTAssertNil(d.editor.selectedLine)
        XCTAssertEqual(d.editor.zoneSelection, ["c"])
        d.selectLine("front.middle")
        d.toggleZoneSelection("a")
        XCTAssertNil(d.editor.selectedLine, "Shift-click on a zone lets the line go")
        d.selectLine("nope")
        XCTAssertNil(d.editor.selectedLine, "an unknown line is not selected")
    }

    func testUndoAndSwitchTargetClearTheLineSelectionTheBoxAndTheLiveZones() throws {
        let d = editing(try three(), selected: ["a"])
        let line = try XCTUnwrap(d.addLine(axis: .vertical))
        XCTAssertEqual(d.editor.selectedLine, line, "a new line is selected")
        XCTAssertTrue(d.editor.zoneSelection.isEmpty)
        d.editor.zoneMarquee = (side, CGRect(x: 1, y: 1, width: 5, height: 5))
        d.editor.liveZones = ["a": .circle(cx: 0.1, cy: 0.1, r: 0.01)]
        d.undoEdit()
        XCTAssertNil(d.editor.selectedLine, "the line is gone")
        XCTAssertNil(d.editor.zoneMarquee)
        XCTAssertTrue(d.editor.liveZones.isEmpty)
        // A line that is still there is let go by undo as well.
        _ = d.addLine(axis: .horizontal)
        d.moveMirrorLine(id: "front.middle", at: 0.4)
        d.selectLine("front.middle")
        d.undoEdit()
        XCTAssertNil(d.editor.selectedLine)
        // Switching to Labels drops all three; the zone ids that left the view are dropped too.
        d.selectLine("front.middle")
        d.editor.zoneMarquee = (side, CGRect(x: 1, y: 1, width: 5, height: 5))
        d.editor.liveZones = ["a": .circle(cx: 0.1, cy: 0.1, r: 0.01)]
        d.editor.switchTarget(.labels)
        XCTAssertNil(d.editor.selectedLine); XCTAssertNil(d.editor.zoneMarquee); XCTAssertTrue(d.editor.liveZones.isEmpty)
        d.editor.switchTarget(.zones)
        d.setZoneSelection(["a", "b"])
        d.updateControl("b") { $0.placed = false }
        XCTAssertEqual(d.editor.zoneSelection, ["a"], "a zone that left the view leaves the selection")
        d.undoEdit()
        XCTAssertEqual(d.editor.zoneSelection, ["a"])
    }

    // MARK: Menu Align

    func testMenuAlignInZonesMovesZonesAndNotLabels() throws {
        var l = try three()
        l.controls[0].labelDx = 0.1; l.controls[1].labelDy = 0.2
        let d = editing(l, selected: ["a", "b"])
        let labelsBefore = d.layout?.controls.map { [$0.x, $0.y, $0.labelDx ?? -1, $0.labelDy ?? -1] }
        XCTAssertTrue(d.canPerformAlign(.leftEdges))
        XCTAssertFalse(d.canPerformAlign(.distributeHorizontally), "needs three")
        d.performAlign(.leftEdges)
        XCTAssertNil(d.editor.alignRequest, "the label align is not asked")
        assertEqual(try zone(d, "b").cx, 0.3)
        assertEqual(try zone(d, "a").cx, 0.3)
        XCTAssertEqual(d.layout?.controls.map { [$0.x, $0.y, $0.labelDx ?? -1, $0.labelDy ?? -1] }, labelsBefore, "labels and legacy x / y untouched")
        XCTAssertEqual(d.editor.undoStack.count, 1)
        // In Labels it is the label align.
        d.editor.switchTarget(.labels)
        d.editor.selection = ["a", "b"]
        d.performAlign(.leftEdges)
        XCTAssertNotNil(d.editor.alignRequest)
    }

    func testAlignSaysWhichFollowersWereKept() throws {
        var l = try three()
        XCTAssertTrue(l.setFollow("b", leader: "c", mirrorV: nil, mirrorH: nil, position: .horizontal))
        l = l.applyingFollows(old: l)
        let d = editing(l, selected: ["a", "b", "c"])
        let note = d.alignSelectedZones(.leftEdges)
        XCTAssertEqual(note, "1 follower kept: it follows C.")
        XCTAssertEqual(d.editor.zoneNote, note)
        XCTAssertEqual(ZoneEditBar.hint(edit: d.layoutEdit, editor: d.editor), note)
        // A refusal is shown.
        let d2 = editing(l, selected: ["c", "b"])
        XCTAssertEqual(d2.alignSelectedZones(.mirrorPositions), "The second zone follows the first; unlink it first.")
        // The note goes with the next selection change.
        d.selectZone("a")
        XCTAssertNil(d.editor.zoneNote)
    }

    // MARK: Line tags

    func testALineTagIsHitBeforeZonesAndAClickOnItSelectsTheLine() throws {
        // A zone sits under the Middle line's tag (the tag is inside the top edge at x = 335).
        let l = try layout([control("a", x: 0.3, y: 0.4), control("t", x: 0.5, y: 0.03, radius: 0.03, order: 2)])
        let d = editing(l, selected: ["a"])
        let tags = d.lineTags(side: side, view: natural, frameSize: CGSize(width: 670, height: 480))
        let tag = try XCTUnwrap(tags.first { $0.id == "front.middle" })
        XCTAssertTrue(tag.frame.minY >= 0 && tag.frame.maxX <= 670, "inside the frame")
        let centre = CGPoint(x: tag.frame.midX, y: tag.frame.midY)
        let info = l.images.info(for: side)
        func hit(_ p: CGPoint, selected: (id: String, geometry: ZoneGeometry)? = nil, lines: [ZoneEditModel.LineTag]) -> ZoneEditModel.Hit {
            ZoneEditModel.hit(at: p, view: natural, info: info, side: side, layout: l, cache: d.zoneGeometry,
                              selected: selected, selectedPoint: nil, lines: lines)
        }
        XCTAssertEqual(hit(centre, lines: tags), .line("front.middle"))
        XCTAssertEqual(hit(centre, lines: []), .zone("t"), "without the tag the zone under it is hit")
        XCTAssertEqual(hit(CGPoint(x: 335, y: 30), lines: tags), .zone("t"), "below the tag the zone is hit")
        // The selected zone's own handles come before the tag: a zone whose handle sits on the tag.
        let g = try XCTUnwrap(d.zoneGeometry["t"])
        let handle = try XCTUnwrap(ZoneEditModel.handlePositions(of: g, turnGap: 22)[.radius])
        let tagsOnHandle = [ZoneEditModel.LineTag(id: "x", axis: .vertical, text: "x", frame: CGRect(x: handle.x - 20, y: handle.y - 9, width: 40, height: 18))]
        XCTAssertEqual(hit(handle, selected: ("t", g), lines: tagsOnHandle), .handle(.radius))
        // The press selects the line and lets the zone go.
        d.zonePress(at: centre, side: side, view: natural, frameSize: CGSize(width: 670, height: 480), shift: false)
        d.zoneReleased(at: centre, side: side, view: natural)
        XCTAssertEqual(d.editor.selectedLine, "front.middle")
        XCTAssertTrue(d.editor.zoneSelection.isEmpty)
        XCTAssertTrue(d.editor.undoStack.isEmpty)
    }

    func testNewLineGoesOnTheSelectedLinesPicture() throws {
        let l = try layout([control("a", x: 0.3, y: 0.4)])
        let d = editing(l, selected: ["a"])
        XCTAssertEqual(d.newLineSide, .front, "a selected zone's picture")
        let backLine = try XCTUnwrap(d.addMirrorLine(side: .back, axis: .vertical))
        d.selectLine(backLine)
        XCTAssertEqual(d.selectedLineInfo?.side, .back)
        XCTAssertEqual(d.newLineSide, .back)
        let added = try XCTUnwrap(d.addLine(axis: .horizontal))
        XCTAssertEqual(d.layout?.mirrorLine(id: added)?.side, .back, "the new line is on the selected line's picture")
    }

    func testTagsOfCloseLinesNeverOverlap() {
        let view = ViewGeometry(originX: 0, imgW: 400, imgH: 300)
        let frameSize = CGSize(width: 400, height: 300)
        let lines = [MirrorLine(id: "v1", axis: .vertical, at: 0.5, name: "Middle"), MirrorLine(id: "v2", axis: .vertical, at: 0.51, name: "Line 1"),
                     MirrorLine(id: "h1", axis: .horizontal, at: 0.5, name: "Row"), MirrorLine(id: "h2", axis: .horizontal, at: 0.51, name: "Row 2")]
        let tags = ZoneEditModel.lineTags(lines: lines, view: view, frameSize: frameSize, used: [])
        XCTAssertEqual(tags.map(\.id), ["v1", "v2", "h1", "h2"], "the lines' order is kept")
        for (i, a) in tags.enumerated() {
            XCTAssertTrue(CGRect(x: -0.001, y: -0.001, width: 400.002, height: 300.002).contains(a.frame), "\(a.id) inside the frame")
            for b in tags[(i + 1)...] { XCTAssertFalse(a.frame.intersects(b.frame), "\(a.id) and \(b.id) overlap") }
        }
        let h = ZoneEditModel.Metrics.tagHeight
        XCTAssertEqual(tags[1].frame.minY, tags[0].frame.maxY + 2, accuracy: 0.001, "pushed down by its height plus 2")
        XCTAssertEqual(tags[1].frame.midX, 0.51 * 400, accuracy: 0.001, "still centred on its line")
        XCTAssertEqual(tags[3].frame.maxX, tags[2].frame.maxX - tags[3].frame.width - 2, accuracy: 0.001, "a horizontal tag is pushed left by its width plus 2")
        XCTAssertEqual(tags[3].frame.midY, 0.51 * 300, accuracy: 0.001, "still centred on its line")
        XCTAssertEqual(tags[1].frame.height, h)
    }

    func testTagsStayInsideTheFrame() {
        // A view with a left and a right gutter: horizontal tags go in the right gutter; with no gutter inside the right edge.
        let lines = [MirrorLine(id: "v", axis: .vertical, at: 0, name: "Left edge"), MirrorLine(id: "v2", axis: .vertical, at: 1, name: "Right edge"),
                     MirrorLine(id: "h", axis: .horizontal, at: 0.5, name: "Row"), MirrorLine(id: "h2", axis: .horizontal, at: 1, name: "Bottom")]
        let withGutter = ZoneEditModel.lineTags(lines: lines, view: ViewGeometry(originX: 100, imgW: 400, imgH: 300),
                                                frameSize: CGSize(width: 700, height: 300), used: ["h"])
        let frame = CGRect(x: -0.001, y: -0.001, width: 700.002, height: 300.002)
        for t in withGutter { XCTAssertTrue(frame.contains(t.frame), "\(t.id) inside the frame") }
        XCTAssertGreaterThanOrEqual(withGutter[2].frame.minX, 500, "a horizontal tag sits in the right gutter")
        XCTAssertTrue(withGutter[2].text.hasSuffix("(used)"))
        XCTAssertEqual(withGutter[0].frame.minY, ZoneEditModel.Metrics.tagInset, "a vertical tag is inside the top edge")
        let none = ZoneEditModel.lineTags(lines: lines, view: ViewGeometry(originX: 0, imgW: 400, imgH: 300),
                                          frameSize: CGSize(width: 400, height: 300), used: [])
        for t in none { XCTAssertTrue(CGRect(x: -0.001, y: -0.001, width: 400.002, height: 300.002).contains(t.frame), "\(t.id) inside the frame") }
        XCTAssertLessThanOrEqual(none[2].frame.maxX, 400, "with no gutter, inside the image's right edge")
    }

    // MARK: Live followers

    private func mirrored() throws -> ControlLayout {
        var l = try three()
        XCTAssertTrue(l.setFollow("b", leader: "a", mirrorV: "front.middle", mirrorH: nil, position: .both))
        return l.applyingFollows(old: l)
    }

    func testALeaderDragShowsItsFollowersLiveAndWritesOnceOnRelease() throws {
        let d = editing(try mirrored())
        let before = d.layout
        d.zonePress(at: pa, side: side, view: natural, shift: false)
        XCTAssertTrue(d.editor.liveZones.isEmpty)
        d.zoneDragged(to: CGPoint(x: pa.x + 67, y: pa.y + 24), side: side, view: natural)
        XCTAssertEqual(Set(d.editor.liveZones.keys), ["a", "b"], "the dragged zone and its follower")
        assertEqual(d.editor.liveZones["a"]!.cx, 0.4)
        assertEqual(d.editor.liveZones["b"]!.cx, 0.6, "mirrored across the Middle line")
        XCTAssertTrue(d.editor.isLive("b"))
        XCTAssertFalse(d.editor.isLive("c"))
        XCTAssertEqual(d.layout, before, "nothing is written while dragging")
        d.zoneReleased(at: CGPoint(x: pa.x + 67, y: pa.y + 24), side: side, view: natural)
        XCTAssertTrue(d.editor.liveZones.isEmpty); XCTAssertNil(d.editor.liveZone)
        XCTAssertEqual(d.editor.undoStack.count, 1)
        assertEqual(try zone(d, "a").cx, 0.4)
        assertEqual(try zone(d, "b").cx, 0.6)
        d.undoEdit()
        XCTAssertEqual(d.layout, before)
    }

    func testDraggingALineTagMovesItLiveAndWritesOnceOnRelease() throws {
        let d = editing(try mirrored())
        let before = d.layout
        let frameSize = CGSize(width: 670, height: 480)
        let tag = try XCTUnwrap(d.lineTags(side: side, view: natural, frameSize: frameSize).first { $0.id == "front.middle" })
        let p = CGPoint(x: tag.frame.midX, y: tag.frame.midY)
        d.zonePress(at: p, side: side, view: natural, frameSize: frameSize, shift: false)
        let to = CGPoint(x: p.x + 67, y: p.y)
        d.zoneDragged(to: to, side: side, view: natural)
        assertEqual(try XCTUnwrap(d.editor.liveLine).at, 0.6)
        assertEqual(try XCTUnwrap(d.editor.liveZones["b"]).cx, 2 * 0.6 - 0.3, "the follower that uses the line moves live")
        XCTAssertEqual(d.layout, before, "the preview writes nothing")
        d.zoneReleased(at: to, side: side, view: natural)
        XCTAssertNil(d.editor.liveLine); XCTAssertTrue(d.editor.liveZones.isEmpty)
        XCTAssertEqual(d.editor.undoStack.count, 1, "one move, one step")
        assertEqual(try XCTUnwrap(d.layout?.mirrorLine(id: "front.middle")).line.at, 0.6)
        assertEqual(try zone(d, "b").cx, 2 * 0.6 - 0.3)
        XCTAssertEqual(d.editor.selectedLine, "front.middle")
        // A click on the tag without moving writes nothing.
        let stack = d.editor.undoStack.count
        let tag2 = try XCTUnwrap(d.lineTags(side: side, view: natural, frameSize: frameSize).first { $0.id == "front.middle" })
        click(d, CGPoint(x: tag2.frame.midX, y: tag2.frame.midY))
        XCTAssertEqual(d.editor.undoStack.count, stack)
    }

    // MARK: One undo step per action

    func testFollowUnlinkAndLineActionsAreOneStepEach() throws {
        let d = editing(try three(), selected: ["b"])
        func step(_ name: String, _ body: () -> Void, file: StaticString = #filePath, line: UInt = #line) {
            let n = d.editor.undoStack.count
            body()
            XCTAssertEqual(d.editor.undoStack.count, n + 1, "\(name): one undo step", file: file, line: line)
        }
        step("choose a leader") { d.changeLeader(of: "b", to: "a") }
        XCTAssertEqual(d.layout?.control(id: "b")?.follow?.of, "a")
        step("mirror") { d.changeMirror(of: "b", axis: .vertical, to: "front.middle") }
        step("position") { d.changePosition(of: "b", to: .both) }
        assertEqual(try zone(d, "b").cx, 0.7, "the exact mirror place across the Middle line")
        step("another leader") { d.changeLeader(of: "b", to: "c") }
        XCTAssertEqual(d.layout?.control(id: "b")?.follow?.mirrorV, "front.middle", "the mirror and Position are kept")
        step("unlink") { d.changeLeader(of: "b", to: nil) }
        XCTAssertNil(d.layout?.control(id: "b")?.follow)
        d.setZoneSelection(["a", "b"])
        step("align") { d.alignSelectedZones(.leftEdges) }
        d.setZoneSelection(["a", "b", "c"])
        step("follow the first") { XCTAssertEqual(d.followFirstSelected(position: .both), []) }
        XCTAssertEqual(d.layout?.control(id: "c")?.follow?.of, "a")
        var line = ""
        step("add a line") { line = d.addLine(axis: .horizontal) ?? "" }
        XCTAssertEqual(line, "front.line1")
        XCTAssertEqual(d.layout?.lines(on: .front).map(\.id), ["front.middle", "front.line1"])
        step("move a line") { d.moveMirrorLine(id: line, at: 0.55) }
        step("remove a line") { d.removeSelectedLine() }
        XCTAssertNil(d.editor.selectedLine)
        XCTAssertEqual(d.layout?.lines(on: .front).map(\.id), ["front.middle"])
        // Everything back, one step at a time.
        while d.canUndoEdit { d.undoEdit() }
        XCTAssertEqual(d.layout, try three())
    }

    func testFollowFirstReportsTheLinksItRefused() throws {
        var l = try three()
        XCTAssertTrue(l.setFollow("a", leader: "b", mirrorV: nil, mirrorH: nil, position: .off))
        let d = editing(l, selected: ["c", "a", "b"])
        let refused = d.followFirstSelected(position: .off)          // c leads; b already leads a... c follows nobody, so a and b follow c
        XCTAssertEqual(refused, [], "a follows b, then b follows c: no loop")
        d.setZoneSelection(["a", "c"])                               // c now leads a through b: a leading c would be a loop
        let again = d.followFirstSelected(position: .off)
        XCTAssertEqual(again, ["c"])
        XCTAssertEqual(d.editor.zoneNote, "Not linked: C (it already leads the first zone, or it is not on a view).")
    }

    func testNewLinesGoToTheSelectedZonesPictureElseTheFirstShown() throws {
        let l = try layout([control("a", view: .back), control("b", view: .front, order: 2)])
        let d = editing(l, selected: ["a"])
        XCTAssertEqual(d.newLineSide, .back)
        XCTAssertEqual(d.addLine(axis: .vertical), "back.line1")
        d.selectZone(nil)
        XCTAssertEqual(d.newLineSide, .sideLeft, "no zone selected: the first picture shown")
        XCTAssertEqual(d.addLine(axis: .horizontal), "sideLeft.line1")
    }

    // MARK: The Follow box's data

    func testMirrorChoicesSummaryAndMissingLeader() throws {
        let l = try layout([control("a", view: .sideLeft), control("b", view: .sideRight, order: 2), control("c", view: .sideRight, order: 3)])
        let d = editing(l, selected: ["b"])
        XCTAssertNil(d.followSummary(for: "b"))
        XCTAssertEqual(d.mirrorChoices(for: "b", axis: .vertical).map(\.title), ["none", "Middle"])
        d.changeLeader(of: "b", to: "a")
        XCTAssertEqual(d.mirrorChoices(for: "b", axis: .vertical).map(\.title), ["none", "Middle", "picture edges"],
                       "a leader on another picture offers picture edges")
        XCTAssertEqual(d.mirrorChoices(for: "b", axis: .horizontal).map(\.title), ["none"])
        d.changeMirror(of: "b", axis: .vertical, to: ZoneFollow.pictureEdges)
        d.changePosition(of: "b", to: .both)
        XCTAssertEqual(d.followSummary(for: "b"), "Follows A, mirrored \u{2194} across picture edges, position both")
        XCTAssertEqual(d.followedByText(for: "a"), "Followed by B (mirrored)")
        d.changeMirror(of: "b", axis: .vertical, to: "sideRight.middle")
        XCTAssertEqual(d.followSummary(for: "b"), "Follows A, mirrored \u{2194} across Middle, position both")
        // The candidates leave out the zone's own followers and itself.
        XCTAssertEqual(Set(d.followLeaderChoices(for: "a").map(\.id)), ["c"], "b follows a, so a cannot follow b")
        // A leader that is not in the layout.
        var broken = try XCTUnwrap(d.layout)
        broken.controls[1].follow = ZoneFollow(of: "ghost", position: .off)
        let d2 = editing(broken, selected: ["b"])
        XCTAssertEqual(d2.followSummary(for: "b"), "Follows (missing)")
        XCTAssertTrue(d2.followLeaderChoices(for: "b").contains { $0.id == "ghost" && $0.label == "(missing)" })
        d2.changeLeader(of: "b", to: nil)
        XCTAssertNil(d2.layout?.control(id: "b")?.follow, "Unlink frees a link to a missing zone")
    }

    // MARK: The polygon turn handle

    func testAPolygonTurnHandleTurnsItAboutItsCentroidEndToEnd() throws {
        let poly = Zone.polygon([[0.4, 0.4], [0.5, 0.4], [0.5, 0.55], [0.4, 0.55]])
        let l = try layout([control("p", radius: nil, zone: poly)])
        let d = editing(l, selected: ["p"])
        let g = try XCTUnwrap(d.selectedZoneGeometry)
        let turn = try XCTUnwrap(ZoneEditModel.handlePositions(of: g, turnGap: Double(ZoneEditModel.Metrics.turnGap))[.turn])
        let c = g.centre
        let r = Double(hypot(turn.x - c.x, turn.y - c.y))
        d.zonePress(at: turn, side: side, view: natural, shift: false)
        XCTAssertEqual(d.editor.zoneDrag?.target, .handle(.turn), "the polygon's turn handle is hit")
        let quarter = CGPoint(x: Double(c.x) + r, y: Double(c.y))       // a quarter turn clockwise from "above"
        d.zoneDragged(to: quarter, side: side, view: natural)
        XCTAssertNotNil(d.editor.liveZone)
        d.zoneReleased(at: quarter, side: side, view: natural)
        XCTAssertEqual(d.editor.undoStack.count, 1)
        let out = try zone(d, "p")
        XCTAssertEqual(out.pts.count, 4)
        // Point 0 turned a quarter about the centroid, in pixels.
        let px = poly.pts[0][0] * W - Double(c.x), py = poly.pts[0][1] * H - Double(c.y)
        assertEqual(out.pts[0][0] * W, Double(c.x) - py, accuracy: 1e-6)
        assertEqual(out.pts[0][1] * H, Double(c.y) + px, accuracy: 1e-6)
        // The centroid did not move.
        let g2 = try XCTUnwrap(d.selectedZoneGeometry)
        assertEqual(Double(g2.centre.x), Double(c.x), accuracy: 1e-6); assertEqual(Double(g2.centre.y), Double(c.y), accuracy: 1e-6)
        d.undoEdit()
        XCTAssertEqual(try zone(d, "p"), poly)
    }

    // MARK: A follower is moved only

    func testAFollowerOffersNoHandlesAndItsShapeToolsDoNothing() throws {
        let d = editing(try mirrored(), selected: ["b"])
        XCTAssertNotNil(d.selectedZoneControl?.follow)
        let z0 = try zone(d, "b")
        d.setZoneShape(.rect)
        XCTAssertEqual(try zone(d, "b"), z0)
        let g = try XCTUnwrap(d.selectedZoneGeometry)
        let handle = try XCTUnwrap(ZoneEditModel.handlePositions(of: g, turnGap: 22)[.radius])
        d.zonePress(at: handle, side: side, view: natural, shift: false)
        XCTAssertNotEqual(d.editor.zoneDrag?.target, .handle(.radius))
    }
}
