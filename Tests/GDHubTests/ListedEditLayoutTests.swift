import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// O7i-3 S4: the Omega's page in Edit layout (docs/plans/omega-plan.md, mockup G). The page is hosted for real (`ListedDeviceScreen`) over a throw-away
/// layout folder, in Labels and in Zones; the modes exclude each other through `ModeGate`, both ways; a label dragged on the page moves and is saved
/// in the Omega's own file. Every test has folders of its own for the layout, the mapping and the shared window layout: the shared per-process test
/// folder must never get an Omega layout file (the frozen drawing tests read the bundled drawing because it has none).
@MainActor
final class ListedEditLayoutTests: XCTestCase {
    private var root: URL!
    private var windows: [NSWindow] = []
    private var suite: UserDefaults!
    private var devices: [ListedDevice] = []
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private var bundled: ControlLayout { ControlLayout.loadBundled(forDevice: "omega")! }
    private var fm: FileManager { .default }

    override func setUp() {
        root = fm.temporaryDirectory.appendingPathComponent("gdhub-edit-layout-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        suite = UserDefaults(suiteName: "gdhub-edit-layout-\(UUID().uuidString)")!
        suite.set(true, forKey: DeveloperSetting.key)
        suite.set(ViewTab.all.rawValue, forKey: "listedDrawingTab.omega")
    }

    override func tearDown() {
        for w in windows { w.contentView = nil }
        windows = []
        devices.forEach { $0.endDeveloper() }
        devices = []
        try? fm.removeItem(at: root)
        let shared = LayoutStore(files: DeviceFiles.device("omega"))
        XCTAssertFalse(fm.fileExists(atPath: shared.userLayoutURL.path), "a test wrote the Omega's layout into the shared test folder")
    }

    // MARK: Fixtures

    private var store: LayoutStore { LayoutStore(files: DeviceFiles.device("omega").inFolder(root)) }

    private func driver() -> DriverManager {
        let plist = root.appendingPathComponent("agent-\(UUID().uuidString).plist")
        fm.createFile(atPath: plist.path, contents: Data("x".utf8))
        let shell = FakeShell()
        shell.respond = { _ in (0, LaunchctlSamples.running) }
        return DriverManager(mode: .inApp, dext: RecordingDext(), agent: EngineAgent(shell: shell, installedPlistURL: plist),
                             embeddedBuild: "17", arguments: [])
    }

    /// The Omega's page the way the app makes it, over folders of its own, with what Developer mode needs to begin.
    private func page() -> ListedDevice {
        let files = DeviceFiles.device("omega").inFolder(root)
        let stores = ListedMappingStores(files: files, mapping: MappingStore(files: files),
                                         profiles: ProfilesStore(url: root.appendingPathComponent("envision-pro-profiles.json")), state: .forDevice(files),
                                         learned: LearnedKeysStore(files: files, groups: omega.learnableGroups))
        let d = ListedDevice(description: omega, layout: store.load(), mappingStores: stores, layoutStore: store,
                             windowLayout: WindowLayout(store: WindowLayoutStore(root: root)))
        d.driverForDeveloper = driver()
        d.developerTemplateFolder = root.appendingPathComponent("scripts")
        d.developerReportDirectory = root.appendingPathComponent("reports")
        d.developerDefaults = UserDefaults(suiteName: "gdhub-edit-layout-dev-\(UUID().uuidString)")!
        devices.append(d)
        return d
    }

    private func host(_ device: ListedDevice, size: CGSize = CGSize(width: 1300, height: 950)) -> NSHostingView<AnyView> {
        let hosting = NSHostingView(rootView: AnyView(ListedDeviceScreen(device: device).defaultAppStorage(suite).frame(width: size.width, height: size.height)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        windows.append(window)
        HostedAccessibility.enable()
        window.orderFrontRegardless()
        settle(hosting)
        return hosting
    }

    private func settle(_ host: NSView) {
        for _ in 0..<5 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.06)) }
    }

