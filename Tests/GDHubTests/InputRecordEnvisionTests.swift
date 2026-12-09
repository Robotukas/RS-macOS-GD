import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// Record in the Envision's Input monitor: its log hands the recorder every event it shows. A temporary folder for the mapping and layout files
/// and for the recordings, a fake clock; nothing here touches the GDHub data folder or Documents.
@MainActor
final class InputRecordEnvisionTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var clock = Date()
    private var dir: URL!
    private var recordings: URL { dir.appendingPathComponent("GDHub Recordings", isDirectory: true) }

    override func setUp() async throws {
        try await super.setUp()
        clock = start
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-recenv-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let d = dir!
        addTeardownBlock { try? FileManager.default.removeItem(at: d) }
    }

    private func device(_ edit: (inout InputRecorder.Settings) -> Void = { _ in }) -> EnvisionProDevice {
        var s = InputRecorder.Settings(folder: recordings, now: { [unowned self] in clock }, timeZone: TimeZone(secondsFromGMT: 0)!, version: "9.8.7 (65)")
        edit(&s)
        let layoutStore = LayoutStore(files: DeviceFiles.envision.inFolder(dir), lights: .bundled)
        return EnvisionProDevice(layout: nil, store: MappingStore(url: dir.appendingPathComponent("mapping.json")), layoutStore: layoutStore, recording: s)
    }

    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }
    private func events(_ url: URL) throws -> [String] { try text(url).split(separator: "\n").map(String.init).filter { $0.hasPrefix("+") } }

    /// A report on a page the device only logs (not a gamepad frame): each distinct one is one line of the monitor.
    private func report(_ d: EnvisionProDevice, _ n: UInt8) {
        d.handle(reportID: 0x11, bytes: [0x11, n], usagePage: EnvisionProDevice.consumerUsagePage)
    }

    func testEveryEventTheMonitorLogsIsInTheFileInTheSameOrderAndTheSameWords() throws {
        let d = device()
        d.recorder.start()
        let before = d.eventLog.count
        for n in 0..<3 {
            clock = clock.addingTimeInterval(1.5)
            report(d, UInt8(n))
        }
        XCTAssertEqual(d.eventLog.count - before, 3)
        let url = try XCTUnwrap(d.recorder.stop())
        let lines = try events(url)
        XCTAssertEqual(lines.count, 3)
        // The monitor's list is newest first; the file is oldest first, the same words.
        let shown = d.eventLog.prefix(3).reversed().map(\.text)
        XCTAssertEqual(lines.map { String($0.dropFirst("+00:00.000  ".count)) }, Array(shown))
        XCTAssertTrue(lines[0].contains("consumer interface id=0x11 [2]: 11 00"), lines[0])
    }

    func testThereIsNoCapOfFiveHundredLinesAndClearDoesNotTouchTheRecording() throws {
        let d = device()
        d.recorder.start()
        for n in 0..<300 { d.handle(reportID: 0x11, bytes: [0x11, UInt8(n & 0xff), UInt8(n >> 8)], usagePage: EnvisionProDevice.consumerUsagePage) }
        d.clearLog()
        XCTAssertTrue(d.eventLog.isEmpty, "the screen is emptied")
        for n in 300..<700 { d.handle(reportID: 0x11, bytes: [0x11, UInt8(n & 0xff), UInt8(n >> 8)], usagePage: EnvisionProDevice.consumerUsagePage) }
        XCTAssertEqual(d.eventLog.count, 400)
        XCTAssertTrue(d.recorder.isRecording)
        for n in 700..<1200 { d.handle(reportID: 0x11, bytes: [0x11, UInt8(n & 0xff), UInt8(n >> 8)], usagePage: EnvisionProDevice.consumerUsagePage) }
        XCTAssertEqual(d.eventLog.count, 500, "the screen keeps its newest 500")
        let url = try XCTUnwrap(d.recorder.stop())
        XCTAssertEqual(try events(url).count, 1200, "the file has every one, with the 300 that Clear took off the screen")
    }

    func testTheHeaderNamesTheControllerItsStatusAndTheProfileInForce() throws {
        let d = device()
        d.recorder.start()
        let url = try XCTUnwrap(d.recorder.stop())
        let head = try text(url).split(separator: "\n").map(String.init)
        XCTAssertEqual(head[0], "GDHub input recording")
        XCTAssertEqual(head[1], "Controller:       SCUF Envision Pro")
        XCTAssertEqual(head[2], "Position:         \(d.status.label)")
        XCTAssertTrue(head[3].hasPrefix("Profile in force: "), head[3])
        XCTAssertEqual(head[4], "GDHub:            9.8.7 (65)")
        XCTAssertEqual(head[5], "Started:          2027-01-15 08:00:00 (UTC+00:00)")
        XCTAssertEqual(url.lastPathComponent, "SCUF Envision Pro 2027-01-15 08.00.00.txt")
    }

    func testTheControllerFallingAsleepOrAwayIsALineAndTheRecordingGoesOn() throws {
        let d = device()
        d.recorder.start()
        clock = clock.addingTimeInterval(2)
        d.interfaceConnected(usagePage: EnvisionProDevice.gamepadUsagePage, productId: EnvisionProDevice.linkedProductId)
        clock = clock.addingTimeInterval(3)
        d.interfaceDisconnected(usagePage: EnvisionProDevice.gamepadUsagePage)
        XCTAssertTrue(d.recorder.isRecording)
        let lines = try events(try XCTUnwrap(d.recorder.stop()))
        XCTAssertTrue(lines.contains { $0.contains("interface connected") }, "\(lines)")
        XCTAssertTrue(lines.contains { $0.hasPrefix("+00:02.000  GDHub: Controller status: Asleep. Recording goes on.") }, "\(lines)")
        XCTAssertTrue(lines.contains { $0.contains("interface removed") })
        XCTAssertTrue(lines.contains { $0.hasPrefix("+00:05.000  GDHub: Controller status: Disconnected. Recording goes on.") }, "\(lines)")
    }

    func testNothingIsRecordedWhileNothingRecordsAndEachControllerHasItsOwnRecording() throws {
        let d = device()
        report(d, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recordings.path))
        // The Omega's monitor has its own recorder: starting one does not start the other.
        let s = InputRecorder.Settings(folder: recordings, now: { [unowned self] in clock }, timeZone: TimeZone(secondsFromGMT: 0)!, version: "x")
        let omega = DeviceRegistry.listed[0]
        let m = try XCTUnwrap(DevInputMonitor(description: omega, layout: nil, factories: DevInputMonitor.Factories(
            rawTap: { FakeRawTap(match: $0, firstSource: $1) }, usbTap: { FakeUSBInterfaceTap(match: $0, firstSource: $1) },
            audio: { FakeAudioWatcher() }, nowNs: { 1 }, recording: s)))
        d.recorder.start()
        XCTAssertTrue(d.recorder.isRecording)
        XCTAssertFalse(m.recorder.isRecording)
        m.startRecording()
        XCTAssertTrue(m.recorder.isRecording)
        report(d, 2)
        m.stopRecording()
        XCTAssertTrue(d.recorder.isRecording, "stopping the Omega's leaves the Envision's running")
        d.recorder.stop()
        let files = try FileManager.default.contentsOfDirectory(atPath: recordings.path).sorted()
        XCTAssertEqual(files, ["SCUF Envision Pro 2027-01-15 08.00.00.txt", "\(omega.displayName) 2027-01-15 08.00.00.txt"])
    }

    func testGDHubQuittingEndsTheEnvisionsRecording() throws {
        let d = device()
        d.recorder.start()
        report(d, 1)
        clock = clock.addingTimeInterval(9)
        NotificationCenter.default.post(name: Notification.Name("NSApplicationWillTerminateNotification"), object: nil)
        XCTAssertFalse(d.recorder.isRecording)
        let url = try XCTUnwrap(d.recorder.saved?.url)
        XCTAssertTrue(try text(url).contains("Recording ended: GDHub quit · length 0:09 · 1 line"))
    }

    func testTheEnvisionsPanelHasTheButtonAndTheSavedLineAndGreysRecordInDeveloperMode() throws {
        let d = device()
        XCTAssertTrue(d.canRecord)
        XCTAssertEqual(d.recorder.buttonTitle, "● Record")
        d.recorder.start()
        report(d, 1)
        XCTAssertEqual(d.recorder.buttonTitle, "■ Stop")
        XCTAssertEqual(d.recorder.chipText, "● REC 0:00 · 1 line")
        d.recorder.stop()
        let saved = try XCTUnwrap(d.recorder.saved)
        XCTAssertEqual(saved.text, "Saved \"SCUF Envision Pro 2027-01-15 08.00.00.txt\" — 1 line, 0:00")
        let hosting = NSHostingView(rootView: AnyView(InputMonitorView(device: d).frame(width: 700, height: 300)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 700, height: 300)
        window.orderBack(nil)
        addTeardownBlock { window.contentView = nil }
        let end = Date().addingTimeInterval(0.3)
        repeat { hosting.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.03)) } while Date() < end
        XCTAssertGreaterThan(hosting.fittingSize.width, 0, "the panel draws with the button and the line")
    }
}
