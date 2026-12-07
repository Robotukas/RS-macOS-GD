import XCTest
import IOKit
@testable import GDHub

// D8b: the poster's gate and the ways keys go out (docs/plans/driver-keyboard-mouse-plan.md): "the driver path, or the macOS permission", each held
// output released on the way it went down on, the journal with its way, the sleep release through the driver sink, the held test key, and the one
// heartbeat of the engine core. Nothing here posts a real event or opens the driver.

/// The poster with two recording sinks: `events` (CGEventSink's place) and `driver` (DriverHIDSink's place).
final class DriverPosterRig {
    let events = RecordingEventSink()
    let driver = RecordingEventSink()
    let access = FakePostAccess()
    let journal = MemoryJournal()
    let scheduler = ManualScheduler()
    let queue = DispatchQueue(label: "test.poster.driver")
    let poster: OutputPoster

    init(started: Bool = true, journalStore: MemoryJournal? = nil, permission: Bool = true) {
        let sched = scheduler
        access.allowed = permission
        poster = OutputPoster(sink: events, driverSink: driver, access: access, scheduler: scheduler, queue: queue, clock: { sched.now },
                              journal: journalStore ?? journal)
        if started { poster.start(); flush() }
    }

    func flush() { queue.sync {} }
    func advance(ms: Int) { queue.sync { scheduler.advance(by: ms) } }
    func driverUp(_ up: Bool = true) { poster.setDriverPath(up); flush() }
    func press(_ source: String, _ output: PostedOutput, _ down: Bool = true) { poster.press(source: source, output: output, down: down); flush() }
    func key(_ source: String, _ usage: UInt16, _ m: KeyModifiers = [], down: Bool = true) { press(source, .key(KeyChord.key(usage, m)!), down) }
    var eventCalls: [RecordingEventSink.Call] { flush(); return events.calls }
    var driverCalls: [RecordingEventSink.Call] { flush(); return driver.calls }
}

final class DriverKeyPathGateTests: XCTestCase {
    func testOnTheDriverPathKeysGoOutWithoutThePermission() {
        let r = DriverPosterRig(permission: false)
        r.key("a", 4)
        XCTAssertEqual(r.driverCalls, [], "no permission and no devices yet: nothing is sent")
        r.driverUp()
        XCTAssertEqual(r.poster.status, OutputPostingStatus(needed: false, allowed: false, driver: true))
        XCTAssertTrue(r.poster.status.canSend)
        r.key("a", 4)
        r.key("a", 4, down: false)
        r.press("m", .mouse(.left)); r.press("m", .mouse(.left), false)
        XCTAssertEqual(r.driverCalls, [.key("7:4", true), .key("7:4", false), .mouse(.left, true), .mouse(.left, false)])
        XCTAssertEqual(r.eventCalls, [], "nothing was posted as an event")
    }

    func testTheWheelAndThePointerGoThroughTheDriverToo() {
        let r = DriverPosterRig(permission: false)
        r.driverUp()
        r.press("w", .wheel(.up))
        XCTAssertEqual(r.driverCalls, [.scroll(1)])
        r.press("w", .wheel(.up), false)
        r.poster.pointerInput.set(slot: 0, x: 1, y: 0, speed: .fast)
        r.poster.pointerWake(); r.flush()
        r.advance(ms: 100)
        XCTAssertTrue(r.driverCalls.contains { if case .move = $0 { return true } else { return false } })
        XCTAssertEqual(r.eventCalls, [])
    }

    func testLosingOrNeverHavingThePermissionChangesNothingOnTheDriverPath() {
        let r = DriverPosterRig(permission: true)
        r.driverUp()
        r.poster.setNeeded(true); r.flush()
        r.key("a", 26, .shift)
        r.access.allowed = false
        r.advance(ms: 5100)                                         // the poll sees the loss
        XCTAssertEqual(r.poster.status, OutputPostingStatus(needed: true, allowed: false, driver: true))
        XCTAssertEqual(r.driverCalls, [.key("7:26+shift", true)], "the key is still down: nothing was let go")
        r.key("a", 26, .shift, down: false)
        XCTAssertEqual(r.driverCalls, [.key("7:26+shift", true), .key("7:26+shift", false)], "its key-up goes out without the permission")
        r.key("b", 5)
        XCTAssertEqual(r.driverCalls.last, .key("7:5", true), "and a new key goes down")
        XCTAssertEqual(r.eventCalls, [])
    }

