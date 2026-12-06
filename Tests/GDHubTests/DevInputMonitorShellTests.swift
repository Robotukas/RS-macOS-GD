import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// The input monitor's shell with fake taps: it reads only while somebody looks, the Developer mode is off and the receiver is there; every
/// tap is stopped otherwise, and there are never two taps of a kind at once. Nothing here opens a device or touches the GDHub data folder.
@MainActor
final class DevInputMonitorShellTests: XCTestCase {
    private typealias F = ListenFixtures

    /// The fakes the monitor was given, in the order it made them.
    @MainActor private final class World {
        var raws: [FakeRawTap] = []
        var usbs: [FakeUSBInterfaceTap] = []
        var audios: [FakeAudioWatcher] = []
        var now: UInt64 = 50_000_000_000

        var liveRaw: Int { raws.filter { $0.starts > $0.stops }.count }
        var liveUSB: Int { usbs.filter { $0.starts > $0.stops }.count }
        var liveAudio: Int { audios.filter { $0.starts > $0.stops }.count }

        func factories() -> DevInputMonitor.Factories {
            DevInputMonitor.Factories(
                rawTap: { [unowned self] m, f in let t = FakeRawTap(match: m, firstSource: f); raws.append(t); return t },
                usbTap: { [unowned self] m, f in let t = FakeUSBInterfaceTap(match: m, firstSource: f); usbs.append(t); return t },
                audio: { [unowned self] in let t = FakeAudioWatcher(); audios.append(t); return t },
                nowNs: { [unowned self] in now })
        }
    }

    private var world: World!
    private let omega = DeviceRegistry.listed[0]

    override func setUp() async throws {
        try await super.setUp()
        world = World()
    }

    private func monitor() throws -> DevInputMonitor {
        try XCTUnwrap(DevInputMonitor(description: omega, layout: ControlLayout.loadBundled(forDevice: omega.id), factories: world.factories()))
    }

    private func assertAtMostOneOfEach(_ note: String, line: UInt = #line) {
        XCTAssertLessThanOrEqual(world.liveRaw, 1, "two HID taps at once: \(note)", line: line)
        XCTAssertLessThanOrEqual(world.liveUSB, 1, "two USB-interface taps at once: \(note)", line: line)
        XCTAssertLessThanOrEqual(world.liveAudio, 1, "two sound watches at once: \(note)", line: line)
    }

    private func assertAllStopped(_ note: String, line: UInt = #line) {
        XCTAssertEqual(world.liveRaw, 0, "HID tap still open: \(note)", line: line)
        XCTAssertEqual(world.liveUSB, 0, "USB-interface tap still open: \(note)", line: line)
        XCTAssertEqual(world.liveAudio, 0, "sound watch still on: \(note)", line: line)
    }

    private func assertAllRunning(_ note: String, line: UInt = #line) {
        XCTAssertEqual(world.liveRaw, 1, note, line: line)
        XCTAssertEqual(world.liveUSB, 1, note, line: line)
        XCTAssertEqual(world.liveAudio, 1, note, line: line)
    }

    // MARK: When it reads

    func testNothingIsOpenedUntilSomebodyLooksAndTheReceiverIsThere() throws {
        let m = try monitor()
        XCTAssertFalse(m.isRunning)
        m.setPageShowing(true)
        XCTAssertFalse(m.isRunning, "the receiver is not there")
        XCTAssertTrue(world.raws.isEmpty && world.usbs.isEmpty && world.audios.isEmpty, "no tap is even made")
        m.setReceiverPresent(true)
        XCTAssertTrue(m.isRunning)
        assertAllRunning("shown, with the receiver there")
    }

