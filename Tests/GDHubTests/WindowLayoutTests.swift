import XCTest
@testable import GDHub

/// O7i-3 S3: the views are titled Top and Bottom (stored raw values unchanged); Front and Back are optional edge views that exist only for a layout
/// with pictures for them; and the arrangement of the views in the window is one shared setting (`window-layout.json`) for every controller. Every file
/// lives in a throw-away folder of its own; nothing here touches the real data folder.
@MainActor
final class WindowLayoutTests: XCTestCase {
    private typealias Side = ControlLayout.Side
    private var root: URL!
    private var fm: FileManager { .default }

    override func setUp() {
        root = fm.temporaryDirectory.appendingPathComponent("gdhub-window-layout-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? fm.removeItem(at: root) }

    private var store: WindowLayoutStore { WindowLayoutStore(root: root) }
    private func envisionStore() -> LayoutStore { LayoutStore(files: DeviceFiles.envision.inFolder(root), lights: .bundled) }
    private func omegaStore() -> LayoutStore { LayoutStore(files: DeviceFiles.device("omega").inFolder(root)) }
    private func envisionDrawing() throws -> ControlLayout { try XCTUnwrap(LayoutStore.envision.loadFromBundle()) }
    private func omegaDrawing() throws -> ControlLayout { try XCTUnwrap(ControlLayout.loadBundled(forDevice: "omega")) }

    /// A drawing with the two optional edge pictures (placeholders: the file names need not exist).
    private func withEdges(_ base: ControlLayout, front: Bool = true, back: Bool = true) -> ControlLayout {
        var l = base
        if front { l.images.frontEdge = ControlLayout.ImageInfo(file: "edge-front.png", width: 800, height: 200) }
        if back { l.images.backEdge = ControlLayout.ImageInfo(file: "edge-back.png", width: 800, height: 200) }
        return l
    }

    // MARK: Names

    func testTheViewsAreTitledTopAndBottomAndTheStoredNamesAreUnchanged() {
        XCTAssertEqual(Side.front.title, "Top")
        XCTAssertEqual(Side.back.title, "Bottom")
        XCTAssertEqual(Side.sideLeft.title, "Left side")
        XCTAssertEqual(Side.sideRight.title, "Right side")
        XCTAssertEqual(Side.frontEdge.title, "Front")
        XCTAssertEqual(Side.backEdge.title, "Back")
        XCTAssertEqual(Side.allCases.map(\.rawValue), ["front", "back", "sideLeft", "sideRight", "frontEdge", "backEdge"])
        XCTAssertEqual(ViewTab.front.rawValue, "front")
        XCTAssertEqual(ViewTab.back.rawValue, "back")
    }

    func testTheEnvisionsFileIsByteForByteWhatItWasAfterASave() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/layouts")
        let names = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }
        XCTAssertFalse(names.isEmpty)
        for name in names {
            let original = try Data(contentsOf: dir.appendingPathComponent(name))
            let layout = try JSONDecoder().decode(ControlLayout.self, from: original)
            XCTAssertEqual(layout.presentSides, Side.required, name)
            let written = try LayoutStore.encode(layout)
            XCTAssertEqual(written, original, "\(name): decoded and written again, byte for byte")
            let text = try XCTUnwrap(String(data: written, encoding: .utf8))
            XCTAssertFalse(text.contains("frontEdge") || text.contains("backEdge"), name)
        }
        // And through a store: save then read the file.
        let e = envisionStore()
        let drawing = try envisionDrawing()
        XCTAssertTrue(e.save(drawing))
        XCTAssertEqual(try Data(contentsOf: e.userLayoutURL), try LayoutStore.encode(drawing))
        XCTAssertFalse(try XCTUnwrap(String(data: Data(contentsOf: e.userLayoutURL), encoding: .utf8)).contains("Edge"))
    }

    // MARK: Edge views in a layout

    func testALayoutWithoutEdgePicturesHasFourViewsAndNoEdgeTabs() throws {
        for l in [try envisionDrawing(), try omegaDrawing()] {
            XCTAssertEqual(l.presentSides, Side.required)
            XCTAssertNil(l.images.picture(for: .frontEdge))
            XCTAssertNil(l.images.picture(for: .backEdge))
            XCTAssertEqual(ViewTab.tabs(for: l).map(\.title), ["All", "Top", "Bottom", "Sides"])
        }
    }