    private func picture(_ host: NSView) throws -> Data {
        settle(host)
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func pump(_ seconds: Double = 0.05) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    // MARK: Hosted: Labels

    func testEditLayoutLabelsLaysOutSettlesWithDoneAndCancelAtTheTop() throws {
        let d = page()
        let plain = host(d)
        let plainIDs = HostedAccessibility.identifiers(in: plain)
        XCTAssertTrue(plainIDs.contains("viewTabs") && plainIDs.contains("listed.developer") && plainIDs.contains("listed.modeSwitch"),
                      "the plain page has its tabs, Developer button and Mapping switch; found \(plainIDs.sorted())")
        XCTAssertFalse(plainIDs.contains("Done (lock layout)"), "no edit bar on the plain page")

        d.beginEditingLayout()
        XCTAssertTrue(d.isEditingLayout)
        settle(plain)
        let frames = HostedAccessibility.frames(in: plain)
        let ids = Set(frames.keys)
        for id in ["Done (lock layout)", "Cancel", "zones.switch", "Reset layout", "Orthogonal", "Fixed size", "gutters.left.front", "gutters.right.back",
                   "gutters.left.sideLeft", "gutters.even.sideLeft"] {
            XCTAssertTrue(ids.contains(id), "\(id) is on the Omega's page in Edit layout → Labels; found \(ids.sorted())")
        }
        XCTAssertTrue(ids.contains { $0.hasPrefix("remap.label.") }, "the labels are drawn as the Envision's editing labels")
        XCTAssertFalse(ids.contains("zones.addLineV"), "the Zones rows are not there while Labels shows")
        for gone in ["viewTabs", "listed.developer", "listed.modeSwitch", "listed.mappingHint"] {
            XCTAssertFalse(ids.contains(gone), "\(gone) is hidden while the page edits its layout")
        }

        // The way out is at the top: Done, then Cancel, above every picture's label and slider.
        let done = try XCTUnwrap(frames["Done (lock layout)"]), cancel = try XCTUnwrap(frames["Cancel"])
        let sliders = try XCTUnwrap(frames["gutters.left.front"])
        XCTAssertGreaterThan(done.minY, sliders.maxY, "Done is above the drawing (screen y grows upward): \(done) \(sliders)")
        XCTAssertEqual(done.midY, cancel.midY, accuracy: 4, "Done and Cancel are on one row")
        XCTAssertLessThan(done.minX, cancel.minX, "Done first")
        let label = try XCTUnwrap(frames.first { $0.key.hasPrefix("remap.label.") }?.value)
        XCTAssertGreaterThan(done.minY, label.maxY)

        // It settled: another pass changes nothing the test can see, and it is still the same session.
        settle(plain)
        XCTAssertEqual(HostedAccessibility.identifiers(in: plain), ids)
        XCTAssertTrue(d.isEditingLayout)
    }

    func testEveryViewIsShownWhateverTheSavedTabIsWhileEditing() throws {
        suite.set(ViewTab.back.rawValue, forKey: "listedDrawingTab.omega")
        let d = page()
        let h = host(d)
        let one = HostedAccessibility.identifiers(in: h)
        XCTAssertFalse(one.contains { $0.hasPrefix("gutters.") })
        d.beginEditingLayout()
        settle(h)
        let ids = HostedAccessibility.identifiers(in: h)
        for side in ["front", "back", "sideLeft", "sideRight"] {
            XCTAssertTrue(ids.contains("gutters.left.\(side)"), "the \(side) view is shown while editing; found \(ids.sorted())")
        }
        d.layoutEdit?.cancel()
        settle(h)
        XCTAssertFalse(HostedAccessibility.identifiers(in: h).contains { $0.hasPrefix("gutters.") }, "the saved tab is back after Cancel")
    }

    // MARK: Hosted: Zones

    func testEditLayoutZonesLaysOutSettlesWithTheZonesRowsUnderTheBar() throws {
        let d = page()
        d.beginEditingLayout()
        d.layoutEdit?.editor.switchTarget(.zones)
        let h = host(d)
        let frames = HostedAccessibility.frames(in: h)
        let ids = Set(frames.keys)
        for id in ["Done (lock layout)", "Cancel", "zones.switch", "zones.hint", "zones.addLineV", "zones.addLineH", "gutters.left.front", "Fixed size"] {
            XCTAssertTrue(ids.contains(id), "\(id) is on the Omega's page in Edit layout → Zones; found \(ids.sorted())")
        }
        XCTAssertTrue(ids.contains { $0.hasPrefix("remap.hotspot.") || $0.hasPrefix("zones.") }, "the zone layer is there")
        let done = try XCTUnwrap(frames["Done (lock layout)"]), rows = try XCTUnwrap(frames["zones.addLineV"]), sliders = try XCTUnwrap(frames["gutters.left.front"])
        XCTAssertGreaterThan(done.minY, rows.maxY - 1, "the Zones rows are under the edit bar (mockup G)")
        XCTAssertGreaterThan(rows.minY, sliders.maxY, "and above the drawing")
        settle(h)
        XCTAssertEqual(HostedAccessibility.identifiers(in: h), ids, "settled")

        // Selecting a zone through the edit model shows its tools in the bar.
        let id = try XCTUnwrap(d.layout?.controls.first { $0.isPlaced }?.id)
        d.layoutEdit?.selectZone(id)
        settle(h)
        XCTAssertTrue(HostedAccessibility.identifiers(in: h).contains("zones.selected"), "the first row names the selected zone")
        d.layoutEdit?.cancel()
    }

    // MARK: Hosted: leaving, and the drawing with no edit

    func testLeavingEditLayoutBringsTheTopRowBack() throws {
        let d = page()
        d.beginEditingLayout()
        let h = host(d)
        XCTAssertTrue(HostedAccessibility.identifiers(in: h).contains("zones.switch"))
        d.layoutEdit?.lock()
        settle(h)
        let ids = HostedAccessibility.identifiers(in: h)
        XCTAssertFalse(ids.contains("zones.switch"))
        XCTAssertFalse(ids.contains { $0.hasPrefix("gutters.") })
        XCTAssertTrue(ids.contains("viewTabs") && ids.contains("listed.developer") && ids.contains("listed.modeSwitch"))
    }

    func testADrawingWithAnEditThatIsNotEditingLooksTheSameAsOneWithNone() throws {
        let edit = EditableLayout(layout: bundled, store: store, windowLayout: WindowLayout(store: WindowLayoutStore(root: root)))
        func drawing(_ e: EditableLayout?) -> NSHostingView<AnyView> {
            let v = LayoutDrawingView(layout: bundled, zoneGeometry: ZoneGeometry.cache(for: bundled), overlay: nil, tab: .all, edit: e)
                .frame(width: 1100, height: 700)
            let hosting = NSHostingView(rootView: AnyView(v))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .closable], backing: .buffered, defer: true)
            window.contentView = hosting
            hosting.frame = NSRect(x: 0, y: 0, width: 1100, height: 700)
            windows.append(window)
            settle(hosting)
            return hosting
        }
        XCTAssertEqual(try picture(drawing(nil)), try picture(drawing(edit)), "an edit that is not editing changes no pixel")
        edit.begin()
        let editing = try picture(drawing(edit))
        XCTAssertNotEqual(editing, try picture(drawing(nil)), "and while editing the drawing is the editing one")
        edit.cancel()
    }

    // MARK: A label dragged on the Omega's page

    func testALabelDraggedOnTheOmegasPageMovesAndIsSavedInItsOwnFile() throws {
        let d = page()
        let edit = try XCTUnwrap(d.layoutEdit)
        let h = host(d)
        d.beginEditingLayout()
        settle(h)
        let before = try picture(h)
        let layout = try XCTUnwrap(d.layout)
        let control = try XCTUnwrap(layout.controls.first { $0.view == .front && $0.labelX != nil && $0.labelAnchor == .center && $0.leader == nil })

        // What the gesture calls, in the geometry the side view builds (the Omega keeps room above its pictures: `originY`).
        let info = layout.images.info(for: .front)
        let imgW = 640.0, imgH = imgW / Double(info.aspectRatio)
        let reserve = LayoutDrawingMath.reserve(layout)
        let view = ViewGeometry(originX: CGFloat(layout.gutters(for: .front).left * imgW), originY: CGFloat(reserve.top * imgH), imgW: CGFloat(imgW), imgH: CGFloat(imgH))
        let controls = layout.controls.filter { $0.view == .front }
        let editing = CalloutEditing(edit: edit, controls: controls, side: .front, layout: layout, view: view, fontSize: 10)
        let placed = editing.geo.placements
        let pl = try XCTUnwrap(placed[control.id])
        edit.editor.selection = []
        editing.dragLabels(control, pl, placed, translation: CGSize(width: 0, height: 60))
        XCTAssertEqual(d.layout?.control(id: control.id)?.labelY, control.labelY, "nothing is written until the release")
        editing.commitDrag(placed)
        let moved = try XCTUnwrap(d.layout?.control(id: control.id))
        let expected = view.toFraction(CGPoint(x: pl.anchor.x, y: pl.anchor.y + 60))
        XCTAssertEqual(try XCTUnwrap(moved.labelY), expected.1, accuracy: 7 / imgH, "moved down by the drag, in the picture's own fractions (room above included)")
        XCTAssertGreaterThan(try XCTUnwrap(moved.labelY), try XCTUnwrap(control.labelY))
        XCTAssertTrue(edit.canUndoEdit)
        XCTAssertNotEqual(before, try picture(h), "the page redrew the moved label")
        XCTAssertEqual(d.mapping?.layout.control(id: control.id)?.labelY, moved.labelY, "Mapping mode's copy follows")

        edit.lock()
        XCTAssertFalse(d.isEditingLayout)
        let saved = try XCTUnwrap(store.load()?.control(id: control.id))
        XCTAssertEqual(saved.labelY, moved.labelY, "saved in the Omega's own file")
        XCTAssertTrue(fm.fileExists(atPath: store.userLayoutURL.path))
        XCTAssertFalse(fm.fileExists(atPath: DeviceFiles.envision.inFolder(root).layoutURL.path), "nothing of the Envision's")
        XCTAssertFalse(fm.fileExists(atPath: store.preEditSnapshotURL.path), "Done removed the snapshot")
    }

    func testCancelPutsTheOmegaBackAsItWas() throws {
        let d = page()
        let edit = try XCTUnwrap(d.layoutEdit)
        d.beginEditingLayout()
        edit.updateControl("a") { $0.labelX = 0.7; $0.labelY = 0.1; $0.labelAnchor = .center }
        edit.autosaveNow()
        XCTAssertTrue(fm.fileExists(atPath: store.userLayoutURL.path), "the edit is autosaved as it goes")
        edit.cancel()
        XCTAssertEqual(d.layout, bundled)
        XCTAssertEqual(store.load(), bundled)
        XCTAssertFalse(d.isEditingLayout)
    }

    // MARK: The modes exclude each other (ModeGate, both ways)

    private enum Mode: CaseIterable { case none, mapping, profiles, developer, relearn, learnAll }

    private func enter(_ mode: Mode, _ d: ListedDevice) {
        let m = d.mapping!
        m.setMirror(up: true)
        switch mode {
        case .none: break
        case .mapping: XCTAssertTrue(m.beginRemapping())
        case .profiles: XCTAssertTrue(m.beginProfiles())
        case .developer: XCTAssertTrue(d.beginDeveloper())
        case .relearn: XCTAssertTrue(m.beginRelearn())
        case .learnAll: XCTAssertTrue(m.startLearnAll())
        }
    }

    func testTheModeGateOfAListedDeviceFollowsItsOwnState() throws {
        for mode in Mode.allCases {
            let d = page()
            enter(mode, d)
            let gate = d.modeGate
            XCTAssertEqual(gate.devOn, mode == .developer, "\(mode)")
            XCTAssertEqual(gate.remapping, [.mapping, .relearn, .learnAll].contains(mode), "\(mode)")
            XCTAssertEqual(gate.profiling, mode == .profiles, "\(mode)")
            XCTAssertEqual(gate.relearning, mode == .relearn, "\(mode)")
            XCTAssertEqual(gate.learning, mode == .learnAll ? .guided : .none, "\(mode)")
            XCTAssertFalse(gate.isEditing)
            XCTAssertEqual(gate.canBeginEditing, mode == .none, "Edit layout may start only with no other mode on: \(mode)")
            d.beginEditingLayout()
            XCTAssertEqual(d.isEditingLayout, mode == .none, "beginEditingLayout asks the gate: \(mode)")
            XCTAssertEqual(d.layoutEdit?.editor.isEditing, mode == .none)
            XCTAssertEqual(d.mapping?.layoutEditingOn, mode == .none)
            XCTAssertEqual(d.mapping?.editingLevel, true, "something is open in every case here: the engine switches no profile (\(mode))")
        }
    }

    func testWhileEditingNoOtherModeCanStartAndAfterwardsAllCan() throws {
        let d = page()
        let m = try XCTUnwrap(d.mapping)
        m.setMirror(up: true)
        d.beginEditingLayout()
        XCTAssertTrue(d.isEditingLayout)
        XCTAssertTrue(d.modeGate.isEditing)
        XCTAssertTrue(m.layoutEditingOn)
        XCTAssertTrue(m.editingLevel, "the engine holds the profile while the layout is edited")
        XCTAssertFalse(m.mappingSwitchShown, "the Mapping switch is hidden")
        XCTAssertFalse(m.beginRemapping())
        XCTAssertFalse(m.beginProfiles())
        XCTAssertFalse(d.beginDeveloper())
        XCTAssertNil(d.dev)
        XCTAssertFalse(m.startLearnAll(), "Learn all begins Mapping, which cannot begin")
        XCTAssertFalse(m.beginRelearn())
        XCTAssertFalse(m.canStartLearnAll)
        XCTAssertFalse(m.canBeginRelearn)
        XCTAssertFalse(d.canBeginDeveloperMode, "the Developer menu's item is grey")
        XCTAssertFalse(d.canLearnAll)
        XCTAssertFalse(d.canBeginRelearnMode)
        XCTAssertFalse(m.isRemapping)

        d.layoutEdit?.lock()
        XCTAssertFalse(m.layoutEditingOn)
        XCTAssertFalse(m.editingLevel)
        XCTAssertTrue(m.mappingSwitchShown)
        XCTAssertTrue(d.canBeginDeveloperMode)
        XCTAssertTrue(d.canLearnAll)
        XCTAssertTrue(d.canBeginRelearnMode)
        XCTAssertTrue(m.beginRemapping())
        m.endRemapping()
        XCTAssertTrue(m.beginProfiles())
        m.endProfiles()
        XCTAssertTrue(d.beginDeveloper())
    }

    func testTheMenusEditLayoutValueFollowsTheModesOfBothSides() throws {
        let d = page()
        XCTAssertTrue(d.canBeginEditingLayout)
        let m = try XCTUnwrap(d.mapping)
        XCTAssertTrue(m.beginRemapping())
        pump()
        XCTAssertFalse(d.canBeginEditingLayout, "Mapping is on: Edit layout is grey")
        m.endRemapping()
        pump()
        XCTAssertTrue(d.canBeginEditingLayout)
        XCTAssertTrue(d.beginDeveloper())
        XCTAssertFalse(d.canBeginEditingLayout, "Developer mode is on: grey, at once")
        d.endDeveloper()
        XCTAssertTrue(d.canBeginEditingLayout)
        d.beginEditingLayout()
        XCTAssertTrue(d.canBeginEditingLayout, "while editing it stays enabled: it is how to turn it off")
    }

    func testDeveloperModeAndEditLayoutExcludeEachOtherThroughThePage() throws {
        let d = page()
        XCTAssertTrue(d.beginDeveloper())
        d.beginEditingLayout()
        XCTAssertFalse(d.isEditingLayout, "Developer mode is on")
        d.endDeveloper()
        d.beginEditingLayout()
        XCTAssertTrue(d.isEditingLayout)
        XCTAssertFalse(d.beginDeveloper(), "the Developer button of the page and the menu item both refuse")
        d.layoutEdit?.cancel()
    }
}
