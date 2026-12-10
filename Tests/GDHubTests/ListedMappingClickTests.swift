import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// O7p: in the Omega's Mapping view every label and every drawn button takes a mouse click (the owner, 2026-12-10: "I can't interact with Outer paddles on
/// GDHub mapping", "Nothing happens"; an accessibility press on the same label opened its menu, a mouse click did not).
///
/// Two kinds of test. The mouse tests host the page in a window and send real mouse events (`window.sendEvent`) at the places the accessibility tree
/// gives for each label and zone; Re-learn is the witness of a click that arrived (a click on a paddle starts its learn, on another control says it has
/// nothing to learn), where Mapping's own click opens a menu that blocks. SwiftUI's gestures only hear events in an active application, which a test
/// process is not (`NSApp.isActive` stays false, no window becomes key), so these tests first send the same events to a plain tap and run only where
/// that arrives; elsewhere they are skipped, and the structural tests below say what they can.
@MainActor
final class ListedMappingClickTests: XCTestCase {
    private var dir: URL!
    private var suite: UserDefaults!
    private var windows: [NSWindow] = []
    private var model: ListedMappingModel?
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let layout = ControlLayout.loadBundled(forDevice: "omega")!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-mapclick-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        suite = UserDefaults(suiteName: "gdhub-mapclick-\(UUID().uuidString)")!
    }

    override func tearDown() {
        for w in windows { w.contentView = nil }
        windows = []
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: Fixtures

    /// The owner's page: the Omega with its paddles and side buttons learned (each sends a key of its own; without that they have no menu) and a
    /// "Dune"-shaped mapping: the outer paddles are Button Shifters 1 and 2, with picks in the layers.
    private func page() -> ListedDevice {
        let f = DeviceFiles.device("omega").inFolder(dir)
        let groups = omega.learnableGroups
        let learned = LearnedKeysStore(files: f, groups: groups)
        var keys = LearnedKeys()
        for (i, g) in groups.enumerated() { keys = keys.assigning(0x68 + i, to: g, in: groups) }
        learned.save(keys)
        let stores = ListedMappingStores(files: f, mapping: MappingStore(files: f),
                                         profiles: ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")), state: .forDevice(f),
                                         learned: learned)
        let wl = WindowLayout(store: WindowLayoutStore(root: dir))
        let d = ListedDevice(description: omega, layout: layout, mappingStores: stores, layoutStore: LayoutStore(files: f), windowLayout: wl)
        d.inputMirror = FakeInputMirror()
        d.setEngineLink(up: true)
        let m = d.mapping!
        m.setOutput(.shifter(1), for: "paddle_outer_left")
        m.setOutput(.shifter(2), for: "paddle_outer_right")
        m.setOutput(.shifter(3), for: "g5")
        m.beginRemapping()
        m.setViewLayer(1); m.setOutput(.pad(.b), for: "y"); m.setOutput(.pad(.a), for: "x")
        m.setViewLayer(2); m.setOutput(.pad(.x), for: "a"); m.setOutput(.pad(.y), for: "b")
        m.setViewLayer(0)
        m.endRemapping()
        model = m
        return d
    }

    private func place(_ device: ListedDevice, size: CGSize = CGSize(width: 1300, height: 900)) -> (NSHostingView<AnyView>, NSWindow) {
        HostedAccessibility.enable()
        let hosting = NSHostingView(rootView: AnyView(ListedDeviceScreen(device: device).defaultAppStorage(suite).frame(width: size.width, height: size.height)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        windows.append(window)
        window.orderFrontRegardless()
        settle(hosting)
        return (hosting, window)
    }

    private func settle(_ host: NSView) {
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    }

    /// Every view under `root` whose class name contains `fragment`.
    private func views(in root: NSView, named fragment: String) -> [NSView] {
        var out: [NSView] = []
        func walk(_ v: NSView) {
            if String(describing: type(of: v)).contains(fragment) { out.append(v) }
            v.subviews.forEach(walk)
        }
        walk(root)
        return out
    }

    // MARK: Nothing lies over the drawing but what is being edited

    /// The page's views carry a drag destination (an `NSView` over the whole view, among the hosting view's own subviews) only while Edit layout shows
    /// Zones, the one time a chip of the list can be dropped on a view (`canAcceptZoneDrop`). Before O7p every view of the page had one in the live view
    /// and in Mapping as well, with a `contentShape(Rectangle())` on the ZStack that holds the buttons and the labels.
    func testNoDragDestinationLiesOverTheViewsInTheLiveViewOrInMappingButOnlyWhileZonesAreEdited() throws {
        let d = page()
        let (host, _) = place(d)
        XCTAssertEqual(views(in: host, named: "_PlatformDraggingDestinationView").count, 0, "the live view")
        let m = try XCTUnwrap(model)
        m.setMirror(up: true)
        XCTAssertTrue(m.beginRemapping())
        settle(host)
        XCTAssertEqual(views(in: host, named: "_PlatformDraggingDestinationView").count, 0, "Mapping")
        m.endRemapping()
        suite.set(true, forKey: DeveloperSetting.key)
        settle(host)
        XCTAssertEqual(views(in: host, named: "_PlatformDraggingDestinationView").count, 0, "Developer ticked, input monitor on the page")
        suite.set(false, forKey: DeveloperSetting.key)

        // Edit layout → Labels: nothing is dropped on a view either.
        d.beginEditingLayout()
        XCTAssertTrue(d.isEditingLayout)
        settle(host)
        XCTAssertEqual(views(in: host, named: "_PlatformDraggingDestinationView").count, 0, "Edit layout, Labels")
        // Edit layout → Zones: every drawn view takes a chip (the four views of the Omega), as before.
        let edit = try XCTUnwrap(d.layoutEdit)
        edit.editor.editTarget = .zones
        XCTAssertTrue(edit.isEditingZones)
        settle(host)
        XCTAssertEqual(views(in: host, named: "_PlatformDraggingDestinationView").count, layout.presentSides.count, "Edit layout, Zones: one on each view")
        // And back: gone again.
        edit.editor.editTarget = .labels
        settle(host)
        XCTAssertEqual(views(in: host, named: "_PlatformDraggingDestinationView").count, 0)
    }

    // MARK: Every label and button lies inside its own view

    /// A label or a drawn button that lies outside its own view's frame lies over (or under) the next view, whose layers take the click instead. For the
    /// Omega's drawing, in every arrangement of the views and at every window size, each label's pill and each button's frame is inside its view.
    func testEveryLabelAndDrawnButtonLiesInsideItsOwnViewForEveryArrangementAndSize() {
        let arrangements: [[[ControlLayout.Side]]] = [
            [[.sideLeft], [.front, .back], [.sideRight]],
            [[.front, .back], [.sideLeft, .sideRight]],
            [[.front], [.back], [.sideLeft], [.sideRight]],
            [[.sideLeft, .front], [.back, .sideRight]],
            [[.front, .back, .sideLeft, .sideRight]],
        ]
        let sizes = [CGSize(width: 1236, height: 520), CGSize(width: 1100, height: 400), CGSize(width: 900, height: 700), CGSize(width: 1600, height: 800)]
        let zoneGeometry = Dictionary(uniqueKeysWithValues: layout.controls.map { ($0.id, layout.geometry(of: $0)) })
        for columns in arrangements {
            for size in sizes {
                let scale = LayoutDrawingMath.gridScale(layout: layout, columns: columns, size: size)
                for side in columns.flatMap({ $0 }) {
                    let info = layout.images.info(for: side)
                    let gutters = layout.gutters(for: side)
                    let frameW = layout.framedWidth(for: side) * scale
                    let frameH = CGFloat(LayoutDrawingMath.framedHeight(layout, side)) * scale
                    let imgW = frameW / (1 + gutters.left + gutters.right)
                    let imgH = imgW / info.aspectRatio
                    let reserve = LayoutDrawingMath.reserve(layout)
                    let view = ViewGeometry(originX: gutters.left * imgW, originY: reserve.top * imgH, imgW: imgW, imgH: imgH)
                    let controls = ZoneDrawing.drawOrder(layout: layout, side: side, cache: zoneGeometry)
                    let geometry = CalloutGeometry(controls: controls, side: side, layout: layout, view: view, fontSize: 11, cache: zoneGeometry, pillSizes: [:])
                    let bounds = CGRect(x: -1, y: -1, width: frameW + 2, height: frameH + 2)
                    // A label's anchor is the pill's edge (or its middle) the label grows from; the pill is as wide as its text (22 to about 100 points).
                    for (id, placed) in geometry.placements {
                        XCTAssertTrue(bounds.contains(placed.anchor), "\(id) anchor \(placed.anchor) outside \(side) \(frameW)x\(frameH) at \(size) \(columns)")
                    }
                    for c in controls {
                        let frame = ZoneDrawing.hotspotFrame(ZoneDrawing.geometry(of: c, layout: layout, cache: zoneGeometry), in: view)
                        XCTAssertTrue(bounds.contains(frame), "\(c.id) button \(frame) outside \(side) \(frameW)x\(frameH) at \(size) \(columns)")
                    }
                }
            }
        }
    }

    // MARK: Real mouse events

    /// Sends a left click at `p` (window coordinates).
    private func click(at p: CGPoint, window: NSWindow) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
            window.sendEvent(e)
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    /// Does a mouse click sent with `window.sendEvent` reach a plain SwiftUI tap in this process? In an application that is not active it does not.
    private func eventsReachSwiftUI() -> Bool {
        final class Box { var taps = 0 }
        let box = Box()
        let hosting = NSHostingView(rootView: Color.blue.frame(width: 200, height: 100).contentShape(Rectangle()).onTapGesture { box.taps += 1 })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        window.orderFrontRegardless()
        windows.append(window)
        settle(hosting)
        click(at: hosting.convert(NSPoint(x: 100, y: 50), to: nil), window: window)
        return box.taps == 1
    }

    /// Every accessibility node under the host with its identifier, label and frame (screen coordinates, y up), in tree order.
    private func nodes(in host: NSView) -> [(id: String, label: String, frame: CGRect)] {
        var out: [(id: String, label: String, frame: CGRect)] = []
        var seen = Set<ObjectIdentifier>()
        func ask(_ o: NSObject, _ name: String) -> Any? {
            let sel = NSSelectorFromString(name)
            guard o.responds(to: sel) else { return nil }
            return o.perform(sel)?.takeUnretainedValue()
        }
        func walk(_ any: Any) {
            guard let obj = any as? NSObject, seen.insert(ObjectIdentifier(obj)).inserted else { return }
            let frame = (obj.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue ?? .zero
            let id = (ask(obj, "accessibilityIdentifier") as? String) ?? "", label = (ask(obj, "accessibilityLabel") as? String) ?? ""
            if !id.isEmpty || !label.isEmpty { out.append((id: id, label: label, frame: frame)) }
            for child in (ask(obj, "accessibilityChildren") as? [Any]) ?? [] { walk(child) }
            if let view = obj as? NSView { for sub in view.subviews { walk(sub) } }
        }
        walk(host)
        return out
    }

    /// The centre of a control's label (`"label"`) or drawn button (`"hotspot"`), in the window's coordinates (y up). Both carry the control's words as
    /// their accessibility label, so they are told apart by size (the label is the smaller; the Omega's paddles are taller than their pills are wide).
    private func centre(_ kind: String, _ id: String, host: NSView, window: NSWindow) throws -> CGPoint {
        let m = try XCTUnwrap(model)
        let words = m.label(for: try XCTUnwrap(layout.control(id: id))).fullText
        let both = nodes(in: host).filter { $0.label == words && $0.frame.width > 0 }
        XCTAssertEqual(both.count, 2, "a label and a drawn button for \(id) (\(words))")
        let sorted = both.sorted { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        let node = try XCTUnwrap(kind == "label" ? sorted.first : sorted.last)
        return window.convertFromScreen(NSRect(x: node.frame.midX, y: node.frame.midY, width: 0, height: 0)).origin
    }

    /// Clicks `point` with Re-learn on and says whether the model heard it (a learn began or a hint appeared), then puts the model back.
    private func heard(_ m: ListedMappingModel, _ point: CGPoint, window: NSWindow) -> Bool {
        m.endLearnTools()
        m.endRemapping()
        m.setMirror(up: true)
        XCTAssertTrue(m.beginRelearn())
        click(at: point, window: window)
        let got = m.learning != nil || m.learnHint != nil
        m.endLearnTools()
        return got
    }

    func testAMouseClickOnEveryLabelAndEveryDrawnButtonOfTheOmegaReachesItsHandler() throws {
        try XCTSkipUnless(eventsReachSwiftUI(), "mouse events do not reach SwiftUI gestures in this process (the application is not active)")
        for size in [CGSize(width: 1300, height: 900), CGSize(width: 1236, height: 800), CGSize(width: 1100, height: 700)] {
            let d = page()
            let (host, window) = place(d, size: size)
            let m = try XCTUnwrap(model)
            m.setMirror(up: true)
            XCTAssertTrue(m.beginRelearn())
            settle(host)
            var failed: [String] = []
            for id in ["paddle_outer_left", "paddle_outer_right", "paddle_inner_left", "paddle_inner_right", "sax_left", "sax_right"] {
                for kind in ["label", "hotspot"] {
                    let p = try centre(kind, id, host: host, window: window)
                    if !heard(m, p, window: window) { failed.append("\(kind) \(id) at \(p)") }
                    XCTAssertTrue(m.beginRelearn())
                    settle(host)
                }
            }
            XCTAssertEqual(failed, [], "a mouse click on these did nothing at \(size)")
            window.contentView = nil
        }
    }

    func testAMouseClickOnTheLabelsOfTheOtherViewsReachesItsHandlerToo() throws {
        try XCTSkipUnless(eventsReachSwiftUI(), "mouse events do not reach SwiftUI gestures in this process (the application is not active)")
        let d = page()
        let (host, window) = place(d)
        let m = try XCTUnwrap(model)
        m.setMirror(up: true)
        XCTAssertTrue(m.beginRelearn())
        settle(host)
        var failed: [String] = []
        for id in ["lb", "g1", "a", "g5"] {
            let p = try centre("label", id, host: host, window: window)
            if !heard(m, p, window: window) { failed.append("label \(id) at \(p)") }
            XCTAssertTrue(m.beginRelearn())
            settle(host)
        }
        XCTAssertEqual(failed, [], "a mouse click on these did nothing")
    }
}
