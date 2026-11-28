import XCTest
@testable import GDHub

/// Zones (phase Z1): the model and its lenient file format, the geometry in image pixels, the generic overlap rule, the
/// device's geometry cache and the save safety around the layout file. Every file lands in the unit tests' throw-away
/// support folder (`MappingStore.testSupportDirectory`), never in the owner's real one.
@MainActor
final class ZoneTests: XCTestCase {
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

    private func bundled() throws -> ControlLayout { try XCTUnwrap(ControlLayout.loadFromBundle()) }

    private func control(_ id: String, view: ControlLayout.Side = .front, x: Double = 0.5, y: Double = 0.5, radius: Double? = nil,
                         zone: Zone? = nil, placed: Bool? = nil, order: Int = 1) -> Control {
        var c = Control(id: id, label: id, kind: .button, order: order, view: view, x: x, y: y)
        c.radius = radius; c.zone = zone; c.placed = placed
        return c
    }

    private func layout(_ controls: [Control]) throws -> ControlLayout {
        var l = try bundled()
        l.controls = controls
        return l
    }

    private func jsonObject(_ layout: ControlLayout) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(layout)) as? [String: Any])
    }

    /// The bundled layout with `mutate` applied to its first control's JSON, decoded again.
    private func decode(firstControl mutate: (inout [String: Any]) -> Void) throws -> ControlLayout {
        var obj = try jsonObject(try bundled())
        var controls = try XCTUnwrap(obj["controls"] as? [[String: Any]])
        mutate(&controls[0])
        obj["controls"] = controls
        return try JSONDecoder().decode(ControlLayout.self, from: JSONSerialization.data(withJSONObject: obj))
    }

    private func zoneBytes(_ json: String) -> Data { Data(json.utf8) }

    private func assertClose(_ a: CGRect, _ b: CGRect, accuracy: Double = 1e-9, _ message: String = "", line: UInt = #line) {
        XCTAssertEqual(Double(a.minX), Double(b.minX), accuracy: accuracy, message, line: line)
        XCTAssertEqual(Double(a.minY), Double(b.minY), accuracy: accuracy, message, line: line)
        XCTAssertEqual(Double(a.width), Double(b.width), accuracy: accuracy, message, line: line)
        XCTAssertEqual(Double(a.height), Double(b.height), accuracy: accuracy, message, line: line)
    }

    /// Front view of the bundled layout: 670 x 480.
    private let W = 670.0, H = 480.0

    private func geometry(_ zone: Zone, view: ControlLayout.Side = .front) throws -> ZoneGeometry {
        let l = try layout([control("z", view: view, zone: zone)])
        return l.geometry(of: l.controls[0])
    }

    // MARK: Lenient decoding

    func testZoneThatCannotBeReadDecodesAsInvalidAndNeverThrows() throws {
        let bad = [#""circle""#, "[]", "5", "null", #"{"shape":"blob","cx":0.5,"cy":0.5,"r":0.1}"#,
                   #"{"shape":"polygon","pts":[[0.1,0.1],[0.2,0.2]]}"#, #"{"shape":"polygon"}"#,
                   #"{"shape":"polygon","pts":[[0.1,0.1],[0.2],[0.3,0.3]]}"#,
                   #"{"shape":"circle","cx":0.5,"cy":0.5}"#, #"{"shape":"circle","cx":0.5,"cy":0.5,"r":"big"}"#,
                   #"{"shape":"circle","cx":0.5,"cy":0.5,"r":-0.1}"#, #"{"shape":"circle","r":0.1}"#,
                   #"{"shape":"pill","cx":0.5,"cy":0.5,"w":0.3}"#, #"{"shape":"rect","cx":0.5,"cy":0.5,"w":0,"h":0.1}"#,
                   #"{"cx":0.5,"cy":0.5,"r":0.1}"#]
        for json in bad {
            let z = try JSONDecoder().decode(Zone.self, from: zoneBytes(json))
            XCTAssertFalse(z.isValid, json)
        }
        let good = try JSONDecoder().decode(Zone.self, from: zoneBytes(#"{"shape":"circle","cx":0.5,"cy":0.25,"r":0.1}"#))
        XCTAssertTrue(good.isValid)
        XCTAssertEqual(good, .circle(cx: 0.5, cy: 0.25, r: 0.1))
    }

    func testOneBadZoneNeverCostsTheLayout() throws {
        for bad: Any in ["circle", [Any](), ["shape": "blob"], ["shape": "polygon", "pts": [[0.1, 0.1], [0.2, 0.2]]],
                         ["shape": "circle", "cx": 0.5, "cy": 0.5], NSNull()] {
            let l = try decode(firstControl: { $0["zone"] = bad })
            XCTAssertEqual(l.controls.count, 31, "\(bad)")
            XCTAssertNil(l.controls[0].zone, "\(bad): the control falls back to x, y, radius")
            XCTAssertEqual(l.controls.dropFirst().compactMap(\.zone).count, 0)
            XCTAssertEqual(l.controls[1].id, try bundled().controls[1].id)
        }
    }

    func testLoadFromFileWithAMalformedZoneKeepsTheOtherControls() throws {
        var obj = try jsonObject(try bundled())
        var controls = try XCTUnwrap(obj["controls"] as? [[String: Any]])
        controls[0]["zone"] = "circle"
        controls[1]["zone"] = ["shape": "circle", "cx": 0.4, "cy": 0.6, "r": 0.07]
        controls[2]["zone"] = ["shape": "polygon", "pts": [[0.1, 0.1]]]
        obj["controls"] = controls
        obj["device"] = "the user's file"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zones-malformed-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONSerialization.data(withJSONObject: obj).write(to: url)
        let l = try XCTUnwrap(ControlLayout.load(from: url))
        XCTAssertEqual(l.device, "the user's file", "this file's layout, not the bundled one")
        XCTAssertEqual(l.controls.count, 31)
        XCTAssertNil(l.controls[0].zone)
        XCTAssertEqual(l.controls[1].zone, .circle(cx: 0.4, cy: 0.6, r: 0.07))
        XCTAssertNil(l.controls[2].zone)

        try JSONSerialization.data(withJSONObject: obj).write(to: ControlLayout.userLayoutURL)
        XCTAssertEqual(ControlLayout.load()?.device, "the user's file", "load() too")
    }

    // MARK: Encoding

    func testInvalidZoneIsOmittedOnEncodeAndValidOneIsWritten() throws {
        var l = try bundled()
        l.controls[0].zone = .circle(cx: .nan, cy: 0.5, r: 0.1)
        l.controls[1].zone = .polygon([[0.1, 0.1], [0.2, 0.2]])
        l.controls[2].zone = .circle(cx: 0.5, cy: 0.5, r: -1)
        l.controls[3].zone = .circle(cx: 0.5, cy: 0.5, r: 0.1)
        let data = try JSONEncoder().encode(l)           // would throw on a NaN if it were written
        let controls = try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["controls"] as? [[String: Any]])
        XCTAssertNil(controls[0]["zone"])
        XCTAssertNil(controls[1]["zone"])
        XCTAssertNil(controls[2]["zone"])
        XCTAssertNotNil(controls[3]["zone"])
        XCTAssertEqual(controls.filter { $0["zone"] != nil }.count, 1)
        XCTAssertEqual(try JSONDecoder().decode(ControlLayout.self, from: data).controls.compactMap(\.zone).count, 1)
    }

    func testEveryShapeAndThePlacedFlagRoundTrip() throws {
        let zones: [Zone] = [.circle(cx: 0.31, cy: 0.42, r: 0.05), .pill(cx: 0.5, cy: 0.5, w: 0.2, h: 0.06, rot: 0.4),
                             .rect(cx: 0.6, cy: 0.3, w: 0.1, h: 0.08, rot: -1.2),
                             .polygon([[0.1, 0.1], [0.3, 0.12], [0.35, 0.4], [0.2, 0.5], [0.08, 0.3]])]
        var l = try bundled()
        for (i, z) in zones.enumerated() { l.controls[i].zone = z }
        l.controls[4].placed = false
        l.controls[5].placed = true
        let back = try JSONDecoder().decode(ControlLayout.self, from: JSONEncoder().encode(l))
        for (i, z) in zones.enumerated() { XCTAssertEqual(back.controls[i].zone, z, z.shape.rawValue) }
        XCTAssertEqual(back.controls[4].placed, false)
        XCTAssertEqual(back.controls[5].placed, true)
        XCTAssertNil(back.controls[6].placed)
        XCTAssertEqual(back.controls, l.controls)
        XCTAssertFalse(back.controls[4].isPlaced)
        XCTAssertTrue(back.controls[6].isPlaced)
    }

    func testBundledLayoutWithoutZonesReEncodesUnchanged() throws {
        let l = try bundled()
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let once = try enc.encode(l)
        let text = String(decoding: once, as: UTF8.self)
        XCTAssertFalse(text.contains("\"zone\""))
        XCTAssertFalse(text.contains("\"placed\""))
        // Stable: reading what we wrote and writing it again gives the same bytes.
        XCTAssertEqual(try enc.encode(JSONDecoder().decode(ControlLayout.self, from: once)), once)
        // And the same content as the bundled file itself (formatting aside).
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GDHub/Resources/envision-pro-layout.json")
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: src)) as? NSDictionary
        XCTAssertEqual(try JSONSerialization.jsonObject(with: once) as? NSDictionary, raw)
    }

    func testOwnerLayoutFixtureReEncodesByteForByte() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/layouts/owner-layout-2026-11-27.json")
        let original = try Data(contentsOf: url)
        let l = try JSONDecoder().decode(ControlLayout.self, from: original)
        XCTAssertEqual(l.controls.count, 31)
        XCTAssertTrue(l.controls.allSatisfy { $0.zone == nil && $0.placed == nil })
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        XCTAssertEqual(try enc.encode(l), original)
    }

    // MARK: Sanitizing

    func testSanitizedRejectsNonFiniteNumbersAndClampsSizes() {
        let prev = Zone.circle(cx: 0.5, cy: 0.5, r: 0.1)
        XCTAssertEqual(Zone.circle(cx: .nan, cy: 0.5, r: 0.1).sanitized(previous: prev), prev)
        XCTAssertEqual(Zone.circle(cx: 0.5, cy: 0.5, r: .infinity).sanitized(previous: prev), prev)
        XCTAssertNil(Zone.circle(cx: 0.5, cy: 0.5, r: .nan).sanitized(previous: nil))
        XCTAssertEqual(Zone.pill(cx: 0.5, cy: 0.5, w: 0.2, h: 0.1, rot: .nan).sanitized(previous: prev), prev)
        XCTAssertEqual(Zone.polygon([[0.1, 0.1], [.nan, 0.2], [0.3, 0.3]]).sanitized(previous: prev), prev)
        XCTAssertEqual(Zone.polygon([[0.1, 0.1], [0.2, 0.2]]).sanitized(previous: prev), prev, "two points are not a polygon")
        XCTAssertEqual(Zone.circle(cx: 0.5, cy: 0.5, r: -3).sanitized(previous: prev)?.r, Zone.minSize)
        XCTAssertEqual(Zone.circle(cx: 0.5, cy: 0.5, r: 0).sanitized(previous: nil)?.r, Zone.minSize)
        let rect = Zone.rect(cx: 0.5, cy: 0.5, w: 0, h: -1).sanitized(previous: nil)
        XCTAssertEqual(rect?.w, Zone.minSize)
        XCTAssertEqual(rect?.h, Zone.minSize)
        XCTAssertEqual(rect?.isValid, true)
        let fine = Zone.pill(cx: 0.3, cy: 0.3, w: 0.2, h: 0.1, rot: 1)
        XCTAssertEqual(fine.sanitized(previous: prev), fine, "a good zone passes unchanged")
    }

    func testAZoneWithNaNNeverBlocksASave() throws {
        var l = try bundled()
        l.controls[0].zone = .circle(cx: .nan, cy: .nan, r: .nan)
        XCTAssertTrue(l.saveAsUserLayout(), "the invalid zone is left out, so encoding cannot fail")
        let back = try XCTUnwrap(ControlLayout.load())
        XCTAssertNil(back.controls[0].zone)
        XCTAssertEqual(back.controls.count, 31)
    }

    func testDeviceSetZoneSanitizesAgainstThePreviousZone() throws {
        let d = EnvisionProDevice(layout: try bundled(), store: MappingStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("zones-\(UUID().uuidString).json")))
        let id = try XCTUnwrap(d.layout?.controls.first?.id)
        XCTAssertTrue(d.setZone(.circle(cx: 0.5, cy: 0.5, r: 0.1), for: id))
        XCTAssertTrue(d.setZone(.circle(cx: .nan, cy: 0.5, r: 0.1), for: id))
        XCTAssertEqual(d.layout?.control(id: id)?.zone, .circle(cx: 0.5, cy: 0.5, r: 0.1), "the NaN edit was dropped")
        XCTAssertTrue(d.setZone(nil, for: id), "Reset zone")
        XCTAssertNil(d.layout?.control(id: id)?.zone)
        XCTAssertFalse(d.setZone(.circle(cx: 0.5, cy: 0.5, r: 0.1), for: "no such control"))
    }

    // MARK: Geometry

    func testControlWithoutZoneGivesTodaysGeometryExactly() throws {
        let l = try bundled()
        for c in l.controls {
            let info = l.images.info(for: c.view)
            let r = (c.radius ?? l.defaultHotspotRadius) * info.width
            let g = l.geometry(of: c)
            XCTAssertTrue(g.isLegacy)
            let want = c.isPill
                ? CGRect(x: c.x * info.width - 2 * r, y: c.y * info.height - r, width: 4 * r, height: 2 * r)
                : CGRect(x: c.x * info.width - r, y: c.y * info.height - r, width: 2 * r, height: 2 * r)
            assertClose(g.box, want, c.id)
            XCTAssertEqual(Double(g.centre.x), c.x * info.width, accuracy: 1e-9, c.id)
            XCTAssertEqual(Double(g.centre.y), c.y * info.height, accuracy: 1e-9, c.id)
            let a = l.anchor(of: c)
            XCTAssertEqual(a.x, c.x, accuracy: 1e-9, c.id)
            XCTAssertEqual(a.y, c.y, accuracy: 1e-9, c.id)
            XCTAssertEqual(g.anchorFraction.x, c.x, accuracy: 1e-9)
            XCTAssertEqual(g.anchorFraction.y, c.y, accuracy: 1e-9)
            XCTAssertEqual(l.zone(for: c).shape, c.isPill ? .pill : .circle)
        }
        XCTAssertTrue(l.controls.contains { $0.isPill }, "the bundled layout has pills, so the pill formula is covered")
    }

    func testCircleGeometry() throws {
        let g = try geometry(.circle(cx: 0.5, cy: 0.5, r: 0.1))
        XCTAssertFalse(g.isLegacy)
        XCTAssertEqual(g.outline.count, ZoneGeometry.circleSegments)
        assertClose(g.box, CGRect(x: 335 - 67, y: 240 - 67, width: 134, height: 134))
        XCTAssertEqual(Double(g.centre.x), 335, accuracy: 1e-9)
        XCTAssertEqual(Double(g.centre.y), 240, accuracy: 1e-9)
        XCTAssertEqual(g.area, Double.pi * 67 * 67, accuracy: Double.pi * 67 * 67 * 0.005, "a 48-gon is within 0.5% of the circle")
        XCTAssertTrue(g.contains(CGPoint(x: 335, y: 240)))
        XCTAssertTrue(g.contains(CGPoint(x: 335 + 66, y: 240)))
        XCTAssertFalse(g.contains(CGPoint(x: 335 + 68, y: 240)))
        XCTAssertFalse(g.contains(CGPoint(x: 335 + 50, y: 240 + 50)), "inside the box, outside the circle")
    }

    func testPillGeometryIncludingTurn() throws {
        let g = try geometry(.pill(cx: 0.5, cy: 0.5, w: 0.3, h: 0.1))
        assertClose(g.box, CGRect(x: 335 - 100.5, y: 240 - 33.5, width: 201, height: 67))
        XCTAssertTrue(g.contains(CGPoint(x: 335 + 95, y: 240)))
        XCTAssertFalse(g.contains(CGPoint(x: 335 + 100, y: 240 + 30)), "the cap is round")
        let t = try geometry(.pill(cx: 0.5, cy: 0.5, w: 0.3, h: 0.1, rot: .pi / 2))
        assertClose(t.box, CGRect(x: 335 - 33.5, y: 240 - 100.5, width: 67, height: 201), accuracy: 1e-9, "turned a quarter")
        XCTAssertTrue(t.contains(CGPoint(x: 335, y: 240 + 95)), "clockwise: the long axis now runs down the image")
        XCTAssertFalse(t.contains(CGPoint(x: 335 + 95, y: 240)))
        for p in t.outline { XCTAssertTrue(t.box.insetBy(dx: -1e-9, dy: -1e-9).contains(p)) }
        let slanted = try geometry(.pill(cx: 0.5, cy: 0.5, w: 0.3, h: 0.1, rot: .pi / 6))
        for p in slanted.outline { XCTAssertTrue(slanted.box.insetBy(dx: -1e-9, dy: -1e-9).contains(p)) }
    }

    func testRectGeometryIncludingTurn() throws {
        let g = try geometry(.rect(cx: 0.5, cy: 0.5, w: 0.2, h: 0.1))
        assertClose(g.box, CGRect(x: 335 - 67, y: 240 - 33.5, width: 134, height: 67))
        XCTAssertEqual(g.area, 134 * 67, accuracy: 134 * 67 * 0.02, "rounded corners take a little off")
        XCTAssertTrue(g.contains(CGPoint(x: 335 + 60, y: 240 + 28)))
        let t = try geometry(.rect(cx: 0.5, cy: 0.5, w: 0.2, h: 0.1, rot: .pi / 2))
        assertClose(t.box, CGRect(x: 335 - 33.5, y: 240 - 67, width: 67, height: 134))
        let square = try geometry(.rect(cx: 0.5, cy: 0.5, w: 0.1, h: 0.1, rot: .pi / 4))
        XCTAssertEqual(Double(square.box.width), Double(square.box.height), accuracy: 1e-9)
        XCTAssertGreaterThan(Double(square.box.width), 67)
        XCTAssertLessThan(Double(square.box.width), 67 * 2.0.squareRoot())
    }

    func testPolygonGeometryCentroidAndAreaAndDegenerateFallback() throws {
        let tri = try geometry(.polygon([[0.1, 0.1], [0.5, 0.1], [0.1, 0.9]]))
        let pts = [CGPoint(x: 67, y: 48), CGPoint(x: 335, y: 48), CGPoint(x: 67, y: 432)]
        XCTAssertEqual(tri.outline, pts)
        XCTAssertEqual(tri.area, 0.5 * 268 * 384, accuracy: 1e-6)
        XCTAssertEqual(Double(tri.centre.x), (67 + 335 + 67) / 3, accuracy: 1e-9, "a triangle's centroid is its vertex mean")
        XCTAssertEqual(Double(tri.centre.y), (48 + 48 + 432) / 3, accuracy: 1e-9)
        assertClose(tri.box, CGRect(x: 67, y: 48, width: 268, height: 384))
        XCTAssertEqual(tri.anchorFraction.x, tri.centre.x / W, accuracy: 1e-12)
        XCTAssertEqual(tri.anchorFraction.y, tri.centre.y / H, accuracy: 1e-12)
        XCTAssertTrue(tri.contains(CGPoint(x: 120, y: 100)))
        XCTAssertFalse(tri.contains(CGPoint(x: 300, y: 300)), "beyond the hypotenuse")

        // An L shape: the centroid is the area centroid, not the vertex mean.
        let l = try geometry(.polygon([[0, 0], [0.4, 0], [0.4, 0.1], [0.1, 0.1], [0.1, 0.5], [0, 0.5]]))
        XCTAssertEqual(Double(l.centre.x), (134 + 33.5) / 2, accuracy: 1e-9, "two bars of equal area: 134 and 33.5")
        XCTAssertNotEqual(Double(l.centre.x), Double(0 + 268 + 268 + 67 + 67 + 0) / 6, accuracy: 1, "not the vertex mean")
        XCTAssertTrue(l.contains(CGPoint(x: 10, y: 200)))
        XCTAssertFalse(l.contains(CGPoint(x: 200, y: 200)), "the notch of the L")

        // Three points on a line: no area, so the centre is the mean of the points.
        let line = try geometry(.polygon([[0.1, 0.1], [0.2, 0.2], [0.4, 0.4]]))
        XCTAssertEqual(line.area, 0, accuracy: 1e-9)
        XCTAssertEqual(Double(line.centre.x), (67 + 134 + 268) / 3, accuracy: 1e-9)
        XCTAssertEqual(Double(line.centre.y), (48 + 96 + 192) / 3, accuracy: 1e-9)
        XCTAssertTrue(line.centre.x.isFinite && line.centre.y.isFinite)
    }

    func testAnchorOfAZonedControlIsTheZoneCentre() throws {
        var l = try layout([control("a", x: 0.2, y: 0.2, zone: .pill(cx: 0.7, cy: 0.6, w: 0.2, h: 0.1)),
                            control("b", x: 0.2, y: 0.2, zone: .polygon([[0.1, 0.1], [0.5, 0.1], [0.1, 0.9]])),
                            control("c", x: 0.2, y: 0.2)])
        XCTAssertEqual(l.anchor(of: l.controls[0]).x, 0.7)
        XCTAssertEqual(l.anchor(of: l.controls[0]).y, 0.6)
        let p = l.anchor(of: l.controls[1])
        XCTAssertEqual(p.x, (0.1 + 0.5 + 0.1) / 3, accuracy: 1e-12)
        XCTAssertEqual(p.y, (0.1 + 0.1 + 0.9) / 3, accuracy: 1e-12)
        XCTAssertEqual(p.x, l.geometry(of: l.controls[1]).anchorFraction.x, accuracy: 1e-12)
        XCTAssertEqual(l.anchor(of: l.controls[2]).x, 0.2)
        l.controls[2].zone = .circle(cx: .nan, cy: 0, r: 1)
        XCTAssertEqual(l.anchor(of: l.controls[2]).x, 0.2, "an invalid zone is ignored")
    }

    func testContainsOverlapsAndFullyContains() throws {
        let big = try geometry(.circle(cx: 0.5, cy: 0.5, r: 0.2))
        let inner = try geometry(.circle(cx: 0.5, cy: 0.5, r: 0.05))
        let partial = try geometry(.circle(cx: 0.65, cy: 0.5, r: 0.1))
        let far = try geometry(.circle(cx: 0.1, cy: 0.1, r: 0.03))
        XCTAssertTrue(big.overlaps(inner)); XCTAssertTrue(inner.overlaps(big))
        XCTAssertTrue(big.fullyContains(inner)); XCTAssertFalse(inner.fullyContains(big))
        XCTAssertTrue(big.overlaps(partial)); XCTAssertTrue(partial.overlaps(big))
        XCTAssertFalse(big.fullyContains(partial)); XCTAssertFalse(partial.fullyContains(big))
        XCTAssertFalse(big.overlaps(far)); XCTAssertFalse(far.overlaps(big))
        XCTAssertFalse(big.fullyContains(far))

        // Two rectangles crossing like a plus: no vertex of either is inside the other, only the edges cross.
        let h = try geometry(.rect(cx: 0.5, cy: 0.5, w: 0.4, h: 0.04))
        let v = try geometry(.rect(cx: 0.5, cy: 0.5, w: 0.04, h: 0.4, rot: 0))
        XCTAssertTrue(h.overlaps(v)); XCTAssertFalse(h.fullyContains(v))
        // A polygon and a pill touching only by their boxes do not overlap.
        let tri = try geometry(.polygon([[0.1, 0.1], [0.4, 0.1], [0.1, 0.4]]))
        let corner = try geometry(.circle(cx: 0.35, cy: 0.35, r: 0.03))
        XCTAssertTrue(tri.box.intersects(corner.box))
        XCTAssertFalse(tri.overlaps(corner))
        // Identical zones overlap and contain each other.
        XCTAssertTrue(big.overlaps(big)); XCTAssertTrue(big.fullyContains(big))
    }

    func testShapeConversionKeepsPlaceAndSize() throws {
        let pill = try geometry(.pill(cx: 0.5, cy: 0.5, w: 0.3, h: 0.1))
        let circle = Zone.converted(to: .circle, from: pill)
        XCTAssertEqual(circle.shape, .circle)
        XCTAssertEqual(circle.r, 0.15, accuracy: 1e-12, "r = max(w, h) / 2 of the box")
        XCTAssertEqual(circle.cx, 0.5, accuracy: 1e-12); XCTAssertEqual(circle.cy, 0.5, accuracy: 1e-12)

        let round = try geometry(.circle(cx: 0.4, cy: 0.3, r: 0.1))
        let toPill = Zone.converted(to: .pill, from: round)
        XCTAssertEqual(toPill.w, 0.2 * 1.6, accuracy: 1e-12, "w = max(w, 1.6 h)")
        XCTAssertEqual(toPill.h, 0.2, accuracy: 1e-12)
        let wide = try geometry(.rect(cx: 0.4, cy: 0.3, w: 0.4, h: 0.1))
        let widePill = Zone.converted(to: .pill, from: wide)
        XCTAssertEqual(widePill.w, 0.4, accuracy: 1e-12); XCTAssertEqual(widePill.h, 0.1, accuracy: 1e-12)

        let rect = Zone.converted(to: .rect, from: wide)
        XCTAssertEqual(rect.w, 0.4, accuracy: 1e-9); XCTAssertEqual(rect.h, 0.1, accuracy: 1e-9)
        XCTAssertEqual(rect.cx, 0.4, accuracy: 1e-9); XCTAssertEqual(rect.cy, 0.3, accuracy: 1e-9)

        let poly = Zone.converted(to: .polygon, from: round)
        XCTAssertEqual(poly.shape, .polygon)
        XCTAssertEqual(poly.pts.count, 5, "a polygon starts as five points")
        XCTAssertTrue(poly.isValid)
        let top = poly.pts[0]
        XCTAssertEqual(top[0], 0.4, accuracy: 1e-12, "one point at the top, on the centre line")
        XCTAssertEqual(top[1] * H, 0.3 * H - 67, accuracy: 1e-9, "at the top of the box")
        XCTAssertEqual(poly.pts.filter { abs($0[1] * H - (0.3 * H - 67)) < 1e-9 }.count, 1, "only one point is at the top")
        let polyGeo = try geometry(poly)
        XCTAssertGreaterThan(polyGeo.area, 0)
        XCTAssertTrue(polyGeo.box.insetBy(dx: -1e-9, dy: -1e-9).contains(CGPoint(x: 0.4 * W, y: 0.3 * H)))
    }

    // MARK: Overlap rule

    func testOverlapRuleFlagsPartialOverlapOnly() throws {
        let l = try layout([
            control("a", x: 0.30, y: 0.30, radius: 0.05, order: 1),
            control("b", x: 0.36, y: 0.30, radius: 0.05, order: 2),                       // partly over a
            control("inner", x: 0.30, y: 0.30, radius: 0.008, order: 3),                   // wholly inside a, clear of b
            control("other-view", view: .back, x: 0.30, y: 0.30, radius: 0.05, order: 4),  // same place, another view
            control("hidden", x: 0.31, y: 0.30, radius: 0.05, placed: false, order: 5),    // overlaps a but is not placed
            control("apart", x: 0.8, y: 0.8, radius: 0.04, order: 6),
        ])
        let pairs = ZoneOverlap.tooClose(l)
        let names = Set(pairs.map { "\($0.0)+\($0.1)" })
        XCTAssertTrue(names.contains("a+b"), "partial overlap is flagged")
        XCTAssertFalse(names.contains("a+inner"), "nesting is by design")
        XCTAssertFalse(names.contains { $0.contains("other-view") }, "different views never conflict")
        XCTAssertFalse(names.contains { $0.contains("hidden") }, "a zone that is not placed is not on any view")
        XCTAssertFalse(names.contains { $0.contains("apart") })
        // inner (r .008 at .30) ends at .308, short of b (which starts at .31): no pair there.
        XCTAssertEqual(names, ["a+b"])
    }

    func testOverlapRuleUsesDrawnZonesAndTheDeviceCache() throws {
        // Both zones are polygons that cross; a third sits wholly inside one of them.
        let l = try layout([
            control("p", zone: .polygon([[0.1, 0.1], [0.5, 0.1], [0.5, 0.5], [0.1, 0.5]]), order: 1),
            control("q", zone: .rect(cx: 0.5, cy: 0.5, w: 0.2, h: 0.2), order: 2),
            control("r", zone: .circle(cx: 0.2, cy: 0.2, r: 0.03), order: 3),
        ])
        XCTAssertEqual(ZoneOverlap.tooClose(l).map { "\($0.0)+\($0.1)" }, ["p+q"])
        let d = EnvisionProDevice(layout: l, store: MappingStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("zones-\(UUID().uuidString).json")))
        XCTAssertEqual(ZoneOverlap.tooClose(l, geometry: d.zoneGeometry).map { "\($0.0)+\($0.1)" }, ["p+q"])
    }

    // MARK: Device cache

    func testDeviceKeepsOneGeometryPerControlAndRebuildsWhenTheLayoutChanges() throws {
        let l = try bundled()
        let d = EnvisionProDevice(layout: l, store: MappingStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("zones-\(UUID().uuidString).json")))
        XCTAssertEqual(Set(d.zoneGeometry.keys), Set(l.zoneItems.map(\.id)), "one per zone item: the buttons and the described lights")
        XCTAssertEqual(l.zoneItems.count, l.controls.count + 6)
        let first = l.controls[0], second = l.controls[1]
        XCTAssertEqual(d.zoneGeometry[first.id], l.geometry(of: first))
        let untouched = d.zoneGeometry[second.id]
        d.setZone(.rect(cx: 0.5, cy: 0.5, w: 0.2, h: 0.1), for: first.id)
        XCTAssertEqual(d.zoneGeometry[first.id]?.zone.shape, .rect)
        XCTAssertEqual(d.zoneGeometry[first.id], d.layout.map { $0.geometry(of: $0.controls[0]) })
        XCTAssertEqual(d.zoneGeometry[second.id], untouched)
        d.updateControl(second.id) { $0.labelX = 0.123 }       // a label edit does not change a zone
        XCTAssertEqual(d.zoneGeometry[second.id], untouched)
        d.layout = nil
        XCTAssertTrue(d.zoneGeometry.isEmpty)
        XCTAssertTrue(EnvisionProDevice(layout: nil, store: MappingStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("zones-\(UUID().uuidString).json"))).zoneGeometry.isEmpty)
    }

    // MARK: Save safety

    private func device() throws -> EnvisionProDevice {
        EnvisionProDevice(layout: try bundled(), store: MappingStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("zones-\(UUID().uuidString).json")))
    }

    func testEditSessionBacksUpOnlyTheFirstSaveAndDone() throws {
        let l = try bundled()
        XCTAssertTrue(l.saveAsUserLayout())               // today's layout file exists
        XCTAssertTrue(ControlLayout.backups().isEmpty, "nothing to back up on the first ever save")
        let d = try device()
        d.beginEditingLayout()                            // under the tests this writes the throw-away folder only
        XCTAssertTrue(d.editor.isEditing)
        let before = try Data(contentsOf: ControlLayout.userLayoutURL)

        d.updateControl(l.controls[0].id) { $0.labelX = 0.11 }
        d.autosaveLayoutNow()
        XCTAssertEqual(ControlLayout.backups().count, 1, "the first save of the session keeps the state before the edit")
        XCTAssertEqual(try Data(contentsOf: ControlLayout.backups()[0]), before)

        d.updateControl(l.controls[0].id) { $0.labelX = 0.12 }
        d.autosaveLayoutNow()
        d.updateControl(l.controls[0].id) { $0.labelX = 0.13 }
        d.autosaveLayoutNow()
        XCTAssertEqual(ControlLayout.backups().count, 1, "later autosaves of the same session write none")

        d.updateControl(l.controls[0].id) { $0.labelX = 0.14 }
        d.lockLayout()
        XCTAssertEqual(ControlLayout.backups().count, 2, "Done keeps one more")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ControlLayout.preEditSnapshotURL.path), "saved, so the snapshot is gone")
        XCTAssertEqual(ControlLayout.load()?.controls[0].labelX, 0.14)

        // A second session starts afresh.
        d.beginEditingLayout()
        d.updateControl(l.controls[0].id) { $0.labelX = 0.2 }
        d.autosaveLayoutNow()
        XCTAssertEqual(ControlLayout.backups().count, 3)
        d.autosaveLayoutNow()
        d.cancelEditingLayout()
    }

    func testOutsideEditingEverySaveKeepsABackup() throws {
        var l = try bundled()
        XCTAssertTrue(l.saveAsUserLayout())
        for i in 1...3 {
            l.controls[0].labelX = Double(i) / 10
            XCTAssertTrue(l.saveAsUserLayout())
        }
        XCTAssertEqual(ControlLayout.backups().count, 3, "today's behaviour, including several in one second")
        XCTAssertTrue(l.saveAsUserLayout())
        XCTAssertEqual(ControlLayout.backups().count, 3, "an unchanged layout writes nothing")
        l.controls[0].labelX = 0.9
        XCTAssertTrue(l.saveAsUserLayout(backup: false))
        XCTAssertEqual(ControlLayout.backups().count, 3, "backup: false")
    }

    func testPinnedCopyIsWrittenOnceAndSurvivesPruning() throws {
        var l = try bundled()
        XCTAssertTrue(l.saveAsUserLayout())
        let pinned = ControlLayout.beforeZonesURL
        XCTAssertEqual(pinned.lastPathComponent, "layout before zones.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pinned.path))
        let original = try Data(contentsOf: pinned)
        XCTAssertTrue(try JSONDecoder().decode(ControlLayout.self, from: original).controls.allSatisfy { $0.zone == nil })
        XCTAssertTrue(ControlLayout.backups().isEmpty, "the pinned copy is not one of the rotating backups")

        for i in 1...50 {
            l.controls[0].labelX = Double(i) / 100
            l.controls[1].zone = .circle(cx: 0.5, cy: 0.5, r: 0.01 + Double(i) / 1000)
            XCTAssertTrue(l.saveAsUserLayout())
        }
        XCTAssertEqual(ControlLayout.backups().count, 40, "rotation keeps 40")
        XCTAssertEqual(try Data(contentsOf: pinned), original, "never overwritten")
        XCTAssertEqual(ControlLayout.restorableBackups().first, pinned, "the Restore menu lists it first")
        XCTAssertEqual(ControlLayout.restorableBackups(limit: 15).count, 16)
        XCTAssertFalse(ControlLayout.backups().contains(pinned))
        XCTAssertNotNil(ControlLayout.load(from: pinned))
    }

    func testNoPinnedCopyIsMadeFromAFileThatAlreadyHasZones() throws {
        var l = try bundled()
        l.controls[0].zone = .circle(cx: 0.5, cy: 0.5, r: 0.05)
        try Data("placeholder".utf8).write(to: ControlLayout.userLayoutURL)      // not decodable: nothing "before zones" in it
        XCTAssertTrue(l.saveAsUserLayout())
        XCTAssertFalse(FileManager.default.fileExists(atPath: ControlLayout.beforeZonesURL.path))
        l.controls[1].zone = .circle(cx: 0.4, cy: 0.4, r: 0.05)
        XCTAssertTrue(l.saveAsUserLayout())                                     // the file on disk now has a zone
        XCTAssertFalse(FileManager.default.fileExists(atPath: ControlLayout.beforeZonesURL.path))
    }

    func testUnreadableLayoutIsCopiedAsideBeforeTheBundledOneIsUsed() throws {
        let garbage = Data("{ this is not a layout".utf8)
        try FileManager.default.createDirectory(at: ControlLayout.userLayoutURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try garbage.write(to: ControlLayout.userLayoutURL)
        var notes: [String] = []
        let l = try XCTUnwrap(ControlLayout.load { notes.append($0) })
        XCTAssertEqual(l.device, try bundled().device, "falls back to the bundled layout")
        let kept = try FileManager.default.contentsOfDirectory(at: ControlLayout.backupsDirectory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("unreadable ") }
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(try Data(contentsOf: kept[0]), garbage)
        XCTAssertTrue(kept[0].lastPathComponent.range(of: #"^unreadable \d{4}-\d{2}-\d{2} \d{2}-\d{2}-\d{2}\.json$"#, options: .regularExpression) != nil,
                      kept[0].lastPathComponent)
        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(try Data(contentsOf: ControlLayout.userLayoutURL), garbage, "the file itself is left as it was")
        _ = ControlLayout.load()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(at: ControlLayout.backupsDirectory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("unreadable ") }.count, 1, "starting again with the same file adds no copy")
        XCTAssertTrue(ControlLayout.backups().isEmpty, "unreadable copies are not offered for restore")

        // A file that is JSON but not a layout is treated the same way.
        try Data("{\"controls\": 5}".utf8).write(to: ControlLayout.userLayoutURL)
        XCTAssertNotNil(ControlLayout.load())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(at: ControlLayout.backupsDirectory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("unreadable ") }.count, 2)
    }

    func testDoneKeepsTheBeforeEditSnapshotWhenTheSaveFails() throws {
        let d = try device()
        d.beginEditingLayout()
        let snapshot = ControlLayout.preEditSnapshotURL
        XCTAssertTrue(FileManager.default.fileExists(atPath: snapshot.path))
        // A folder where the layout file should be: the write cannot succeed.
        let fm = FileManager.default
        try fm.createDirectory(at: ControlLayout.userLayoutURL.appendingPathComponent("in the way"), withIntermediateDirectories: true)
        d.updateControl(d.layout!.controls[0].id) { $0.labelX = 0.5 }
        d.lockLayout()
        XCTAssertFalse(d.editor.isEditing)
        XCTAssertTrue(fm.fileExists(atPath: snapshot.path), "the snapshot stays: the layout was not saved")
        XCTAssertEqual(d.eventLog.last?.text, "Layout could not be saved")
        // Once the file can be written, the next Done saves and clears the snapshot.
        try fm.removeItem(at: ControlLayout.userLayoutURL)
        d.beginEditingLayout()
        d.lockLayout()
        XCTAssertFalse(fm.fileExists(atPath: snapshot.path))
        XCTAssertEqual(ControlLayout.load()?.controls[0].labelX, 0.5)
    }
}
