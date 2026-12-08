import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// The Omega's page, hosted for real (a window, SwiftUI's own updates), lights a pressed control from the engine's mirror with no Developer mode and
/// no change of tab (the 16:18 lesson: what the drawing reads must come from a view that observes its source), in Live view and in Mapping, and
/// puts it out on release. Pictures of the page are compared: a page that was lit while it was on screen must look like one opened with the same
/// control held, and like the idle page once released. Stores are throw-away folders; nothing touches the real data folder.
@MainActor
final class ListedPressLightsRedrawTests: XCTestCase {
    private var dirs: [URL] = []
    private var suite: UserDefaults!
    private var windows: [NSWindow] = []
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let layout = ControlLayout.loadBundled(forDevice: "omega")!

    override func setUp() {
        suite = UserDefaults(suiteName: "gdhub-pressredraw-\(UUID().uuidString)")!        // Developer mode is off in it
    }

    override func tearDown() {
        for w in windows { w.contentView = nil }
        windows = []
        for d in dirs { try? FileManager.default.removeItem(at: d) }
        dirs = []
    }

    /// A page with a folder of its own and a mirror that says yes.
    private func device(linkUp: Bool = true) -> (ListedDevice, FakeInputMirror) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-pressredraw-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        let files = DeviceFiles.device("omega").inFolder(dir)
        let stores = ListedMappingStores(files: files, mapping: MappingStore(files: files),
                                         profiles: ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")), state: .forDevice(files))
        let d = ListedDevice(description: omega, layout: layout, mappingStores: stores)
        let m = FakeInputMirror()
        d.inputMirror = m
        d.setEngineLink(up: linkUp)
        return (d, m)
    }

