import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// The page of a listed controller during a listening Developer run, laid out in a real hosting view at the app's default window size and a
/// small one (owner, 2026-12-05: after a few steps of "Omega 2" the whole window stopped drawing: the sidebar blank, the page's text in the
/// title bar, the Developer bar gone). The session is the real one with the real "omega-every-control" row, driven by the fakes of
/// `ListeningTestSupport`; nothing touches a device or the GDHub data folder.
@MainActor
final class ListedPageLayoutTests: XCTestCase {
    private typealias F = ListenFixtures
    private var work: URL!
    private var host: ListedDevice!
    private var session: DevSession!
    private var tap: FakeRawTap!
    private var suite: UserDefaults!
    private var windows: [NSWindow] = []

    override func setUp() async throws {
        try await super.setUp()
        work = try XCTUnwrap(MappingStore.testSupportDirectory).appendingPathComponent("listed-page-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let name = "gdhub-listed-page-\(UUID().uuidString)"
        suite = UserDefaults(suiteName: name)!
        suite.set(true, forKey: DeveloperSetting.key)
    }

    override func tearDown() async throws {
        for w in windows { w.contentView = nil }
        windows = []
        session?.shutDown()
        session = nil
        host = nil
        try? FileManager.default.removeItem(at: work)
        try await super.tearDown()
    }

    // MARK: A run to look at

    private func driver() -> DriverManager {
        let plist = work.appendingPathComponent("agent-\(UUID().uuidString).plist")
        FileManager.default.createFile(atPath: plist.path, contents: Data("x".utf8))
        let shell = FakeShell()
        shell.respond = { _ in (0, LaunchctlSamples.running) }
        return DriverManager(mode: .inApp, dext: RecordingDext(), agent: EngineAgent(shell: shell, installedPlistURL: plist),
                             embeddedBuild: "17", arguments: [])
    }

    /// The Omega's page with Developer mode on and the "Every control, one by one" row selected (not started).
    /// `drawing` false: a listed device with no bundled layout (the page then shows the step's words where a drawing would be).
    private func makeHost(drawing: Bool = true) throws {
        let scripts = work.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        host = drawing ? ListedDevice(description: DeviceRegistry.listed[0]) : ListedDevice(description: DeviceRegistry.listed[0], layout: nil)
        host.driverForDeveloper = driver()
        let defaults = UserDefaults(suiteName: "gdhub-listed-page-session-\(UUID().uuidString)")!
        let reports = work.appendingPathComponent("reports", isDirectory: true)
        let path = RecordingPathControl()
        host.developerSessionFactory = { [unowned self] listed, driver in
            DevSession(listed: listed, driver: driver, defaults: defaults, templateFolder: scripts, reportDirectory: reports,
                       pathControl: path,
                       rawTapFactory: { match, first in let t = FakeRawTap(match: match, firstSource: first); self.tap = t; return t },
                       usbWatcherFactory: { vendor in FakeUSBWatcher(vendorId: vendor) })
        }
        XCTAssertTrue(host.beginDeveloper())
        session = try XCTUnwrap(host.dev)
        session.selectedTemplateID = "omega-every-control"
    }

    private func pause(_ ms: Int) async { try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }

    /// Waits (up to `seconds`) for a condition of the session that the pump and the live strip publish.
    private func until(_ what: String, seconds: Double = 5, _ ok: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !ok(), Date() < end { await pause(20) }
        XCTAssertTrue(ok(), "timed out waiting for: \(what)")
    }

    /// Starts the run, answers the two questions and skips on to `step` (0-based); with `press` a press of Button 2 is on the wire
    /// in that step, so its "Seen this step" list has a line and the rows of the steps before it are in the table.
    private func run(toStep step: Int, press: Bool = true, drawing: Bool = true) async throws {
        try makeHost(drawing: drawing)
        session.start()
        XCTAssertTrue(session.isRunning, session.hint ?? "")
        tap.attach(F.interface(src: 0))
        for i in 0..<step {
            if i < 2 { session.answer(i == 0 ? "Off" : "No") } else { session.skip() }
        }
        await until("step \(step) is current") { self.session.currentStepIndex == step }
        guard press else { return }
        // Reports at rest, then one press of Button 2 and its release, 4 ms apart as on the wire.
        for n in 0..<120 {
            tap.report(F.moving(n) { if (40..<80).contains(n) { $0[8] |= 0x20 } })
            await pause(4)
        }
        await until("the press is listed under 'Seen this step'") {
            (self.session.live?.listen?.seen ?? []).contains { $0.contains("went on") }
        }
    }

    /// The same, to the last step with every earlier row in the table.
    private func runToLastStep() async throws {
        try makeHost()
        session.start()
        tap.attach(F.interface(src: 0))
        let last = (session.resolvedSteps.count) - 1
        for i in 0..<last {
            if i < 2 { session.answer(i == 0 ? "Off" : "No") } else { session.skip() }
        }
        await until("the last step is current") { self.session.currentStepIndex == last }
        for n in 0..<120 {
            tap.report(F.moving(n) { if (40..<80).contains(n) { $0[8] |= 0x20 } })
            await pause(4)
        }
    }

    // MARK: Hosting

    private struct Placed {
        var host: NSHostingView<AnyView>
        var window: NSWindow
    }

    /// The page in a window of the given size: the sidebar list and the detail like `RootView`'s split view, or the detail alone.
    private func place<V: View>(_ view: V, width: CGFloat, height: CGFloat) -> Placed {
        let root = AnyView(view.defaultAppStorage(suite))
        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.contentView = hosting
        window.setContentSize(NSSize(width: width, height: height))
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        windows.append(window)
        return Placed(host: hosting, window: window)
    }

    private func split(width: CGFloat, height: CGFloat) -> Placed {
        let device = host!
        return place(NavigationSplitView {
            List { Section("Devices") { ListedDeviceRow(device: device).tag(device.id) } }
                .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } detail: {
            ListedDeviceScreen(device: device)
        }, width: width, height: height)
    }

    private func detail(width: CGFloat, height: CGFloat) -> Placed {
        place(ListedDeviceScreen(device: host).frame(width: width, height: height), width: width, height: height)
    }

    private func settle(_ p: Placed) {
        for _ in 0..<3 { p.host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    }

    private func allSubviews(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(allSubviews) }

    private func frame(of view: NSView, in root: NSView) -> CGRect { root.convert(view.bounds, from: view) }

    /// The result table's frame from the top of the host (nil while the page has no table).
    private func tableFrame(_ p: Placed) -> CGRect? {
        guard let table = allSubviews(p.host).first(where: { $0 is NSTableView }) else { return nil }
        // The table's own frame is its whole document (every row); the scroll view around it is what is on the page.
        var f = frame(of: table.enclosingScrollView ?? table, in: p.host)
        if !p.host.isFlipped { f.origin.y = p.host.bounds.height - f.maxY }
        return f
    }

    // MARK: The checks

    /// The whole page laid out twice gives the same thing, is finite and inside the window, and asks for no more height than the
    /// default window has (the bug: 2522 pt, taller than any screen, which pushed the window's top above the screen).
    private func assertSane(_ p: Placed, _ label: String, requested: CGSize, file: StaticString = #filePath, line: UInt = #line) {
        settle(p)
        let first = (p.host.fittingSize, p.window.contentMinSize, tableFrame(p), p.window.contentView?.frame.size)
        settle(p)
        let second = (p.host.fittingSize, p.window.contentMinSize, tableFrame(p), p.window.contentView?.frame.size)
        XCTAssertEqual(first.0, second.0, "\(label): laying out twice gives the same fitting size", file: file, line: line)
        XCTAssertEqual(first.1, second.1, "\(label): ... and the same minimum size", file: file, line: line)
        XCTAssertEqual(first.2, second.2, "\(label): ... and the same table frame", file: file, line: line)
        XCTAssertEqual(first.3, second.3, "\(label): ... and the window does not keep growing", file: file, line: line)
        let fit = p.host.fittingSize
        XCTAssertTrue(fit.width.isFinite && fit.height.isFinite, "\(label): fitting size is finite", file: file, line: line)
        XCTAssertLessThanOrEqual(fit.width, requested.width + 0.5, "\(label): not wider than the window: \(fit)", file: file, line: line)
        let minSize = p.window.contentMinSize
        XCTAssertLessThanOrEqual(minSize.width, requested.width, "\(label): minimum width \(minSize.width)", file: file, line: line)
        XCTAssertLessThanOrEqual(minSize.height, Self.defaultWindowHeight,
                                 "\(label): the page's minimum height \(minSize.height) is more than the default window's", file: file, line: line)
        let content = p.window.contentView?.frame.size ?? .zero
        XCTAssertLessThanOrEqual(content.height, max(requested.height, minSize.height) + Self.titleBarAllowance, "\(label): the window was not made taller than it has to be: \(content)", file: file, line: line)
        if let table = tableFrame(p) {
            XCTAssertGreaterThanOrEqual(table.minY, 0, "\(label): the table is not above the top edge", file: file, line: line)
            XCTAssertLessThanOrEqual(table.maxY, content.height + 0.5, "\(label): the table is inside the window: \(table) in \(content)", file: file, line: line)
        }
    }

    static let defaultWindowHeight: CGFloat = 860
    /// The split view's title bar inset that the offscreen window adds to the content height.
    static let titleBarAllowance: CGFloat = 40
    private let sizes: [CGSize] = [CGSize(width: 1200, height: 860), CGSize(width: 900, height: 600)]

    func testTheRunAtStepSixWithAPressAndFiveRowsLaysOutAndSettles() async throws {
        try await run(toStep: 5)
        XCTAssertGreaterThanOrEqual(session.rows.count, 5)
        XCTAssertTrue((session.live?.listen?.seen ?? []).contains { $0.contains("went on") })
        for size in sizes {
            assertSane(split(width: size.width, height: size.height), "split \(Int(size.width))x\(Int(size.height))", requested: size)
            assertSane(detail(width: size.width - 220, height: size.height), "detail \(Int(size.width))x\(Int(size.height))",
                       requested: CGSize(width: size.width - 220, height: size.height))
        }
    }

    func testTheLastStepWithEveryEarlierRowLaysOutAndSettles() async throws {
        try await runToLastStep()
        XCTAssertEqual(session.rows.count, session.resolvedSteps.count - 1)
        XCTAssertTrue(session.isRunning)
        for size in sizes {
            assertSane(split(width: size.width, height: size.height), "last step \(Int(size.width))x\(Int(size.height))", requested: size)
        }
    }

    func testTheFinishedRunWithAllFiftyFourRowsLaysOutAndSettles() async throws {
        try await runToLastStep()
        session.skip()
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.rows.count, 54)
        for size in sizes {
            assertSane(split(width: size.width, height: size.height), "finished \(Int(size.width))x\(Int(size.height))", requested: size)
        }
    }

    /// Content taller than the window is cut at the bottom, never at the top: the Developer panel keeps its place (a plain centred VStack
    /// pushed the panel's top above the window edge). Checked on a host forced much shorter than the page's minimum so that nothing grows
    /// to make room; the text box of the step's question sits in the panel, an AppKit view whose place can be read.
    func testAnOverflowingPageKeepsItsPanelAtTheTop() async throws {
        try await run(toStep: 0, press: false)
        await until("the first question is open") { self.session.ask != nil }
        let host = NSHostingView(rootView: AnyView(ListedDeviceScreen(device: self.host).defaultAppStorage(suite)))
        host.sizingOptions = []
        for height in [300.0, 200.0] {
            host.frame = NSRect(x: 0, y: 0, width: 948, height: height)
            for _ in 0..<3 { host.layoutSubtreeIfNeeded() }
            let field = try XCTUnwrap(allSubviews(host).first { $0 is NSTextField && ($0 as? NSTextField)?.isEditable == true },
                                      "the question's text box is in the panel")
            var f = frame(of: field, in: host)
            if !host.isFlipped { f.origin.y = host.bounds.height - f.maxY }
            XCTAssertGreaterThanOrEqual(f.minY, 0, "host \(height) pt high: the panel is not above the top edge: \(f)")
            XCTAssertLessThan(f.minY, 260, "host \(height) pt high: the panel is where the top of the page is: \(f)")
        }
    }

    // MARK: The page with the drawing (the Omega's own, bundled)

    private func stepIndex(_ id: String) throws -> Int {
        try XCTUnwrap(DevBuiltins.omegaTemplates().first { $0.id == "omega-every-control" }?.steps.firstIndex { $0.id == id }, id)
    }

    private func segmentedTabs(_ p: Placed) -> [NSSegmentedControl] {
        allSubviews(p.host).compactMap { $0 as? NSSegmentedControl }.filter { c in
            (0..<c.segmentCount).map { c.label(forSegment: $0) } == ViewTab.tabs(for: nil).map(\.title)
        }
    }

    private func snapshot(_ p: Placed, _ name: String) {
        guard let keep = ProcessInfo.processInfo.environment["GDHUB_SNAPSHOT_DIR"],
              let rep = p.host.bitmapImageRepForCachingDisplay(in: p.host.bounds) else { return }
        p.host.cacheDisplay(in: p.host.bounds, to: rep)
        try? FileManager.default.createDirectory(atPath: keep, withIntermediateDirectories: true)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: keep).appendingPathComponent("\(name).png"))
    }

    /// A page with a drawing has the view tabs and, in a run, the step's control lit on the right view; it lays out at the app's default window
    /// size and a small one with a minimum height that fits the default window, settles, and keeps the Developer panel at the top, for a step on
    /// the front, the back and the sides, with a press in it (a "Seen this step" line) and without.
    func testThePageWithTheDrawingLaysOutAndSettlesForAStepOnEachView() async throws {
        for (id, view) in [("dpad-down", "front"), ("touchpad-right", "front"), ("press-outer-left", "back"), ("l1", "sideLeft"), ("r2", "sideRight")] {
            host = nil; session = nil
            try makeHost()
            let index = try stepIndex(id)
            session.start()
            XCTAssertTrue(session.isRunning, session.hint ?? "")
            tap.attach(F.interface(src: 0))
            for i in 0..<index { if i < 2 { session.answer(i == 0 ? "Off" : "No") } else { session.skip() } }
            await until("step \(id) is current") { self.session.currentStepIndex == index }
            let want = session.resolvedSteps[index].step.shows ?? []
            XCTAssertEqual(Set(session.highlights.filter { $0.value == .wanted }.keys), Set(want), "\(id) is lit")
            XCTAssertEqual(Set(want.compactMap { c in host.layout?.control(id: c)?.view.rawValue }), [view], "\(id) is on \(view)")
            for n in 0..<120 {
                tap.report(F.moving(n) { if (40..<80).contains(n) { $0[8] |= 0x20 } })
                await pause(4)
            }
            for size in sizes {
                let p = split(width: size.width, height: size.height)
                assertSane(p, "\(id) split \(Int(size.width))x\(Int(size.height))", requested: size)
                XCTAssertEqual(segmentedTabs(p).count, 1, "\(id): the view tabs are on the page")
                XCTAssertEqual(segmentedTabs(p).first?.isEnabled, false, "\(id): a run chooses the views, the tabs wait")
                if size == sizes[0] { snapshot(p, "page-\(id)") }
            }
        }
    }

    /// Before a run the page is the drawing with its tabs enabled, and the minimum height is small.
    func testThePageWithTheDrawingBeforeARunHasEnabledTabsAndSettles() throws {
        try makeHost()
        for size in sizes {
            let p = split(width: size.width, height: size.height)
            assertSane(p, "idle \(Int(size.width))x\(Int(size.height))", requested: size)
            XCTAssertEqual(segmentedTabs(p).first?.isEnabled, true)
            if size == sizes[0] { snapshot(p, "page-idle") }
        }
    }

    /// A device with no drawing keeps the page it had: the step's words where the drawing would be, no tabs.
    func testAPageWithNoDrawingKeepsTheWordsAndHasNoTabs() async throws {
        try await run(toStep: 5, drawing: false)
        XCTAssertNil(host.layout)
        for size in sizes {
            let p = split(width: size.width, height: size.height)
            assertSane(p, "no drawing \(Int(size.width))x\(Int(size.height))", requested: size)
            XCTAssertEqual(segmentedTabs(p).count, 0)
        }
    }

    /// The words' own minimum height does not depend on how much the step has seen (the bug: 1634 pt for a press with its lines).
    func testTheWordsOfTheStepHaveABoundedMinimumHeight() async throws {
        try await run(toStep: 5)
        let p = place(DevListenWords(session: session), width: 600, height: 400)
        settle(p)
        XCTAssertLessThan(p.window.contentMinSize.height, 260, "words min height \(p.window.contentMinSize.height)")
        XCTAssertLessThan(p.host.fittingSize.height, 260)
    }

    /// The listening strip too (its moved line wraps without limit otherwise).
    func testTheListenStripHasABoundedMinimumHeight() async throws {
        try await run(toStep: 5)
        let p = place(DevListenStrip(session: session), width: 600, height: 400)
        settle(p)
        XCTAssertLessThan(p.window.contentMinSize.height, 140, "strip min height \(p.window.contentMinSize.height)")
    }
}
