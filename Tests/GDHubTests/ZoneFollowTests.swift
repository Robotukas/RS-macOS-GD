import XCTest
import Combine
@testable import GDHub

/// Zones, phase Z6: follow links, mirror lines, propagation, polygon turning and Align as pure functions, and the device's
/// write paths (one write per action). Every file lands in the unit tests' throw-away support folder
/// (`MappingStore.testSupportDirectory`), never in the owner's real one; the tests skip themselves when that is not the
/// folder in use.
@MainActor
final class ZoneFollowTests: XCTestCase {
    typealias Control = ControlLayout.Control
    typealias Model = ZoneFollowModel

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

    /// Front and back are 670 x 480; the side views 320 x 480.
    private let W = 670.0, H = 480.0
    private var size: CGSize { CGSize(width: W, height: H) }
    private var natural: ViewGeometry { ViewGeometry(originX: 0, imgW: 670, imgH: 480) }

    private func bundled() throws -> ControlLayout { try XCTUnwrap(ControlLayout.loadFromBundle()) }

    private func control(_ id: String, view: ControlLayout.Side = .back, x: Double = 0.5, y: Double = 0.5, radius: Double? = nil,
                         zone: Zone? = nil, placed: Bool? = nil, order: Int = 1) -> Control {
        var c = Control(id: id, label: id.uppercased(), kind: .button, order: order, view: view, x: x, y: y)
        c.radius = radius; c.zone = zone; c.placed = placed
        return c
    }

    private func layout(_ controls: [Control]) throws -> ControlLayout {
        var l = try bundled()
        l.controls = controls
        return l
    }

