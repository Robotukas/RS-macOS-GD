import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// The words of a listening step (DevListenWords) and the Developer bar's labels: bounded, and never wrapped (owner, 2026-12-05).
@MainActor
final class DevListenWordsBoundTests: XCTestCase {
    private var work: URL!
    private var sessions: [DevSession] = []
    private var hosts: [ListedDevice] = []
    private var devices: [EnvisionProDevice] = []
    private var windows: [NSWindow] = []

    override func setUp() async throws {
        try await super.setUp()
        work = try XCTUnwrap(MappingStore.testSupportDirectory).appendingPathComponent("listen-words-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for w in windows { w.contentView = nil }
        windows = []
        for s in sessions { s.shutDown() }
        sessions = []
        hosts = []
        devices = []
        try? FileManager.default.removeItem(at: work)
        try await super.tearDown()
    }

    private func driver() -> DriverManager {
        let plist = work.appendingPathComponent("agent-\(UUID().uuidString).plist")
        FileManager.default.createFile(atPath: plist.path, contents: Data("x".utf8))
        let shell = FakeShell()
        shell.respond = { _ in (0, LaunchctlSamples.running) }
        return DriverManager(mode: .inApp, dext: RecordingDext(), agent: EngineAgent(shell: shell, installedPlistURL: plist),
                             embeddedBuild: "17", arguments: [])
    }

    private func folder() throws -> URL {
        let dir = work.appendingPathComponent("scripts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func omegaSession() throws -> DevSession {
        let host = ListedDevice(description: DeviceRegistry.listed[0])
        hosts.append(host)
        let s = DevSession(listed: host, driver: driver(), defaults: UserDefaults(suiteName: "gdhub-words-\(UUID().uuidString)")!,
                           templateFolder: try folder(), reportDirectory: work.appendingPathComponent("reports"),
                           pathControl: RecordingPathControl())
        sessions.append(s)
        return s
    }

    private func envisionSession() throws -> DevSession {
        let envision = EnvisionProDevice(layout: ControlLayout.loadFromBundle(), store: MappingStore(url: work.appendingPathComponent("mapping.json")))
        devices.append(envision)
        let defaults = UserDefaults(suiteName: "gdhub-words-env-\(UUID().uuidString)")!
        let s = DevSession(device: envision, driver: driver(), reader: VirtualPadReader(),
                           pathControl: RecordingPathControl(), defaults: defaults, templateFolder: try folder(),
                           reportDirectory: work.appendingPathComponent("reports"))
        sessions.append(s)
        return s
    }

    // MARK: The words

    func testTheSeenListIsBoundedToTheNewestLines() {
        let max = DevListenWords.maxSeenLines
        let few = (1...max).map { "line \($0)" }
        XCTAssertEqual(DevListenWords.shownSeen(few), few, "a list that fits is shown whole")
        let many = (1...40).map { "line \($0)" }
        let shown = DevListenWords.shownSeen(many)
        XCTAssertEqual(shown.count, max, "never more than \(max) lines")
        XCTAssertEqual(shown.last, "line 40", "the newest line is kept")
        XCTAssertEqual(Array(shown.dropFirst()), (36...40).map { "line \($0)" })
        XCTAssertEqual(shown.first, "35 earlier lines not shown", "what is left out is said")
        XCTAssertEqual(DevListenWords.shownSeen([]), [])
    }

    func testTheWordsShowWhileAStepWaitsForItsGateAndNotWithoutARun() {
        // Before the step's first live refresh there is no live line yet: the list is still there.
        XCTAssertEqual(DevListenWords.seenLines(nil, running: true), ["Nothing moved yet."])
        var waiting = DevListenLive()
        waiting.waiting = "Waiting for the receiver's reports"
        XCTAssertEqual(DevListenWords.seenLines(waiting, running: true), ["Nothing moved yet."])
        var seen = DevListenLive()
        seen.seen = ["Button 2: went on 1 time, off 1", "Moving: bytes 16–28"]
        XCTAssertEqual(DevListenWords.seenLines(seen, running: true), seen.seen)
        XCTAssertNil(DevListenWords.seenLines(seen, running: false), "no list when no run is on")
    }

    func testTheGateWordsAreInTheLiveStateOfAWaitingStep() async throws {
        // A listening step that has not started (no receiver reports yet) is a running listening run with words to show.
        let s = try omegaSession()
        s.selectedTemplateID = "omega-every-control"
        s.start()
        XCTAssertTrue(s.isRunning)
        XCTAssertTrue(s.isListeningRun, "the page shows the words for a listening run from its first step")
        XCTAssertFalse(s.instruction.title.isEmpty)
        XCTAssertFalse(s.instruction.detail.isEmpty, "what to do is in the words")
        s.skip(); s.skip()          // the two questions
        for _ in 0..<40 where s.currentStepIndex != 2 { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(s.isRunning && s.isListeningRun)
        XCTAssertEqual(DevListenWords.seenLines(s.live?.listen, running: s.isRunning)?.isEmpty, false)
    }

    // MARK: The Developer bar

    private func place<V: View>(_ view: V, width: CGFloat) -> (NSHostingView<AnyView>, NSWindow) {
        let host = NSHostingView(rootView: AnyView(view))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = host
        window.setContentSize(NSSize(width: width, height: 400))
        windows.append(window)
        for _ in 0..<3 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.03)) }
        return (host, window)
    }

    /// The bar over every row of the controller's picker, at the width a 900 pt window leaves the page (900 less the sidebar's 220): the
    /// labels do not wrap (the bar is as high as at a wide width, not three lines taller), and its minimum width fits.
    private func checkBar(_ s: DevSession, _ name: String) {
        XCTAssertFalse(s.templates.isEmpty)
        let longest = s.templates.map { DeveloperBar.rowLabel($0, number: 99) }.max { $0.count < $1.count } ?? ""
        for e in s.templates {
            s.selectedTemplateID = e.id
            let (narrow, _) = place(DeveloperBar(session: s).frame(width: 680), width: 680)
            let (wide, _) = place(DeveloperBar(session: s).frame(width: 1600), width: 1600)
            // A row that cannot start says why in a sentence that wraps like any text; the labels are what is checked here.
            if s.startBlockReason == nil {
                XCTAssertEqual(narrow.fittingSize.height, wide.fittingSize.height, accuracy: 0.5,
                               "\(name) \"\(e.title)\": the bar is as high at 680 pt as at 1600 (no label wrapped)")
            }
            let (free, window) = place(DeveloperBar(session: s), width: 680)
            XCTAssertLessThanOrEqual(window.contentMinSize.width, 680, "\(name) \"\(e.title)\": the bar's minimum width \(window.contentMinSize.width) fits a 900 pt window")
            _ = free
        }
        XCTAssertGreaterThan(longest.count, 30, "\(name): the longest row title is among the rows checked: \(longest)")
    }

    func testTheOmegaBarKeepsItsLabelsAndReloadAt900() throws {
        try checkBar(omegaSession(), "Omega")
    }

    func testTheEnvisionBarKeepsItsLabelsAndReloadAt900() throws {
        try checkBar(envisionSession(), "Envision")
    }

    func testTheBarsPickerGivesWayBeforeTheLabelsDo() {
        XCTAssertLessThan(DeveloperBar.pickerMinWidth, 120, "the picker can be cut down to a short title")
        XCTAssertGreaterThan(DeveloperBar.pickerMaxWidth, 400, "and is wide enough for the longest row title when there is room")
    }
}