    func testShownStartsTheTapsOnTheDescriptionsMatchAndHiddenStopsEveryOne() throws {
        let m = try monitor()
        m.setReceiverPresent(true)
        m.setPageShowing(true)
        let raw = try XCTUnwrap(world.raws.first), usb = try XCTUnwrap(world.usbs.first)
        XCTAssertEqual(raw.match.vendorId, 0x1b1c)
        XCTAssertEqual(raw.match.productIds, [0x3a29, 0x3a2a, 0x3a28, 0x3a27])
        XCTAssertNil(raw.match.usagePages)
        XCTAssertEqual(raw.firstSource, 0)
        XCTAssertEqual(usb.match.usbInterfaces, [DevUSBInterfaceMatch(interfaceClass: 255, subClass: 93, interfaceProtocol: 1)])
        XCTAssertEqual(usb.firstSource, DevUSBInterfaceTap.firstSource, "the numbers of the two taps never meet")
        m.setPageShowing(false)
        XCTAssertFalse(m.isRunning)
        assertAllStopped("hidden")
        XCTAssertEqual(raw.stops, 1)
        XCTAssertEqual(usb.stops, 1, "the Xbox-protocol interface is closed")
        XCTAssertNil(raw.onReport, "a late report goes nowhere")
        XCTAssertEqual(m.snapshot, .empty)
        XCTAssertTrue(m.lights.lit.isEmpty)
        // Shown again: a new set, the old ones stay stopped.
        m.setPageShowing(true)
        XCTAssertEqual(world.raws.count, 2)
        assertAllRunning("shown again")
        assertAtMostOneOfEach("shown again")
    }

    func testDeveloperModeBeginningStopsEverythingAndItsEndBringsTheMonitorBack() throws {
        let m = try monitor()
        m.setReceiverPresent(true)
        m.setPageShowing(true)
        assertAllRunning("before")
        m.setDeveloperMode(true)
        assertAllStopped("Developer mode begins: the run must find the interface free")
        m.setPageShowing(false)
        m.setPageShowing(true)
        assertAllStopped("shown again during Developer mode")
        m.setOwnWindow(true)
        assertAllStopped("an own window during Developer mode")
        m.setOwnWindow(false)
        m.setDeveloperMode(false)
        assertAllRunning("Developer mode ended with the page showing")
        assertAtMostOneOfEach("after")
    }

    func testAnOwnWindowKeepsItReadingWhenThePageIsHiddenAndClosingItStopsIt() throws {
        let m = try monitor()
        m.setReceiverPresent(true)
        m.setPageShowing(true)
        m.setOwnWindow(true)
        m.setPageShowing(false)
        XCTAssertTrue(m.isRunning, "the window is open: still running")
        assertAllRunning("window open, page hidden")
        XCTAssertEqual(world.raws.count, 1, "the same taps: the interface is not opened twice")
        m.setOwnWindow(false)
        assertAllStopped("window closed, page hidden")
    }

    func testAnOwnWindowAloneStartsItAndTheNextOneOpensNothingTwice() throws {
        let m = try monitor()
        m.setReceiverPresent(true)
        m.setOwnWindow(true)
        assertAllRunning("window only")
        m.setPageShowing(true)
        m.setPageShowing(false)
        m.setOwnWindow(true)
        XCTAssertEqual(world.raws.count, 1)
        assertAtMostOneOfEach("window and page toggled")
    }

    func testTheReceiverGoingAwayStopsItAndItsReturnStartsItAgain() throws {
        let m = try monitor()
        m.setReceiverPresent(true)
        m.setPageShowing(true)
        m.setReceiverPresent(false)
        assertAllStopped("the receiver went away")
        m.setReceiverPresent(true)
        assertAllRunning("the receiver is back")
        XCTAssertEqual(world.raws.count, 2)
        assertAtMostOneOfEach("back")
    }

    func testShuttingDownClosesEverythingForGood() throws {
        let m = try monitor()
        m.setReceiverPresent(true)
        m.setPageShowing(true)
        m.setOwnWindow(true)
        m.shutDown()
        assertAllStopped("the app is quitting")
        m.setPageShowing(true)
        m.setOwnWindow(true)
        assertAllStopped("nothing starts again after the shut-down")
    }

    // MARK: What it shows