    private func device(_ l: ControlLayout) -> EnvisionProDevice {
        EnvisionProDevice(layout: l, store: MappingStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("zone-follow-\(UUID().uuidString).json")))
    }

    private func editing(_ l: ControlLayout) -> EnvisionProDevice {
        let d = device(l)
        d.beginEditingLayout()
        XCTAssertTrue(d.editor.isEditing)
        d.editor.switchTarget(.zones)
        return d
    }

    /// `l` with `f` following `leader`, brought up to date the way the device does it.
    private func linked(_ l: ControlLayout, _ f: String, _ leader: String, v: String? = nil, h: String? = nil,
                        pos: ZoneFollow.Position = .off, file: StaticString = #filePath, line: UInt = #line) -> ControlLayout {
        var n = l
        XCTAssertTrue(n.setFollow(f, leader: leader, mirrorV: v, mirrorH: h, position: pos), file: file, line: line)
        return n.applyingFollows(old: l)
    }

    private func zone(_ l: ControlLayout, _ id: String) -> Zone { l.zone(for: l.control(id: id)!) }

    /// `l` after control `id` got a new zone, propagated as `updateControl` does.
    private func moving(_ l: ControlLayout, _ id: String, to z: Zone) -> ControlLayout {
        var n = l
        n.controls[n.controls.firstIndex { $0.id == id }!].zone = z
        return n.applyingFollows(old: l, explicit: [id])
    }

    private func assertEqual(_ a: Double, _ b: Double, accuracy: Double = 1e-9, _ m: String = "", line: UInt = #line) {
        XCTAssertEqual(a, b, accuracy: accuracy, m, line: line)
    }

    private func encoder() -> JSONEncoder {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e
    }

    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/layouts/\(name)"))
    }

    private func object(_ l: ControlLayout) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(l)) as? [String: Any])
    }

    private func decode(_ obj: [String: Any]) throws -> ControlLayout {
        try JSONDecoder().decode(ControlLayout.self, from: JSONSerialization.data(withJSONObject: obj))
    }

    /// Counts the assignments of the device's `layout`.
    private func countAssignments(_ d: EnvisionProDevice, _ bag: inout Set<AnyCancellable>) -> () -> Int {
        var n = 0
        d.layoutEdit.$layout.dropFirst().sink { _ in n += 1 }.store(in: &bag)
        return { n }
    }

    // MARK: Lenient decoding

    func testBadFollowAndBadLinesDecodeWithoutLosingTheLayout() throws {
        var obj = try object(try bundled())
        var controls = try XCTUnwrap(obj["controls"] as? [[String: Any]])
        let bad: [Any] = ["circle", [Any](), 5, NSNull(), ["of": ""], ["of": "x", "anchor": [1.0]], ["of": "x", "anchor": [1.0, "a"]],
                          ["position": "both"], ["of": 7]]
        for (i, b) in bad.enumerated() { controls[i]["follow"] = b }
        controls[10]["follow"] = ["of": controls[11]["id"] as Any, "position": "both", "anchor": [0.25, 0.5], "mirrorV": "front.middle"]
        controls[12]["follow"] = ["of": controls[11]["id"] as Any, "position": "sideways"]          // unknown position: off
        obj["controls"] = controls
        obj["mirrorLines"] = [
            "front": [5, ["id": "a"], ["id": "b", "axis": "vertical", "at": 1.5], ["id": "c", "axis": "vertical", "at": -0.1],
                      ["id": "d", "axis": "diagonal", "at": 0.2], ["id": "e", "axis": "horizontal", "at": 0.4, "name": "Row"],
                      ["id": "e", "axis": "horizontal", "at": 0.6], ["id": "f", "axis": "vertical", "at": 0.25]],
            "back": "nope", "sideLeft": [],
        ] as [String: Any]
        let l = try decode(obj)
        XCTAssertEqual(l.controls.count, 31, "the layout is not lost")
        for i in 0..<9 { XCTAssertNil(l.controls[i].follow, "bad follow \(i)") }
        XCTAssertEqual(l.controls[10].follow, ZoneFollow(of: l.controls[11].id, mirrorV: "front.middle", position: .both, anchor: [0.25, 0.5]))
        XCTAssertEqual(l.controls[12].follow?.position, .off)
        XCTAssertEqual(l.mirrorLines?["front"]?.map(\.id), ["e", "f"], "bad, outside and repeated lines are dropped; the rest stay in order")
        XCTAssertEqual(l.mirrorLines?["front"]?.first?.name, "Row")
        XCTAssertNil(l.mirrorLines?["back"], "a picture whose lines are not a list has the Middle again")
        XCTAssertEqual(l.mirrorLines?["sideLeft"], [], "an empty list stays: no lines")
        XCTAssertEqual(l.lines(on: .back).map(\.id), ["back.middle"])
        XCTAssertEqual(l.lines(on: .sideLeft), [])
        // Something that is not an object at all.
        obj["mirrorLines"] = [1, 2]
        XCTAssertNil(try decode(obj).mirrorLines)
        obj["mirrorLines"] = NSNull()
        XCTAssertNil(try decode(obj).mirrorLines)
    }

    func testLoopsAndSelfLinksAreDroppedAtLoad() throws {
        var obj = try object(try bundled())
        var controls = try XCTUnwrap(obj["controls"] as? [[String: Any]])
        let id = { (i: Int) in controls[i]["id"] as Any }
        controls[0]["follow"] = ["of": id(1)]                 // 0 <-> 1
        controls[1]["follow"] = ["of": id(0)]
        controls[2]["follow"] = ["of": id(2)]                 // itself
        controls[3]["follow"] = ["of": id(4)]                 // 3 -> 4 -> 5 -> 3
        controls[4]["follow"] = ["of": id(5)]
        controls[5]["follow"] = ["of": id(3)]
        controls[6]["follow"] = ["of": id(0)]                 // hangs off a loop: kept
        controls[7]["follow"] = ["of": id(8)]                 // a chain: kept
        controls[8]["follow"] = ["of": "no such control"]     // dangling: kept (counts as none)
        obj["controls"] = controls
        let l = try decode(obj)
        for i in 0...5 { XCTAssertNil(l.controls[i].follow, "link \(i) is in a loop or to itself") }
        XCTAssertEqual(l.controls[6].follow?.of, l.controls[0].id)
        XCTAssertEqual(l.controls[7].follow?.of, l.controls[8].id)
        XCTAssertEqual(l.controls[8].follow?.of, "no such control")
        // The same through the file paths.
        var bad = try bundled()
        bad.controls[0].follow = ZoneFollow(of: bad.controls[1].id)
        bad.controls[1].follow = ZoneFollow(of: bad.controls[0].id)
        XCTAssertTrue(bad.saveAsUserLayout())
        let loaded = try XCTUnwrap(ControlLayout.load())
        XCTAssertNil(loaded.controls[0].follow)
        XCTAssertNil(loaded.controls[1].follow)
    }

    func testLayoutsWithoutTheNewFieldsReEncodeByteForByte() throws {
        let enc = encoder()
        let b = try bundled()
        let bytes = try enc.encode(b)
        let text = String(decoding: bytes, as: UTF8.self)
        XCTAssertFalse(text.contains("\"follow\""))
        XCTAssertFalse(text.contains("mirrorLines"))
        XCTAssertEqual(try enc.encode(JSONDecoder().decode(ControlLayout.self, from: bytes)), bytes)
        let owner = try fixture("owner-layout-2026-11-27.json")
        XCTAssertEqual(try enc.encode(JSONDecoder().decode(ControlLayout.self, from: owner)), owner)
    }

    /// The owner's own layout with the 27 zones they drew on 2026-11-27 (before follow links existed): this build reads every
    /// zone and writes the file back byte for byte, so installing it cannot lose or change a drawn zone.
    func testTheOwnersDrawnZonesSurviveThisBuildByteForByte() throws {
        let enc = encoder()
        let drawn = try fixture("owner-layout-zones-2026-11-27.json")
        let l = try JSONDecoder().decode(ControlLayout.self, from: drawn)
        XCTAssertEqual(l.controls.filter { $0.zone != nil }.count, 27)
        XCTAssertTrue(l.controls.allSatisfy { $0.follow == nil })
        XCTAssertNil(l.mirrorLines)
        XCTAssertEqual(try enc.encode(l), drawn)
    }

    /// The owner's layout as they drew it on 2026-11-28 with part 2: 31 zones, 18 of them following another (the d-pad, the
    /// G keys, A / B / Y, the right stick, and the mirrored pairs: Menu, SAX, LB / RB, LT / RT and both paddles). This build
    /// keeps every link, writes the file back byte for byte, and a leader's change reaches its followers and goes back cleanly.
    func testTheOwnersFollowLinksSurviveThisBuildAndStillWork() throws {
        let enc = encoder()
        let drawn = try fixture("owner-layout-follows-2026-11-28.json")
        let l = try JSONDecoder().decode(ControlLayout.self, from: drawn)
        XCTAssertEqual(l.controls.filter { $0.zone != nil }.count, 31)
        let followers = l.controls.filter { $0.follow != nil }
        XCTAssertEqual(followers.count, 18, "a link was dropped on reading")
        for c in followers { XCTAssertNotNil(l.control(id: c.follow!.of), "\(c.id) follows a control that is not there") }
        XCTAssertEqual(try enc.encode(l), drawn)

        // G1 leads profile and G2-G5: a wider G1 widens all five, in place; narrowing it back gives the file again.
        let g1 = zone(l, "g1")
        var wide = g1; wide.w *= 1.5
        let widened = moving(l, "g1", to: wide)
        for id in ["profile", "g2", "g3", "g4", "g5"] {
            assertEqual(zone(widened, id).w, wide.w, "\(id) did not take G1's width")
            assertEqual(zone(widened, id).cx, zone(l, id).cx, "\(id) moved although position is off")
        }
        XCTAssertEqual(try enc.encode(moving(widened, "g1", to: g1)), drawn)

        // The outer paddles mirror across the back picture's Middle: a changed left outline changes the right one, mirrored
        // left to right about its own place; putting the left one back gives the file again.
        let left = zone(l, "paddle_outer_left")
        var bent = left; bent.pts[0][1] += 0.02
        let changed = moving(l, "paddle_outer_left", to: bent)
        XCTAssertNotEqual(zone(changed, "paddle_outer_right"), zone(l, "paddle_outer_right"))
        XCTAssertEqual(zone(changed, "paddle_outer_left").pts.count, zone(changed, "paddle_outer_right").pts.count)
        // Back again, the right outline is where it was to rounding (it was re-placed at its own centre twice).
        let back = moving(changed, "paddle_outer_left", to: left)
        let was = zone(l, "paddle_outer_right").pts, now = zone(back, "paddle_outer_right").pts
        XCTAssertEqual(was.count, now.count)
        for (p, q) in zip(was, now) { assertEqual(p[0], q[0], accuracy: 1e-12); assertEqual(p[1], q[1], accuracy: 1e-12) }
    }

    func testAnEmptyLineListIsKeptAndEveryNewFieldRoundTripsByteForByte() throws {
        let enc = encoder()
        // The fixture is the owner's layout with `"mirrorLines": { "back": [] }`.
        let emptyLists = try fixture("owner-layout-empty-lines-2026-11-27.json")
        let l = try JSONDecoder().decode(ControlLayout.self, from: emptyLists)
        XCTAssertEqual(l.mirrorLines, ["back": []])
        XCTAssertEqual(l.lines(on: .back), [], "present and empty: no lines, not the Middle")
        XCTAssertEqual(try enc.encode(l), emptyLists)
        // Lines and links written by this build read back and write again the same.
        var n = try bundled()
        n.controls[0].zone = .circle(cx: 0.3, cy: 0.3, r: 0.05)
        n.controls[1].follow = ZoneFollow(of: n.controls[0].id, mirrorV: ZoneFollow.pictureEdges, position: .horizontal, anchor: [0.3, 0.3])
        n.mirrorLines = ["front": [MirrorLine(id: "front.middle", axis: .vertical, at: 0.5, name: "Middle"),
                                   MirrorLine(id: "front.line1", axis: .horizontal, at: 0.4, name: "Line 1")], "back": []]
        let once = try enc.encode(n)
        let back = try JSONDecoder().decode(ControlLayout.self, from: once)
        XCTAssertEqual(back.mergingDescribedLights(.bundled), n, "reading does not merge the described lights; the loaders do")
        XCTAssertEqual(try enc.encode(back), once)
    }

    // MARK: Derive and place

    func testReflectionIsExactAndMirroringTwiceIsTheIdentity() throws {
        let leader = Zone.pill(cx: 0.3, cy: 0.4, w: 0.12, h: 0.05, rot: 0.4)
        var l = try layout([control("a", zone: leader), control("b", x: 0.8, y: 0.6, order: 2), control("c", x: 0.1, y: 0.1, order: 3),
                            control("d", x: 0.1, y: 0.9, order: 4)])
        l.mirrorLines = ["back": [MirrorLine(id: "back.middle", axis: .vertical, at: 0.5, name: "Middle"),
                                 MirrorLine(id: "back.line1", axis: .horizontal, at: 0.45, name: "Line 1")]]
        l = linked(l, "b", "a", v: "back.middle", h: "back.line1", pos: .both)
        let b = zone(l, "b")
        XCTAssertEqual(b.shape, .pill)
        assertEqual(b.cx, 2 * 0.5 - 0.3, accuracy: 1e-12)
        assertEqual(b.cy, 2 * 0.45 - 0.4, accuracy: 1e-12)
        assertEqual(b.w, 0.12); assertEqual(b.h, 0.05)
        assertEqual(b.rot, 0.4, "two flips turn it by half a circle: the same shape")
        // c mirrors b across the same lines: back to the leader's own shape, place and turn.
        l = linked(l, "c", "b", v: "back.middle", h: "back.line1", pos: .both)
        let c = zone(l, "c")
        assertEqual(c.cx, 0.3, accuracy: 1e-12); assertEqual(c.cy, 0.4, accuracy: 1e-12)
        assertEqual(c.rot, 0.4); assertEqual(c.w, 0.12); assertEqual(c.h, 0.05)
        // One flip negates the turn; the follower's own row is kept when y is not followed.
        l = linked(l, "d", "a", v: "back.middle", pos: .horizontal)
        assertEqual(zone(l, "d").rot, -0.4); assertEqual(zone(l, "d").cx, 0.7, accuracy: 1e-12); assertEqual(zone(l, "d").cy, 0.9)
    }

    func testPositionAxesAndTheMirrorSelectsAreIndependent() throws {
        let l0 = try layout([control("a", zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", x: 0.8, y: 0.6, order: 2)])
        // Position off: only the shape is copied (mirror select or not), the place is the follower's own.
        let off = linked(l0, "b", "a", v: "back.middle")
        assertEqual(zone(off, "b").cx, 0.8); assertEqual(zone(off, "b").cy, 0.6); assertEqual(zone(off, "b").r, 0.05)
        // Vertical only: y from the leader's move (none yet), x the follower's own.
        var withLine = l0
        let lineID = withLine.addMirrorLine(on: .back, axis: .horizontal)
        let both = linked(withLine, "b", "a", v: "back.middle", h: lineID, pos: .vertical)
        assertEqual(zone(both, "b").cx, 0.8, "x is not followed")
        assertEqual(zone(both, "b").cy, 2 * 0.4 - 0.4, "y: reflected across the horizontal line at 0.4")
        let horizontal = linked(withLine, "b", "a", v: "back.middle", h: lineID, pos: .horizontal)
        assertEqual(zone(horizontal, "b").cx, 0.7); assertEqual(zone(horizontal, "b").cy, 0.6)
        // Pure place: delta and reflection.
        let f = ZoneFollow(of: "a", position: .both, anchor: [0.3, 0.4])
        let p = Model.place(f, leader: (0.35, 0.3), follower: (0.7, 0.6), lineV: nil, lineH: nil)
        assertEqual(p.x, 0.75); assertEqual(p.y, 0.5)
        let q = Model.place(f, leader: (0.35, 0.3), follower: (0.7, 0.6), lineV: 0.5, lineH: 0.25)
        assertEqual(q.x, 0.65); assertEqual(q.y, 0.2)
    }

    func testTwoHundredLeaderMovesKeepTheFollowersWithinNanometres() throws {
        var l = try layout([control("a", zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("m", x: 0.8, y: 0.6, order: 2),
                            control("d", x: 0.1, y: 0.8, order: 3)])
        l.mirrorLines = ["back": [MirrorLine(id: "back.middle", axis: .vertical, at: 0.5, name: "Middle"),
                                 MirrorLine(id: "back.line1", axis: .horizontal, at: 0.62, name: "Line 1")]]
        l = linked(l, "m", "a", v: "back.middle", h: "back.line1", pos: .both)
        l = linked(l, "d", "a", pos: .both)
        let d0 = zone(l, "d")
        var seed: UInt64 = 42
        func next() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
        for _ in 0..<200 {
            l = moving(l, "a", to: .circle(cx: 0.1 + next() * 0.8, cy: 0.1 + next() * 0.8, r: 0.05))
            let a = zone(l, "a"), m = zone(l, "m"), d = zone(l, "d")
            assertEqual(m.cx, 2 * 0.5 - a.cx, accuracy: 1e-9)
            assertEqual(m.cy, 2 * 0.62 - a.cy, accuracy: 1e-9)
            assertEqual(d.cx, d0.cx + (a.cx - 0.3), accuracy: 1e-9)
            assertEqual(d.cy, d0.cy + (a.cy - 0.4), accuracy: 1e-9)
        }
    }

    func testPolygonFlipKeepsCentroidAndAreaAndTheLeaderIsLeftAlone() throws {
        let poly = Zone.polygon([[0.1, 0.1], [0.3, 0.12], [0.35, 0.4], [0.2, 0.5], [0.08, 0.3]])
        let src = try layout([control("a", zone: poly)])
        let g = src.geometry(of: src.controls[0])
        for (fx, fy) in [(true, false), (false, true), (true, true)] {
            let z = Model.derive(leader: poly, leaderSize: size, followerSize: size, at: (0.6, 0.7), flipX: fx, flipY: fy)
            let r = try layout([control("z", zone: z)])
            let zg = r.geometry(of: r.controls[0])
            XCTAssertEqual(Double(zg.centre.x), 0.6 * W, accuracy: 1e-9, "flip \(fx) \(fy)")
            XCTAssertEqual(Double(zg.centre.y), 0.7 * H, accuracy: 1e-9)
            XCTAssertEqual(zg.area, g.area, accuracy: 1e-6)
        }
        // Flipped left <-> right: a point right of the centroid goes left of it by the same distance.
        let c = Model.centre(of: poly, size: size)
        let z = Model.derive(leader: poly, leaderSize: size, followerSize: size, at: (0.6, 0.7), flipX: true, flipY: false)
        assertEqual(z.pts[1][0] - 0.6, -(poly.pts[1][0] - c.x)); assertEqual(z.pts[1][1] - 0.7, poly.pts[1][1] - c.y)
        // A circle is unchanged by a flip; two flips of a pill keep its turn.
        XCTAssertEqual(Model.derive(leader: .circle(cx: 0.2, cy: 0.2, r: 0.05), leaderSize: size, followerSize: size, at: (0.5, 0.5), flipX: true, flipY: true),
                       .circle(cx: 0.5, cy: 0.5, r: 0.05))
        assertEqual(Model.derive(leader: .rect(cx: 0.2, cy: 0.2, w: 0.1, h: 0.05, rot: 0.7), leaderSize: size, followerSize: size, at: (0.5, 0.5), flipX: true, flipY: true).rot, 0.7)
        assertEqual(Model.derive(leader: .rect(cx: 0.2, cy: 0.2, w: 0.1, h: 0.05, rot: 0.7), leaderSize: size, followerSize: size, at: (0.5, 0.5), flipX: false, flipY: true).rot, -0.7)
    }

    func testPolygonTurnKeepsTheCentroidAndAreaAndTurnsClockwiseOnScreen() throws {
        let poly = Zone.polygon([[0.1, 0.1], [0.3, 0.12], [0.35, 0.4], [0.2, 0.5], [0.08, 0.3]])
        let r = try layout([control("a", zone: poly)])
        let g = r.geometry(of: r.controls[0])
        for a in [0.3, -1.1, .pi / 2, 3.0] {
            let t = ZoneEditModel.apply(.handle(.turn), to: poly, imageSize: size, start: CGPoint(x: g.centre.x, y: g.centre.y - 100),
                                        now: CGPoint(x: Double(g.centre.x) + 100 * sin(a), y: Double(g.centre.y) - 100 * cos(a)))
            let tl = try layout([control("t", zone: t)])
            let tg = tl.geometry(of: tl.controls[0])
            XCTAssertEqual(Double(tg.centre.x), Double(g.centre.x), accuracy: 1e-9, "turn \(a)")
            XCTAssertEqual(Double(tg.centre.y), Double(g.centre.y), accuracy: 1e-9)
            XCTAssertEqual(tg.area, g.area, accuracy: 1e-6)
        }
        // A quarter turn clockwise: a point right of the centroid goes below it.
        let diamond = Zone.polygon([[0.6, 0.5], [0.5, 0.4], [0.4, 0.5], [0.5, 0.6]])          // centroid (335, 240) px
        let t = ZoneEditModel.apply(.handle(.turn), to: diamond, imageSize: size, start: CGPoint(x: 335, y: 100), now: CGPoint(x: 600, y: 240))
        XCTAssertEqual(t.pts[0][0] * W, 335, accuracy: 1e-9)
        XCTAssertEqual(t.pts[0][1] * H, 240 + 67, accuracy: 1e-9)
        // The handle sits over the centroid, `turnGap` above the box.
        let pos = ZoneEditModel.handlePositions(of: g, turnGap: 20)
        XCTAssertEqual(Double(try XCTUnwrap(pos[.turn]).y), Double(g.box.minY) - 20, accuracy: 1e-9)
    }

    // MARK: Propagation

    func testAChainWithTheLeaderAndTheMiddleOneChangedLetsTheExplicitOnesWin() throws {
        var l = try layout([control("a", zone: .circle(cx: 0.2, cy: 0.2, r: 0.05)), control("b", x: 0.4, y: 0.4, order: 2),
                            control("c", x: 0.7, y: 0.7, order: 3)])
        l = linked(l, "b", "a", pos: .both)
        l = linked(l, "c", "b", pos: .both)
        let b0 = zone(l, "b"), c0 = zone(l, "c")
        // The action moves a and b by hand.
        var n = l
        n.controls[0].zone = .circle(cx: 0.25, cy: 0.3, r: 0.05)
        n.controls[1].zone = .circle(cx: 0.5, cy: 0.45, r: 0.05)
        let r = n.applyingFollows(old: l, explicit: ["a", "b"])
        XCTAssertEqual(zone(r, "b"), .circle(cx: 0.5, cy: 0.45, r: 0.05), "the explicit follower wins")
        assertEqual(r.control(id: "b")!.follow!.anchor![0], 0.25); assertEqual(r.control(id: "b")!.follow!.anchor![1], 0.3)
        // c moves by what b moved, once.
        assertEqual(zone(r, "c").cx, c0.cx + (0.5 - b0.cx)); assertEqual(zone(r, "c").cy, c0.cy + (0.45 - b0.cy))
        assertEqual(r.control(id: "c")!.follow!.anchor![0], 0.5)
        // Without b being explicit, b follows a by a's move.
        let r2 = n.applyingFollows(old: l, explicit: ["a"])
        assertEqual(zone(r2, "b").cx, 0.55, "a change to a follower that is not explicit is overwritten: it follows a's move from where it is")
    }

    func testNothingFollowingMeansNothingIsDone() throws {
        let l = try layout([control("a", zone: .circle(cx: 0.2, cy: 0.2, r: 0.05))])
        var n = l
        n.controls[0].zone = .circle(cx: 0.5, cy: 0.2, r: 0.05)
        XCTAssertEqual(n.applyingFollows(old: l, explicit: ["a"]), n)
    }

    func testALeaderDroppedOrSentBackOrMovedToAnotherPictureMovesNoFollower() throws {
        var l = try layout([control("a", view: .back, zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", view: .back, x: 0.7, y: 0.6, order: 2)])
        l = linked(l, "b", "a", pos: .both)
        let b0 = zone(l, "b")
        let d = device(l)
        // Back to the list: the follower stays, keeps its link, and is not touched.
        d.updateControl("a") { $0.placed = false }
        XCTAssertEqual(d.layout?.control(id: "b")?.zone, b0)
        XCTAssertEqual(d.layout?.control(id: "b")?.follow?.of, "a")
        XCTAssertEqual(d.layout?.control(id: "b")?.follow?.anchor, l.control(id: "b")?.follow?.anchor)
        // Dropped again on another picture: b keeps its place; its shape is re-derived and its anchor re-synced.
        let dropped = try XCTUnwrap(ZoneListModel.dropped("a", onto: .front, atFraction: (x: 0.2, y: 0.2), in: try XCTUnwrap(d.layout)))
        d.updateControl("a") { $0 = dropped }
        let b1 = try XCTUnwrap(d.layout?.control(id: "b"))
        XCTAssertEqual(try XCTUnwrap(b1.zone).cx, b0.cx, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(b1.zone).cy, b0.cy, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(b1.zone).shape, .circle)
        XCTAssertEqual(try XCTUnwrap(b1.zone).r, d.layout!.defaultHotspotRadius * 670 / 670, accuracy: 1e-12, "the shape is the new leader's (the default circle)")
        XCTAssertEqual(b1.follow?.anchor?[0] ?? 0, 0.2, accuracy: 1e-12, "the anchor is the leader's new centre")
        // The leader's picture changes while it stays on the drawing: nobody moves either.
        let l2 = try layout([control("a", view: .back, zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", view: .back, x: 0.7, y: 0.6, order: 2)])
        let l2l = linked(l2, "b", "a", pos: .both)
        var n = l2l
        n.controls[0].view = .front
        n.controls[0].zone = .circle(cx: 0.9, cy: 0.1, r: 0.05)
        let r = n.applyingFollows(old: l2l, explicit: ["a"])
        assertEqual(zone(r, "b").cx, zone(l2l, "b").cx); assertEqual(zone(r, "b").cy, zone(l2l, "b").cy)
        assertEqual(r.control(id: "b")!.follow!.anchor![0], 0.9)
    }

    func testADroppedFollowerIsRederivedAtTheDropPointAndKeepsItsLink() throws {
        var l = try layout([control("a", zone: .rect(cx: 0.3, cy: 0.4, w: 0.1, h: 0.04, rot: 0.3)), control("b", x: 0.7, y: 0.6, order: 2)])
        l = linked(l, "b", "a", v: "back.middle", pos: .both)
        let d = device(l)
        d.updateControl("b") { $0.placed = false }
        let dropped = try XCTUnwrap(ZoneListModel.dropped("b", onto: .back, atFraction: (x: 0.55, y: 0.25), in: try XCTUnwrap(d.layout)))
        d.updateControl("b") { $0 = dropped }
        let b = try XCTUnwrap(d.layout?.control(id: "b"))
        let z = try XCTUnwrap(b.zone)
        XCTAssertEqual(z.shape, .rect)
        XCTAssertEqual(z.cx, 0.55, accuracy: 1e-12, "at the drop point, not at the mirror place"); XCTAssertEqual(z.cy, 0.25, accuracy: 1e-12)
        XCTAssertEqual(z.rot, -0.3, accuracy: 1e-12)
        XCTAssertEqual(b.follow?.of, "a")
        XCTAssertEqual(b.follow?.anchor?[0] ?? 0, 0.3, accuracy: 1e-12)
        XCTAssertEqual(b.follow?.anchor?[1] ?? 0, 0.4, accuracy: 1e-12)
    }

    func testAnUnplacedFollowerAndALinkToAMissingControlAreSkipped() throws {
        var l = try layout([control("a", zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", x: 0.7, y: 0.6, placed: false, order: 2),
                            control("c", x: 0.2, y: 0.9, order: 3)])
        l.controls[1].follow = ZoneFollow(of: "a", position: .both, anchor: [0.3, 0.4])
        l.controls[2].follow = ZoneFollow(of: "ghost", position: .both)
        let r = moving(l, "a", to: .circle(cx: 0.5, cy: 0.5, r: 0.1))
        XCTAssertNil(r.control(id: "b")?.zone)
        XCTAssertEqual(r.control(id: "b")?.follow?.anchor, [0.3, 0.4])
        XCTAssertNil(r.control(id: "c")?.zone)
    }

    // MARK: Anchor lifecycle

    func testTheAnchorIsTheLeadersCentreWhenLinkedAndWhenTheSelectsChange() throws {
        let l0 = try layout([control("a", zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", x: 0.7, y: 0.6, order: 2)])
        var l = linked(l0, "b", "a", pos: .horizontal)
        XCTAssertEqual(l.control(id: "b")?.follow?.anchor, [0.3, 0.4])
        assertEqual(zone(l, "b").cx, 0.7, "linking alone moves nothing")
        l = moving(l, "a", to: .circle(cx: 0.4, cy: 0.5, r: 0.05))
        assertEqual(zone(l, "b").cx, 0.8); assertEqual(zone(l, "b").cy, 0.6, "vertical not followed")
        XCTAssertEqual(l.control(id: "b")?.follow?.anchor, [0.4, 0.5])
        // Changing Position re-links: anchor = the leader's centre now, nobody jumps.
        let l3 = linked(l, "b", "a", pos: .both)
        XCTAssertEqual(l3.control(id: "b")?.follow?.anchor, [0.4, 0.5])
        assertEqual(zone(l3, "b").cx, 0.8); assertEqual(zone(l3, "b").cy, 0.6)
        let l4 = moving(l3, "a", to: .circle(cx: 0.4, cy: 0.6, r: 0.05))
        assertEqual(zone(l4, "b").cy, 0.7)
    }

    func testMovingAFollowerByHandKeepsItsHandOffsetOnAFreeAxis() throws {
        var l = try layout([control("a", zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", x: 0.7, y: 0.6, order: 2)])
        l = linked(l, "b", "a", pos: .both)
        l = moving(l, "b", to: .circle(cx: 0.75, cy: 0.62, r: 0.05))            // by hand
        XCTAssertEqual(zone(l, "b"), .circle(cx: 0.75, cy: 0.62, r: 0.05))
        XCTAssertEqual(l.control(id: "b")?.follow?.anchor, [0.3, 0.4])
        l = moving(l, "a", to: .circle(cx: 0.4, cy: 0.4, r: 0.05))
        assertEqual(zone(l, "b").cx, 0.85, "the new hand offset is kept")
    }

    func testRemovingALineClearsItsUsersAndTheMiddleIsWrittenOnTheFirstLineEdit() throws {
        var l = try layout([control("a", zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", x: 0.7, y: 0.6, order: 2),
                            control("c", view: .front, x: 0.2, y: 0.2, order: 3)])
        XCTAssertNil(l.mirrorLines)
        XCTAssertEqual(l.lines(on: .back).map(\.id), ["back.middle"])
        let id = l.addMirrorLine(on: .back, axis: .vertical)
        XCTAssertEqual(id, "back.line1")
        XCTAssertEqual(l.mirrorLines?["back"]?.map(\.id), ["back.middle", "back.line1"], "the Middle is written out first")
        XCTAssertNil(l.mirrorLines?["front"], "other pictures are untouched")
        l = linked(l, "b", "a", v: id, pos: .both)
        XCTAssertEqual(l.control(id: "b")?.follow?.mirrorV, id)
        let before = l
        var n = l
        XCTAssertEqual(n.removeMirrorLine(id: id), ["b"])
        XCTAssertNil(n.control(id: "b")?.follow?.mirrorV)
        XCTAssertEqual(n.mirrorLines?["back"]?.map(\.id), ["back.middle"])
        l = n.applyingFollows(old: before)
        XCTAssertEqual(zone(l, "b").cx, zone(before, "b").cx, "the follower is not moved by losing its line")
        // Removing every line leaves an empty list, never the implicit Middle again.
        XCTAssertNotNil(n.removeMirrorLine(id: "back.middle"))
        XCTAssertEqual(n.mirrorLines?["back"], [])
        XCTAssertEqual(n.lines(on: .back), [])
        XCTAssertNil(n.removeMirrorLine(id: "no such line"))
        // Ids are one above the highest present and above the floor the device keeps, never reused.
        var m = try layout([control("a")])
        XCTAssertEqual(m.addMirrorLine(on: .front, axis: .vertical), "front.line1")
        XCTAssertEqual(m.addMirrorLine(on: .front, axis: .horizontal), "front.line2")
        m.removeMirrorLine(id: "front.line2")
        XCTAssertEqual(m.addMirrorLine(on: .front, axis: .horizontal, minimumNumber: 2), "front.line3")
        XCTAssertEqual(m.addMirrorLine(on: .sideLeft, axis: .vertical), "sideLeft.line1")
        // A line that is not on the follower's picture counts as none.
        var o = try layout([control("a", view: .front, zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", view: .back, x: 0.7, y: 0.6, order: 2)])
        let frontLine = o.addMirrorLine(on: .front, axis: .vertical)
        var p = o
        XCTAssertTrue(p.setFollow("b", leader: "a", mirrorV: frontLine, position: .horizontal))
        XCTAssertNil(p.control(id: "b")?.follow?.mirrorV, "a line of another picture is dropped when linking")
        o.controls[1].follow = ZoneFollow(of: "a", mirrorV: frontLine, position: .horizontal, anchor: [0.3, 0.4])
        XCTAssertNil(o.resolvedMirrors(of: o.controls[1].follow!, on: .back).v)
    }

    func testMovingALineReplacesItsFollowersAndOnlyItsFollowers() throws {
        var l = try layout([control("a", zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", x: 0.7, y: 0.6, order: 2),
                            control("c", x: 0.2, y: 0.8, order: 3)])
        l = linked(l, "b", "a", v: "back.middle", pos: .horizontal)
        l = linked(l, "c", "a", pos: .horizontal)
        let c0 = zone(l, "c")
        var n = l
        XCTAssertTrue(n.moveMirrorLine(id: "back.middle", to: 0.6))
        XCTAssertEqual(n.mirrorLines?["back"]?.first?.at, 0.6)
        let r = n.applyingFollows(old: l)
        assertEqual(zone(r, "b").cx, 2 * 0.6 - 0.3)
        XCTAssertEqual(zone(r, "c"), c0)
        XCTAssertFalse(n.moveMirrorLine(id: "nope", to: 0.2))
        XCTAssertFalse(n.moveMirrorLine(id: "back.middle", to: .nan))
        XCTAssertTrue(n.moveMirrorLine(id: "back.middle", to: 7))
        XCTAssertEqual(n.mirrorLines?["back"]?.first?.at, 1, "kept inside the picture")
    }

    // MARK: Pairs on two pictures

    func testSizesAreCopiedInPixelsAcrossPicturesAndPictureEdgesMirrorTheFractions() throws {
        // sideLeft and sideRight are 320 x 480, front is 670 x 480.
        let circle = Zone.circle(cx: 0.3, cy: 0.1, r: 0.1)                            // r = 32 px
        let pill = Zone.pill(cx: 0.3, cy: 0.1, w: 0.2, h: 0.05, rot: 0.3)             // 64 x 16 px
        let poly = Zone.polygon([[0.2, 0.1], [0.4, 0.1], [0.4, 0.2], [0.2, 0.2]])      // 64 x 48 px
        for z in [circle, pill, poly] {
            var l = try layout([control("lt", view: .sideLeft, zone: z), control("fr", view: .front, x: 0.5, y: 0.5, order: 2),
                                control("rt", view: .sideRight, x: 0.5, y: 0.5, order: 3)])
            l = linked(l, "fr", "lt", pos: .off)
            let fr = zone(l, "fr")
            let g = l.geometry(of: l.control(id: "fr")!), lg = l.geometry(of: l.control(id: "lt")!)
            XCTAssertEqual(Double(g.box.width), Double(lg.box.width), accuracy: 1e-6, "\(z.shape) is the same size on screen")
            XCTAssertEqual(Double(g.box.height), Double(lg.box.height), accuracy: 1e-6)
            XCTAssertEqual(g.area, lg.area, accuracy: 1e-6)
            XCTAssertEqual(fr.shape, z.shape)
            // Picture edges: x = 1 - leader.x, shape flipped; same width, so r stays.
            l = linked(l, "rt", "lt", v: ZoneFollow.pictureEdges, pos: .horizontal)
            let rtc = l.anchor(of: l.control(id: "rt")!)
            assertEqual(rtc.x, 1 - Model.centre(of: z, size: CGSize(width: 320, height: 480)).x, accuracy: 1e-9)
            assertEqual(rtc.y, 0.5, accuracy: 1e-9, "vertical not followed")
            if z.shape == .pill { assertEqual(zone(l, "rt").rot, -0.3) }
        }
        // A delta move on another picture is the leader's fraction applied to the follower's fractions.
        var l = try layout([control("lt", view: .sideLeft, zone: circle), control("fr", view: .front, x: 0.5, y: 0.5, order: 2)])
        l = linked(l, "fr", "lt", pos: .both)
        l = moving(l, "lt", to: .circle(cx: 0.4, cy: 0.3, r: 0.1))
        assertEqual(zone(l, "fr").cx, 0.6); assertEqual(zone(l, "fr").cy, 0.7)
        // Mirror lines belong to one picture: a leader on another picture reflects its fraction across the follower's line.
        var m = try layout([control("lt", view: .sideLeft, zone: circle), control("fr", view: .front, x: 0.5, y: 0.5, order: 2)])
        m = linked(m, "fr", "lt", v: "front.middle", pos: .horizontal)
        assertEqual(zone(m, "fr").cx, 1 - 0.3)
    }

    // MARK: Links

    func testALinkThatWouldLoopOrBeToItselfIsRefusedAndTheFollowsMenuLeavesOutDescendants() throws {
        var l = try layout([control("a", zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", x: 0.7, y: 0.6, order: 2),
                            control("c", x: 0.2, y: 0.8, order: 3), control("u", x: 0.9, y: 0.9, placed: false, order: 4)])
        l = linked(l, "b", "a")
        l = linked(l, "c", "b")
        XCTAssertEqual(l.descendants(of: "a"), ["b", "c"])
        XCTAssertEqual(l.descendants(of: "c"), [])
        XCTAssertFalse(l.canFollow("a", leader: "c"), "c follows b follows a")
        XCTAssertFalse(l.canFollow("a", leader: "b"))
        XCTAssertFalse(l.canFollow("a", leader: "a"))
        XCTAssertFalse(l.canFollow("a", leader: "u"), "an unplaced leader")
        XCTAssertFalse(l.canFollow("u", leader: "a"), "an unplaced follower")
        XCTAssertFalse(l.canFollow("a", leader: "ghost"))
        XCTAssertTrue(l.canFollow("c", leader: "a"))
        XCTAssertEqual(l.followCandidates(for: "a").map(\.id), [])
        XCTAssertEqual(l.followCandidates(for: "b").map(\.id), ["a"])
        XCTAssertEqual(l.followCandidates(for: "c").map(\.id), ["a", "b"])
        var n = l
        XCTAssertFalse(n.setFollow("a", leader: "c"))
        XCTAssertEqual(n, l)
        // A damaged layout that holds a loop anyway cannot run away: every descendant walk and every pass ends.
        var loop = l
        loop.controls[0].follow = ZoneFollow(of: "c", position: .both, anchor: [0.2, 0.8])
        _ = loop.descendants(of: "a")
        var moved = loop
        moved.controls[0].zone = .circle(cx: 0.5, cy: 0.5, r: 0.05)
        _ = moved.applyingFollows(old: loop, explicit: ["a"])
    }

    // MARK: Align

    private func alignLayout() throws -> ControlLayout {
        try layout([control("a", zone: .circle(cx: 0.2, cy: 0.2, r: 0.05)), control("b", zone: .circle(cx: 0.4, cy: 0.3, r: 0.05), order: 2),
                    control("c", zone: .circle(cx: 0.9, cy: 0.5, r: 0.05), order: 3), control("d", zone: .rect(cx: 0.6, cy: 0.8, w: 0.1, h: 0.04), order: 4),
                    control("other", view: .front, zone: .circle(cx: 0.1, cy: 0.9, r: 0.05), order: 5)])
    }

    func testAlignEdgesCentresAndDistributeInPixels() throws {
        let l = try alignLayout()
        func run(_ a: ZoneAlignAction, _ ids: [String]) -> ControlLayout { ZoneAlign.apply(a, ids: ids, to: l).layout }
        func box(_ r: ControlLayout, _ id: String) -> CGRect { r.geometry(of: r.control(id: id)!).box }
        var r = run(.leftEdges, ["a", "b", "c", "d"])
        for id in ["a", "b", "c", "d"] { XCTAssertEqual(Double(box(r, id).minX), Double(box(l, "a").minX), accuracy: 1e-9, id) }
        r = run(.rightEdges, ["a", "b", "c"])
        for id in ["a", "b", "c"] { XCTAssertEqual(Double(box(r, id).maxX), Double(box(l, "c").maxX), accuracy: 1e-9) }
        r = run(.topEdges, ["a", "b", "d"])
        for id in ["a", "b", "d"] { XCTAssertEqual(Double(box(r, id).minY), Double(box(l, "a").minY), accuracy: 1e-9) }
        r = run(.bottomEdges, ["a", "b", "d"])
        for id in ["a", "b", "d"] { XCTAssertEqual(Double(box(r, id).maxY), Double(box(l, "d").maxY), accuracy: 1e-9) }
        // Centres go to the FIRST zone's centre line / row; the first stays.
        r = run(.centresVertical, ["b", "a", "d"])
        for id in ["a", "b", "d"] { XCTAssertEqual(Double(box(r, id).midX), Double(box(l, "b").midX), accuracy: 1e-9) }
        XCTAssertEqual(r.control(id: "b")?.zone, l.control(id: "b")?.zone, "the reference zone is not touched")
        r = run(.centresRow, ["d", "a", "b"])
        for id in ["a", "b", "d"] { XCTAssertEqual(Double(box(r, id).midY), Double(box(l, "d").midY), accuracy: 1e-9) }
        // Distribute: the two outer ones stay, the middle one is evenly between.
        r = run(.distributeHorizontally, ["a", "c", "b"])
        XCTAssertEqual(Double(box(r, "b").midX), (Double(box(l, "a").midX) + Double(box(l, "c").midX)) / 2, accuracy: 1e-9)
        XCTAssertEqual(Double(box(r, "a").midX), Double(box(l, "a").midX), accuracy: 1e-9)
        r = run(.distributeVertically, ["a", "d", "b"])
        XCTAssertEqual(Double(box(r, "b").midY), (Double(box(l, "a").midY) + Double(box(l, "d").midY)) / 2, accuracy: 1e-9)
        // Fewer than needed, an unknown id and another picture's zone do nothing.
        XCTAssertFalse(ZoneAlign.apply(.distributeHorizontally, ids: ["a", "b"], to: l).changed)
        XCTAssertFalse(ZoneAlign.apply(.leftEdges, ids: ["a", "other"], to: l).changed, "only the first one's picture takes part")
        XCTAssertFalse(ZoneAlign.apply(.leftEdges, ids: ["ghost", "a"], to: l).changed)
        XCTAssertEqual(ZoneAlignAction(.sameRow), .centresRow)
        XCTAssertEqual(ZoneAlignAction(.centersHorizontal), .centresVertical)
    }

    func testAlignLeavesFollowersOutOnTheirFollowedAxesAndMovesThemOnTheOthers() throws {
        var l = try alignLayout()
        l = linked(l, "b", "a", pos: .horizontal)               // follows x only
        let r = ZoneAlign.apply(.leftEdges, ids: ["c", "a", "b"], to: l)
        XCTAssertEqual(r.keptFollowers, ["b"])
        XCTAssertFalse(r.explicit.contains("b"), "not moved")
        XCTAssertEqual(r.layout.control(id: "b")?.zone, l.control(id: "b")?.zone)
        XCTAssertTrue(r.explicit.contains("c"))
        // On y it is free: it is moved like any other zone.
        let t = ZoneAlign.apply(.topEdges, ids: ["c", "a", "b"], to: l)
        XCTAssertEqual(t.keptFollowers, [])
        XCTAssertTrue(t.explicit.contains("b"))
        XCTAssertEqual(Double(t.layout.geometry(of: t.layout.control(id: "b")!).box.minY), Double(l.geometry(of: l.control(id: "a")!).box.minY), accuracy: 1e-9)
        // Same size skips followers (and says so); the others take the first's shape and keep their centres.
        let s = ZoneAlign.apply(.sameSize, ids: ["d", "a", "b", "c"], to: l)
        XCTAssertEqual(s.keptFollowers, ["b"])
        XCTAssertEqual(s.layout.control(id: "a")?.zone, .rect(cx: 0.2, cy: 0.2, w: 0.1, h: 0.04))
        XCTAssertEqual(s.layout.control(id: "c")?.zone, .rect(cx: 0.9, cy: 0.5, w: 0.1, h: 0.04))
        XCTAssertEqual(s.layout.control(id: "b")?.zone, l.control(id: "b")?.zone)
        XCTAssertFalse(s.explicit.contains("d"))
    }

    func testMirrorPositionsGoesToTheExactMirrorPlaceAndIsRefusedForAFollowerOfTheFirst() throws {
        var l = try alignLayout()
        var r = ZoneAlign.apply(.mirrorPositions, ids: ["a", "c"], to: l)
        XCTAssertEqual(r.explicit, ["c"])
        assertEqual(r.layout.anchor(of: r.layout.control(id: "c")!).x, 2 * 0.5 - 0.2, accuracy: 1e-12)
        assertEqual(r.layout.anchor(of: r.layout.control(id: "c")!).y, 0.2, accuracy: 1e-12)
        // The picture's first vertical line is the one used.
        l.mirrorLines = ["back": [MirrorLine(id: "back.line1", axis: .horizontal, at: 0.1, name: "H"),
                                 MirrorLine(id: "back.line2", axis: .vertical, at: 0.45, name: "V")]]
        r = ZoneAlign.apply(.mirrorPositions, ids: ["a", "c"], to: l)
        assertEqual(r.layout.anchor(of: r.layout.control(id: "c")!).x, 2 * 0.45 - 0.2, accuracy: 1e-12)
        XCTAssertFalse(ZoneAlign.apply(.mirrorPositions, ids: ["a", "b", "c"], to: l).changed, "exactly two zones")
        l.mirrorLines = ["back": []]
        XCTAssertNotNil(ZoneAlign.apply(.mirrorPositions, ids: ["a", "c"], to: l).refusal, "no vertical line")
        // The second follows the first: refused.
        var f = try alignLayout()
        f = linked(f, "c", "a", pos: .both)
        let refused = ZoneAlign.apply(.mirrorPositions, ids: ["a", "c"], to: f)
        XCTAssertFalse(refused.changed)
        XCTAssertNotNil(refused.refusal)
    }

    // MARK: Device: one write per action

    func testEveryActionIsOneUndoStepAndOneAssignment() throws {
        let l = try layout([control("a", zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", x: 0.7, y: 0.6, order: 2),
                            control("c", x: 0.2, y: 0.8, order: 3), control("t", zone: .circle(cx: 0.8, cy: 0.1, r: 0.05), order: 4)])
        let d = editing(l)
        var bag = Set<AnyCancellable>()
        let writes = countAssignments(d, &bag)
        func step(_ name: String, _ body: () -> Void, file: StaticString = #filePath, line: UInt = #line) {
            let stack = d.editor.undoStack.count, assigned = writes()
            body()
            XCTAssertEqual(d.editor.undoStack.count, stack + 1, "\(name): one undo step", file: file, line: line)
            XCTAssertEqual(writes(), assigned + 1, "\(name): one assignment", file: file, line: line)
        }
        step("follow") { XCTAssertTrue(d.follow("b", leader: "a", mirrorV: "back.middle", position: .both)) }
        step("follow, again, with another Position") { XCTAssertTrue(d.follow("b", leader: "a", mirrorV: "back.middle", position: .horizontal)) }
        step("followFirst") { XCTAssertEqual(d.followFirst(["a", "c"], position: .both), []) }
        var line = ""
        step("add a line") { line = d.addMirrorLine(side: .back, axis: .vertical) ?? "" }
        XCTAssertEqual(line, "back.line1")
        step("move a line") { d.moveMirrorLine(id: line, at: 0.4) }
        step("align") { XCTAssertEqual(d.alignZones(["t", "a", "b"], .topEdges), []) }
        step("remove a line") { d.removeMirrorLine(id: line) }
        step("unlink") { d.unlink("c") }
        step("a leader's zone written") { d.setZone(.circle(cx: 0.35, cy: 0.45, r: 0.05), for: "a") }
        // The write of a leader moved its followers in that same single write.
        assertEqual(d.layout!.anchor(of: d.layout!.control(id: "b")!).x, 0.65, accuracy: 1e-12)
        // Undo puts it back as one step.
        let stack = d.editor.undoStack.count
        d.undoEdit()
        XCTAssertEqual(d.editor.undoStack.count, stack - 1)
        // Refusals write nothing.
        let before = writes()
        XCTAssertFalse(d.follow("a", leader: "b"), "a loop")
        XCTAssertEqual(d.followFirst(["b", "a"]), ["a"], "reported as refused")
        XCTAssertEqual(writes(), before)
        // Outside editing nothing is done.
        d.lockLayout()
        XCTAssertFalse(d.follow("t", leader: "a"))
        XCTAssertNil(d.addMirrorLine(side: .back, axis: .vertical))
        XCTAssertEqual(d.alignZones(["a", "b"], .leftEdges), [])
        _ = bag
    }

    func testMirrorLineIdsAreNotReusedWithinARun() throws {
        let d = editing(try layout([control("a")]))
        XCTAssertEqual(d.addMirrorLine(side: .back, axis: .vertical), "back.line1")
        XCTAssertEqual(d.addMirrorLine(side: .back, axis: .vertical), "back.line2")
        d.removeMirrorLine(id: "back.line2")
        XCTAssertEqual(d.addMirrorLine(side: .back, axis: .horizontal), "back.line3")
        XCTAssertEqual(d.layout?.mirrorLines?["back"]?.map(\.id), ["back.middle", "back.line1", "back.line3"])
    }

    func testAlignWithAFollowerMovesItOnce() throws {
        let l = try layout([control("a", zone: .circle(cx: 0.5, cy: 0.4, r: 0.05)), control("b", x: 0.8, y: 0.7, order: 2),
                            control("t", zone: .circle(cx: 0.1, cy: 0.1, r: 0.05), order: 3)])
        let d = editing(linked(l, "b", "a", pos: .horizontal))
        let b0 = zone(d.layout!, "b")
        var bag = Set<AnyCancellable>()
        let writes = countAssignments(d, &bag)
        let kept = d.alignZones(["t", "a", "b"], .leftEdges)
        XCTAssertEqual(kept, ["b"], "b follows x, so Left edges leaves it out")
        XCTAssertEqual(writes(), 1)
        XCTAssertEqual(d.editor.undoStack.count, 1)
        let a = zone(d.layout!, "a")
        assertEqual(a.cx, 0.1, "a went to t's left edge")
        assertEqual(zone(d.layout!, "b").cx, b0.cx + (0.1 - 0.5), "b moved by what a moved, once")
        assertEqual(zone(d.layout!, "b").cy, b0.cy)
        d.undoEdit()
        XCTAssertEqual(zone(d.layout!, "b"), b0)
        _ = bag
    }

    func testTheExistingZoneWritesPropagateToFollowers() throws {
        let l = try layout([control("a", x: 0.3, y: 0.4, zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", x: 0.7, y: 0.6, order: 2)])
        let d = editing(linked(l, "b", "a", v: "back.middle", pos: .both))
        d.selectZone("a")
        XCTAssertEqual(zone(d.layout!, "b").shape, .circle)
        d.setZoneShape(.pill)                                        // shape change
        XCTAssertEqual(zone(d.layout!, "b").shape, .pill)
        d.setZoneShape(.polygon)
        XCTAssertEqual(zone(d.layout!, "b").shape, .polygon)
        XCTAssertEqual(zone(d.layout!, "b").pts.count, 5)
        d.selectPoint(0)
        XCTAssertTrue(d.removeSelectedPoint())                       // polygon point edit
        XCTAssertEqual(zone(d.layout!, "b").pts.count, 4)
        d.resetSelectedZone()                                        // Reset zone: the legacy circle again
        XCTAssertEqual(zone(d.layout!, "b").shape, .circle)
        XCTAssertEqual(zone(d.layout!, "b").r, zone(d.layout!, "a").r, accuracy: 1e-12)
        // A drag of the leader writes once on release and the follower mirrors it.
        d.zonePress(at: CGPoint(x: 0.3 * W, y: 0.4 * H), side: .back, view: natural)
        d.zoneDragged(to: CGPoint(x: 0.3 * W + 67, y: 0.4 * H + 48), side: .back, view: natural)
        let before = d.layout
        d.zoneReleased(at: CGPoint(x: 0.3 * W + 67, y: 0.4 * H + 48), side: .back, view: natural)
        XCTAssertNotEqual(d.layout, before)
        assertEqual(zone(d.layout!, "a").cx, 0.4, accuracy: 1e-9)
        assertEqual(zone(d.layout!, "b").cx, 0.6, accuracy: 1e-9)
        // Back to the list: the follower stays and keeps its link.
        d.selectZone("a")
        d.sendSelectedZoneBackToList()
        XCTAssertEqual(d.layout?.control(id: "b")?.follow?.of, "a")
        XCTAssertEqual(zone(d.layout!, "b").cx, 0.6, accuracy: 1e-9)
    }

    func testAFollowerHasNoShapeToolsAndItsReflectedAxesAreLockedWhileDragging() throws {
        var l = try layout([control("a", zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", x: 0.7, y: 0.6, order: 2)])
        l = linked(l, "b", "a", v: "back.middle", pos: .horizontal)       // x reflected, y free (not followed)
        let d = editing(l)
        d.selectZone("b")
        let z0 = zone(d.layout!, "b")
        d.setZoneShape(.rect)
        d.resetSelectedZone()
        d.beginRedraw()
        XCTAssertEqual(zone(d.layout!, "b"), z0, "no shape tool works on a follower")
        XCTAssertNil(d.editor.redraw)
        // Press on it (a handle position would be a radius handle on a free zone), drag right and down.
        let handle = CGPoint(x: 0.7 * W + 0.05 * W, y: 0.6 * H)          // where a radius handle would be
        d.zonePress(at: handle, side: .back, view: natural)
        XCTAssertNil(d.editor.zoneDrag.flatMap { $0.target == .handle(.radius) ? $0 : nil }, "no handles on a follower")
        d.zonePress(at: CGPoint(x: 0.7 * W, y: 0.6 * H), side: .back, view: natural)
        XCTAssertEqual(d.editor.zoneDrag?.target, .move)
        d.zoneDragged(to: CGPoint(x: 0.7 * W + 40, y: 0.6 * H + 24), side: .back, view: natural)
        let live = try XCTUnwrap(d.editor.liveZone?.zone)
        assertEqual(live.cx, 0.7, "x is reflected across the line: locked"); assertEqual(live.cy, 0.6 + 24 / H)
        d.zoneReleased(at: CGPoint(x: 0.7 * W + 40, y: 0.6 * H + 24), side: .back, view: natural)
        let b = zone(d.layout!, "b")
        assertEqual(b.cx, 0.7); assertEqual(b.cy, 0.6 + 24 / H)
        XCTAssertEqual(d.layout?.control(id: "b")?.follow?.of, "a")
    }

    func testALeaderAndItsFollowersShowLiveWhileDraggingWithoutWritingAnything() throws {
        var l = try layout([control("a", zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", x: 0.7, y: 0.6, order: 2),
                            control("c", x: 0.2, y: 0.8, order: 3), control("u", x: 0.9, y: 0.9, order: 4)])
        l = linked(l, "b", "a", v: "back.middle", pos: .both)
        l = linked(l, "c", "b", pos: .both)
        let d = editing(l)
        var bag = Set<AnyCancellable>()
        let writes = countAssignments(d, &bag)
        let live = d.liveFollowers(for: "a", zone: .circle(cx: 0.35, cy: 0.5, r: 0.06))
        XCTAssertEqual(Set(live.keys), ["a", "b", "c"], "the dragged zone and its followers, and theirs; not an unrelated zone")
        XCTAssertEqual(live["a"], .circle(cx: 0.35, cy: 0.5, r: 0.06))
        assertEqual(live["b"]!.cx, 0.65); assertEqual(live["b"]!.r, 0.06)
        assertEqual(live["c"]!.cx, zone(l, "c").cx - 0.05, "c follows b's move (b moved by -0.05 in x)")
        XCTAssertEqual(writes(), 0)
        XCTAssertEqual(d.layout, l)
        XCTAssertTrue(d.editor.undoStack.isEmpty)
        // A zone nobody follows is just itself.
        XCTAssertEqual(d.liveFollowers(for: "u", zone: .circle(cx: 0.1, cy: 0.1, r: 0.05)).keys.sorted(), ["u"])
        // A line drag: preview, then one write on release.
        let pre = try XCTUnwrap(d.mirrorLinePreview(id: "back.middle", at: 0.6))
        assertEqual(pre.zones["b"]!.cx, 2 * 0.6 - 0.3)
        XCTAssertEqual(d.layout, l, "the preview writes nothing")
        XCTAssertNil(d.mirrorLinePreview(id: "nope", at: 0.6))
        d.moveMirrorLine(id: "back.middle", at: 0.6)
        XCTAssertEqual(writes(), 1)
        XCTAssertEqual(d.editor.undoStack.count, 1)
        XCTAssertEqual(zone(d.layout!, "b"), pre.zones["b"])
        _ = bag
    }

    // MARK: Device: no propagation from undo, Cancel, restore, reset

    func testUndoingALeaderDragRestoresTheFollowerAndItsAnchor() throws {
        let l = try layout([control("a", zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", x: 0.7, y: 0.6, order: 2)])
        let d = editing(linked(l, "b", "a", pos: .both))
        let before = d.layout
        d.commitZone(.circle(cx: 0.5, cy: 0.5, r: 0.05), for: "a")
        XCTAssertNotEqual(d.layout?.control(id: "b")?.zone, before?.control(id: "b")?.zone)
        XCTAssertEqual(d.layout?.control(id: "b")?.follow?.anchor, [0.5, 0.5])
        d.undoEdit()
        XCTAssertEqual(d.layout, before)
        XCTAssertEqual(d.layout?.control(id: "b")?.follow?.anchor, [0.3, 0.4])
    }

    func testUndoCancelRestoreAndResetPutBackSnapshotsWithoutPropagating() throws {
        // A layout whose follower is deliberately out of step with its leader, as a hand-edited file could be.
        var odd = try layout([control("a", zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", zone: .circle(cx: 0.1, cy: 0.1, r: 0.01), order: 2)])
        odd.controls[1].follow = ZoneFollow(of: "a", mirrorV: "back.middle", position: .both, anchor: [0.9, 0.9])
        let d = editing(odd)
        d.updateControl("a") { $0.labelX = 0.2 }                         // a label edit: not a zone change, nothing propagates
        XCTAssertEqual(d.layout?.control(id: "b")?.zone, odd.control(id: "b")?.zone)
        d.autosaveLayoutNow()
        d.undoEdit()
        XCTAssertEqual(d.layout, odd, "undo puts the snapshot back as it was")
        d.updateControl("a") { $0.labelX = 0.4 }
        d.cancelEditingLayout()
        XCTAssertEqual(d.layout, odd, "Cancel too")
        // Restore from a file.
        XCTAssertTrue(odd.saveAsUserLayout())
        let other = device(try layout([control("a")]))
        other.restoreLayout(from: ControlLayout.userLayoutURL)
        XCTAssertEqual(other.layout, odd)
        // Recovery after an interrupted edit.
        let rec = editing(try layout([control("a")]))
        odd.writePreEditSnapshot()
        rec.recoverInterruptedEditIfNeeded()
        XCTAssertEqual(rec.layout, odd)
        // Reset layout: the bundled layout as it is.
        rec.resetLayout()
        XCTAssertEqual(rec.layout, ControlLayout.loadFromBundle())
    }

    func testCancelRestoresTheFileByteForByteIncludingLines() throws {
        var start = try layout([control("a", zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", x: 0.7, y: 0.6, order: 2)])
        start.mirrorLines = ["back": [], "front": [MirrorLine(id: "front.middle", axis: .vertical, at: 0.5, name: "Middle")]]
        XCTAssertTrue(start.saveAsUserLayout())
        let original = try Data(contentsOf: ControlLayout.userLayoutURL)
        let d = editing(start)
        d.follow("b", leader: "a", mirrorV: ZoneFollow.pictureEdges, position: .both)
        let id = d.addMirrorLine(side: .back, axis: .horizontal)
        XCTAssertNotNil(id)
        d.moveMirrorLine(id: "front.middle", at: 0.4)
        d.autosaveLayoutNow()
        XCTAssertNotEqual(try Data(contentsOf: ControlLayout.userLayoutURL), original, "the autosave wrote the edit")
        d.cancelEditingLayout()
        XCTAssertEqual(try Data(contentsOf: ControlLayout.userLayoutURL), original)
        XCTAssertEqual(d.layout, start)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ControlLayout.preEditSnapshotURL.path))
    }

    func testTheFollowCodeNeverTouchesTheOwnersFolder() throws {
        let real = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("GDHub", isDirectory: true).standardizedFileURL.path
        let d = editing(try layout([control("a", zone: .circle(cx: 0.3, cy: 0.4, r: 0.05)), control("b", x: 0.7, y: 0.6, order: 2)]))
        d.follow("b", leader: "a", mirrorV: "back.middle", position: .both)
        d.addMirrorLine(side: .back, axis: .vertical)
        d.autosaveLayoutNow()
        d.lockLayout()
        for u in [ControlLayout.userLayoutURL, ControlLayout.preEditSnapshotURL, ControlLayout.backupsDirectory, ControlLayout.beforeZonesURL] {
            XCTAssertFalse(u.standardizedFileURL.path.hasPrefix(real), "\(u.path)")
        }
        let saved = try XCTUnwrap(ControlLayout.load())
        XCTAssertEqual(saved.control(id: "b")?.follow?.of, "a")
        XCTAssertEqual(saved.mirrorLines?["back"]?.count, 2)
    }
}
