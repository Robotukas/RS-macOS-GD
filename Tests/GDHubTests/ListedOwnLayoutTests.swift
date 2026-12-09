import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// O7i-3 S3: the Omega's page draws its own layout file (`devices/omega/layout.json`), not only the bundled drawing, and follows every change of it.
/// Every test has throw-away folders of its own for the layout and for the shared window layout; the shared per-process test folder must never get an
/// Omega layout file (the frozen drawing tests read the bundled drawing because it has none).
@MainActor
final class ListedOwnLayoutTests: XCTestCase {
    private var root: URL!
    private var windows: [NSWindow] = []
    private var suite: UserDefaults!
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private var bundled: ControlLayout { ControlLayout.loadBundled(forDevice: "omega")! }
    private var fm: FileManager { .default }

    override func setUp() {
        root = fm.temporaryDirectory.appendingPathComponent("gdhub-own-layout-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        suite = UserDefaults(suiteName: "gdhub-own-layout-\(UUID().uuidString)")!
    }

    override func tearDown() {
        for w in windows { w.contentView = nil }
        windows = []
        try? fm.removeItem(at: root)
        let shared = LayoutStore(files: DeviceFiles.device("omega"))
        XCTAssertFalse(fm.fileExists(atPath: shared.userLayoutURL.path), "a test wrote the Omega's layout into the shared test folder")
    }

    // MARK: Fixtures

    private func store(in folder: URL? = nil) -> LayoutStore { LayoutStore(files: DeviceFiles.device("omega").inFolder(folder ?? root)) }
    private func windowLayout(in folder: URL? = nil) -> WindowLayout { WindowLayout(store: WindowLayoutStore(root: folder ?? root)) }

    private func stores(_ folder: URL) -> ListedMappingStores {
        let files = DeviceFiles.device("omega").inFolder(folder)
        return ListedMappingStores(files: files, mapping: MappingStore(files: files),
                                   profiles: ProfilesStore(url: folder.appendingPathComponent("envision-pro-profiles.json")), state: .forDevice(files))
    }

    private func newFolder() -> URL {
        let d = fm.temporaryDirectory.appendingPathComponent("gdhub-own-layout-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: d) }
        return d
    }

    /// A page of the Omega the way the app makes it (it loads its own file or the bundled drawing), over a folder of its own.
    private func page(folder: URL? = nil) -> ListedDevice {
        let folder = folder ?? root!
        let s = store(in: folder)
        return ListedDevice(description: omega, layout: s.load(), mappingStores: stores(folder), layoutStore: s, windowLayout: windowLayout(in: folder))
    }

    /// A page opened with this layout as its drawing (no file), over a folder of its own.
    private func page(drawing: ControlLayout) -> ListedDevice {
        let folder = newFolder()
        return ListedDevice(description: omega, layout: drawing, mappingStores: stores(folder), layoutStore: store(in: folder), windowLayout: windowLayout(in: folder))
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

    private func movedLabel(_ c: inout ControlLayout.Control) { c.labelX = 0.62; c.labelY = 0.07; c.labelAnchor = .center; c.leader = nil }

    // MARK: The file is what the page draws

    func testWithNoFileThePageDrawsTheBundledDrawing() throws {
        let d = page()
        XCTAssertEqual(d.layout, bundled)
        XCTAssertEqual(d.zoneGeometry.count, 34)
        XCTAssertEqual(d.mapping?.layout, bundled)
        XCTAssertFalse(fm.fileExists(atPath: store().userLayoutURL.path), "opening the page writes nothing")
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("devices").path))
    }

    func testASavedFileInTheOmegasFolderIsWhatThePageDraws() throws {
        var saved = bundled
        saved.updateZoneItem("a") { $0.zone?.cx += 0.08 }
        XCTAssertNotEqual(saved, bundled)
        XCTAssertTrue(store().save(saved))
        let d = page()
        XCTAssertEqual(d.layout, saved)
        XCTAssertEqual(d.layout?.control(id: "a")?.zone, saved.control(id: "a")?.zone)
        XCTAssertEqual(d.mapping?.layout, saved, "Mapping reads the saved drawing")
        XCTAssertEqual(d.zoneGeometry["a"], saved.geometry(of: try XCTUnwrap(saved.control(id: "a"))))
        // And the pixels: a page whose drawing is the saved layout and one that loaded the file look the same.
        XCTAssertEqual(try picture(place(d)), try picture(place(page(drawing: saved))))
    }

    func testTheProductionInitLoadsTheSavedFileThroughTheOmegasStore() throws {
        // The convenience init reads `LayoutStore(files: .device(id))`; the same call on a store in a folder of its own is the same code.
        let s = store()
        XCTAssertEqual(s.load(), bundled, "no file: the bundled drawing")
        var saved = bundled
        saved.updateZoneItem("b") { $0.y += 0.05 }
        XCTAssertTrue(s.save(saved))
        XCTAssertEqual(s.load(), saved)
        let host = ListedDevice(description: DeviceRegistry.listed[0])
        XCTAssertEqual(host.layout, bundled, "the real page of the shared test folder has no file, so it draws the bundled drawing")
        XCTAssertEqual(host.layoutEdit?.store.files, DeviceFiles.device("omega"))
    }

    func testADeviceWithNoDrawingHasNoLayoutEdit() {
        let none = ListedDevice(description: DeviceDescription(id: "plain", displayName: "Plain", identities: [DeviceIdentity(vendorId: 1, productId: 2, role: "linked")]))
        XCTAssertNil(none.layoutEdit)
        XCTAssertNil(none.layout)
        XCTAssertTrue(none.zoneGeometry.isEmpty)
    }

    func testAnUpdateReachesTheLayoutTheGeometryAndMapping() throws {
        let d = page()
        let edit = try XCTUnwrap(d.layoutEdit)
        let before = try XCTUnwrap(d.zoneGeometry["a"])
        var changes = 0
        let sub = d.objectWillChange.sink { changes += 1 }
        edit.updateControl("a") { $0.zone?.cx += 0.1; $0.labelX = 0.4 }
        sub.cancel()
        XCTAssertGreaterThan(changes, 0, "the page is told")
        let now = try XCTUnwrap(d.layout?.control(id: "a"))
        XCTAssertEqual(now.labelX, 0.4)
        XCTAssertEqual(d.mapping?.layout.control(id: "a")?.labelX, 0.4, "Mapping mode's copy follows")
        XCTAssertEqual(d.mapping?.layout, d.layout)
        XCTAssertNotEqual(d.zoneGeometry["a"], before, "the zone geometry was worked out again")
        XCTAssertEqual(d.zoneGeometry["a"], d.layout?.geometry(of: now))
        XCTAssertEqual(d.zoneGeometry.count, 34)
    }

    func testARenamedControlRebuildsTheMappingRolesAndAMovedOneDoesNot() throws {
        let d = page()
        let model = try XCTUnwrap(d.mapping)
        let rolesBefore = model.roles
        d.layoutEdit?.updateControl("a") { $0.zone?.cx += 0.1 }
        XCTAssertEqual(model.roles, rolesBefore)
        d.layoutEdit?.updateControl("g1") { $0.label = "Gee one" }
        XCTAssertEqual(model.layout.control(id: "g1")?.label, "Gee one")
        XCTAssertEqual(model.learnName("g1"), "Gee one", "what the hints say follows the label")
    }

    func testAMovedZoneLightsAtItsNewPlaceWhenPressed() throws {
        let d = page()
        let m = FakeInputMirror()
        d.inputMirror = m
        d.setEngineLink(up: true)
        let host = place(d)
        let idle = try picture(host)
        d.receive(inputChanges: [.edge("a", down: true, tNs: 1)])
        let before = try picture(host)
        XCTAssertNotEqual(idle, before, "A is lit")
        d.layoutEdit?.updateControl("a") { $0.zone?.cx += 0.1 }
        let after = try picture(host)
        XCTAssertNotEqual(before, after, "the lit zone moved")
        // A page opened with the moved drawing and A held draws the same.
        var moved = bundled
        moved.updateZoneItem("a") { $0.zone?.cx += 0.1 }
        let fresh = page(drawing: moved)
        let m2 = FakeInputMirror()
        fresh.inputMirror = m2
        fresh.setEngineLink(up: true)
        let freshHost = place(fresh)
        fresh.receive(inputChanges: [.edge("a", down: true, tNs: 1)])
        XCTAssertEqual(after, try picture(freshHost))
    }

    func testAHostedRedrawShowsAMovedPill() throws {
        let d = page()
        let host = place(d)
        let before = try picture(host)
        d.layoutEdit?.updateControl("a", movedLabel)
        let after = try picture(host)
        XCTAssertNotEqual(before, after, "the label moved on the page with no change of tab")
        var moved = bundled
        moved.updateZoneItem("a", movedLabel)
        XCTAssertEqual(after, try picture(place(page(drawing: moved))), "as a page opened with the moved label")
    }

    func testEditingTheOmegaWritesOnlyItsOwnFolder() throws {
        let envisionFiles = DeviceFiles.envision.inFolder(root)
        let d = page()
        let edit = try XCTUnwrap(d.layoutEdit)
        edit.begin()
        edit.updateControl("a", movedLabel)
        edit.autosaveNow()
        edit.lock()
        XCTAssertTrue(fm.fileExists(atPath: store().userLayoutURL.path))
        XCTAssertFalse(fm.fileExists(atPath: envisionFiles.layoutURL.path), "nothing of the Envision's")
        XCTAssertEqual(store().load()?.control(id: "a")?.labelX, 0.62)
        // A page made again loads what was saved.
        XCTAssertEqual(page().layout?.control(id: "a")?.labelX, 0.62)
    }

    func testRecoveryAtLaunchPutsTheOmegaBackFromItsOwnSnapshot() throws {
        let d = page()
        let edit = try XCTUnwrap(d.layoutEdit)
        edit.begin()
        edit.updateControl("a", movedLabel)
        edit.autosaveNow()                          // as if the app were quit now: the in-progress layout is saved, the snapshot stays
        XCTAssertTrue(fm.fileExists(atPath: store().preEditSnapshotURL.path))
        let relaunched = page()
        XCTAssertEqual(relaunched.layout?.control(id: "a")?.labelX, 0.62, "the file holds the unfinished edit")
        relaunched.layoutEdit?.recoverInterruptedEditIfNeeded()
        XCTAssertEqual(relaunched.layout, bundled, "back as it was when the edit began")
        XCTAssertEqual(relaunched.mapping?.layout, bundled)
        XCTAssertFalse(fm.fileExists(atPath: store().preEditSnapshotURL.path))
    }
}