    func testEdgePicturesDecodeAndEncode() throws {
        let l = withEdges(try omegaDrawing())
        let data = try LayoutStore.encode(l)
        let back = try JSONDecoder().decode(ControlLayout.self, from: data)
        XCTAssertEqual(back, l)
        XCTAssertEqual(back.images.frontEdge, ControlLayout.ImageInfo(file: "edge-front.png", width: 800, height: 200))
        XCTAssertEqual(back.presentSides, [.front, .back, .sideLeft, .sideRight, .frontEdge, .backEdge])
        XCTAssertEqual(back.images.info(for: .backEdge).aspectRatio, 4)
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("\"frontEdge\"") && text.contains("\"backEdge\""))
        // One edge only.
        let one = withEdges(try omegaDrawing(), back: false)
        XCTAssertEqual(one.presentSides, [.front, .back, .sideLeft, .sideRight, .frontEdge])
        XCTAssertFalse(try XCTUnwrap(String(data: LayoutStore.encode(one), encoding: .utf8)).contains("backEdge"))
    }

    func testControlsCanSitOnAnEdgeView() throws {
        var l = withEdges(try omegaDrawing())
        l.updateZoneItem("lt") { $0.view = .frontEdge }
        let back = try JSONDecoder().decode(ControlLayout.self, from: LayoutStore.encode(l))
        XCTAssertEqual(back.control(id: "lt")?.view, .frontEdge)
        XCTAssertEqual(back.geometry(of: try XCTUnwrap(back.control(id: "lt"))).imageSize, CGSize(width: 800, height: 200))
        XCTAssertEqual(back.framedWidth(for: .frontEdge), 800)
    }

    func testTabsAndCaptionsAppearOnlyForViewsWithPictures() throws {
        let base = try omegaDrawing()
        XCTAssertEqual(ViewTab.tabs(for: withEdges(base)).map(\.title), ["All", "Top", "Bottom", "Front", "Back", "Sides"], "in this order")
        XCTAssertEqual(ViewTab.tabs(for: withEdges(base, back: false)).map(\.title), ["All", "Top", "Bottom", "Front", "Sides"])
        XCTAssertEqual(ViewTab.tabs(for: withEdges(base, front: false)).map(\.title), ["All", "Top", "Bottom", "Back", "Sides"])
        // A saved edge tab on a controller without that picture is All; one it has stays.
        XCTAssertEqual(ViewTab.resolved("frontEdge", for: base), .all)
        XCTAssertEqual(ViewTab.resolved("frontEdge", for: withEdges(base)), .frontEdge)
        XCTAssertEqual(ViewTab.resolved("nonsense", for: base), .all)
        XCTAssertEqual(ViewTab.resolved("back", for: base), .back)
        XCTAssertEqual(ViewTab.visibleColumns(tab: .frontEdge, editing: false, devRunning: false, devFocus: [], guidedLearn: false), [[.frontEdge]])
        XCTAssertEqual(ViewTab.visibleColumns(tab: .backEdge, editing: false, devRunning: false, devFocus: [], guidedLearn: false), [[.backEdge]])
        // The view captions are the sides' titles (the page prints `side.title`).
        XCTAssertEqual(withEdges(base).presentSides.map(\.title), ["Top", "Bottom", "Left side", "Right side", "Front", "Back"])
        XCTAssertEqual(base.presentSides.map(\.title), ["Top", "Bottom", "Left side", "Right side"])
    }

    func testTheOwnArrangementOfALayoutNeedsOnlyItsPresentViews() throws {
        var l = try omegaDrawing()
        l.viewColumns = [["sideLeft"], ["front", "back"], ["sideRight"]]
        XCTAssertEqual(l.columns, [[.sideLeft], [.front, .back], [.sideRight]])
        var e = withEdges(l)
        XCTAssertEqual(e.columns, ControlLayout.defaultViewColumns, "an arrangement that lacks a present view is not used")
        e.viewColumns = [["sideLeft"], ["frontEdge", "front", "back", "backEdge"], ["sideRight"]]
        XCTAssertEqual(e.columns, [[.sideLeft], [.frontEdge, .front, .back, .backEdge], [.sideRight]])
    }

    // MARK: The shared arrangement: file, migration, default

    func testWithNoFileAndNoEnvisionLayoutTheDefaultIsMadeAndSaved() throws {
        XCTAssertFalse(fm.fileExists(atPath: store.fileURL.path))
        XCTAssertEqual(store.load(), [[.sideLeft], [.front, .back], [.sideRight]])
        XCTAssertEqual(WindowLayoutStore.defaultColumns, [[.sideLeft], [.front, .back], [.sideRight]])
        XCTAssertTrue(fm.fileExists(atPath: store.fileURL.path), "it exists from now on")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any]
        XCTAssertEqual(json?["viewColumns"] as? [[String]], [["sideLeft"], ["front", "back"], ["sideRight"]], "raw values")
        XCTAssertEqual(store.fileURL, root.appendingPathComponent("window-layout.json"))
    }

    func testItIsMadeFromTheEnvisionsSavedArrangement() throws {
        var saved = try envisionDrawing()
        saved.viewColumns = [["front", "sideLeft"], ["back"], ["sideRight"]]
        let e = envisionStore()
        XCTAssertTrue(e.save(saved))
        let envisionBytes = try Data(contentsOf: e.userLayoutURL)
        XCTAssertEqual(store.load(), [[.front, .sideLeft], [.back], [.sideRight]], "what the owner arranged")
        XCTAssertTrue(fm.fileExists(atPath: store.fileURL.path))
        XCTAssertEqual(try Data(contentsOf: e.userLayoutURL), envisionBytes, "the Envision's file is read, never changed")
        XCTAssertEqual(try envisionStore().load()?.viewColumns, [["front", "sideLeft"], ["back"], ["sideRight"]], "its own field stays")
    }

    func testAnEnvisionFileWithNoUsableArrangementGivesTheDefault() throws {
        var saved = try envisionDrawing()
        saved.viewColumns = [["front"], ["back"]]                 // not all four views
        XCTAssertTrue(envisionStore().save(saved))
        XCTAssertEqual(store.load(), WindowLayoutStore.defaultColumns)
        saved.viewColumns = nil                                    // the Envision never arranged them
        try? fm.removeItem(at: store.fileURL)
        XCTAssertTrue(envisionStore().save(saved))
        XCTAssertEqual(store.load(), WindowLayoutStore.defaultColumns)
    }

    func testOnceTheFileExistsTheEnvisionsFieldIsIgnored() throws {
        XCTAssertEqual(store.load(), WindowLayoutStore.defaultColumns)
        var saved = try envisionDrawing()
        saved.viewColumns = [["front", "sideLeft"], ["back"], ["sideRight"]]
        XCTAssertTrue(envisionStore().save(saved))
        XCTAssertEqual(store.load(), WindowLayoutStore.defaultColumns)
    }

    func testAnUnreadableFileIsKeptAndReplaced() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: store.fileURL)
        XCTAssertEqual(store.load(), WindowLayoutStore.defaultColumns)
        let kept = try fm.contentsOfDirectory(atPath: store.backupsURL.path)
        XCTAssertEqual(kept.filter { $0.hasPrefix("unreadable ") }.count, 1)
        XCTAssertEqual(try Data(contentsOf: store.backupsURL.appendingPathComponent(try XCTUnwrap(kept.first))), Data("{ not json".utf8))
        XCTAssertNotNil(try? JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)), "the file is good again")
    }

    func testBackupsRotateAndTheFileKeepsTheLast() throws {
        // 48 different arrangements: the 24 orders of the four views in one column each, then the same with an edge view added.
        func perms(_ a: [Side]) -> [[Side]] {
            a.count <= 1 ? [a] : a.indices.flatMap { i in perms(Array(a[..<i] + a[(i + 1)...])).map { [a[i]] + $0 } }
        }
        let all = perms(Side.required).map { $0.map { [$0] } }
        let arrangements = all + all.map { $0 + [[Side.frontEdge]] }
        XCTAssertEqual(Set(arrangements.map { $0.flatMap { $0 }.map(\.rawValue) }).count, 48)
        XCTAssertEqual(store.write(arrangements[0], backup: true), .written(backedUp: false), "the first write has nothing to back up")
        for a in arrangements.dropFirst() { XCTAssertEqual(store.write(a, backup: true), .written(backedUp: true)) }
        XCTAssertEqual(store.backups().count, WindowLayoutStore.backupsKept)
        XCTAssertEqual(WindowLayoutStore.backupsKept, 40)
        XCTAssertEqual(store.write(arrangements.last!, backup: true), .unchanged, "an unchanged arrangement writes nothing and keeps no backup")
        XCTAssertEqual(store.backups().count, 40)
        XCTAssertEqual(store.write(arrangements[0], backup: false), .written(backedUp: false), "no backup when it is not asked for")
        XCTAssertEqual(store.backups().count, 40)
        XCTAssertEqual(store.load(), arrangements[0])
    }
}
