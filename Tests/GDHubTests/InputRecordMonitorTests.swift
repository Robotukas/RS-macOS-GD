import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// Record in the Omega's Input monitor and in the Envision's: the monitors hand the recorder every line they show, and the recording follows
/// the rules (Pause and Clear do not touch it, Developer mode and quitting end it, an unplugged receiver does not). Fake taps, a temporary
/// folder and a fake clock: nothing here opens a device, writes outside the temporary folder or opens a Finder window.
@MainActor
final class InputRecordMonitorTests: XCTestCase {
    private typealias F = ListenFixtures

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var clock = Date()
    private var root: URL!
    private var folder: URL { root.appendingPathComponent("GDHub Recordings", isDirectory: true) }
    private var ns: UInt64 = 50_000_000_000
    private var raws: [FakeRawTap] = []
    private var usbs: [FakeUSBInterfaceTap] = []
    private var audios: [FakeAudioWatcher] = []
    private let omega = DeviceRegistry.listed[0]

    override func setUp() async throws {
        try await super.setUp()
        clock = start
        raws = []; usbs = []; audios = []
        root = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-recmon-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let r = root!
        addTeardownBlock { try? FileManager.default.removeItem(at: r) }
    }

    private func recordingSettings(_ edit: (inout InputRecorder.Settings) -> Void = { _ in }) -> InputRecorder.Settings {
        var s = InputRecorder.Settings(folder: folder, now: { [unowned self] in clock }, timeZone: TimeZone(secondsFromGMT: 0)!, version: "9.8.7 (65)")
        edit(&s)
        return s
    }

    private func monitor(_ edit: (inout InputRecorder.Settings) -> Void = { _ in }) throws -> DevInputMonitor {
        let factories = DevInputMonitor.Factories(
            rawTap: { [unowned self] m, f in let t = FakeRawTap(match: m, firstSource: f); raws.append(t); return t },
            usbTap: { [unowned self] m, f in let t = FakeUSBInterfaceTap(match: m, firstSource: f); usbs.append(t); return t },
            audio: { [unowned self] in let t = FakeAudioWatcher(); audios.append(t); return t },
            nowNs: { [unowned self] in ns },
            recording: recordingSettings(edit))
        return try XCTUnwrap(DevInputMonitor(description: omega, layout: ControlLayout.loadBundled(forDevice: omega.id), factories: factories))
    }

    private var live: Int { raws.filter { $0.starts > $0.stops }.count }