    func testReportsFlowThroughToTheLogAndTheLightsAndStopClearsThem() throws {
        let m = try monitor()
        m.setReceiverPresent(true)
        m.setPageShowing(true)
        let raw = try XCTUnwrap(world.raws.first)
        let t = world.now
        raw.onInterface?(.attached(F.interface(src: 0)), t)
        raw.onReport?(0, 1, F.idle, t + 1_500_000_000)
        raw.onReport?(0, 1, F.report(F.button2), t + 1_504_000_000)
        world.now = t + 1_510_000_000
        m.flush()
        XCTAssertEqual(m.snapshot.log.first?.text, "Button 2 = ✕ down · or Paddle outer left, by the controller's own profile")
        XCTAssertEqual(m.snapshot.held.map(\.text), ["Button 2 = ✕"])
        XCTAssertEqual(m.lights.lit, ["a": .pressed, "paddle_outer_left": .same])
        XCTAssertEqual(m.timeText(t + 1_504_000_000).count, 12)
        m.togglePause()
        XCTAssertTrue(m.isPaused)
        XCTAssertTrue(m.snapshot.paused)
        raw.onReport?(0, 1, F.idle, t + 1_600_000_000)
        m.flush()
        XCTAssertEqual(m.snapshot.log.count, 1, "paused: the release is not logged")
        XCTAssertTrue(m.snapshot.held.isEmpty, "but held now follows")
        m.togglePause()
        m.clear()
        XCTAssertTrue(m.snapshot.log.isEmpty)
        m.setPageShowing(false)
        XCTAssertTrue(m.lights.lit.isEmpty, "stopped: nothing stays lit")
        XCTAssertEqual(m.snapshot, .empty)
    }

    func testTheUSBTapsNotesAndTheSoundWatchReachThePanel() throws {
        let m = try monitor()
        m.setReceiverPresent(true)
        m.setOwnWindow(true)
        let usb = try XCTUnwrap(world.usbs.first), audio = try XCTUnwrap(world.audios.first)
        usb.note("USB interface 5 (class 255/93/1) of 1B1C:3A2A is held by another driver or program (X); it was not opened.")
        audio.devices([DevAudioDeviceBlock(index: 0, name: "Speakers", roles: ["default output"], inputChannels: 0, outputChannels: 2,
                                           atStart: [DevAudioReading(scope: .output, property: .volume, channel: 0, value: 0.5)])])
        audio.change(DevAudioEvent(device: "Speakers", scope: .output, property: .volume, channel: 0, value: 0.44, from: 0.5))
        m.flush()
        XCTAssertEqual(m.snapshot.notes.count, 1)
        XCTAssertEqual(m.snapshot.log.first?.text, "Mac volume 50% → 44%")
        XCTAssertEqual(m.snapshot.sources.last?.title, "Sound")
    }

    func testPauseSurvivesAStopAndStartAndIsShownWhileStopped() throws {
        let m = try monitor()
        m.togglePause()
        XCTAssertTrue(m.snapshot.paused, "even while nothing is read")
        m.setReceiverPresent(true)
        m.setPageShowing(true)
        m.flush()
        XCTAssertTrue(m.snapshot.paused)
    }

    // MARK: The device that owns it

    private func driver(_ work: URL) -> DriverManager {
        let plist = work.appendingPathComponent("agent-\(UUID().uuidString).plist")
        FileManager.default.createFile(atPath: plist.path, contents: Data("x".utf8))
        let shell = FakeShell()
        shell.respond = { _ in (0, LaunchctlSamples.running) }
        return DriverManager(mode: .inApp, dext: RecordingDext(), agent: EngineAgent(shell: shell, installedPlistURL: plist),
                             embeddedBuild: "17", arguments: [])
    }