    func testLettingGoOfEverythingOnTheDriverPathNeedsNoPermission() {
        let r = DriverPosterRig(permission: false)
        r.driverUp()
        r.key("a", 4); r.press("m", .mouse(.left))
        r.poster.releaseAll(.controllerGone, wait: true)
        XCTAssertEqual(r.driverCalls.count, 4)
        XCTAssertEqual(Array(r.driverCalls.suffix(2)), [.mouse(.left, false), .key("7:4", false)], "buttons first, then keys")
        XCTAssertEqual(r.eventCalls, [])
        XCTAssertEqual(r.journal.held.get(), [])
    }

    func testWithoutTheDriverTheEventsPathNeedsThePermissionAsToday() {
        let r = DriverPosterRig(permission: false)
        r.key("a", 4)
        XCTAssertEqual(r.eventCalls, [])
        r.access.allowed = true
        r.poster.setNeeded(true); r.flush()                          // reads the permission
        r.key("a", 4)
        XCTAssertEqual(r.eventCalls, [.key("7:4", true)])
        XCTAssertEqual(r.driverCalls, [])
    }

    func testTheTestRunsOnTheDriverPathWithoutThePermission() {
        let r = DriverPosterRig(permission: false)
        XCTAssertNotNil(r.poster.runTestInput { _, _ in }, "no way to send: refused")
        r.driverUp()
        let result = Locked<(Bool, String?)?>(nil)
        XCTAssertNil(r.poster.runTestInput { ok, d in result.update { $0 = (ok, d) } }, "the driver's devices need no permission")
        r.advance(ms: 10_000)
        XCTAssertEqual(result.get()?.0, true)
        XCTAssertEqual(r.driverCalls.count, 10 + 40 + 2)
        XCTAssertEqual(r.eventCalls, [])
    }

    func testStatusSaysCanSendOnEitherPath() {
        XCTAssertFalse(OutputPostingStatus(needed: true, allowed: false, driver: false).canSend)
        XCTAssertTrue(OutputPostingStatus(needed: true, allowed: true, driver: false).canSend)
        XCTAssertTrue(OutputPostingStatus(needed: true, allowed: false, driver: true).canSend)
    }
}

final class DriverKeyPathChangeTests: XCTestCase {
    func testWhenTheDriverComesUpWhatWasHeldAsEventsIsLetGoThereFirst() {
        let r = DriverPosterRig()
        r.key("a", 26, .shift); r.press("m", .mouse(.left))
        XCTAssertEqual(r.eventCalls, [.key("7:26+shift", true), .mouse(.left, true)])
        r.driverUp()
        XCTAssertEqual(Set(r.eventCalls.dropFirst(2).map(\.description)), ["7:26+shift up", "left up"], "let go on the way it went down on")
        XCTAssertEqual(r.driverCalls, [], "nothing was pressed on the driver")
        XCTAssertEqual(r.journal.held.get(), [])
        r.key("a", 26, .shift, down: false)                          // the control is let go later: nothing more happens
        XCTAssertEqual(r.eventCalls.count, 4)
        XCTAssertEqual(r.driverCalls, [])
        r.key("b", 5)
        XCTAssertEqual(r.driverCalls, [.key("7:5", true)], "new presses go the new way")
    }

    func testAKeyReleasesOnTheWayItWentDownOn() {
        let r = DriverPosterRig()
        r.driverUp()
        r.key("a", 4)                                               // down on the driver
        r.driverUp(false)                                            // the devices went: let go there first
        XCTAssertEqual(r.driverCalls, [.key("7:4", true), .key("7:4", false)])
        XCTAssertEqual(r.eventCalls, [], "an up for a key that went down on the driver never reaches events")
        r.key("a", 4, down: false)
        XCTAssertEqual(r.driverCalls.count, 2)
        XCTAssertEqual(r.eventCalls, [])
        r.key("b", 5)
        XCTAssertEqual(r.eventCalls, [.key("7:5", true)], "the permission is there: the events way is the new one")
    }

