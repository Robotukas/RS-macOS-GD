import XCTest
import SwiftUI
import AppKit
import CryptoKit
@testable import GDHub

/// The Omega's drawing (docs/plans/omega-plan.md section 7, mockup B v2): its bundled layout, and the Envision page's drawing code that the
/// page of a listed device shares (`CalloutGeometry`, `DevHighlightOutline`). Nothing here touches the GDHub data folder.
@MainActor
final class OmegaDrawingTests: XCTestCase {
    private var resources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GDHub/Resources", isDirectory: true)
    }
    private var fixtures: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/layouts") }

    private let envisionIDs = ["a", "b", "x", "y", "lb", "rb", "lt", "rt", "l3", "r3", "left_stick", "right_stick", "view", "menu", "start",
                               "profile", "dpad_up", "dpad_right", "dpad_down", "dpad_left", "g1", "g2", "g3", "g4", "g5",
                               "paddle_outer_left", "paddle_inner_left", "paddle_inner_right", "paddle_outer_right", "sax_left", "sax_right"]

    private func omega() throws -> ControlLayout { try XCTUnwrap(ControlLayout.loadBundled(forDevice: "omega")) }

    // MARK: The bundled layout

    func testTheBundledOmegaLayoutDecodesAndHasThirtyFourControls() throws {
        let data = try Data(contentsOf: resources.appendingPathComponent("omega-layout.json"))
        let layout = try JSONDecoder().decode(ControlLayout.self, from: data)
        XCTAssertEqual(layout.device, "SCUF Omega")
        XCTAssertEqual(layout.usb, ControlLayout.USB(vendorId: "0x1b1c", productId: "0x3a29"))
        XCTAssertEqual(layout.controls.count, 34)
        XCTAssertEqual(Set(layout.controls.map(\.id)), Set(envisionIDs + ["touchpad_left", "touchpad_right", "touch"]))
        XCTAssertEqual(Set(layout.controls.map(\.id)).count, 34)
        XCTAssertEqual(Set(layout.controls.map(\.order)).count, 34, "orders are unique")
        XCTAssertEqual(try omega(), layout, "loading by convention is the plain decode")
    }

    func testEveryPictureIsInTheBundleAndEveryPositionIsInsideThePicture() throws {
        let layout = try omega()
        for side in ControlLayout.Side.allCases {
            let info = layout.images.info(for: side)
            XCTAssertTrue(info.file.hasPrefix("omega-"), info.file)
            // Found in the app's bundle the way the drawing finds it (`ControllerImages`), and as wide as the layout says.
            let image = try XCTUnwrap(ControllerImages.image(file: info.file), "\(info.file) is in the bundle")
            let rep = try XCTUnwrap(image.representations.first)
            XCTAssertEqual(Double(rep.pixelsWide), info.width, "\(info.file) is as wide as the layout says")
            XCTAssertEqual(Double(rep.pixelsHigh), info.height)
            XCTAssertTrue(FileManager.default.fileExists(atPath: resources.appendingPathComponent(info.file).path))
        }
        for c in layout.controls {
            XCTAssertTrue((0...1).contains(c.x) && (0...1).contains(c.y), "\(c.id) at \(c.x), \(c.y)")
            XCTAssertNotNil(c.validZone, "\(c.id) has a zone")
            XCTAssertNotNil(c.labelX); XCTAssertNotNil(c.labelY)
            XCTAssertTrue(c.isPlaced)
        }
    }

    func testNoFollowLinkNamesAMissingIdAndThereAreNoLights() throws {
        let layout = try omega()
        let ids = Set(layout.controls.map(\.id))
        for c in layout.controls {
            if let f = c.follow { XCTAssertTrue(ids.contains(f.of) && f.of != c.id, "\(c.id) follows \(f.of)") }
        }
        XCTAssertNil(layout.lights, "the Omega has no lights in its drawing")
        XCTAssertTrue(layout.zoneItems.allSatisfy { !$0.isLight })
        XCTAssertNil(layout.mirrorLines)
    }

    func testTheOmegaKeepsTheEnvisionsLabelSpaceFontAndPlacesIdByIdAndHasItsOwnNames() throws {
        let omega = try omega()
        let envision = try XCTUnwrap(ControlLayout.loadFromBundle())
        XCTAssertEqual(omega.labelGutters, envision.labelGutters)
        XCTAssertEqual(omega.labelColumns, envision.labelColumns)
        XCTAssertEqual(omega.labelFont, envision.labelFont)
        XCTAssertEqual(omega.defaultHotspotRadius, envision.defaultHotspotRadius)
        for c in omega.controls where envisionIDs.contains(c.id) {
            let e = try XCTUnwrap(envision.control(id: c.id))
            XCTAssertEqual(c.kind, e.kind, c.id); XCTAssertEqual(c.radius, e.radius, c.id)
        }
        let names = Dictionary(uniqueKeysWithValues: omega.controls.map { ($0.id, $0.label) })
        XCTAssertEqual(names["a"], "✕"); XCTAssertEqual(names["b"], "○"); XCTAssertEqual(names["x"], "□"); XCTAssertEqual(names["y"], "△")
        XCTAssertEqual(names["lb"], "L1"); XCTAssertEqual(names["lt"], "L2"); XCTAssertEqual(names["view"], "Create")
        XCTAssertEqual(names["menu"], "Options"); XCTAssertEqual(names["start"], "PS"); XCTAssertEqual(names["sax_left"], "Side button left")
        XCTAssertEqual(names["touchpad_left"], "Touchpad left"); XCTAssertEqual(names["touchpad_right"], "Touchpad right")
    }

    func testTheTouchpadHalvesAreRectanglesThatTogetherCoverThePad() throws {
        let layout = try omega()
        let left = try XCTUnwrap(layout.control(id: "touchpad_left")), right = try XCTUnwrap(layout.control(id: "touchpad_right"))
        let lz = try XCTUnwrap(left.validZone), rz = try XCTUnwrap(right.validZone)
        XCTAssertEqual(lz.shape, .rect); XCTAssertEqual(rz.shape, .rect)
        XCTAssertEqual(left.kind, .button); XCTAssertEqual(left.view, .front)
        XCTAssertEqual(lz.cx + lz.w / 2, rz.cx - rz.w / 2, accuracy: 1e-4, "they meet in the middle")
        XCTAssertEqual(lz.h, rz.h)
        let lastOther = layout.controls.filter { !$0.id.hasPrefix("touch") }.map(\.order).max()!
        XCTAssertEqual([left.order, right.order], [lastOther + 1, lastOther + 2])
        // Their geometry is the rectangle: the box in picture pixels is what the script computed (about x 236-436, y 46-152 of 670 x 480).
        let g = ZoneGeometry(control: left, in: layout)
        XCTAssertEqual(Double(g.box.minX), 236, accuracy: 1); XCTAssertEqual(Double(g.box.maxY), 152, accuracy: 1)
    }

    func testLoadingByConventionFindsOnlyADeviceThatHasAFileAndTheEnvisionsIsNotChanged() throws {
        XCTAssertNotNil(ControlLayout.loadBundled(forDevice: "omega"))
        XCTAssertNil(ControlLayout.loadBundled(forDevice: "no-such-device"))
        XCTAssertEqual(ControlLayout.bundledLayoutName(forDevice: DeviceRegistry.envisionID), "envision-pro-layout")
        let host = ListedDevice(description: DeviceRegistry.listed[0])
        XCTAssertEqual(host.layout, try omega())
        XCTAssertEqual(host.zoneGeometry.count, 34)
        let none = ListedDevice(description: DeviceDescription(id: "plain", displayName: "Plain", identities: [DeviceIdentity(vendorId: 1, productId: 2, role: "linked")]))
        XCTAssertNil(none.layout); XCTAssertTrue(none.zoneGeometry.isEmpty)
    }

    /// The Envision's bundled layout and pictures are byte for byte what they were at a593a74.
    func testTheEnvisionsBundledLayoutAndPicturesAreByteIdentical() throws {
        let pins = ["envision-pro-layout.json": "fff05aa7ef89706184c39a77fdaa4ccb71e8bb80bc6faf457edfd9280fe2b545",
                    "envision-pro-back.png": "23409484fc5fa6db2f1c15446026e97144f8714937dffc1fe9610339a9b63f57",
                    "envision-pro-front.png": "865a0a9ffd932fc0b2ef51de3748adf7737fdb0e342630cecbd73f99e91ef48b",
                    "envision-pro-side-left.png": "f0419c4cb3ef6b7afa6c8a2b2575612a89c164bd85cac946c10db5cc91d97d3a",
                    "envision-pro-side-right.png": "a27f3458f796a0bd7a39c67f3bc463a1ac24383ea75b23c6286e815199cf55d9"]
        for (name, hash) in pins {
            let data = try Data(contentsOf: resources.appendingPathComponent(name))
            XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), hash, name)
        }
    }

    // MARK: CalloutGeometry is the Envision's code, moved

    /// The label and leader code of the Envision page's `CalloutLayer` as it was at a593a74, frozen here as the reference (the bodies are
    /// the old ones, with `editor.pillSizes` and `editor.liveAnchors` as plain properties).
    private struct FrozenCalloutLayer {
        struct Placed { var anchor: CGPoint; var kind: ControlLayout.LabelAnchor }
        let controls: [ControlLayout.Control]
        let side: ControlLayout.Side
        let layout: ControlLayout
        let view: ViewGeometry
        let fontSize: CGFloat
        let zoneGeometry: [String: ZoneGeometry]
        let pillSizes: [String: CGSize]
        let liveAnchors: [String: CGPoint]
        var viewKey: String { side.rawValue }
        var size: CGSize { view.size }
        var origin: CGPoint { view.origin }
        func zone(_ c: ControlLayout.Control) -> ZoneGeometry { ZoneDrawing.geometry(of: c, layout: layout, cache: zoneGeometry) }
        func anchor(_ c: ControlLayout.Control) -> (x: Double, y: Double) { ZoneDrawing.anchor(of: c, layout: layout, cache: zoneGeometry) }
        func point(_ c: ControlLayout.Control) -> CGPoint { let a = anchor(c); return view.toFrame(a.x, a.y) }
        func toFrame(_ fx: Double, _ fy: Double) -> CGPoint { view.toFrame(fx, fy) }
        func freePoint(_ c: ControlLayout.Control) -> CGPoint { ZoneDrawing.freePoint(c, anchor: anchor(c), geometry: zone(c), view: view) }

        func computePlacements(includeLive: Bool) -> [String: Placed] {
            var out: [String: Placed] = [:]
            for c in controls {
                if let lx = c.labelX, let ly = c.labelY { out[c.id] = Placed(anchor: toFrame(lx, ly), kind: c.labelAnchor ?? .center) }
            }
            let gap: CGFloat = fontSize * 2
            let cols = layout.labelColumns?[viewKey]
            for side in ["left", "right"] {
                let members = controls.filter { $0.labelSide == side && out[$0.id] == nil }
                guard !members.isEmpty, let cols else { continue }
                let x = origin.x + (side == "left" ? cols.left : cols.right) * size.width
                for m in ZoneDrawing.columnYs(members.map { (id: $0.id, anchorY: anchor($0).y) }, view: view, gap: gap) {
                    out[m.id] = Placed(anchor: CGPoint(x: x, y: m.y), kind: side == "left" ? .trailing : .leading)
                }
            }
            for c in controls where out[c.id] == nil { out[c.id] = Placed(anchor: freePoint(c), kind: .center) }
            if includeLive { for (id, live) in liveAnchors where out[id] != nil { out[id]!.anchor = live } }
            return out
        }

        func leaderEnd(_ c: ControlLayout.Control, _ p: Placed) -> CGPoint {
            let rect = pillRect(c.id, p)
            if let dx = c.leaderEndDx, let dy = c.leaderEndDy { return CGPoint(x: rect.midX + dx * rect.width, y: rect.midY + dy * rect.height) }
            let ctr = point(c)
            var attach = c.leaderAttach ?? "auto"
            if attach == "auto" {
                let dx = ctr.x - rect.midX, dy = ctr.y - rect.midY
                attach = abs(dy) > abs(dx) ? (dy > 0 ? "below" : "above") : "side"
            }
            switch attach {
            case "below": return CGPoint(x: rect.midX, y: rect.maxY + 2)
            case "above": return CGPoint(x: rect.midX, y: rect.minY - 2)
            default: return ctr.x < rect.midX ? CGPoint(x: rect.minX - 2, y: rect.midY) : CGPoint(x: rect.maxX + 2, y: rect.midY)
            }
        }

        func targetPoint(_ c: ControlLayout.Control) -> CGPoint? {
            guard let dx = c.leaderTargetDx, let dy = c.leaderTargetDy else { return nil }
            let a = anchor(c)
            return toFrame(a.x + dx, a.y + dy)
        }

        func corners(_ c: ControlLayout.Control, _ p: Placed) -> [CGPoint] {
            if let l = c.leader { return l.compactMap { $0.count == 2 ? toFrame($0[0], $0[1]) : nil } }
            return presetCorners(c, p)
        }

        func presetCorners(_ c: ControlLayout.Control, _ p: Placed) -> [CGPoint] {
            guard let preset = c.leaderPreset else { return [] }
            let e = leaderEnd(c, p), ctr = targetPoint(c) ?? point(c)
            let byGeometry = abs(e.x - ctr.x) >= abs(e.y - ctr.y)
            let horizontal: Bool
            switch c.leaderOrientation {
            case "hFirst": horizontal = true
            case "vFirst": horizontal = false
            case "flip": horizontal = !byGeometry
            default: horizontal = byGeometry
            }
            switch preset {
            case "oneCorner": return [horizontal ? CGPoint(x: ctr.x, y: e.y) : CGPoint(x: e.x, y: ctr.y)]
            case "twoCorners":
                if horizontal { let m = (e.x + ctr.x) / 2; return [CGPoint(x: m, y: e.y), CGPoint(x: m, y: ctr.y)] }
                let m = (e.y + ctr.y) / 2
                return [CGPoint(x: e.x, y: m), CGPoint(x: ctr.x, y: m)]
            default: return []
            }
        }

        func leaderPoints(_ c: ControlLayout.Control, _ p: Placed) -> [CGPoint] {
            let cs = corners(c, p)
            let end = leaderEnd(c, p)
            if let t = targetPoint(c) { return [t] + cs + [end] }
            let start = ZoneDrawing.leaderStart(geometry: zone(c), view: view, centre: point(c), toward: cs.first ?? end,
                                                legacyRadius: layout.radius(of: c))
            return [start] + cs + [end]
        }

        func pillRect(_ id: String, _ p: Placed) -> CGRect {
            let sz = pillSizes[id] ?? CGSize(width: 40, height: 16)
            let x: CGFloat
            switch p.kind { case .center: x = p.anchor.x - sz.width / 2; case .leading: x = p.anchor.x; case .trailing: x = p.anchor.x - sz.width }
            return CGRect(x: x, y: p.anchor.y - sz.height / 2, width: sz.width, height: sz.height)
        }
    }

    /// For the Envision's bundled layout, the owner's layout of 28 Nov (leaders with corners, presets, hand-set ends and targets, follow
    /// links) and the Omega's, in every view, at three sizes, with and without measured pills, with and without a drag in progress, the
    /// shared code gives the old code's placements, leader points and pill rectangles exactly.
    func testCalloutGeometryGivesExactlyWhatTheEnvisionPageDrewBefore() throws {
        let layouts: [ControlLayout] = [try XCTUnwrap(ControlLayout.loadFromBundle()),
                                        try XCTUnwrap(ControlLayout.load(from: fixtures.appendingPathComponent("owner-layout-follows-2026-11-28.json"))),
                                        try omega()]
        var compared = 0
        for layout in layouts {
            let cache = ZoneGeometry.cache(for: layout)
            for side in ControlLayout.Side.allCases {
                let info = layout.images.info(for: side)
                let gutters = layout.gutters(for: side)
                let controls = ZoneDrawing.drawOrder(layout: layout, side: side, cache: cache)
                for imgW in [CGFloat(180), 420, 700] {
                    let imgH = imgW / info.aspectRatio
                    let view = ViewGeometry(originX: gutters.left * imgW, imgW: imgW, imgH: imgH)
                    for sizes in [[String: CGSize](), Dictionary(uniqueKeysWithValues: controls.map { ($0.id, CGSize(width: 22 + CGFloat($0.label.count) * 6, height: 15)) })] {
                        for live in [[String: CGPoint](), Dictionary(uniqueKeysWithValues: controls.prefix(2).map { ($0.id, CGPoint(x: 31, y: 47)) })] {
                            let fontSize = CGFloat(layout.font.pointSize(viewScale: Double(imgW / info.width)))
                            let now = CalloutGeometry(controls: controls, side: side, layout: layout, view: view, fontSize: fontSize, cache: cache,
                                                      pillSizes: sizes, liveAnchors: live)
                            let old = FrozenCalloutLayer(controls: controls, side: side, layout: layout, view: view, fontSize: fontSize,
                                                         zoneGeometry: cache, pillSizes: sizes, liveAnchors: live)
                            for includeLive in [false, true] {
                                let a = now.computePlacements(includeLive: includeLive), b = old.computePlacements(includeLive: includeLive)
                                XCTAssertEqual(Set(a.keys), Set(b.keys))
                                for c in controls {
                                    let pa = try XCTUnwrap(a[c.id]), pb = try XCTUnwrap(b[c.id])
                                    XCTAssertEqual(pa.anchor, pb.anchor, "\(c.id) anchor"); XCTAssertEqual(pa.kind, pb.kind, "\(c.id) kind")
                                    XCTAssertEqual(now.leaderPoints(c, pa), old.leaderPoints(c, .init(anchor: pb.anchor, kind: pb.kind)), "\(c.id) leader")
                                    XCTAssertEqual(now.leaderEnd(c, pa), old.leaderEnd(c, .init(anchor: pb.anchor, kind: pb.kind)), "\(c.id) end")
                                    XCTAssertEqual(now.corners(c, pa), old.corners(c, .init(anchor: pb.anchor, kind: pb.kind)), "\(c.id) corners")
                                    XCTAssertEqual(now.pillRect(c.id, pa), old.pillRect(c.id, .init(anchor: pb.anchor, kind: pb.kind)), "\(c.id) pill")
                                    compared += 1
                                }
                            }
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(compared, 2000)
    }

    // MARK: DevHighlightOutline is the Envision's code, moved

    /// The zone mark of `HotspotView.devOverlay` as it was at a593a74 (frozen).
    private struct FrozenOutline: View {
        let highlight: DevHighlight?
        let paused: Bool
        let shape: ZoneShape
        let width: CGFloat, height: CGFloat, diameter: CGFloat
        let centreOffset: CGSize
        var body: some View {
            let purple = DevPalette.purple
            switch highlight {
            case .wanted?:
                if paused {
                    shape.fill(purple.opacity(0.2))
                    shape.stroke(purple, lineWidth: 3)
                    Text("❚❚").font(.system(size: max(diameter * 0.35, 9), weight: .heavy)).foregroundStyle(purple).offset(centreOffset)
                } else {
                    DevPulse(shape: shape)
                }
            case .linked?: shape.stroke(purple.opacity(0.55), lineWidth: 2)
            case .passed?: shape.stroke(DevPalette.pass, lineWidth: 2.5)
            case .failed?: shape.stroke(DevPalette.fail, lineWidth: 2.5)
            case .inconclusive?: shape.stroke(DevPalette.inconclusive, lineWidth: 2.5)
            case .recorded?: shape.stroke(DevPalette.recorded, lineWidth: 2.5)
            case .skipped?:
                shape.stroke(DevPalette.skipped, lineWidth: 2)
                Path { p in
                    p.move(to: CGPoint(x: width * 0.15, y: height * 0.85))
                    p.addLine(to: CGPoint(x: width * 0.85, y: height * 0.15))
                }
                .stroke(DevPalette.skipped, lineWidth: 1.5)
                .frame(width: width, height: height)
            case .restOutline?: shape.stroke(purple.opacity(0.25), lineWidth: 1)
            case nil: EmptyView()
            }
        }
    }

    private func pixels<V: View>(_ view: V, width: CGFloat = 120, height: CGFloat = 90) throws -> Data {
        let host = NSHostingView(rootView: view.frame(width: width, height: height).background(Color.black))
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        for _ in 0..<2 { host.layoutSubtreeIfNeeded() }
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func testTheZoneMarkDrawsExactlyWhatTheEnvisionsHotspotDrewBefore() throws {
        let layout = try XCTUnwrap(ControlLayout.loadFromBundle())
        // A circle, a pill, a rectangle and a polygon, as zones of the Envision's own layout.
        let ids = ["left_stick", "g1", "lt", "paddle_outer_left", "a"]
        let states: [(DevHighlight?, Bool)] = [(.wanted, true), (.linked, false), (.passed, false), (.failed, false), (.inconclusive, false),
                                               (.recorded, false), (.skipped, false), (.restOutline, false), (nil, false)]
        for id in ids {
            let g = ZoneGeometry(control: try XCTUnwrap(layout.control(id: id)), in: layout)
            let scale: CGFloat = 1.4
            let w = g.box.width * scale, h = g.box.height * scale
            let offset = g.zone.shape == .polygon ? CGSize(width: (g.centre.x - g.box.midX) * scale, height: (g.centre.y - g.box.midY) * scale) : .zero
            for (highlight, paused) in states {
                let shape = ZoneShape(geometry: g)
                let old = ZStack { FrozenOutline(highlight: highlight, paused: paused, shape: shape, width: w, height: h, diameter: min(w, h), centreOffset: offset) }
                    .frame(width: w, height: h)
                let new = ZStack { DevHighlightOutline(highlight: highlight, paused: paused, shape: shape, width: w, height: h, diameter: min(w, h), centreOffset: offset) }
                    .frame(width: w, height: h)
                XCTAssertEqual(try pixels(old), try pixels(new), "\(id) \(String(describing: highlight)) paused \(paused)")
            }
        }
    }

    // MARK: Arithmetic of the drawing

    func testTheReserveAboveThePicturesCoversTheTouchpadLabelsAndAnEnvisionLayoutNeedsNoneBelow() throws {
        let omega = try omega()
        XCTAssertEqual(LayoutDrawingMath.reserve(omega).top, 0.095 + LayoutDrawingMath.labelMargin, accuracy: 1e-9)
        XCTAssertEqual(LayoutDrawingMath.reserve(omega).bottom, 0)
        XCTAssertEqual(LayoutDrawingMath.framedHeight(omega, .front), 480 * (1 + 0.125), accuracy: 1e-6)
        let none = try XCTUnwrap(ControlLayout.loadFromBundle())
        XCTAssertEqual(LayoutDrawingMath.reserve(none).bottom, 0)
    }

    func testTheGridScaleFitsTheAreaInBothDirectionsAndAFocusedViewIsCapped() throws {
        let layout = try omega()
        for size in [CGSize(width: 1000, height: 500), CGSize(width: 500, height: 1000), CGSize(width: 1300, height: 700)] {
            for columns in [layout.columns, [[ControlLayout.Side.front]], [[.sideLeft], [.sideRight]]] {
                let s = LayoutDrawingMath.gridScale(layout: layout, columns: columns, size: size)
                let widths = columns.map { $0.map { layout.framedWidth(for: $0) }.max()! }.reduce(0, +)
                let heights = columns.map { $0.reduce(0.0) { $0 + LayoutDrawingMath.framedHeight(layout, $1) } }.max()!
                let rows = columns.map(\.count).max()!
                XCTAssertLessThanOrEqual(widths * Double(s) + 16 * Double(columns.count - 1), size.width + 0.01)
                XCTAssertLessThanOrEqual(heights * Double(s) + Double(rows) * 18 + 16 * Double(rows - 1), size.height + 0.01)
                XCTAssertTrue(abs(widths * Double(s) + 16 * Double(columns.count - 1) - size.width) < 0.01
                              || abs(heights * Double(s) + Double(rows) * 18 + 16 * Double(rows - 1) - size.height) < 0.01, "one direction is full")
            }
        }
        let big = LayoutDrawingMath.focusScale(layout: layout, sides: [.front], index: 0, size: CGSize(width: 4000, height: 4000))
        XCTAssertEqual(Double(big) * layout.framedWidth(for: .front), 900, accuracy: 0.01, "capped at 900 points wide")
        let two = [LayoutDrawingMath.focusScale(layout: layout, sides: [.front, .back], index: 0, size: CGSize(width: 1016, height: 4000)),
                   LayoutDrawingMath.focusScale(layout: layout, sides: [.front, .back], index: 1, size: CGSize(width: 1016, height: 4000))]
        XCTAssertEqual(Double(two[0]) * layout.framedWidth(for: .front), 1000 * 0.62, accuracy: 0.01)
        XCTAssertEqual(Double(two[1]) * layout.framedWidth(for: .back), 1000 * 0.38, accuracy: 0.01)
    }

    // MARK: Which views a step shows

    func testAStepShowsTheViewOfItsControlTheWayTheEnvisionsDeveloperRunDoes() throws {
        let layout = try omega()
        func sides(_ ids: [String]) -> [ControlLayout.Side] {
            DevFocus.sides(overlay: DevOverlay(highlights: Dictionary(uniqueKeysWithValues: ids.map { ($0, DevHighlight.wanted) }), isRunning: true), layout: layout)
        }
        XCTAssertEqual(sides(["touchpad_left"]), [.front])
        XCTAssertEqual(sides(["paddle_outer_left"]), [.back])
        XCTAssertEqual(sides(["lb"]), [.sideLeft])
        XCTAssertEqual(sides(["rt"]), [.sideRight])
        XCTAssertEqual(sides(["a", "paddle_outer_left"]), [.front, .back], "hold ✕ and press a paddle: both views")
        XCTAssertEqual(sides([]), [], "a step with nothing to light shows every view")
        XCTAssertEqual(ViewTab.visibleColumns(tab: .sides, editing: false, devRunning: true, devFocus: [.back], guidedLearn: false,
                                              allColumns: layout.columns), [[.back]], "the focus wins over the tab while a run is on")
        XCTAssertEqual(ViewTab.visibleColumns(tab: .sides, editing: false, devRunning: true, devFocus: [], guidedLearn: false,
                                              allColumns: layout.columns), layout.columns, "no focus: all views")
        XCTAssertEqual(ViewTab.visibleColumns(tab: .sides, editing: false, devRunning: false, devFocus: [], guidedLearn: false,
                                              allColumns: layout.columns), [[.sideLeft], [.sideRight]])
        XCTAssertFalse(ViewTab.tabPickerEnabled(editing: false, devRunning: true, guidedLearn: false))
    }

    func testTheSeenLineIsOneBoundedLine() {
        XCTAssertEqual(DevSeenLine.text(["Nothing moved yet."]), "Nothing moved yet.")
        XCTAssertEqual(DevSeenLine.text(["Button 2: went on 1 time, off 1"]), "Button 2: went on 1 time, off 1")
        XCTAssertEqual(DevSeenLine.text(["3 earlier lines not shown", "a", "b"]), "b (+2 more)")
        XCTAssertEqual(DevSeenLine.text([]), "Nothing moved yet.")
    }

    // MARK: A listening run lights the step's controls

    private func resolved(_ t: DevTemplate) -> [DevResolvedStep] { DevResolvedStep.listening(template: t) }

    /// Through the real run core, row by row: while a step is on, the controls it names in `shows` are "wanted" and no others, and once
    /// it has ended its controls keep the colour of what the step recorded (green; amber when no press was seen).
    func testTheRunCoreLightsExactlyTheControlsOfTheCurrentStepAndKeepsFinishedOnesMarked() throws {
        for t in DevBuiltins.omegaTemplates() {
            let rig = ListenRig()
            rig.perReport = { rig, n in rig.current = ListenFixtures.moving(n) }
            rig.start(t)
            func highlights() -> [String: DevHighlight] {
                for a in rig.log.reversed() { if case .setHighlights(let h) = a { return h } }
                return [:]
            }
            var lastWanted: [Int: Set<String>] = [:]
            var guardCount = 0
            while rig.core.state != .finished, guardCount < 4000 {
                guardCount += 1
                if case .step(let i, _) = rig.core.state {
                    lastWanted[i] = Set(highlights().filter { $0.value == .wanted }.keys)
                }
                if case .step(let i, .controller) = rig.core.state {
                    // The one Omega row with ops (the key silence's check): the shell would answer them accepted.
                    let ops = t.steps[i].controller ?? []
                    rig.send(.controllerOpResult(step: i, results: ops.map { DevControllerOpRecord(op: $0.op, status: 0, note: "set") }, tNs: rig.now))
                } else if let ask = rig.core.currentAsk {
                    rig.send(.answer(ask.isConsent ? DevChoices.goOn : try XCTUnwrap(ask.choices.first)))
                } else {
                    rig.advance(1000, every: 20)
                }
            }
            for (i, step) in t.steps.enumerated() {
                XCTAssertEqual(lastWanted[i] ?? [], Set(step.shows ?? []), "\(t.id) step \(step.id)")
            }
            let final = highlights()
            XCTAssertFalse(final.values.contains(.wanted), "\(t.id): nothing is wanted after the run")
            let shown = Set(t.steps.flatMap { $0.shows ?? [] })
            XCTAssertEqual(Set(final.keys), shown, "\(t.id): every control a step showed keeps a mark")
            XCTAssertTrue(final.values.allSatisfy { $0 == .recorded || $0 == .inconclusive || $0 == .skipped }, "\(t.id): \(final)")
        }
    }

    // MARK: The drawing, drawn

    private func snapshot(_ rep: Data, _ name: String) {
        guard let keep = ProcessInfo.processInfo.environment["GDHUB_SNAPSHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: keep, withIntermediateDirectories: true)
        try? rep.write(to: URL(fileURLWithPath: keep).appendingPathComponent("\(name).png"))
    }

    private func drawing(tab: ViewTab, wanted: [String] = [], recorded: [String] = [], width: CGFloat = 1100, height: CGFloat = 640) throws -> Data {
        let layout = try omega()
        var h: [String: DevHighlight] = [:]
        for id in recorded { h[id] = .recorded }
        for id in wanted { h[id] = .wanted }
        let overlay = wanted.isEmpty && recorded.isEmpty ? nil : DevOverlay(highlights: h, isPaused: true, isRunning: !wanted.isEmpty)
        return try pixels(LayoutDrawingView(layout: layout, zoneGeometry: ZoneGeometry.cache(for: layout), overlay: overlay, tab: tab)
            .defaultAppStorage(UserDefaults(suiteName: "gdhub-omega-drawing-\(UUID().uuidString)")!), width: width, height: height)
    }

    func testTheDrawingDrawsEveryTabAndTheStepsControlChangesThePicture() throws {
        var seen = Set<Data>()
        for tab in ViewTab.allCases {
            let png = try drawing(tab: tab)
            snapshot(png, "omega-\(tab.rawValue)")
            XCTAssertTrue(seen.insert(png).inserted, "tab \(tab) draws its own views")
        }
        let idle = try drawing(tab: .all)
        let wantedPad = try drawing(tab: .all, wanted: ["touchpad_left"])
        let wantedOther = try drawing(tab: .all, wanted: ["touchpad_right"])
        snapshot(wantedPad, "omega-wanted-touchpad-left")
        snapshot(try drawing(tab: .all, wanted: ["paddle_outer_left"], recorded: ["a", "view"]), "omega-wanted-paddle")
        snapshot(try drawing(tab: .all, wanted: ["a", "sax_left"]), "omega-wanted-two-views")
        XCTAssertNotEqual(idle, wantedPad)
        XCTAssertNotEqual(wantedPad, wantedOther, "left and right halves are lit differently")
        // A step that wants a paddle shows the back view (focus), so that is not the all-views picture either.
        XCTAssertNotEqual(try drawing(tab: .all, wanted: ["paddle_outer_left"]), idle)
    }
}
