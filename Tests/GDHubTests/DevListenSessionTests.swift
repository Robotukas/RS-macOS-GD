import XCTest
@testable import GDHub

/// A listening run on a listed controller's session (docs/plans/omega-plan.md §8): the tap and the USB watcher open at Start and close at the
/// end, at Stop, at termination and when the mode is switched off; the run never calls the input-path control, never reads or opens the pad
/// reader and never takes a lease. The tap and the watcher are fakes; the folders are throw-away ones. Nothing touches a device.
@MainActor
final class DevListenSessionTests: XCTestCase {
    private typealias F = ListenFixtures
    private var other: DeviceDescription { DeviceRegistry.listed[0] }
    private var work: URL!
    private var hosts: [ListedDevice] = []
    private var sessions: [DevSession] = []
    private var taps: [FakeRawTap] = []
    private var watchers: [FakeUSBWatcher] = []
    private var usbTaps: [FakeUSBInterfaceTap] = []
    private let path = RecordingPathControl()

    override func setUp() async throws {
        try await super.setUp()
        work = try XCTUnwrap(MappingStore.testSupportDirectory).appendingPathComponent("listen-session-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for s in sessions { s.shutDown() }
        sessions = []
        hosts = []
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

    private func session(_ steps: [DevStep], usbInterfaces: [DevUSBInterfaceMatch]? = nil) throws -> DevSession {
        let dir = work.appendingPathComponent("scripts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let t = F.template(steps, usbInterfaces: usbInterfaces)
        try t.encoded().write(to: dir.appendingPathComponent("\(t.id).json"))
        let host = ListedDevice(description: other)
        hosts.append(host)
        let s = DevSession(listed: host, driver: driver(), defaults: UserDefaults(suiteName: "gdhub-listen-\(UUID().uuidString)")!,
                           templateFolder: dir, reportDirectory: work.appendingPathComponent("reports", isDirectory: true),
                           pathControl: path,
                           rawTapFactory: { [unowned self] match, first in
                               let t = FakeRawTap(match: match, firstSource: first); self.taps.append(t); return t },
                           usbWatcherFactory: { [unowned self] vendor in
                               let w = FakeUSBWatcher(vendorId: vendor); self.watchers.append(w); return w },
                           usbInterfaceTapFactory: { [unowned self] match, first in
                               let t = FakeUSBInterfaceTap(match: match, firstSource: first); self.usbTaps.append(t); return t })
        sessions.append(s)
        // The Omega's own built-in rows come first in its list; the run under test is the local one.
        s.selectedTemplateID = t.id
        return s
    }

    private func pause(_ ms: Int) async { try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }

    private func readReport(_ s: DevSession) throws -> DevRunReport {
        let url = try XCTUnwrap(s.lastReportURL, "a report is written")
        return try XCTUnwrap(DevRunReport.decode(try Data(contentsOf: url)))
    }

    // MARK: Opening and closing

    func testStartOpensTheTapAndTheWatcherForTheTemplatesMatchAndStopClosesThem() async throws {
        let s = try session([F.ask("q1"), F.listen("l", seconds: 1)])
        XCTAssertFalse(s.isListeningTapOpen, "nothing is open before Start")
        XCTAssertTrue(taps.isEmpty)
        s.start()
        XCTAssertTrue(s.isRunning)
        XCTAssertTrue(s.isListeningTapOpen)
        let tap = try XCTUnwrap(taps.first)
        XCTAssertEqual(taps.count, 1)
        XCTAssertEqual(tap.starts, 1)
        XCTAssertEqual(tap.match, DevMatch(vendorId: 0x1b1c, productIds: [0x3a29, 0x3a2a], usagePages: [0x0001, 0xff42]))
        XCTAssertEqual(tap.firstSource, 0)
        let watcher = try XCTUnwrap(watchers.first)
        XCTAssertEqual(watcher.vendorId, 0x1b1c)
        XCTAssertEqual(watcher.starts, 1)
        XCTAssertEqual(s.isListeningRun, true)

        tap.attach(F.interface(src: 0))
        watcher.emit(DevUSBObservation(arrived: true, present: true, vendorId: 0x1b1c, productId: 0x3a29, productString: F.productName, bcdDevice: 0x402,
                                       interfaces: [DevUSBInterfaceClass(number: 0, interfaceClass: 3, subClass: 0, interfaceProtocol: 0)]))
        s.answer("Nothing changed")
        for n in 0..<60 {
            tap.report(F.moving(n) { if n == 30 { $0[8] |= 0x20 } })
            await pause(4)
        }
        s.stop()
        XCTAssertFalse(s.isRunning)
        XCTAssertFalse(s.isListeningTapOpen)
        XCTAssertEqual(tap.stops, 1)
        XCTAssertEqual(watcher.stops, 1)
        XCTAssertEqual(path.calls, [], "a listening run never calls the input-path control")

        let report = try readReport(s)
        XCTAssertFalse(report.complete)
        XCTAssertEqual(report.requestedPath, "none")
        XCTAssertEqual(report.effectivePath, "none")
        XCTAssertEqual(report.header.device, other.id)
        XCTAssertEqual(report.header.usbDevice?.productId, "0x3a29")
        XCTAssertEqual(report.header.padIdentity, "", "no pad was read")
        XCTAssertEqual(report.steps[0].attempts.last?.answer, "Nothing changed")
        let heard = try XCTUnwrap(report.steps[1].attempts.last)
        XCTAssertEqual(heard.verdict, .invalid("stopped"), "stopped in its window; what was heard is kept")
        XCTAssertGreaterThan(heard.deviceSummary?.first?.reports ?? 0, 0)
        XCTAssertEqual(report.steps[0].attempts.last?.usbEvents?.first?.event, "present", "the watcher's first look is in the first step")
        XCTAssertTrue(report.steps.flatMap(\.attempts).contains { $0.interfaceEvents?.contains { $0.event == "attached" } == true })
        XCTAssertTrue(s.rows.count >= 1, "the result table has its rows")
    }

    func testTheTapIsClosedWhenTheRunEndsByItself() async throws {
        let s = try session([F.ask("q1"), F.ask("q2")])
        s.start()
        XCTAssertTrue(s.isListeningTapOpen)
        s.answer("Nothing changed")
        XCTAssertTrue(s.isListeningTapOpen, "the run is not over")
        s.answer("Not sure")
        XCTAssertFalse(s.isRunning)
        XCTAssertFalse(s.isListeningTapOpen)
        XCTAssertEqual(taps[0].stops, 1)
        XCTAssertEqual(watchers[0].stops, 1)
        XCTAssertTrue(try readReport(s).complete)
        XCTAssertEqual(path.calls, [])
    }

    func testTerminationWritesTheReportAndClosesTheTap() async throws {
        let s = try session([F.ask("q1"), F.ask("q2")])
        s.start()
        s.answer("Nothing changed")
        s.finishForTermination()
        XCTAssertFalse(s.isRunning)
        XCTAssertFalse(s.isListeningTapOpen)
        XCTAssertEqual(taps[0].stops, 1)
        let report = try readReport(s)
        XCTAssertFalse(report.complete)
        XCTAssertTrue(report.notes.contains { $0.contains("quit") })
        XCTAssertEqual(path.calls, [])
    }

    func testSwitchingTheModeOffClosesTheTapAndStopsTheRun() async throws {
        let s = try session([F.ask("q1"), F.ask("q2")])
        s.start()
        s.answer("Nothing changed")
        s.shutDown()
        XCTAssertFalse(s.isListeningTapOpen)
        XCTAssertEqual(taps[0].stops, 1)
        XCTAssertEqual(watchers[0].stops, 1)
        XCTAssertNotNil(s.lastReportURL)
    }

    func testOnlyOneTapPerRunAndANewTapForAContinuedRunWithFreshSourceNumbers() async throws {
        let s = try session([F.ask("q1"), F.ask("q2")])
        s.start()
        s.start()
        XCTAssertEqual(taps.count, 1, "a second Start while running opens nothing")
        taps[0].attach(F.interface(src: 0))
        taps[0].attach(F.interface(src: 1))
        s.answer("Nothing changed")
        s.stop()
        XCTAssertFalse(s.isListeningTapOpen)
        s.continueRun()
        XCTAssertEqual(taps.count, 2)
        XCTAssertTrue(s.isListeningTapOpen)
        XCTAssertEqual(taps[1].firstSource, 2, "the numbers go on where the first tap stopped")
        s.answer("Not sure")
        XCTAssertFalse(s.isListeningTapOpen)
        XCTAssertEqual(path.calls, [])
    }

    func testNothingOpensBeforeStartAndAListeningRowHasNoBlock() throws {
        let s = try session([F.ask("q")])
        XCTAssertNil(s.startBlockReason)
        XCTAssertEqual(s.pathsNote, "Listening only")
        XCTAssertTrue(taps.isEmpty)
        XCTAssertFalse(s.isListeningRun)
    }

    // MARK: A window in real time

    func testAListenStepRecordsAWindowOfRealReports() async throws {
        let s = try session([F.listen("l", seconds: 1, ready: 0)])
        s.start()
        let tap = taps[0]
        tap.attach(F.interface(src: 0))
        for n in 0..<400 {
            tap.report(F.moving(n) { if n == 100 { $0[8] |= 0x20 } })
            await pause(4)
            if !s.isRunning { break }
        }
        XCTAssertFalse(s.isRunning, "the one-second window ended by itself")
        XCTAssertFalse(s.isListeningTapOpen)
        let report = try readReport(s)
        XCTAssertTrue(report.complete)
        let a = try XCTUnwrap(report.steps[0].attempts.last)
        guard case .recorded(let text) = a.verdict else { return XCTFail("\(a.verdict)") }
        XCTAssertTrue(text.contains("press"), text)
        XCTAssertGreaterThan(a.deviceReports?.count ?? 0, 5)
        XCTAssertEqual(s.rows.first?.verdict, .recorded(text))
        XCTAssertEqual(path.calls, [])
    }

    // MARK: The USB-interface listener

    func testARowWithoutUSBInterfacesOpensNoUSBInterfaceListener() throws {
        let s = try session([F.ask("q1"), F.ask("q2")])
        s.start()
        XCTAssertTrue(usbTaps.isEmpty)
        XCTAssertFalse(s.isUSBInterfaceTapOpen)
        s.stop()
    }

    func testARowWithUSBInterfacesOpensTheListenerWithTheTapAndClosesItAtStop() async throws {
        let s = try session([F.ask("q1"), F.listen("l", seconds: 1)], usbInterfaces: [F.xinputMatch])
        XCTAssertFalse(s.isUSBInterfaceTapOpen)
        s.start()
        XCTAssertTrue(s.isUSBInterfaceTapOpen)
        let usb = try XCTUnwrap(usbTaps.first)
        XCTAssertEqual(usbTaps.count, 1)
        XCTAssertEqual(usb.starts, 1)
        XCTAssertEqual(usb.firstSource, DevUSBInterfaceTap.firstSource)
        XCTAssertEqual(usb.match.usbInterfaces, [F.xinputMatch])
        XCTAssertEqual(taps.count, 1, "the HID tap opens as before")
        usb.attach(F.xinputInterface(src: 1000))
        usb.note("USB interface 5 (class 255/93/1) of 1B1C:3A2A could not be opened: nope (x 1).")
        s.answer("Nothing changed")
        for n in 0..<60 {
            usb.report(src: 1000, F.xinputPacket(buttons: n == 30 ? 0x1000 : 0, lt: UInt8(n)))
            await pause(4)
        }
        s.stop()
        XCTAssertFalse(s.isUSBInterfaceTapOpen)
        XCTAssertEqual(usb.stops, 1)
        XCTAssertEqual(taps[0].stops, 1)
        XCTAssertEqual(path.calls, [])
        let report = try readReport(s)
        XCTAssertTrue(report.notes.contains { $0.contains("could not be opened") })
        let heard = try XCTUnwrap(report.steps[1].attempts.last)
        XCTAssertTrue(heard.deviceSummary?.contains { $0.src == 1000 && $0.id == 0 } == true)
        XCTAssertEqual(report.header.usbDevice?.interfaces.first?.usbInterface?.endpointAddress, 0x84)
        XCTAssertTrue(report.steps.flatMap(\.attempts).contains { $0.interfaceEvents?.contains { $0.interfaceNumber == 5 } == true })
    }

    func testTheListenerClosesWhenTheRunEndsAtTerminationAndWhenTheModeIsSwitchedOff() async throws {
        let ends = try session([F.ask("q1")], usbInterfaces: [F.xinputMatch])
        ends.start()
        ends.answer("Nothing changed")
        XCTAssertFalse(ends.isRunning)
        XCTAssertFalse(ends.isUSBInterfaceTapOpen)
        XCTAssertEqual(usbTaps[0].stops, 1)

        let quits = try session([F.ask("q1"), F.ask("q2")], usbInterfaces: [F.xinputMatch])
        quits.start()
        quits.finishForTermination()
        XCTAssertFalse(quits.isUSBInterfaceTapOpen)
        XCTAssertEqual(usbTaps[1].stops, 1)

        let off = try session([F.ask("q1"), F.ask("q2")], usbInterfaces: [F.xinputMatch])
        off.start()
        off.shutDown()
        XCTAssertFalse(off.isUSBInterfaceTapOpen)
        XCTAssertEqual(usbTaps[2].stops, 1)
    }

    func testTheListenersNumbersGoOnWhereTheFirstRunStopped() async throws {
        let s = try session([F.ask("q1"), F.ask("q2")], usbInterfaces: [F.xinputMatch])
        s.start()
        usbTaps[0].attach(F.xinputInterface(src: 1000))
        usbTaps[0].attach(F.xinputInterface(src: 1001))
        s.answer("Nothing changed")
        s.stop()
        s.continueRun()
        XCTAssertEqual(usbTaps.count, 2)
        XCTAssertEqual(usbTaps[1].firstSource, 1002)
        s.answer("Not sure")
        XCTAssertEqual(usbTaps[1].stops, 1)
    }
}