    func testTheDriverGoingAwayWithoutThePermissionStillLetsGoOnTheDriver() {
        let r = DriverPosterRig(permission: false)
        r.driverUp()
        r.key("a", 4)
        r.driverUp(false)
        XCTAssertEqual(r.driverCalls, [.key("7:4", true), .key("7:4", false)])
        r.key("b", 5)
        XCTAssertEqual(r.driverCalls.count, 2)
        XCTAssertEqual(r.eventCalls, [], "no way to send now")
    }

    func testThePermissionComingBackOnTheDriverPathChangesNothing() {
        let r = DriverPosterRig(permission: false)
        r.driverUp()
        r.poster.setNeeded(true); r.flush()
        r.key("a", 4)
        r.access.allowed = true
        r.advance(ms: 5100)
        XCTAssertEqual(r.driverCalls, [.key("7:4", true)])
        XCTAssertEqual(r.eventCalls, [])
        XCTAssertTrue(r.poster.status.allowed)
        r.key("a", 4, down: false)
        XCTAssertEqual(r.driverCalls, [.key("7:4", true), .key("7:4", false)])
    }

    func testTheJournalSaysTheWayAndAMixIsNeverHeld() {
        let r = DriverPosterRig()
        r.key("a", 4)
        XCTAssertEqual(r.journal.route.get(), .events)
        r.driverUp()
        r.key("b", 5)
        XCTAssertEqual(r.journal.held.get(), ["key:7:5"])
        XCTAssertEqual(r.journal.route.get(), .driver)
    }

    func testAnEventsJournalIsReplayedAsKeyUpsAndADriverJournalIsOnlyCleared() {
        let events = MemoryJournal()
        events.write(["key:7:4", "mouse:left"], route: .events)
        let a = DriverPosterRig(started: false, journalStore: events)
        a.poster.start(); a.flush()
        XCTAssertEqual(Set(a.eventCalls.map(\.description)), ["7:4 up", "left up"])
        XCTAssertEqual(a.driverCalls, [])
        XCTAssertEqual(events.held.get(), [])

        let driver = MemoryJournal()
        driver.write(["key:7:4", "mouse:left"], route: .driver)
        let b = DriverPosterRig(started: false, journalStore: driver)
        b.poster.start(); b.flush()
        XCTAssertEqual(b.eventCalls, [], "the driver let go when the client went: no key-up is posted")
        XCTAssertEqual(b.driverCalls, [])
        XCTAssertEqual(driver.held.get(), [], "and it is cleared")
    }

    func testAnEventsJournalWithoutThePermissionIsClearedWithoutPosting() {
        let events = MemoryJournal()
        events.write(["key:7:4"], route: .events)
        let r = DriverPosterRig(started: false, journalStore: events, permission: false)
        r.poster.start(); r.flush()
        XCTAssertEqual(r.eventCalls, [])
        XCTAssertEqual(events.held.get(), [])
    }

    func testAHeldKeyOnTheEventsPathWithoutThePermissionAfterALossIsNotPostedAndThePathChangeFindsNothingToDo() {
        let r = DriverPosterRig()
        r.poster.setNeeded(true); r.flush()
        r.key("a", 4)
        r.access.allowed = false
        r.advance(ms: 5100)                                         // permission lost on the events path: everything is let go without posting
        XCTAssertEqual(r.eventCalls, [.key("7:4", true)])
        r.driverUp()
        XCTAssertEqual(r.eventCalls, [.key("7:4", true)], "nothing to let go of: no key-up is posted without the permission")
    }
}

// MARK: - Sleep through the driver sink

