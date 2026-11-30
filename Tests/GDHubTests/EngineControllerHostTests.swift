import XCTest
@testable import GDHub

/// C3a of docs/plans/controller-in-engine-plan.md: the engine's controller side. The host is built the way the engine builds it (the
/// control and the takeover on `ControlActor`, the sender being what the interface-4 reader's output call is), with a fake controller
/// behind the sender and a fake clock behind the timers, and driven by the engine's own signals: the receiver's presence, interface 4,
/// the console user, the Mac's sleep and wake, a Profile release, the link's commands, SIGTERM.
final class EngineControllerHostTests: XCTestCase {
    private var clock: FakeControlClock!
    private var device: FakeCorsairDevice!
    private var host: EngineControllerHost!
    private var store: ControllerInflightStore!
    private var folder: URL!
    private let alive = PidSet()
    private let changes = Locked(0)
    private let ownPid: Int32 = 4242

    override func setUp() async throws {
        clock = FakeControlClock()
        device = FakeCorsairDevice()
        // Never the owner's folder: a throw-away one under the unit tests' own.
        folder = try XCTUnwrap(MappingStore.testSupportDirectory).appendingPathComponent("host-\(UUID().uuidString)", isDirectory: true)
        store = ControllerInflightStore(url: folder.appendingPathComponent("dev-runs/.controller-inflight"))
        XCTAssertTrue(store.url.path.hasPrefix(MappingStore.testSupportDirectory!.path))
        host = makeHost()
    }

    override func tearDown() async throws {
        host.presenceChanged(.asleep)
        await clock.advance(30)
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeHost() -> EngineControllerHost {
        let device = device!, pids = alive, clock = clock!
        let h = EngineControllerHost(send: { packet in device.transmit(packet) }, store: store, scheduler: clock.scheduler,
                                     now: { clock.now }, pid: ownPid, processStart: 1_000,
                                     isProcessAlive: { pid, _ in pids.value.contains(pid) })
        device.bindReplies(to: h.control)
        clock.watch(h.control)
        clock.watch(h.takeover)
        h.onChange = { [changes] in changes.update { $0 += 1 } }
        return h
    }

    private func status() -> EngineControllerStatus {
        var r = EngineControllerStatus()
        host.statusFill(&r)
        return r
    }

    /// The linked receiver is active, interface 4 is present, and the console is this user's: the controller is on and its first
    /// reads are done (and forgotten).
    private func turnOn() async {
        host.interfaceFourChanged(present: true)
        host.presenceChanged(.active)
        await clock.advance(1)
        await ControlActor.barrier()
        device.clearLog()
    }

    @ControlActor
    private func changeTheController() async throws {
        let lease = try XCTUnwrap(host.takeover.begin(owner: "test"))
        lease.grantConsent()
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.lights([LEDColor](repeating: LEDColor(r: 255, g: 0, b: 255), count: 9)))
    }

    // MARK: On

    func testTheControllerIsOnOnlyWhenTheReceiverIsActiveAndInterfaceFourIsPresentAndThisUserIsAtTheConsole() async {
        host.presenceChanged(.active)
        await clock.advance(1)
        XCTAssertFalse(status().controllerOn, "interface 4 is not there yet")
        XCTAssertEqual(device.frames.count, 0, "nothing is sent")
        host.interfaceFourChanged(present: true)
        await clock.advance(1)
        await ControlActor.barrier()
        XCTAssertTrue(status().controllerOn)
        XCTAssertFalse(device.frames.isEmpty, "the first reads went out through the sender")
        let r = status()
        XCTAssertTrue(r.holdsControlChannel)
        XCTAssertEqual(r.controller.batteryPercent, 42.0)
        XCTAssertEqual(r.controller.sleepSetting, .minutes(30))
        XCTAssertEqual(r.controller.profileSlot, 1)
        XCTAssertEqual(r.controller.profileReadings, 1)
        XCTAssertFalse(r.controller.isBusy)
        XCTAssertFalse(r.controller.sleepControlHidden)
        XCTAssertGreaterThan(changes.get(), 0, "the status file and the link were told")
    }

