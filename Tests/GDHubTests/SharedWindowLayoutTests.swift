import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// O7i-3 S3: the arrangement of the views is one setting for every game controller: what a page draws is `WindowLayout.columns(for:)` of it, moving a
/// view on one controller's page changes it on every controller's, Undo and Cancel put it back, and a view a controller has no picture for is skipped.
/// Every file lives in a throw-away folder of its own.
@MainActor
final class SharedWindowLayoutTests: XCTestCase {
    private typealias Side = ControlLayout.Side
    private var root: URL!
    private var windows: [NSWindow] = []
    private var fm: FileManager { .default }
    private let omegaDescription: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!

    override func setUp() {
        root = fm.temporaryDirectory.appendingPathComponent("gdhub-shared-window-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        for w in windows { w.contentView = nil }
        windows = []
        try? fm.removeItem(at: root)
    }

    private func shared() -> WindowLayout { WindowLayout(store: WindowLayoutStore(root: root)) }
    private func omegaDrawing() throws -> ControlLayout { try XCTUnwrap(ControlLayout.loadBundled(forDevice: "omega")) }
    private func envisionDrawing() throws -> ControlLayout { try XCTUnwrap(LayoutStore.envision.loadFromBundle()) }
    private func withEdges(_ l: ControlLayout, front: Bool = true, back: Bool = true) -> ControlLayout {
        var l = l
        if front { l.images.frontEdge = ControlLayout.ImageInfo(file: "edge-front.png", width: 800, height: 200) }
        if back { l.images.backEdge = ControlLayout.ImageInfo(file: "edge-back.png", width: 800, height: 200) }
        return l
    }

    /// The Envision's editor and the Omega's, over the one shared arrangement, each with its own files in the folder.
    private func pair(_ window: WindowLayout? = nil) throws -> (envision: EditableLayout, omega: EditableLayout, window: WindowLayout) {
        let w = window ?? shared()
        let e = EditableLayout(layout: try envisionDrawing(), store: LayoutStore(files: DeviceFiles.envision.inFolder(root), lights: .bundled), windowLayout: w)
        let o = EditableLayout(layout: try omegaDrawing(), store: LayoutStore(files: DeviceFiles.device("omega").inFolder(root)), windowLayout: w)
        return (e, o, w)
    }

    // MARK: What a controller draws

    func testMissingViewsAreSkippedAndPresentOnesNotNamedAreWhereTheRuleSays() {
        let both: [Side] = [.front, .back, .sideLeft, .sideRight, .frontEdge, .backEdge]
        let arrangement: [[Side]] = [[.sideLeft], [.front, .back], [.sideRight]]
        // A controller with no edge pictures: the four views.
        XCTAssertEqual(WindowLayout.columns(arrangement: arrangement, present: Side.required), arrangement)
        // The saved arrangement names the edges, the controller has none: skipped.
        let named: [[Side]] = [[.sideLeft], [.frontEdge, .front, .back, .backEdge], [.sideRight]]
        XCTAssertEqual(WindowLayout.columns(arrangement: named, present: Side.required), arrangement)
        XCTAssertEqual(WindowLayout.columns(arrangement: named, present: both), named)
        // The saved arrangement does not name them: Front first in the column that holds Top, Back last in the column that holds Bottom.
        XCTAssertEqual(WindowLayout.columns(arrangement: arrangement, present: both), [[.sideLeft], [.frontEdge, .front, .back, .backEdge], [.sideRight]])
        let apart: [[Side]] = [[.sideLeft, .back], [.front], [.sideRight]]
        XCTAssertEqual(WindowLayout.columns(arrangement: apart, present: both), [[.sideLeft, .back, .backEdge], [.frontEdge, .front], [.sideRight]])
        // One edge only.
        XCTAssertEqual(WindowLayout.columns(arrangement: arrangement, present: Side.required + [.backEdge]),
                       [[.sideLeft], [.front, .back, .backEdge], [.sideRight]])
        XCTAssertEqual(WindowLayout.columns(arrangement: arrangement, present: Side.required + [.frontEdge]),
                       [[.sideLeft], [.frontEdge, .front, .back], [.sideRight]])
        // An arrangement that lacks a view every controller has is not used.
        XCTAssertEqual(WindowLayout.columns(arrangement: [[.front], [.back]], present: Side.required), WindowLayoutStore.defaultColumns)
        XCTAssertEqual(WindowLayout.columns(arrangement: [], present: Side.required), WindowLayoutStore.defaultColumns)
    }

    func testEveryControllersPageDrawsTheSharedArrangement() throws {
        let (e, o, w) = try pair()
        XCTAssertEqual(w.arrangement, WindowLayoutStore.defaultColumns)
        XCTAssertEqual(e.viewColumns, [[.sideLeft], [.front, .back], [.sideRight]], "the Envision's bundled layout has no arrangement of its own: it draws the shared one")
        XCTAssertEqual(o.viewColumns, e.viewColumns)
        // The Omega's bundled drawing keeps its own `viewColumns` in its file; it no longer decides.
        XCTAssertNotNil(try omegaDrawing().viewColumns)
        w.setColumns([[.front], [.sideLeft, .sideRight], [.back]])
        XCTAssertEqual(e.viewColumns, [[.front], [.sideLeft, .sideRight], [.back]])
        XCTAssertEqual(try omegaDrawing().columns, [[.sideLeft], [.front, .back], [.sideRight]], "(its own field is another arrangement)")
        XCTAssertEqual(o.viewColumns, e.viewColumns)
    }

    func testAControllerWithEdgePicturesDrawsThemByTheDefaultRuleAndTheOthersDoNot() throws {
        let w = shared()
        let plain = EditableLayout(layout: try omegaDrawing(), store: LayoutStore(files: DeviceFiles.device("omega").inFolder(root)), windowLayout: w)
        let edged = EditableLayout(layout: withEdges(try omegaDrawing()), store: LayoutStore(files: DeviceFiles.device("omega").inFolder(root)), windowLayout: w)
        XCTAssertEqual(plain.viewColumns, [[.sideLeft], [.front, .back], [.sideRight]])
        XCTAssertEqual(edged.viewColumns, [[.sideLeft], [.frontEdge, .front, .back, .backEdge], [.sideRight]])
    }

    // MARK: A move on one page is a move on every page

    func testAMoveOnOneControllersPageChangesTheOthers() throws {
        let (e, o, w) = try pair()
        e.begin()
        e.moveView(.back, dx: -1, dy: 0)                         // Bottom leaves the Top's column to the left: its own column
        XCTAssertEqual(e.viewColumns, [[.sideLeft, .back], [.front], [.sideRight]])
        XCTAssertEqual(o.viewColumns, e.viewColumns, "the Omega's page draws it at once")
        XCTAssertEqual(WindowLayout(store: w.store).arrangement, e.viewColumns, "and it is saved: another start reads it")
        // And the other way round.
        o.begin()
        o.moveView(.sideRight, dx: -1, dy: 0)
        XCTAssertEqual(e.viewColumns, o.viewColumns)
        XCTAssertEqual(e.viewColumns.flatMap { $0 }.count, 4)
        o.cancel()
        e.cancel()
    }

    func testAMoveDoesNotTouchEitherControllersOwnFile() throws {
        let (e, o, _) = try pair()
        let envisionBefore = e.layout, omegaBefore = o.layout
        e.begin()
        e.moveView(.sideLeft, dx: 1, dy: 0)
        e.setViewColumns([[.front], [.back], [.sideLeft], [.sideRight]])
        e.autosaveNow()
        XCTAssertEqual(e.layout, envisionBefore, "the layout (and its `viewColumns` field) is untouched")
        XCTAssertEqual(o.layout, omegaBefore)
        XCTAssertEqual(e.layout?.viewColumns, envisionBefore?.viewColumns)
        e.lock()
        let written = try XCTUnwrap(e.store.load())
        XCTAssertEqual(written.viewColumns, envisionBefore?.viewColumns, "an older build still reads the field as it was")
    }

    func testTheViewsMenuPresetsSetTheSharedArrangement() throws {
        let (e, o, w) = try pair()
        e.begin()
        e.setViewColumns([[.sideLeft], [.front], [.back], [.sideRight]])
        XCTAssertEqual(o.viewColumns, [[.sideLeft], [.front], [.back], [.sideRight]])
        XCTAssertEqual(w.arrangement, [[.sideLeft], [.front], [.back], [.sideRight]])
        e.setViewColumns([[.sideLeft], [.front], [.back], [.sideRight]])
        XCTAssertEqual(e.editor.undoStack.count, 1, "the same arrangement again is no step")
        e.cancel()
    }

    func testUndoPutsTheArrangementBackOnEveryPage() throws {
        let (e, o, w) = try pair()
        e.begin()
        let start = w.arrangement
        e.moveView(.back, dx: -1, dy: 0)
        XCTAssertEqual(e.editor.undoStack.count, 1, "a move is one step")
        e.moveView(.sideLeft, dx: 1, dy: 0)
        XCTAssertEqual(e.editor.undoStack.count, 2, "even within the autosave's 0.4 s")
        XCTAssertTrue(e.canUndoEdit)
        let afterFirst = [[Side.sideLeft, .back], [.front], [.sideRight]]
        e.undoEdit()
        XCTAssertEqual(o.viewColumns, afterFirst, "one step back, on the Omega's page too")
        e.undoEdit()
        XCTAssertEqual(o.viewColumns, start)
        XCTAssertEqual(WindowLayout(store: w.store).arrangement, start, "and in the file")
        XCTAssertFalse(e.canUndoEdit)
    }

    func testAnUndoOfALabelEditLeavesTheSharedArrangementAlone() throws {
        let (e, o, w) = try pair()
        e.begin()
        let start = w.arrangement
        e.updateControl("a") { $0.labelX = 0.2 }
        e.editor.closeUndoBurst()
        e.moveView(.back, dx: -1, dy: 0)
        e.undoEdit()                                    // the move
        XCTAssertEqual(w.arrangement, start)
        o.begin()
        o.moveView(.sideRight, dx: -1, dy: 0)           // another controller's move, after the Envision's
        let theirs = w.arrangement
        XCTAssertNotEqual(theirs, start)
        e.undoEdit()                                    // the label: this step holds no arrangement
        XCTAssertNil(e.layout?.control(id: "a")?.labelX)
        XCTAssertEqual(w.arrangement, theirs, "the other controller's move stays")
        e.cancel(); o.cancel()
    }

    func testCancelPutsTheArrangementBackAndDoneKeepsIt() throws {
        let (e, o, w) = try pair()
        let start = w.arrangement
        e.begin()
        e.moveView(.back, dx: -1, dy: 0)
        XCTAssertNotEqual(w.arrangement, start)
        e.cancel()
        XCTAssertEqual(w.arrangement, start)
        XCTAssertEqual(o.viewColumns, [[.sideLeft], [.front, .back], [.sideRight]])
        o.begin()
        o.moveView(.back, dx: -1, dy: 0)
        o.lock()
        XCTAssertEqual(e.viewColumns, [[.sideLeft, .back], [.front], [.sideRight]], "Done keeps it, for every controller")
        XCTAssertEqual(WindowLayout(store: w.store).arrangement, w.arrangement)
    }

    func testBackupsOfTheArrangementKeepOneCopyPerSessionAndRestoreIsPossible() throws {
        let (e, _, w) = try pair()
        let first = w.arrangement
        e.begin()
        e.moveView(.back, dx: -1, dy: 0)
        e.moveView(.sideLeft, dx: 1, dy: 0)
        XCTAssertEqual(w.store.backups().count, 1, "the first change of a session keeps the file as it was; the later ones none")
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: w.store.backups()[0])) as? [String: [[String]]],
                       ["viewColumns": first.map { $0.map(\.rawValue) }])
        e.lock()
        e.begin()
        e.moveView(.sideRight, dx: -1, dy: 0)
        XCTAssertEqual(w.store.backups().count, 2, "the next session keeps one more")
        e.cancel()
    }

    func testViewsAMoveCannotSeeKeepTheirPlace() {
        let old: [[Side]] = [[.sideLeft], [.frontEdge, .front, .back, .backEdge], [.sideRight]]
        // A controller with no edge pictures moves Bottom to the left.
        let new: [[Side]] = [[.back], [.sideLeft], [.front], [.sideRight]]
        XCTAssertEqual(WindowLayout.merging(hiddenFrom: old, into: new), [[.back, .backEdge], [.sideLeft], [.frontEdge, .front], [.sideRight]],
                       "Front goes before Top and Back after Bottom, where they were beside them")
        XCTAssertEqual(WindowLayout.merging(hiddenFrom: [[.sideLeft], [.front, .back], [.sideRight]], into: [[.sideLeft], [.front, .back], [.sideRight]]),
                       [[.sideLeft], [.front, .back], [.sideRight]], "nothing hidden, nothing added")
        XCTAssertEqual(WindowLayout.merging(hiddenFrom: [[.frontEdge]], into: [[.front]]), [[.front], [.frontEdge]], "alone in its column: a column of its own")
    }

    func testAMoveOnAControllerWithoutEdgesKeepsTheEdgeViewsOfTheArrangement() throws {
        let w = shared()
        let edged = EditableLayout(layout: withEdges(try omegaDrawing()), store: LayoutStore(files: DeviceFiles.device("omega").inFolder(root)), windowLayout: w)
        let plain = EditableLayout(layout: try envisionDrawing(), store: LayoutStore(files: DeviceFiles.envision.inFolder(root), lights: .bundled), windowLayout: w)
        edged.setViewColumns([[.sideLeft], [.back, .front, .backEdge], [.frontEdge], [.sideRight]])
        XCTAssertEqual(plain.viewColumns, [[.sideLeft], [.back, .front], [.sideRight]])
        plain.moveView(.sideRight, dx: -1, dy: 0)
        XCTAssertEqual(plain.viewColumns, [[.sideLeft], [.sideRight, .back, .front]])
        XCTAssertEqual(w.arrangement, [[.sideLeft], [.sideRight, .back, .front, .backEdge], [.frontEdge]],
                       "the edge views are still in the arrangement, beside the views they were with")
        XCTAssertEqual(edged.viewColumns.flatMap { $0 }.count, 6)
    }

    // MARK: Pages

    private func place(_ view: some View, size: CGSize = CGSize(width: 1100, height: 760)) -> NSHostingView<AnyView> {
        let hosting = NSHostingView(rootView: AnyView(view.frame(width: size.width, height: size.height)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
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

    private func omegaPage(window: WindowLayout, folder: URL? = nil) -> ListedDevice {
        let folder = folder ?? root!
        let files = DeviceFiles.device("omega").inFolder(folder)
        let stores = ListedMappingStores(files: files, mapping: MappingStore(files: files),
                                         profiles: ProfilesStore(url: folder.appendingPathComponent("envision-pro-profiles.json")), state: .forDevice(files))
        return ListedDevice(description: omegaDescription, layout: ControlLayout.loadBundled(forDevice: "omega"), mappingStores: stores,
                            layoutStore: LayoutStore(files: files), windowLayout: window)
    }

    func testTheOmegasPageRedrawsWhenAViewIsMovedOnTheEnvisionsPage() throws {
        let suite = UserDefaults(suiteName: "gdhub-shared-window-\(UUID().uuidString)")!
        let w = shared()
        let omega = omegaPage(window: w)
        let envision = EditableLayout(layout: try envisionDrawing(), store: LayoutStore(files: DeviceFiles.envision.inFolder(root), lights: .bundled), windowLayout: w)
        let host = place(ListedDeviceScreen(device: omega).defaultAppStorage(suite))
        let before = try picture(host)
        envision.begin()
        envision.moveView(.back, dx: -1, dy: 0)
        let after = try picture(host)
        XCTAssertNotEqual(before, after, "the Omega's views moved with no touch on its own page")
        // The same page opened with that arrangement already saved looks the same.
        let other = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-shared-window-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: other) }
        XCTAssertNotEqual(WindowLayoutStore(root: other).write(w.arrangement, backup: false), .failed)
        let freshWindow = WindowLayout(store: WindowLayoutStore(root: other))
        XCTAssertEqual(freshWindow.arrangement, w.arrangement)
        XCTAssertEqual(after, try picture(place(ListedDeviceScreen(device: omegaPage(window: freshWindow, folder: other)).defaultAppStorage(suite))))
        envision.cancel()
    }

    private func segmentLabels(in host: NSView) -> [[String]] {
        var out: [[String]] = []
        func walk(_ v: NSView) {
            if let c = v as? NSSegmentedControl { out.append((0..<c.segmentCount).map { c.label(forSegment: $0) ?? "" }) }
            v.subviews.forEach(walk)
        }
        walk(host)
        return out
    }

    func testAPageShowsTheEdgeTabsAndViewsOnlyWhenTheLayoutHasThePictures() throws {
        let suite = UserDefaults(suiteName: "gdhub-shared-window-\(UUID().uuidString)")!
        let w = shared()
        let files = DeviceFiles.device("omega").inFolder(root)
        func page(_ drawing: ControlLayout) -> ListedDevice {
            let stores = ListedMappingStores(files: files, mapping: MappingStore(files: files),
                                             profiles: ProfilesStore(url: root.appendingPathComponent("envision-pro-profiles.json")), state: .forDevice(files))
            return ListedDevice(description: omegaDescription, layout: drawing, mappingStores: stores, layoutStore: LayoutStore(files: files), windowLayout: w)
        }
        let plain = place(ListedDeviceScreen(device: page(try omegaDrawing())).defaultAppStorage(suite))
        XCTAssertTrue(segmentLabels(in: plain).contains(["All", "Top", "Bottom", "Sides"]), "\(segmentLabels(in: plain))")
        let plainPicture = try picture(plain)
        let edged = place(ListedDeviceScreen(device: page(withEdges(try omegaDrawing()))).defaultAppStorage(suite))
        XCTAssertTrue(segmentLabels(in: edged).contains(["All", "Top", "Bottom", "Front", "Back", "Sides"]), "\(segmentLabels(in: edged))")
        let edgedPicture = try picture(edged)
        XCTAssertNotEqual(edgedPicture, plainPicture, "two more views are drawn")
        // A saved edge tab on a controller without the picture falls back to All.
        let key = "listedDrawingTab.omega"
        suite.set("frontEdge", forKey: key)
        let stale = place(ListedDeviceScreen(device: page(try omegaDrawing())).defaultAppStorage(suite))
        suite.removeObject(forKey: key)
        XCTAssertEqual(try picture(stale), plainPicture)
        // And the tab of an edge view draws that view alone.
        suite.set("backEdge", forKey: key)
        let only = place(ListedDeviceScreen(device: page(withEdges(try omegaDrawing()))).defaultAppStorage(suite))
        XCTAssertNotEqual(try picture(only), edgedPicture, "fewer views are drawn")
    }
}
