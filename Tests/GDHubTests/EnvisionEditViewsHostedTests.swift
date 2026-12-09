import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// O7i-3 S2: the Envision's page (`ControllerView`) hosted for real in Edit layout, Labels and Zones, after the editing views were retyped
/// from the device to `EditableLayout` and split into `UI/LayoutEditing/`. It had never been hosted in a test. The device, its mapping
/// and its layout files live in a throw-away folder; nothing touches the real data folder, and the window's defaults are a suite of their own.
@MainActor
final class EnvisionEditViewsHostedTests: XCTestCase {
    private var dir: URL!
    private var suite: UserDefaults!
    private var suiteName: String!
    private var window: NSWindow?
    private var fm: FileManager { .default }

    override func setUp() {
        dir = fm.temporaryDirectory.appendingPathComponent("gdhub-envision-edit-hosted-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        suiteName = "gdhub-envision-edit-hosted-\(UUID().uuidString)"
        suite = UserDefaults(suiteName: suiteName)!
        suite.set(true, forKey: DeveloperSetting.key)          // the label check line (ZoneOverlapLine) shows in it
        suite.set(ViewTab.all.rawValue, forKey: "controllerViewTab")
    }

    override func tearDown() {
        window?.contentView = nil
        window = nil
        suite.removePersistentDomain(forName: suiteName)
        try? fm.removeItem(at: dir)
    }

    // MARK: Helpers

    private func makeDevice() throws -> EnvisionProDevice {
        let layoutStore = LayoutStore(files: DeviceFiles.envision.inFolder(dir), lights: .bundled)
        let layout = try XCTUnwrap(ControlLayout.loadFromBundle())
        return EnvisionProDevice(layout: layout, store: MappingStore(url: dir.appendingPathComponent("mapping.json")), layoutStore: layoutStore)
    }

    private func host(_ device: EnvisionProDevice) -> NSHostingView<AnyView> {
        let model = ControllerStatusModel(lights: .bundled, remote: nil)
        let audio = HostAudioState(observer: FakeVolumeObserver())
        let size = NSSize(width: 1500, height: 950)
        let hosting = NSHostingView(rootView: AnyView(ControllerView(device: device, control: model, hostAudio: audio)
            .defaultAppStorage(suite).frame(width: size.width, height: size.height)))
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        w.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        window = w
        // SwiftUI builds its accessibility tree only for a client that asks for it: say so, as an assistive app would.
        NSApplication.shared.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXManualAccessibility"))
        NSApplication.shared.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        w.orderFrontRegardless()
        settle(hosting)
        return hosting
    }

    private func settle(_ host: NSView) {
        for _ in 0..<5 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.06)) }
    }

    /// Every accessibility identifier and label SwiftUI exposes under the hosting view (the hosting view inside the zoom view's scroll view
    /// included).
    /// SwiftUI's accessibility nodes answer the accessibility selectors without declaring the protocol, so they are asked by selector.
    private func identifiers(in host: NSView) -> Set<String> {
        var out = Set<String>()
        var seen = Set<ObjectIdentifier>()
        func ask(_ o: NSObject, _ name: String) -> Any? {
            let sel = NSSelectorFromString(name)
            guard o.responds(to: sel) else { return nil }
            return o.perform(sel)?.takeUnretainedValue()
        }
        func walk(_ any: Any) {
            guard let obj = any as? NSObject, seen.insert(ObjectIdentifier(obj)).inserted else { return }
            for name in ["accessibilityIdentifier", "accessibilityLabel"] {
                if let id = ask(obj, name) as? String, !id.isEmpty { out.insert(id) }
            }
            for child in (ask(obj, "accessibilityChildren") as? [Any]) ?? [] { walk(child) }
            if let view = obj as? NSView { for sub in view.subviews { walk(sub) } }
        }
        walk(host)
        return out
    }

    /// A control whose label floats free on the front view (no column, no position of its own yet): centre-anchored, so a drag stores its centre.
    private func frontLabel(_ layout: ControlLayout) throws -> ControlLayout.Control {
        try XCTUnwrap(layout.controls.first { $0.view == .front && $0.labelSide == nil && $0.labelX == nil && $0.labelY == nil })
    }

    // MARK: Labels

    func testEditLayoutLabelsLaysOutSettlesAndShowsTheEditBar() throws {
        let d = try makeDevice()
        d.beginEditingLayout()
        XCTAssertTrue(d.editor.isEditing)
        XCTAssertEqual(d.editor.editTarget, .labels)
        let h = host(d)
        let ids = identifiers(in: h)
        for id in ["zones.switch", "gutters.left.front", "gutters.right.front", "gutters.left.back", "gutters.right.sideLeft", "viewTabs",
                   "Done (lock layout)", "Cancel", "Reset layout", "Orthogonal", "Views", "Fixed size", "Make even"] {
            XCTAssertTrue(ids.contains(id), "\(id) is on the page in Edit layout → Labels; found \(ids.sorted())")
        }
        XCTAssertTrue(ids.contains { $0.hasPrefix("remap.label.") }, "the labels are drawn")
        XCTAssertFalse(ids.contains("zones.addLineV"), "the Zones rows are not there while Labels shows")
        // It settled: another pass of layout changes nothing the test can see, and the model is still the same editing session.
        settle(h)
        XCTAssertEqual(identifiers(in: h), ids)
        XCTAssertTrue(d.editor.isEditing)
        d.cancelEditingLayout()
    }

    func testAnEditThroughTheEditingModelReachesTheHostedPage() throws {
        let d = try makeDevice()
        d.beginEditingLayout()
        let h = host(d)
        let before = try XCTUnwrap(d.layout)
        let c = try frontLabel(before)

        // What the Done / Font / Gutters controls and a label drag call: the edit model, never the device.
        d.layoutEdit.setGutters(for: .front, left: 0.31)
        settle(h)
        XCTAssertEqual(d.layout?.gutters(for: .front).left ?? 0, 0.31, accuracy: 1e-9)
        XCTAssertTrue(identifiers(in: h).contains("gutters.left.front"), "the page redrew with the change")

        // A label drag, as the gesture does it: the editor holds live anchors while the pointer moves, the release writes the layout.
        let layout = try XCTUnwrap(d.layout)
        let info = layout.images.info(for: .front)
        let imgW = 600.0, imgH = imgW / Double(info.aspectRatio)
        let view = ViewGeometry(originX: CGFloat(layout.gutters(for: .front).left * imgW), imgW: CGFloat(imgW), imgH: CGFloat(imgH))
        let controls = layout.controls.filter { $0.view == .front }
        let editing = CalloutEditing(edit: d.layoutEdit, controls: controls, side: .front, layout: layout, view: view, fontSize: 10)
        let placed = editing.geo.placements
        let pl = try XCTUnwrap(placed[c.id])
        d.layoutEdit.editor.selection = []
        editing.dragLabels(c, pl, placed, translation: CGSize(width: 60, height: 0))
        XCTAssertEqual(d.editor.liveAnchors[c.id]?.x ?? 0, pl.anchor.x + 60, accuracy: 1e-6, "while the pointer moves only the live anchor moves")
        XCTAssertNil(d.layout?.control(id: c.id)?.labelX, "nothing is written until the release")
        editing.commitDrag(placed)
        XCTAssertTrue(d.editor.liveAnchors.isEmpty)
        XCTAssertTrue(d.editor.dragOrigin.isEmpty)
        let moved = view.toFraction(CGPoint(x: pl.anchor.x + 60, y: pl.anchor.y))
        let x1 = try XCTUnwrap(d.layout?.control(id: c.id)?.labelX)
        let y1 = try XCTUnwrap(d.layout?.control(id: c.id)?.labelY)
        XCTAssertEqual(x1, moved.0, accuracy: 7 / imgW, "the label moved right by the drag (within the snap range of other labels)")
        XCTAssertEqual(y1, moved.1, accuracy: 7 / imgH)
        XCTAssertTrue(d.canUndoEdit, "the drag is an undo step")
        settle(h)
        d.undoEdit()
        XCTAssertNil(d.layout?.control(id: c.id)?.labelX, "undo puts the label back")
        d.cancelEditingLayout()
    }

    // MARK: Zones

    func testEditLayoutZonesLaysOutSettlesAndShowsTheZoneRows() throws {
        let d = try makeDevice()
        d.beginEditingLayout()
        d.editor.switchTarget(.zones)
        let h = host(d)
        let ids = identifiers(in: h)
        for id in ["zones.switch", "zones.hint", "zones.addLineV", "zones.addLineH", "gutters.left.front", "viewTabs"] {
            XCTAssertTrue(ids.contains(id), "\(id) is on the page in Edit layout → Zones; found \(ids.sorted())")
        }
        XCTAssertTrue(ids.contains { $0.hasPrefix("remap.hotspot.") || $0.hasPrefix("zones.") }, "the zone layer is there")
        settle(h)
        XCTAssertEqual(identifiers(in: h), ids, "settled")

        // Selecting a zone through the edit model shows its tools in the bar.
        let id = try XCTUnwrap(d.layout?.controls.first { $0.isPlaced }?.id)
        d.selectZone(id)
        settle(h)
        XCTAssertTrue(identifiers(in: h).contains("zones.selected"), "the first row names the selected zone")
        d.cancelEditingLayout()
    }

    func testLeavingEditLayoutBringsTheNormalToolbarBack() throws {
        let d = try makeDevice()
        d.beginEditingLayout()
        let h = host(d)
        XCTAssertTrue(identifiers(in: h).contains("zones.switch"))
        d.lockLayout()
        settle(h)
        let ids = identifiers(in: h)
        XCTAssertFalse(ids.contains("zones.switch"))
        XCTAssertFalse(ids.contains { $0.hasPrefix("gutters.") })
        XCTAssertTrue(ids.contains("viewTabs"))
    }

    // MARK: O7i-3 S4: the edit bar at the top

    func testTheEditBarIsAtTheTopOfThePageInEditLayoutAndNothingElseMoved() throws {
        let d = try makeDevice()
        let h = host(d)
        let plainIDs = identifiers(in: h)
        XCTAssertFalse(plainIDs.contains("Done (lock layout)") || plainIDs.contains("Cancel") && plainIDs.contains("zones.switch"), "no edit bar on the plain page")
        d.beginEditingLayout()
        d.editor.switchTarget(.zones)
        settle(h)
        let f = HostedAccessibility.frames(in: h)
        let done = try XCTUnwrap(f["Done (lock layout)"]), cancel = try XCTUnwrap(f["Cancel"])
        let tabs = try XCTUnwrap(f["viewTabs"]), sliders = try XCTUnwrap(f["gutters.left.front"])
        let rows = try XCTUnwrap(f["zones.addLineV"]), font = try XCTUnwrap(f["Fixed size"])
        XCTAssertGreaterThan(done.minY, tabs.maxY - 1, "Done is above the view tabs: the top of the page; \(done) \(tabs)")
        XCTAssertEqual(done.midY, cancel.midY, accuracy: 4)
        XCTAssertLessThan(done.minX, cancel.minX)
        XCTAssertGreaterThan(done.minY, sliders.maxY, "and above the drawing")
        XCTAssertLessThan(rows.maxY, sliders.minY + 1, "the Zones rows stay under the drawing, where they were: \(rows) \(sliders)")
        XCTAssertLessThan(font.maxY, sliders.minY + 1, "and so does the label font")
        d.cancelEditingLayout()
        settle(h)
        let after = identifiers(in: h)
        XCTAssertFalse(after.contains("zones.switch"))
        XCTAssertEqual(after, plainIDs, "back to the plain page")
    }

    // MARK: O7i-3 S3: Top and Bottom, and the shared window layout

    private func segmentLabels(in host: NSView) -> [[String]] {
        var out: [[String]] = []
        func walk(_ v: NSView) {
            if let c = v as? NSSegmentedControl { out.append((0..<c.segmentCount).map { c.label(forSegment: $0) ?? "" }) }
            v.subviews.forEach(walk)
        }
        walk(host)
        return out
    }

    func testTheTabsAndTheViewCaptionsAreTopAndBottom() throws {
        let d = try makeDevice()
        let h = host(d)
        XCTAssertTrue(segmentLabels(in: h).contains(["All", "Top", "Bottom", "Sides"]), "no Front or Back tab: the Envision has no edge pictures; \(segmentLabels(in: h))")
        let ids = identifiers(in: h)
        XCTAssertTrue(ids.contains("Top") && ids.contains("Bottom"), "the captions above the pictures; found \(ids.sorted())")
        XCTAssertFalse(ids.contains("Front"), "(a Back button of Learn may exist: it is not a view)")
        // Edit layout is the same words; the stored names (gutter ids) are unchanged.
        d.beginEditingLayout()
        settle(h)
        XCTAssertTrue(identifiers(in: h).contains("gutters.left.front"))
        d.cancelEditingLayout()
    }

    func testAViewMovedOnAnotherControllersPageMovesOnTheEnvisionsToo() throws {
        let window = WindowLayout(store: WindowLayoutStore(root: dir))
        let layoutStore = LayoutStore(files: DeviceFiles.envision.inFolder(dir), lights: .bundled)
        let d = EnvisionProDevice(layout: try XCTUnwrap(ControlLayout.loadFromBundle()), store: MappingStore(url: dir.appendingPathComponent("mapping.json")),
                                  layoutStore: layoutStore, windowLayout: window)
        let h = host(d)
        let before = try picture(h)
        let omega = EditableLayout(layout: ControlLayout.loadBundled(forDevice: "omega"),
                                   store: LayoutStore(files: DeviceFiles.device("omega").inFolder(dir)), windowLayout: window)
        omega.begin()
        omega.moveView(.back, dx: -1, dy: 0)
        XCTAssertEqual(d.layoutEdit.viewColumns, [[.sideLeft, .back], [.front], [.sideRight]])
        XCTAssertNotEqual(before, try picture(h), "the Envision's page drew the new arrangement with nothing done on it")
        omega.cancel()
        XCTAssertEqual(try picture(h), before)
        XCTAssertEqual(d.layout, try XCTUnwrap(ControlLayout.loadFromBundle()), "its own layout never changed")
    }

    private func picture(_ host: NSView) throws -> Data {
        settle(host)
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }
}