    func testAListedDeviceFeedsItsMonitorThePresenceAndTheDeveloperMode() throws {
        let work = try XCTUnwrap(MappingStore.testSupportDirectory).appendingPathComponent("monitor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: work) }
        let device = ListedDevice(description: omega, layout: ControlLayout.loadBundled(forDevice: omega.id), monitorFactories: world.factories())
        let m = try XCTUnwrap(device.inputMonitor)
        device.driverForDeveloper = driver(work)
        let defaults = UserDefaults(suiteName: "gdhub-monitor-\(UUID().uuidString)")!
        device.developerSessionFactory = { listed, driver in
            DevSession(listed: listed, driver: driver, defaults: defaults, templateFolder: work.appendingPathComponent("scripts"),
                       reportDirectory: work.appendingPathComponent("reports"), pathControl: RecordingPathControl(),
                       rawTapFactory: { match, first in FakeRawTap(match: match, firstSource: first) },
                       usbWatcherFactory: { vendor in FakeUSBWatcher(vendorId: vendor) })
        }
        m.setPageShowing(true)
        XCTAssertFalse(m.isRunning, "the receiver is not plugged in")
        device.update(present: [USBID(vendor: 0x1b1c, product: 0x3a2a)])
        XCTAssertTrue(m.receiverPresent)
        assertAllRunning("plugged in, page showing")
        XCTAssertTrue(device.beginDeveloper())
        XCTAssertTrue(m.developerMode)
        assertAllStopped("the device's Developer mode began")
        device.endDeveloper()
        XCTAssertFalse(m.developerMode)
        assertAllRunning("Developer mode ended")
        device.update(present: [])
        assertAllStopped("unplugged")
        assertAtMostOneOfEach("whole sequence")
    }

    func testTheEnvisionHasNoMonitorAndAListedDeviceWithoutListenNone() {
        XCTAssertNil(ListedDevice(description: DeviceDescription(id: "x", displayName: "X",
                                                                 identities: [DeviceIdentity(vendorId: 1, productId: 2, role: "linked")]),
                                  layout: nil).inputMonitor)
    }

    // MARK: The page

    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        for w in windows { w.contentView = nil }
        windows = []
        try await super.tearDown()
    }

    private func place(_ device: ListedDevice, _ suite: UserDefaults, width: CGFloat = 1000, height: CGFloat = 860) -> NSHostingView<AnyView> {
        let hosting = NSHostingView(rootView: AnyView(ListedDeviceScreen(device: device).defaultAppStorage(suite)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: true)
        window.contentView = hosting
        window.setContentSize(NSSize(width: width, height: height))
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        window.orderBack(nil)
        windows.append(window)
        return hosting
    }

    private func settle(_ v: NSView, seconds: Double = 0.3) {
        let end = Date().addingTimeInterval(seconds)
        repeat { v.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.03)) } while Date() < end
    }

    func testThePageShowsThePanelOnlyWhileDeveloperIsTickedAndFitsTheWindow() throws {
        let suite = UserDefaults(suiteName: "gdhub-monitor-page-\(UUID().uuidString)")!
        let device = ListedDevice(description: omega, layout: ControlLayout.loadBundled(forDevice: omega.id), monitorFactories: world.factories())
        let m = try XCTUnwrap(device.inputMonitor)
        // Developer is not ticked: nothing of the monitor is there.
        suite.set(false, forKey: DeveloperSetting.key)
        let host = place(device, suite)
        settle(host)
        XCTAssertFalse(m.pageShowing)
        // Ticked: the toggle and the panel come, the page stays within the window's height.
        suite.set(true, forKey: DeveloperSetting.key)
        settle(host, seconds: 0.6)
        XCTAssertTrue(m.pageShowing, "the panel is on the page")
        XCTAssertLessThanOrEqual(host.fittingSize.height, 860, "the whole page still fits on the screen")
        // The toggle hides it and the monitor stops.
        suite.set(false, forKey: DevInputMonitorWindow.showKey)
        settle(host, seconds: 0.6)
        XCTAssertFalse(m.pageShowing, "hidden")
        suite.set(true, forKey: DevInputMonitorWindow.showKey)
        settle(host, seconds: 0.6)
        XCTAssertTrue(m.pageShowing)
        // Unticked again: gone.
        suite.set(false, forKey: DeveloperSetting.key)
        settle(host, seconds: 0.6)
        XCTAssertFalse(m.pageShowing)
        assertAtMostOneOfEach("page")
    }
}
