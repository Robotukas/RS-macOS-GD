import XCTest
@testable import GDHub

/// A listening row's read-only interface lease (docs/plans/omega-plan.md V3.3), the app's side: a template whose match lists `usbInterfaces`
/// asks the engine to let go of the interface first and starts its own tap only after the answer; the interface is given back on Stop, at the
/// run's end, on Back past the first step and at shutdown; a refusal says so and the row goes on; and a template with no USB interfaces never
/// asks. The engine's end is `EngineInterfaceLeases` (below, on a fake reader backend). Nothing touches a device.
@MainActor
final class DevInterfaceLeaseTests: XCTestCase {
    private typealias F = ListenFixtures
    private var other: DeviceDescription { DeviceRegistry.listed[0] }
    private var work: URL!
    private var hosts: [ListedDevice] = []
    private var sessions: [DevSession] = []
    private var usbTaps: [FakeUSBInterfaceTap] = []

    final class FakeLease: DevInterfaceLeasing, @unchecked Sendable {
        private let lock = NSLock()
        private var _calls: [String] = []
        private var waiting: CheckedContinuation<String?, Never>?
        var holdAnswer = false
        var refusal: String?
        var calls: [String] { lock.lock(); defer { lock.unlock() }; return _calls }
        private func add(_ s: String) { lock.lock(); _calls.append(s); lock.unlock() }
        func release(device: String, interface: Int) async -> String? {
            add("release \(device) \(interface)")
            if holdAnswer { return await withCheckedContinuation { c in lock.lock(); waiting = c; lock.unlock() } }
            return refusal
        }
        func takeBack(device: String, interface: Int) { add("takeBack \(device) \(interface)") }
        func answer(_ r: String? = nil) { lock.lock(); let c = waiting; waiting = nil; lock.unlock(); c?.resume(returning: r) }
    }