final class DriverSleepReleaseTests: XCTestCase {
    func testTheSleepReleaseThroughTheDriverSinkFinishesWithoutADeadlockAndTheKeyUpsAreInTheDriverWhenItReturns() {
        let vhid = DispatchQueue(label: "test.vhid.sleep")
        let posterQueue = DispatchQueue(label: "test.poster.sleep")
        let transport = FakeKeyTransport()
        let driverSink = DriverHIDSink(queue: vhid, transport: transport)
        let access = FakePostAccess(); access.allowed = false
        let poster = OutputPoster(sink: RecordingEventSink(), driverSink: driverSink, access: access, scheduler: ManualScheduler(),
                                  queue: posterQueue, journal: MemoryJournal())
        poster.start(); poster.setDriverPath(true); posterQueue.sync {}
        poster.press(source: "a", output: .key(KeyChord.key(26, [.shift])!), down: true)
        poster.press(source: "m", output: .mouse(.left), down: true)
        posterQueue.sync {}
        vhid.sync {}
        let heldPosts = transport.posts.count
        XCTAssertGreaterThan(heldPosts, 0)

        // The engine's willSleep: it runs on the driver queue, waits on the poster (`wait: true`), then sends what the poster handed over.
        let finished = expectation(description: "the sleep step returned")
        let seen = Locked<[(slot: UInt8, bytes: [UInt8])]>([])
        DispatchQueue.global().async {
            vhid.sync {
                poster.releaseAll(.sleep, wait: true)
                driverSink.drainPending()
                seen.update { $0 = transport.posts }
            }
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)
        let after = Array(seen.get().dropFirst(heldPosts))
        XCTAssertEqual(after.map(\.slot), [2, 1, 1], "the button, then the key, then the modifier")
        XCTAssertEqual(after.map(\.bytes), [DriverHIDReports.mouse(buttons: 0),
                                            DriverHIDReports.keyboard(modifierBits: 0x02, usages: []),
                                            DriverHIDReports.keyboard(modifierBits: 0, usages: [])])
        XCTAssertFalse(driverSink.isHolding)
    }

    func testTheEngineHangsTheSleepStepOnTheDriverSink() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GDHub/Engine/EngineService.swift")
        let t = try String(contentsOf: url, encoding: .utf8)
        let release = try XCTUnwrap(t.range(of: "self?.poster.releaseAll(.sleep, wait: true)"))
        let drain = try XCTUnwrap(t.range(of: "self?.driverSink.drainPending()"))
        let neutral = try XCTUnwrap(t.range(of: "self?.core.macWillSleep()"))      // the neutral, then a PlayStation pad's keep-alive stops
        XCTAssertTrue(release.lowerBound < drain.lowerBound && drain.lowerBound < neutral.lowerBound)
        XCTAssertTrue(t.contains("DriverHIDSink(queue: vhidQueue, transport: client)"), "the sink's calls are on the driver queue")
        XCTAssertTrue(t.contains("OutputPoster(sink: CGEventSink(), driverSink: keySink"))
        XCTAssertTrue(t.contains("outputPoster?.setDriverPath(keys.driverUp)"))
        let sink = try String(contentsOf: url.deletingLastPathComponent().appendingPathComponent("Keys/DriverHIDSink.swift"), encoding: .utf8)
        let code = sink.split(separator: "\n").map { $0.components(separatedBy: "//").first ?? "" }.joined(separator: "\n")
        XCTAssertFalse(code.contains(".sync"), "the sink never waits on the driver queue")
        XCTAssertTrue(code.contains("queue.async"))
    }
}

// MARK: - The held test key

final class HoldTestKeyTests: XCTestCase {
    func testTheEngineHoldsF18ForTheTimeAndLetsGo() {
        let r = DriverPosterRig()
        XCTAssertNil(r.poster.holdTestKey(seconds: 10))
        XCTAssertEqual(r.eventCalls, [.key("7:109", true)], "F18 is HID 0x6D")
        r.advance(ms: 9900)
        XCTAssertEqual(r.eventCalls.count, 1)
        r.advance(ms: 200)
        XCTAssertEqual(r.eventCalls, [.key("7:109", true), .key("7:109", false)])
        XCTAssertEqual(r.journal.held.get(), [])
    }

    func testItGoesThroughTheCurrentWayAndNeedsNoPermissionOnTheDriver() {
        let r = DriverPosterRig(permission: false)
        XCTAssertNotNil(r.poster.holdTestKey(seconds: 10), "no way to send now: refused with the reason")
        r.driverUp()
        XCTAssertNil(r.poster.holdTestKey(seconds: 10))
        XCTAssertEqual(r.driverCalls, [.key("7:109", true)])
        XCTAssertEqual(r.eventCalls, [])
        r.advance(ms: 10_000)
        XCTAssertEqual(r.driverCalls, [.key("7:109", true), .key("7:109", false)])
    }