    func testTheReceiverGoingQuietOrInterfaceFourGoingAwayTurnsItOffAndClearsTheReadings() async {
        await turnOn()
        host.presenceChanged(.asleep)
        await clock.advance(1)
        await ControlActor.barrier()
        XCTAssertFalse(status().controllerOn)
        XCTAssertNil(status().controller.batteryPercent)
        XCTAssertNil(status().controller.profileSlot)
        host.presenceChanged(.active)
        await clock.advance(1)
        XCTAssertTrue(status().controllerOn)
        XCTAssertEqual(status().controller.batteryPercent, 42.0)
        host.interfaceFourChanged(present: false)
        await clock.advance(1)
        await ControlActor.barrier()
        XCTAssertFalse(status().controllerOn)
        device.clearLog()
        let done = Locked<Bool?>(nil)
        host.applySleep(.minutes(5)) { ok, _ in done.update { $0 = ok } }
        await clock.advance(1)
        XCTAssertEqual(done.get(), false, "refused: the controller is not on")
        XCTAssertEqual(device.frames.count, 0, "and nothing was sent")
    }

    func testAnotherUserAtTheConsoleStopsEverythingTheEngineSends() async {
        await turnOn()
        host.consoleChanged(allowed: false)
        await clock.advance(1)
        await ControlActor.barrier()
        XCTAssertFalse(status().controllerOn)
        XCTAssertFalse(status().consoleUser)
        device.clearLog()
        let done = Locked<Bool?>(nil)
        host.applySleep(.off) { ok, _ in done.update { $0 = ok } }
        host.refreshProfileSoon()
        host.presenceChanged(.active)                                           // still streaming: no effect while switched out
        await clock.advance(2)
        XCTAssertEqual(done.get(), false)
        XCTAssertEqual(device.frames.count, 0, "switched out: no request goes to the controller")
        host.consoleChanged(allowed: true)
        await clock.advance(1)
        XCTAssertTrue(status().controllerOn, "switched in: on again")
        XCTAssertTrue(status().consoleUser)
        XCTAssertFalse(device.frames.isEmpty, "and the reads are made again")
    }

    // MARK: The link's commands

    func testASleepPresetIsAppliedAndTheCompletionSaysSo() async {
        await turnOn()
        let done = Locked<(Bool, String?)?>(nil)
        host.applySleep(.minutes(5)) { ok, detail in done.update { $0 = (ok, detail) } }
        await clock.advance(2)
        XCTAssertEqual(done.get()?.0, true)
        XCTAssertEqual(device.count("set mode 2"), 1)
        XCTAssertEqual(device.count("set 0e"), 1, "the timer was written")
        XCTAssertTrue(device.hardwareMode, "and the controller is back in its own mode")
    }

    func testTheGiveBackCommandRestoresAChangedController() async throws {
        await turnOn()
        try await changeTheController()
        XCTAssertTrue(status().controller.isChanged)
        XCTAssertTrue(status().controller.showsGiveBack)
        XCTAssertTrue(status().controller.sleepControlHidden)
        XCTAssertTrue(store.exists)
        let done = Locked<(Bool, String?)?>(nil)
        host.giveBack { ok, detail in done.update { $0 = (ok, detail) } }
        await clock.advance(2)
        XCTAssertEqual(done.get()?.0, true)
        XCTAssertTrue(device.hardwareMode)
        XCTAssertFalse(store.exists)
        XCTAssertFalse(status().controller.isChanged)
        XCTAssertFalse(status().controller.showsGiveBack)
    }

    func testAGiveBackWhileAnotherCopyHoldsTheControllerIsRefused() async throws {
        alive.value = [777]
        try store.write(ControllerInflightFile(pid: 777, processStart: 1, state: ControllerChangeState(softwareMode: true)))
        host = makeHost()
        host.start()
        await turnOn()
        XCTAssertTrue(status().controller.externallyChanged)
        let done = Locked<(Bool, String?)?>(nil)
        host.giveBack { ok, detail in done.update { $0 = (ok, detail) } }
        await clock.advance(1)
        XCTAssertEqual(done.get()?.0, false)
        XCTAssertEqual(done.get()?.1, "another copy of GDHub holds the controller")
        XCTAssertEqual(device.frames.count, 0)
    }