    override func setUp() async throws {
        try await super.setUp()
        work = try XCTUnwrap(MappingStore.testSupportDirectory).appendingPathComponent("lease-session-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for s in sessions { s.shutDown() }
        sessions = []; hosts = []
        try? FileManager.default.removeItem(at: work)
        try await super.tearDown()
    }

    private func driver() -> DriverManager {
        let plist = work.appendingPathComponent("agent-\(UUID().uuidString).plist")
        FileManager.default.createFile(atPath: plist.path, contents: Data("x".utf8))
        let shell = FakeShell()
        shell.respond = { _ in (0, LaunchctlSamples.running) }
        return DriverManager(mode: .inApp, dext: RecordingDext(), agent: EngineAgent(shell: shell, installedPlistURL: plist), embeddedBuild: "17", arguments: [])
    }

    private func session(lease: FakeLease?, usb: [DevUSBInterfaceMatch]?) throws -> DevSession {
        let dir = work.appendingPathComponent("scripts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let t = F.template([F.ask("q1"), F.listen("l", seconds: 1)], usbInterfaces: usb)
        try t.encoded().write(to: dir.appendingPathComponent("\(t.id).json"))
        let host = ListedDevice(description: other)
        host.developerInterfaceLease = lease
        hosts.append(host)
        let s = DevSession(listed: host, driver: driver(), defaults: UserDefaults(suiteName: "gdhub-lease-\(UUID().uuidString)")!,
                           templateFolder: dir, reportDirectory: work.appendingPathComponent("reports", isDirectory: true),
                           rawTapFactory: { match, first in FakeRawTap(match: match, firstSource: first) },
                           usbWatcherFactory: { vendor in FakeUSBWatcher(vendorId: vendor) },
                           usbInterfaceTapFactory: { [unowned self] match, first in
                               let t = FakeUSBInterfaceTap(match: match, firstSource: first); self.usbTaps.append(t); return t })
        sessions.append(s)
        s.selectedTemplateID = t.id
        return s
    }

    private func pause(_ ms: Int = 30) async { try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }
    private let xbox = [DevUSBInterfaceMatch(interfaceClass: 255, subClass: 93, interfaceProtocol: 1)]

    func testTheTapOpensOnlyAfterTheEngineLetGoAndTheInterfaceIsGivenBackAfterItClosed() async throws {
        let lease = FakeLease(); lease.holdAnswer = true
        let s = try session(lease: lease, usb: xbox)
        s.start()
        await pause()
        XCTAssertEqual(lease.calls, ["release \(other.id) 5"], "the request names the device and its interface")
        XCTAssertFalse(s.isUSBInterfaceTapOpen, "the run starts its USB tap only after the answer")
        XCTAssertTrue(usbTaps.isEmpty)
        lease.answer()
        await pause()
        XCTAssertTrue(s.isUSBInterfaceTapOpen)
        XCTAssertEqual(usbTaps.first?.starts, 1)
        s.stop()
        XCTAssertFalse(s.isUSBInterfaceTapOpen)
        XCTAssertEqual(usbTaps.first?.stops, 1)
        XCTAssertEqual(lease.calls, ["release \(other.id) 5", "takeBack \(other.id) 5"], "taken back once, after the tap closed")
        await pause()
        XCTAssertEqual(lease.calls.count, 2)
    }

    func testAStopBeforeTheAnswerGivesTheInterfaceBackWhenTheAnswerComesAndNeverOpensTheTap() async throws {
        let lease = FakeLease(); lease.holdAnswer = true
        let s = try session(lease: lease, usb: xbox)
        s.start()
        await pause()
        s.stop()
        XCTAssertEqual(lease.calls, ["release \(other.id) 5"], "nothing to give back yet")
        lease.answer()
        await pause()
        XCTAssertEqual(lease.calls, ["release \(other.id) 5", "takeBack \(other.id) 5"])
        XCTAssertTrue(usbTaps.isEmpty); XCTAssertFalse(s.isUSBInterfaceTapOpen)
    }

    func testARefusalIsSaidAndTheRowGoesOn() async throws {
        let lease = FakeLease(); lease.refusal = "the engine does not read interface 5 of omega"
        let s = try session(lease: lease, usb: xbox)
        s.start()
        await pause()
        XCTAssertTrue(s.isUSBInterfaceTapOpen, "the row still tries its own tap")
        s.stop()
        XCTAssertEqual(lease.calls, ["release \(other.id) 5"], "nothing was let go, so nothing is given back")
    }

    func testATemplateWithoutUSBInterfacesNeverAsks() async throws {
        let lease = FakeLease()
        let s = try session(lease: lease, usb: nil)
        s.start()
        await pause()
        s.stop()
        XCTAssertEqual(lease.calls, [])
        XCTAssertTrue(usbTaps.isEmpty)
    }

    func testWithNoLeaseSourceTheTapOpensAtOnceAsBefore() async throws {
        let s = try session(lease: nil, usb: xbox)
        s.start()
        XCTAssertTrue(s.isUSBInterfaceTapOpen)
        s.stop()
    }

    func testShuttingTheModeDownGivesTheInterfaceBack() async throws {
        let lease = FakeLease()
        let s = try session(lease: lease, usb: xbox)
        s.start()
        await pause()
        XCTAssertTrue(s.isUSBInterfaceTapOpen)
        s.shutDown()
        XCTAssertEqual(lease.calls.last, "takeBack \(other.id) 5")
        XCTAssertFalse(s.isUSBInterfaceTapOpen)
    }

    func testTheLeaseIsAskedForInOnePlaceAndNeverThroughTheControllerLease() throws {
        let text = try String(contentsOf: F.repoRoot.appendingPathComponent("Sources/GDHub/Developer/DevSession.swift"), encoding: .utf8)
        XCTAssertEqual(text.components(separatedBy: ".release(device:").count - 1, 1)
        XCTAssertEqual(text.components(separatedBy: ".takeBack(device:").count - 1, 2, "once at the end of a row, once for an answer that came late")
    }
}

/// The engine's end of the lease on the reader's fake backend: the answer comes after the interface was destroyed, the pad goes neutral through the
/// arbiter for the lease's length, a connection that ends gives the interface back, and the Envision's hold and controller lease are not touched.
final class EngineInterfaceLeaseEngineTests: XCTestCase {
    private typealias Backend = XInputInterfaceReaderTests.FakeBackend
    private let queue = DispatchQueue(label: "test.lease.engine")
    private var env = ManualScheduler()
    private var backend = Backend()
    private var reader: XInputInterfaceReader!
    private var leases: EngineInterfaceLeases!
    private var changes: [Bool] = []

    override func setUp() {
        env = ManualScheduler(); backend = Backend(); changes = []
        reader = XInputInterfaceReader(queue: queue, backend: backend, scheduler: env, match: DevUSBInterfaceMatch(interfaceClass: 255, subClass: 93, interfaceProtocol: 1),
                                       vendorId: 0x1b1c, productId: 0x3a2a, packetBytes: 32)
        reader.onOpenChanged = { [unowned self] in changes.append($0) }
        leases = EngineInterfaceLeases(queue: queue, targets: ["omega": .init(reader: reader)])
        queue.sync { reader.start(); backend.arrive() }
    }

    private func context(_ scope: ConnectionScopedState = ConnectionScopedState()) -> EngineCallContext {
        EngineCallContext(peer: EnginePeer(pid: 1, executablePath: nil), scope: scope, mayChangeController: false)
    }

    private func release(_ device: String = "omega", _ n: Int = 5, _ ctx: EngineCallContext) -> EngineReply {
        let e = expectation(description: "release")
        var out = EngineReply(ok: false)
        leases.releaseInterface(device: device, interface: n, context: ctx) { out = $0; e.fulfill() }
        wait(for: [e], timeout: 2)
        return out
    }

    func testTheAnswerComesAfterTheReaderDestroyedTheInterface() {
        XCTAssertTrue(queue.sync { reader.isOpen })
        let r = release(ctx: context())
        XCTAssertTrue(r.ok)
        XCTAssertEqual(backend.opened[0].destroyed, 1); XCTAssertFalse(queue.sync { reader.isOpen })
        XCTAssertEqual(changes, [true, false], "presence is told, so the pad goes neutral through the arbiter")
    }

    func testTakingItBackOpensItAgainUnderTheRetryRule() {
        let ctx = context()
        XCTAssertTrue(release(ctx: ctx).ok)
        let e = expectation(description: "back")
        leases.takeInterfaceBack(device: "omega", interface: 5, context: ctx) { XCTAssertTrue($0.ok); e.fulfill() }
        wait(for: [e], timeout: 2)
        queue.sync {}
        XCTAssertEqual(backend.opens, [50])
        queue.sync { env.advance(by: 600_000_000 as UInt64) }
        XCTAssertEqual(backend.opens, [50, 50]); XCTAssertEqual(changes, [true, false, true])
    }

    func testTheConnectionEndingGivesItBack() {
        let scope = ConnectionScopedState()
        XCTAssertTrue(release(ctx: context(scope)).ok)
        scope.invalidate()
        queue.sync {}
        queue.sync { env.advance(by: 600_000_000 as UInt64) }
        XCTAssertTrue(queue.sync { reader.isOpen })
    }

    func testAnUnknownDeviceOrInterfaceIsRefusedInWords() {
        XCTAssertEqual(release("nobody", 5, context()).error, "the engine does not read nobody")
        XCTAssertEqual(release("omega", 2, context()).error, "the engine does not read interface 2 of omega")
        XCTAssertTrue(queue.sync { reader.isOpen }, "a refusal changes nothing")
    }

    func testTwoConnectionsEachHoldAndTheInterfaceReturnsWhenBothAreOver() {
        let a = context(), b = context()
        XCTAssertTrue(release(ctx: a).ok); XCTAssertTrue(release(ctx: b).ok)
        let e1 = expectation(description: "a"), e2 = expectation(description: "b")
        leases.takeInterfaceBack(device: "omega", interface: 5, context: a) { _ in e1.fulfill() }
        wait(for: [e1], timeout: 2); queue.sync {}
        queue.sync { env.advance(by: 5_000_000_000 as UInt64) }
        XCTAssertFalse(queue.sync { reader.isOpen }, "one connection still has it")
        leases.takeInterfaceBack(device: "omega", interface: 5, context: b) { _ in e2.fulfill() }
        wait(for: [e2], timeout: 2); queue.sync {}
        queue.sync { env.advance(by: 600_000_000 as UInt64) }
        XCTAssertTrue(queue.sync { reader.isOpen })
    }

    func testAskingTwiceFromOneConnectionCountsOnce() {
        let ctx = context()
        XCTAssertTrue(release(ctx: ctx).ok); XCTAssertTrue(release(ctx: ctx).ok)
        let e = expectation(description: "back")
        leases.takeInterfaceBack(device: "omega", interface: 5, context: ctx) { _ in e.fulfill() }
        wait(for: [e], timeout: 2); queue.sync {}
        queue.sync { env.advance(by: 600_000_000 as UInt64) }
        XCTAssertTrue(queue.sync { reader.isOpen })
    }

    func testTheRequestsAreReadsForAnyPeerAndTheHandlerRoutesThem() throws {
        XCTAssertEqual(EngineCommand.releaseInterface(device: "omega", interface: 5).kind, .read)
        XCTAssertEqual(EngineCommand.takeInterfaceBack(device: "omega", interface: 5).kind, .read)
        let handler = EngineControllerHandler(status: { EngineControllerStatus() }, interfaces: leases)
        let e = expectation(description: "via handler")
        var reply = EngineReply(ok: false)
        handler.read(.releaseInterface(device: "omega", interface: 5), context: context()) { reply = $0; e.fulfill() }
        wait(for: [e], timeout: 2)
        XCTAssertTrue(reply.ok)
        let none = EngineControllerHandler(status: { EngineControllerStatus() })
        var refused = EngineReply(ok: true)
        none.read(.releaseInterface(device: "omega", interface: 5), context: context()) { refused = $0 }
        XCTAssertFalse(refused.ok)
        let data = try EngineIPC.encode(EngineCommand.releaseInterface(device: "omega", interface: 5))
        XCTAssertEqual(try EngineIPC.decode(EngineCommand.self, from: data), .releaseInterface(device: "omega", interface: 5))
    }
}

private extension EngineInterfaceLeaseEngineTests {
    func release(ctx: EngineCallContext) -> EngineReply { release("omega", 5, ctx) }
}