    private func place(_ device: ListedDevice) -> NSHostingView<AnyView> {
        let hosting = NSHostingView(rootView: AnyView(ListedDeviceScreen(device: device).defaultAppStorage(suite).frame(width: 1100, height: 760)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 1100, height: 760)
        windows.append(window)
        settle(hosting)
        return hosting
    }

    private func settle(_ host: NSView) {
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    }

    private func picture(_ host: NSView) throws -> Data {
        settle(host)
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func down(_ ids: String..., on: Bool = true) -> [EngineInputEntry] { ids.map { .edge($0, down: on, tNs: 1) } }

    /// A page opened with the mirror up and `entries` already held, in the given mode.
    private func fresh(mapping: Bool, _ entries: [EngineInputEntry]) throws -> Data {
        let (d, _) = device()
        let host = place(d)
        settle(host)
        if mapping { d.mapping?.beginRemapping() }
        d.receive(inputChanges: entries)
        return try picture(host)
    }

    // MARK: Live view

    func testAPressLightsTheZoneInLiveViewWithNoDeveloperModeAndNoChangeOfTab() throws {
        let (d, m) = device()
        let host = place(d)
        XCTAssertEqual(m.calls, ["subscribe omega"], "showing the page asked the engine for the input")
        XCTAssertTrue(d.pressLights.isUp)
        let idle = try picture(host)
        d.receive(inputChanges: down("a"))
        let lit = try picture(host)
        XCTAssertNotEqual(idle, lit, "the A zone is lit and its label turns orange")
        XCTAssertEqual(lit, try fresh(mapping: false, down("a")), "as a page opened with A held")
        d.receive(inputChanges: down("a", on: false))
        XCTAssertEqual(try picture(host), idle, "released: nothing is lit")
    }

    func testDifferentControlsLightDifferentZones() throws {
        let (d, _) = device()
        let host = place(d)
        d.receive(inputChanges: down("a"))
        let a = try picture(host)
        d.receive(inputChanges: down("a", on: false) + down("g1"))
        let g1 = try picture(host)
        XCTAssertNotEqual(a, g1, "G1 from a key-list edge lights G1's zone, not A's")
        XCTAssertEqual(g1, try fresh(mapping: false, down("g1")))
        d.receive(inputChanges: down("g1", on: false) + [.trigger("lt", down: true, value: 900, tNs: 2), .stick("left_stick", x: 20000, y: 0, tNs: 2)])
        let analog = try picture(host)
        XCTAssertNotEqual(analog, g1, "the trigger's fill and the stick's dot")
        XCTAssertEqual(analog, try fresh(mapping: false, [.trigger("lt", down: true, value: 900, tNs: 2), .stick("left_stick", x: 20000, y: 0, tNs: 2)]))
    }

    func testNothingLightsWithoutTheMirror() throws {
        let (d, _) = device(linkUp: false)
        let host = place(d)
        let idle = try picture(host)
        XCTAssertFalse(d.pressLights.isUp)
        d.receive(inputChanges: down("a"))
        XCTAssertEqual(try picture(host), idle, "the link is not up: the page asked nothing and shows nothing")
    }

    // MARK: Mapping mode

    func testAPressLightsTheZoneInMappingModeToo() throws {
        let (d, _) = device()
        let host = place(d)
        XCTAssertTrue(d.mapping?.beginRemapping() ?? false)
        let idle = try picture(host)
        d.receive(inputChanges: down("a"))
        let lit = try picture(host)
        XCTAssertNotEqual(idle, lit)
        XCTAssertEqual(lit, try fresh(mapping: true, down("a")), "as a page opened in Mapping with A held")
        d.receive(inputChanges: down("a", on: false))
        XCTAssertEqual(try picture(host), idle)
    }

    func testARemapShowsTheLinkedControlToo() throws {
        let (d, _) = device()
        let host = place(d)
        let plainPress = { () throws -> Data in
            d.receive(inputChanges: self.down("g1")); defer { d.receive(inputChanges: self.down("g1", on: false)) }
            return try self.picture(host)
        }
        let before = try plainPress()
        d.mapping?.setOutput(.pad(.y), for: "g1")
        let after = try plainPress()
        XCTAssertNotEqual(before, after, "with G1 set to Y, pressing G1 also lights Y (linked)")
    }

    // MARK: The page being shown

    func testTheSubscriptionFollowsThePageBeingShown() throws {
        let (d, m) = device()
        XCTAssertEqual(m.calls, [])
        let host = place(d)
        XCTAssertEqual(m.calls, ["subscribe omega"])
        let window = try XCTUnwrap(host.window)
        window.contentView = NSView()                                  // the page goes away
        settle(host)
        XCTAssertEqual(m.calls, ["subscribe omega", "unsubscribe omega"], "nothing is asked of the engine for a page that is not shown")
        XCTAssertTrue(d.pressLights.live.isNeutral)
    }

    // MARK: The Envision's lighting is the same drawing

    func testTheSharedLightMarkDrawsWhatTheEnvisionsHotspotDrewBefore() throws {
        // The Envision's `HotspotView` drew these four things itself; they were moved into `ZoneLightMark` unchanged. This is the old code, written out
        // here as the reference, against the shared view on the same zones.
        let envisionLayout = try XCTUnwrap(ControlLayout.load())
        let controls = envisionLayout.controls
        let geometry = ZoneGeometry.cache(for: envisionLayout)
        func reference(_ c: ControlLayout.Control, _ zone: ZoneGeometry, level: RemapLighting.Level?, trigger: Double?, stick: CGPoint?, scale: CGFloat) -> some View {
            let width = zone.box.width * scale, height = zone.box.height * scale
            let diameter = min(width, height)
            let shape = ZoneShape(geometry: zone)
            let centreOffset = zone.zone.shape == .polygon
                ? CGSize(width: (zone.centre.x - zone.box.midX) * scale, height: (zone.centre.y - zone.box.midY) * scale) : .zero
            return ZStack {
                if level == .linked {
                    shape.fill(Color.orange.opacity(0.2))
                    shape.stroke(Color.orange.opacity(0.55), lineWidth: 1)
                }
                if c.kind == .trigger, let t = trigger {
                    if t > 0.02 {
                        ZStack(alignment: .bottom) {
                            Color.clear
                            Rectangle().fill(Color.orange.opacity(0.7)).frame(height: height * t)
                        }
                        .clipShape(shape)
                        shape.stroke(Color.orange.opacity(0.8), lineWidth: 1)
                    }
                } else if level == .pressed {
                    shape.fill(Color.orange.opacity(c.kind == .stick ? 0.3 : 0.6))
                    shape.stroke(Color.orange, lineWidth: 1.5)
                }
                if c.kind == .stick, let p = stick {
                    let travel = diameter / 2 * 0.65
                    Circle()
                        .fill(Color.orange)
                        .overlay(Circle().stroke(Color.black.opacity(0.5), lineWidth: 0.5))
                        .frame(width: diameter * 0.22, height: diameter * 0.22)
                        .offset(x: p.x * travel + centreOffset.width, y: p.y * travel + centreOffset.height)
                }
            }
            .frame(width: width, height: height)
        }
        func shared(_ c: ControlLayout.Control, _ zone: ZoneGeometry, level: RemapLighting.Level?, trigger: Double?, stick: CGPoint?, scale: CGFloat) -> some View {
            let width = zone.box.width * scale, height = zone.box.height * scale
            let centreOffset = zone.zone.shape == .polygon
                ? CGSize(width: (zone.centre.x - zone.box.midX) * scale, height: (zone.centre.y - zone.box.midY) * scale) : .zero
            return ZStack {
                ZoneLightMark(shape: ZoneShape(geometry: zone), kind: c.kind, level: level, trigger: trigger, stick: stick, height: height,
                              diameter: min(width, height), centreOffset: centreOffset)
            }
            .frame(width: width, height: height)
        }
        func render<V: View>(_ v: V) throws -> Data {
            let host = NSHostingView(rootView: v.frame(width: 160, height: 160).background(Color.black))
            host.frame = NSRect(x: 0, y: 0, width: 160, height: 160)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: true)
            window.contentView = host
            windows.append(window)
            settle(host)
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        }
        let button = try XCTUnwrap(controls.first { $0.kind == .button && $0.isPlaced })
        let stick = try XCTUnwrap(controls.first { $0.kind == .stick && $0.isPlaced })
        let trigger = try XCTUnwrap(controls.first { $0.kind == .trigger && $0.isPlaced })
        let cases: [(ControlLayout.Control, RemapLighting.Level?, Double?, CGPoint?)] = [
            (button, .pressed, nil, nil), (button, .linked, nil, nil), (button, nil, nil, nil),
            (stick, .pressed, nil, CGPoint(x: 0.6, y: -0.3)), (stick, nil, nil, CGPoint(x: 0, y: 0)),
            (trigger, .pressed, 0.7, nil), (trigger, nil, 0.0, nil),
        ]
        // (The pictures are not blank: lit differs from unlit, linked from pressed, a trigger's fill from none.)
        let zoneOfButton = ZoneDrawing.geometry(of: button, layout: envisionLayout, cache: geometry)
        let unlit = try render(shared(button, zoneOfButton, level: nil, trigger: nil, stick: nil, scale: 1))
        let pressed = try render(shared(button, zoneOfButton, level: .pressed, trigger: nil, stick: nil, scale: 1))
        let linked = try render(shared(button, zoneOfButton, level: .linked, trigger: nil, stick: nil, scale: 1))
        XCTAssertNotEqual(unlit, pressed); XCTAssertNotEqual(pressed, linked); XCTAssertNotEqual(unlit, linked)
        for (c, level, t, p) in cases {
            let zone = ZoneDrawing.geometry(of: c, layout: envisionLayout, cache: geometry)
            let scale: CGFloat = 80 / max(zone.box.width, zone.box.height, 1)
            let a = try render(reference(c, zone, level: level, trigger: t, stick: p, scale: scale))
            let b = try render(shared(c, zone, level: level, trigger: t, stick: p, scale: scale))
            XCTAssertEqual(a, b, "\(c.id) \(String(describing: level)) \(String(describing: t)) \(String(describing: p))")
        }
    }
}