    func testAProfileReleaseReadsTheSlotSoon() async {
        await turnOn()
        host.profileReleased()
        await clock.advance(0.5)
        XCTAssertGreaterThanOrEqual(device.count("get 6e"), 1, "the slot was read")
        XCTAssertEqual(status().controller.profileReadings, 2, "a repeated reading counts, so the app sees it")
    }

    // MARK: Restore triggers

    func testAPowerCycleWhileChangedRestoresWhenTheControllerIsBackOn() async throws {
        await turnOn()
        try await changeTheController()
        device.powerCycle(keyTableSurvives: true)
        host.presenceChanged(.asleep)
        await clock.advance(1)
        device.clearLog()
        host.presenceChanged(.active)
        await clock.advance(2)
        XCTAssertTrue(device.hardwareMode)
        XCTAssertFalse(store.exists)
        XCTAssertFalse(status().controller.isChanged)
    }

    func testLaunchGivesBackWhatADeadCopyLeftAndTheFileIsTheEnginesOwnFromThen() async throws {
        try store.write(ControllerInflightFile(pid: 777, processStart: 1, state: ControllerChangeState(softwareMode: true)))
        device.mode = 2
        host = makeHost()
        host.start()
        await clock.advance(1)
        XCTAssertEqual(store.read()?.pid, ownPid, "the engine's pid ...")
        XCTAssertEqual(store.read()?.processStart, 1_000, "... and start time")
        XCTAssertTrue(status().controller.showsGiveBack)
        XCTAssertEqual(device.frames.count, 0, "the controller is not on yet: nothing is sent")
        await turnOn()
        await clock.advance(2)
        XCTAssertTrue(device.hardwareMode, "restored as soon as it is on")
        XCTAssertFalse(store.exists)
    }

    func testMacSleepStartsTheRestoreAndSaysWhenItIsOver() async throws {
        await turnOn()
        try await changeTheController()
        let finished = Flag()
        host.macWillSleep { finished.set() }
        await clock.advance(2)
        XCTAssertTrue(finished.value)
        XCTAssertTrue(device.hardwareMode)
        XCTAssertFalse(store.exists)
    }

    func testMacSleepWithNothingOwedFinishesAtOnce() async {
        await turnOn()
        let finished = Flag()
        host.macWillSleep { finished.set() }
        await ControlActor.barrier()
        XCTAssertTrue(finished.value)
        XCTAssertEqual(device.frames.count, 0)
    }

    func testMacWakeRestoresWhatIsStillOwed() async throws {
        await turnOn()
        try await changeTheController()
        device.clearLog()
        host.macDidWake()
        await clock.advance(2)
        XCTAssertTrue(device.hardwareMode)
        XCTAssertFalse(store.exists)
    }

    // MARK: SIGTERM

    func testTheExitRestoreGivesTheControllerBackWithinItsBudget() async throws {
        await turnOn()
        try await changeTheController()
        let host = host!
        let result = await Task.detached { host.restoreBeforeExit(budget: 5) }.value
        XCTAssertEqual(result, .done)
        XCTAssertTrue(device.hardwareMode)
        XCTAssertFalse(store.exists)
    }

    func testTheExitRestoreDoesNothingWhenNothingIsChangedOrTheControllerCannotBeReached() async throws {
        await turnOn()
        let host = host!
        let first = await Task.detached { host.restoreBeforeExit(budget: 1) }.value
        XCTAssertEqual(first, .notNeeded)
        try await changeTheController()
        self.host.presenceChanged(.asleep)
        await clock.advance(1)
        let second = await Task.detached { host.restoreBeforeExit(budget: 1) }.value
        XCTAssertEqual(second, .notNeeded, "off: waiting would not help; the file stays for the next launch")
        XCTAssertTrue(store.exists)
    }

    func testTheExitRestoreGivesUpAtItsBudgetWhenTheControllerDoesNotAnswer() async throws {
        await turnOn()
        try await changeTheController()
        device.silent = true
        let host = host!
        let started = Date()
        let result = await Task.detached { host.restoreBeforeExit(budget: 0.3) }.value
        XCTAssertEqual(result, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2.0)
        XCTAssertTrue(store.exists, "the file stays: the next launch finishes the restore")
    }
}