    func testAnotherCallStartsTheCountAgainAndTheEngineLettingGoEndsIt() {
        let r = DriverPosterRig()
        XCTAssertNil(r.poster.holdTestKey(seconds: 10))
        r.advance(ms: 6000)
        XCTAssertNil(r.poster.holdTestKey(seconds: 10))
        r.advance(ms: 6000)
        XCTAssertEqual(r.eventCalls, [.key("7:109", true)], "still held: the first count was cancelled")
        r.advance(ms: 4100)
        XCTAssertEqual(r.eventCalls, [.key("7:109", true), .key("7:109", false)])
        XCTAssertNil(r.poster.holdTestKey(seconds: 10))
        r.poster.releaseAll(.sleep, wait: true)
        XCTAssertEqual(r.eventCalls.count, 4)
        r.advance(ms: 11_000)
        XCTAssertEqual(r.eventCalls.count, 4, "the timer finds nothing to let go of")
    }

    func testTheLinkCommandHoldsTheKeyAndRefusesWithItsReason() throws {
        let r = DriverPosterRig(permission: false)
        let handler = EngineControllerHandler(status: { EngineControllerStatus() }, input: r.poster)
        let ctx = EngineCallContext(peer: EnginePeer(pid: 1, executablePath: nil), scope: ConnectionScopedState(), mayChangeController: true)
        func ask(_ h: EngineControllerHandler, _ c: EngineCommand) -> EngineReply {
            var reply: EngineReply?
            h.read(c, context: ctx) { reply = $0 }
            return reply!
        }
        let refused = ask(handler, .holdTestKey(seconds: 10))
        XCTAssertFalse(refused.ok)
        XCTAssertNotNil(refused.error)
        r.driverUp()
        XCTAssertTrue(ask(handler, .holdTestKey(seconds: 10)).ok)
        XCTAssertEqual(r.driverCalls, [.key("7:109", true)])
        let none = EngineControllerHandler(status: { EngineControllerStatus() })
        XCTAssertEqual(ask(none, .holdTestKey(seconds: 10)).error, "this engine does not send keys or mouse")
        // additive wire form
        XCTAssertEqual(EngineCommand.holdTestKey(seconds: 10).kind, .read)
        let data = try EngineIPC.encode(EngineCommand.holdTestKey(seconds: 10))
        XCTAssertEqual(try EngineIPC.decode(EngineCommand.self, from: data), .holdTestKey(seconds: 10))
        XCTAssertEqual(EngineIPC.version, 1, "the protocol version stays")
    }
}

// MARK: - The core's one heartbeat

final class EngineCoreHeartbeatTests: XCTestCase {
    private var queue: DispatchQueue!
    private var env: ManualScheduler!
    private var padTransport: FakeTransport!
    private var keyTransport: FakeKeyTransport!
    private var driverSink: DriverHIDSink!
    private var dext: FakeDext!
    private var defaults: UserDefaults!
    private var suite = ""
    private let connected = DextClient.State.connected(dextBuild: 25)
    private var caps = DextProtocol.Capability.keyboard | DextProtocol.Capability.pointer