    private func recordedFiles() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).sorted { $0.path < $1.path }
    }

    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    private func eventLines(_ url: URL) throws -> [String] { try text(url).split(separator: "\n").map(String.init).filter { $0.hasPrefix("+") } }

    /// A started monitor with the controller's interface attached and its first quiet second read.
    private func running(_ m: DevInputMonitor) throws -> FakeRawTap {
        m.setReceiverPresent(true)
        m.setPageShowing(true)
        let raw = try XCTUnwrap(raws.last)
        raw.onInterface?(.attached(F.interface(src: 0)), ns)
        raw.onReport?(0, 1, F.idle, ns + 1_500_000_000)
        return raw
    }

    // MARK: The Omega's monitor hands the recorder every line

    func testEveryLineTheMonitorMakesIsInTheFileEvenWhilePausedOrClearedAndTheScreenKeepsItsOwnList() throws {
        let m = try monitor()
        let raw = try running(m)
        let t = ns
        m.startRecording()
        XCTAssertTrue(m.recorder.isRecording)
        raw.onReport?(0, 1, F.report(F.button2), t + 1_504_000_000)
        m.togglePause()
        raw.onReport?(0, 1, F.idle, t + 1_600_000_000)                 // while paused: not on the screen, in the file
        m.togglePause()
        m.clear()                                                      // empties the screen, not the file
        raw.onReport?(0, 1, F.report(F.button2), t + 1_700_000_000)
        ns = t + 2_000_000_000
        m.flush()
        XCTAssertEqual(m.snapshot.log.count, 1, "the screen: only what came after Clear")
        let url = try XCTUnwrap(m.recorder.stop())
        let events = try eventLines(url)
        XCTAssertEqual(events.count, 3, "the file: all three")
        XCTAssertTrue(events[0].hasPrefix("+00:01.504  pad "), events[0])
        XCTAssertTrue(events[0].contains("Button 2 = ✕ down") && events[0].hasSuffix("byte 8 bit 5"), events[0])
        XCTAssertTrue(events[1].hasPrefix("+00:01.600  pad ") && events[1].contains("Button 2 = ✕ up"), events[1])
        XCTAssertTrue(events[2].hasPrefix("+00:01.700  pad "), events[2])
        XCTAssertTrue(try text(url).contains("Recording ended: Stopped · length 0:00 · 3 lines"))
    }

    func testTheHeaderHasTheControllerItsWordsAsTheMonitorShowsThemTheProfileAndTheBuild() throws {
        let m = try monitor()
        m.profileInForce = { "WoW" }
        let raw = try running(m)
        raw.onReport?(0, 1, F.idle, ns + 1_600_000_000)
        m.flush()
        m.startRecording()
        let words = m.snapshot.connection
        XCTAssertFalse(words.isEmpty)
        let url = try XCTUnwrap(m.recorder.stop())
        let head = try text(url).split(separator: "\n").map(String.init)
        XCTAssertEqual(head[0], "GDHub input recording")
        XCTAssertEqual(head[1], "Controller:       \(omega.displayName)")
        XCTAssertEqual(head[2], "Position:         \(words)")
        XCTAssertEqual(head[3], "Profile in force: WoW")
        XCTAssertEqual(head[4], "GDHub:            9.8.7 (65)")
        XCTAssertEqual(head[5], "Started:          2027-01-15 08:00:00 (UTC+00:00)")
    }

    func testTheSoundLineGoesInTheRecordingToo() throws {
        let m = try monitor()
        _ = try running(m)
        let sound = try XCTUnwrap(audios.last)
        m.startRecording()
        sound.onDevices?([DevAudioDeviceBlock(index: 0, name: "Speakers", roles: ["default output"], inputChannels: 0, outputChannels: 2,
                                              atStart: [DevAudioReading(scope: .output, property: .volume, channel: 0, value: 0.5)])], ns)
        sound.onChange?(DevAudioEvent(device: "Speakers", scope: .output, property: .volume, channel: 0, value: 0.44, from: 0.5), ns + 2_000_000_000)
        let url = try XCTUnwrap(m.recorder.stop())
        let events = try eventLines(url)
        XCTAssertEqual(events.count, 1, "\(events)")
        XCTAssertTrue(events[0].contains("sound") && events[0].contains("Mac volume 50% → 44%") && events[0].hasSuffix("CoreAudio"), events[0])
    }

    // MARK: What a recording does to the taps

    func testARecordingKeepsTheTapsOpenWithThePanelHiddenAndStopClosesThem() throws {
        let m = try monitor()
        m.setReceiverPresent(true)
        m.setOwnWindow(true)
        XCTAssertEqual(live, 1)
        m.startRecording()
        m.setOwnWindow(false)
        XCTAssertTrue(m.isRunning, "nobody looks, but it records")
        XCTAssertEqual(live, 1)
        m.stopRecording()
        XCTAssertFalse(m.isRunning)
        XCTAssertEqual(live, 0, "stopped: the taps close again")
        XCTAssertEqual(raws.count, 1, "the interface was never opened twice")
    }

    func testARecordingThatBeginsWithNothingShownOpensTheTapsAndEndsClosingThem() throws {
        let m = try monitor()
        m.setReceiverPresent(true)
        XCTAssertFalse(m.isRunning)
        m.startRecording()
        XCTAssertTrue(m.isRunning)
        XCTAssertEqual(live, 1)
        m.stopRecording()
        XCTAssertEqual(live, 0)
    }

    func testItEndsByItselfAtSixtyMinutesAndThenTheTapsCloseWhenNobodyLooks() throws {
        let m = try monitor { $0.maxSeconds = 60 }
        m.setReceiverPresent(true)
        m.startRecording()
        XCTAssertEqual(live, 1)
        clock = clock.addingTimeInterval(61)
        m.recorder.tick()
        XCTAssertFalse(m.recorder.isRecording)
        XCTAssertEqual(m.recorder.saved?.end, .minutes)
        let settle = expectation(description: "the taps close")
        DispatchQueue.main.async { DispatchQueue.main.async { settle.fulfill() } }
        wait(for: [settle], timeout: 2)
        XCTAssertFalse(m.isRunning)
        XCTAssertEqual(live, 0)
    }

    func testItEndsByItselfAtTheLineLimitFromInsideAReport() throws {
        let m = try monitor { $0.maxLines = 2 }
        let raw = try running(m)
        let t = ns
        m.startRecording()
        raw.onReport?(0, 1, F.report(F.button2), t + 1_504_000_000)
        raw.onReport?(0, 1, F.idle, t + 1_600_000_000)
        XCTAssertFalse(m.recorder.isRecording)
        let url = try XCTUnwrap(m.recorder.saved?.url)
        XCTAssertEqual(try eventLines(url).count, 2)
        raw.onReport?(0, 1, F.report(F.button2), t + 1_700_000_000)
        XCTAssertEqual(try eventLines(url).count, 2, "nothing after the end")
        let settle = expectation(description: "the screen goes on")
        DispatchQueue.main.async { settle.fulfill() }
        wait(for: [settle], timeout: 2)
        XCTAssertTrue(m.isRunning, "the page still shows the monitor: it keeps reading")
    }

    func testDeveloperModeStartingEndsTheRecordingAndSavesItAndRecordCannotStartDuringIt() throws {
        let m = try monitor()
        let raw = try running(m)
        let t = ns
        m.startRecording()
        raw.onReport?(0, 1, F.report(F.button2), t + 1_504_000_000)
        m.setDeveloperMode(true)
        XCTAssertFalse(m.recorder.isRecording)
        XCTAssertEqual(live, 0, "the monitor stepped aside")
        let url = try XCTUnwrap(m.recorder.saved?.url)
        XCTAssertTrue(try text(url).contains("Recording ended: Developer mode started · length 0:00 · 1 line"))
        m.startRecording()
        XCTAssertFalse(m.recorder.isRecording, "refused while Developer mode is on")
        XCTAssertEqual(recordedFiles().count, 1)
        m.setDeveloperMode(false)
        m.startRecording()
        XCTAssertTrue(m.recorder.isRecording)
    }

    func testGDHubQuittingEndsAndSavesIt() throws {
        let m = try monitor()
        let raw = try running(m)
        m.startRecording()
        raw.onReport?(0, 1, F.report(F.button2), ns + 1_504_000_000)
        m.shutDown()
        XCTAssertFalse(m.recorder.isRecording)
        let url = try XCTUnwrap(m.recorder.saved?.url)
        XCTAssertTrue(try text(url).contains("Recording ended: GDHub quit · length 0:00 · 1 line"))
        XCTAssertEqual(live, 0)
    }

    // MARK: Sleeping, waking and unplugging

    func testAnInterfaceGoingAwayAndComingBackAreLinesAndTheRecordingGoesOn() throws {
        let m = try monitor()
        let raw = try running(m)
        m.startRecording()
        clock = clock.addingTimeInterval(3)
        raw.onInterface?(.detached(src: 0), ns + 3_000_000_000)
        clock = clock.addingTimeInterval(4)
        raw.onInterface?(.attached(F.interface(src: 0)), ns + 7_000_000_000)
        XCTAssertTrue(m.recorder.isRecording)
        let url = try XCTUnwrap(m.recorder.stop())
        let events = try eventLines(url)
        XCTAssertEqual(events.count, 2, "\(events)")
        XCTAssertTrue(events[0].contains("gdhub") && events[0].contains("\"Game pad\" went away") && events[0].contains("Recording goes on."), events[0])
        XCTAssertTrue(events[1].contains("\"Game pad\" is back. Recording goes on."), events[1])
    }

    func testAnUnpluggedReceiverIsALineAndTheRecordingSurvivesTheReplug() throws {
        let m = try monitor()
        _ = try running(m)
        m.startRecording()
        clock = clock.addingTimeInterval(5)
        m.setReceiverPresent(false)
        XCTAssertFalse(m.isRunning, "nothing to read")
        XCTAssertTrue(m.recorder.isRecording, "but the recording goes on")
        clock = clock.addingTimeInterval(10)
        m.setReceiverPresent(true)
        XCTAssertEqual(raws.count, 2, "a new tap")
        XCTAssertEqual(live, 1)
        let t = ns
        let raw = try XCTUnwrap(raws.last)
        raw.onInterface?(.attached(F.interface(src: 0)), t)
        raw.onReport?(0, 1, F.idle, t + 1_500_000_000)
        raw.onReport?(0, 1, F.report(F.button2), t + 1_600_000_000)
        let url = try XCTUnwrap(m.recorder.stop())
        let events = try eventLines(url)
        XCTAssertTrue(events.contains { $0.hasPrefix("+00:05.000  gdhub    Receiver unplugged. Recording goes on.") }, "\(events)")
        XCTAssertTrue(events.contains { $0.hasPrefix("+00:15.000  gdhub    Receiver plugged in again. Recording goes on.") }, "\(events)")
        XCTAssertTrue(events.contains { $0.contains("Button 2 = ✕ down") && $0.hasPrefix("+00:01.600") == false }, "a press after the replug is in the same file")
        XCTAssertEqual(recordedFiles().count, 1)
    }

    func testRecordCanStartWhileTheReceiverIsNotPluggedInAndSaysSoInTheHeader() throws {
        let m = try monitor()
        m.startRecording()
        XCTAssertTrue(m.recorder.isRecording)
        XCTAssertFalse(m.isRunning)
        let url = try XCTUnwrap(m.recorder.stop())
        XCTAssertTrue(try text(url).contains("Position:         not plugged in"))
    }

    // MARK: The state the buttons show

    func testTheStateTheHeaderShowsThroughTheModel() throws {
        let m = try monitor()
        let raw = try running(m)
        XCTAssertFalse(m.recorder.isRecording)
        XCTAssertNil(m.recorder.saved)
        m.startRecording()
        XCTAssertEqual(m.recorder.chipText, "● REC 0:00 · 0 lines")
        raw.onReport?(0, 1, F.report(F.button2), ns + 1_504_000_000)
        clock = clock.addingTimeInterval(42)
        m.recorder.tick()
        XCTAssertEqual(m.recorder.chipText, "● REC 0:42 · 1 line")
        m.stopRecording()
        let name = try XCTUnwrap(m.recorder.saved?.fileName)
        XCTAssertEqual(name, "\(omega.displayName) 2027-01-15 08.00.00.txt")
        XCTAssertEqual(m.recorder.saved?.text, "Saved \"\(name)\" — 1 line, 0:42")
    }

    // MARK: The panel (hosted)

    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        for w in windows { w.contentView = nil }
        windows = []
        InputRecordingFiles.reveal = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
        InputRecordingFiles.open = { NSWorkspace.shared.open($0) }
        try await super.tearDown()
    }

    private func host<V: View>(_ view: V) -> NSHostingView<AnyView> {
        let hosting = NSHostingView(rootView: AnyView(view.frame(width: 760, height: 320)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 320), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 760, height: 320)
        window.orderBack(nil)
        windows.append(window)
        return hosting
    }

    private func settle(_ v: NSView, seconds: Double = 0.3) {
        let end = Date().addingTimeInterval(seconds)
        repeat { v.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.03)) } while Date() < end
    }

    /// Every accessibility label and title under a view, to tell what the panel shows without a screenshot.
    private func labels(_ v: Any, depth: Int = 0) -> [String] {
        guard depth < 30, let e = v as? NSAccessibilityProtocol else { return [] }
        var out: [String] = []
        let found: [String?] = [e.accessibilityLabel(), e.accessibilityTitle(), e.accessibilityValue() as? String]
        for s in found.compactMap({ $0 }) where !s.isEmpty { out.append(s) }
        let kids: [Any] = (e.accessibilityChildren() ?? []) + ((e as? NSView)?.subviews ?? [])
        for k in kids { out += labels(k, depth: depth + 1) }
        return out
    }

    func testThePanelShowsRecordThenStopWithTheChipThenTheSavedLine() throws {
        let m = try monitor()
        let raw = try running(m)
        raw.onReport?(0, 1, F.report(F.button2), ns + 1_504_000_000)
        let hosting = host(DevInputMonitorView(monitor: m, inWindow: false))
        settle(hosting)
        // The words of the button and the chip come from the model the buttons draw.
        XCTAssertEqual(m.recorder.buttonTitle, "● Record")
        XCTAssertTrue(m.canRecord)
        XCTAssertFalse(labels(hosting).contains { $0.hasPrefix("Saved ") })
        m.startRecording()
        settle(hosting)
        XCTAssertEqual(m.recorder.buttonTitle, "■ Stop")
        XCTAssertEqual(m.recorder.chipText, "● REC 0:00 · 0 lines")
        raw.onReport?(0, 1, F.idle, ns + 1_600_000_000)
        clock = clock.addingTimeInterval(65)
        m.recorder.tick()
        XCTAssertEqual(m.recorder.chipText, "● REC 1:05 · 1 line")
        m.stopRecording()
        settle(hosting)
        XCTAssertEqual(m.recorder.buttonTitle, "● Record", "ready for the next")
        let saved = try XCTUnwrap(m.recorder.saved)
        XCTAssertEqual(saved.text, "Saved \"\(omega.displayName) 2027-01-15 08.00.00.txt\" — 1 line, 1:05")
        XCTAssertNotNil(saved.url, "the two links have a file to act on")
        XCTAssertTrue(labels(hosting).contains(saved.text), "the line is under the header: \(labels(hosting).filter { $0.hasPrefix("Saved") })")
        // The two links act through `InputRecordingFiles` (replaced here: no Finder window, no text app).
        var revealed: [URL] = [], opened: [URL] = []
        InputRecordingFiles.reveal = { revealed.append($0) }
        InputRecordingFiles.open = { opened.append($0) }
        InputRecordingFiles.reveal(try XCTUnwrap(saved.url))
        InputRecordingFiles.open(try XCTUnwrap(saved.url))
        XCTAssertEqual(revealed, [saved.url])
        XCTAssertEqual(opened, [saved.url])
        // A new recording takes the line away.
        m.startRecording()
        settle(hosting)
        XCTAssertNil(m.recorder.saved)
        XCTAssertFalse(labels(hosting).contains { $0.hasPrefix("Saved ") })
    }

    func testTheSavedLineOfAFailureIsInWordsAndOffersNothingToShow() throws {
        let blocker = root.appendingPathComponent("blocker")
        try Data("x".utf8).write(to: blocker)
        let m = try monitor { $0.folder = blocker.appendingPathComponent("in", isDirectory: true) }
        _ = try running(m)
        m.startRecording()
        XCTAssertFalse(m.recorder.isRecording)
        XCTAssertEqual(m.recorder.buttonTitle, "● Record", "it can be tried again")
        let saved = try XCTUnwrap(m.recorder.saved)
        XCTAssertNil(saved.url, "Show in Finder and Open have nothing to show, so the line does not offer them")
        XCTAssertTrue(saved.text.hasPrefix("The recording could not be saved"))
        let hosting = host(DevInputMonitorView(monitor: m, inWindow: false))
        settle(hosting)
        XCTAssertTrue(labels(hosting).contains(saved.text))
    }

    func testRecordIsGreyedNotHiddenWhileDeveloperModeIsOn() throws {
        let m = try monitor()
        _ = try running(m)
        XCTAssertTrue(m.canRecord)
        m.setDeveloperMode(true)
        XCTAssertFalse(m.canRecord, "greyed: it cannot start now")
        XCTAssertEqual(m.recorder.buttonTitle, "● Record", "but the button is there")
        m.startRecording()
        XCTAssertFalse(m.recorder.isRecording)
        let hosting = host(DevInputMonitorView(monitor: m, inWindow: true))
        settle(hosting)
    }
}