    override func setUp() {
        queue = DispatchQueue(label: "test.engine.hb")
        env = ManualScheduler()
        padTransport = FakeTransport(env: env)
        keyTransport = FakeKeyTransport()
        dext = FakeDext()
        suite = "gdhub.tests.enginehb.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        caps = DextProtocol.Capability.keyboard | DextProtocol.Capability.pointer
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func makeCore() -> (EngineCore, KeyDevices) {
        let pad = VirtualPadSink(queue: queue, transport: padTransport, clock: { [env] in env!.now }, scheduler: env,
                                 defaults: defaults, duplicateCheck: { _ in nil })
        driverSink = DriverHIDSink(queue: queue, transport: keyTransport)
        let keys = KeyDevices(queue: queue, transport: keyTransport, sink: driverSink, scheduler: env, capabilities: { [unowned self] in self.caps })
        let core = EngineCore(queue: queue, dext: dext, sink: pad, scheduler: env, defaults: defaults, mapping: .default,
                              keyDevices: keys, clock: { [env] in env!.now })
        return (core, keys)
    }

    func testTheHeartbeatRunsWhileOnlyTheKeyboardAndMouseExistWithNoPad() {
        let (core, keys) = makeCore()
        queue.sync { core.handleDextState(connected) }
        XCTAssertTrue(keys.driverUp)
        XCTAssertTrue(core.heartbeatRunning, "a held key with no pad must not be let go by the watchdog")
        queue.sync { env.advance(by: 2000) }
        XCTAssertEqual(padTransport.heartbeats, 4, "the pad's period, 500 ms")
        queue.sync { core.handleDextState(.stopped) }
        XCTAssertFalse(core.heartbeatRunning, "no slot, no heartbeat")
        let before = padTransport.heartbeats
        queue.sync { env.advance(by: 2000) }
        XCTAssertEqual(padTransport.heartbeats, before)
    }

    func testOnePadAndTheKeyDevicesShareOneTimer() {
        let (core, _) = makeCore()
        queue.sync { core.handleDextState(connected); core.controllerStatus(.active) }
        XCTAssertEqual(core.padState, .published("xbox-bt16-02e0"))
        padTransport.clear()
        queue.sync { env.advance(by: 2000) }
        XCTAssertEqual(padTransport.heartbeats, 4, "one heartbeat per period for every slot together")
        XCTAssertEqual(env.activeTimers, 1)
        // the pad goes: the keys keep the heartbeat
        queue.sync { core.unpublish() }
        XCTAssertTrue(core.heartbeatRunning)
        // the connection goes: nothing is left
        queue.sync { core.handleDextState(.stopped) }
        XCTAssertFalse(core.heartbeatRunning)
        XCTAssertEqual(env.activeTimers, 0)
    }

    func testWithOnlyAPadTheHeartbeatBehavesAsBefore() {
        caps = DextProtocol.Capability.pad                           // an older driver
        let (core, _) = makeCore()
        queue.sync { core.handleDextState(connected) }
        XCTAssertFalse(core.heartbeatRunning, "no slot yet")
        queue.sync { core.controllerStatus(.active) }
        XCTAssertTrue(core.heartbeatRunning)
        queue.sync { env.advance(by: 1000) }
        XCTAssertEqual(padTransport.heartbeats, 2)
    }

    func testAStallToldToBothSinksResendsTheHeldKey() {
        let (core, _) = makeCore()
        queue.sync { core.handleDextState(connected) }
        driverSink.key(KeyChord.key(26)!, down: true)
        queue.sync {}
        keyTransport.clear()
        queue.sync { env.stall(until: env.now + 3_000_000_000) }      // SIGSTOP for 3 s: the watchdog let go behind our back
        XCTAssertEqual(keyTransport.posts.map(\.bytes), [DriverHIDReports.keyboard(modifierBits: 0, usages: [26])], "re-sent whole")
        queue.sync { env.advance(by: 500) }
        XCTAssertEqual(keyTransport.posts.count, 1, "and only once")
    }

    func testAHeartbeatThatSaysNotReadyMarksTheKeyDevicesLostAndThePadSinkToo() {
        let (core, keys) = makeCore()
        queue.sync { core.handleDextState(connected); core.controllerStatus(.active) }
        padTransport.heartbeatResult = DextProtocol.krNotReady
        keyTransport.clear()
        queue.sync { env.advance(by: 500) }
        XCTAssertEqual(keys.keyboard, .waiting)
        XCTAssertEqual(core.padState, .publishing("xbox-bt16-02e0"), "the pad's own recovery is as it was")
        padTransport.heartbeatResult = KERN_SUCCESS
        queue.sync { env.advance(by: 1100) }
        XCTAssertTrue(keys.driverUp, "made again")
    }

    func testShutdownDestroysTheKeyboardAndMouseBeforeThePad() {
        let (core, keys) = makeCore()
        queue.sync { core.handleDextState(connected); core.controllerStatus(.active) }
        keyTransport.clear(); padTransport.clear()
        queue.sync { core.shutdown() }
        XCTAssertEqual(keyTransport.calls, [.neutral(1), .destroy(1), .neutral(2), .destroy(2)])
        XCTAssertEqual(keys.keyboard, .off)
        XCTAssertFalse(core.heartbeatRunning)
        XCTAssertTrue(dext.calls.contains("stop"))
    }
}
