import XCTest
@testable import GDHub

/// P2 of docs/plans/app-profiles-plan.md: the controller-hold in the engine. The engine's controller host is built the way the engine
/// builds it (the control, the takeover and the hold on `ControlActor`, the sender being the interface-4 reader's output call), with a
/// fake controller behind the sender, a fake clock behind every timer, a private in-flight file and the hold's own two files in memory
/// (or in a throw-away folder). It is driven by the engine's own signals: the receiver's presence, interface 4, the console user, the
/// Mac's sleep and wake, report 0x06's software-mode bit, the link's commands, SIGTERM. Nothing here touches the real data folder.
final class ControllerHoldTests: XCTestCase {
    private var clock: FakeControlClock!
    private var device: FakeCorsairDevice!
    private var host: EngineControllerHost!
    private var inflight: ControllerInflightStore!
    private var holdStore: HoldStore!
    private var folder: URL!
    private let alive = PidSet()
    private let ownPid: Int32 = 4242
    private let engaged = Locked<[Bool]>([])
    /// Wall-clock seconds, as the set-up counter sees them: a fixed base and the fake clock.
    private let wallBase: TimeInterval = 1_700_000_000

    /// The key table of the owner's controller (read 2026-11-29): bytes 0, 15, 24, 25 and G1-G5 (26-30) are 0, everything else 1.
    private var ownerTable: [UInt8] {
        [0] + [UInt8](repeating: 1, count: 14) + [0] + [UInt8](repeating: 1, count: 8) + [0, 0] + [UInt8](repeating: 0, count: 5) + [1]
    }
    /// What the hold writes: the owner's table with G1-G5 at 1.
    private var holdTable: [UInt8] {
        var t = ownerTable
        for b in 26...30 { t[b] = 1 }
        return t
    }

    override func setUp() async throws {
        clock = FakeControlClock()
        device = FakeCorsairDevice()
        device.keyTable = ownerTable
        folder = try XCTUnwrap(MappingStore.testSupportDirectory).appendingPathComponent("hold-\(UUID().uuidString)", isDirectory: true)
        inflight = ControllerInflightStore(url: folder.appendingPathComponent("dev-runs/.controller-inflight"))
        XCTAssertTrue(inflight.url.path.hasPrefix(MappingStore.testSupportDirectory!.path))
        holdStore = HoldStore()
        host = makeHost()
    }

    override func tearDown() async throws {
        host.presenceChanged(.asleep)
        await clock.advance(30)
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeHost(store: HoldStore? = nil, parameters: HoldParameters = HoldParameters()) -> EngineControllerHost {
        let device = device!, pids = alive, clock = clock!, base = wallBase
        let h = EngineControllerHost(send: { packet in device.transmit(packet) }, store: inflight, scheduler: clock.scheduler,
                                     now: { clock.now }, pid: ownPid, processStart: 1_000,
                                     isProcessAlive: { pid, _ in pids.value.contains(pid) },
                                     holdStore: store ?? holdStore, holdParameters: parameters, wallNow: { base + clock.now })
        device.bindReplies(to: h.control)
        clock.watch(h.control)
        clock.watch(h.takeover)
        clock.watch(h.hold)
        let engaged = engaged
        h.onHoldEngaged = { on in engaged.update { $0.append(on) } }
        return h
    }

    private func status() -> EngineControllerStatus {
        var r = EngineControllerStatus()
        host.statusFill(&r)
        return r
    }

    private var hold: HoldReadout { status().controller.hold }

    /// The receiver is active, interface 4 is present and the console is this user's; the hold (if its setting is on) sets up.
    private func turnOn() async {
        host.interfaceFourChanged(present: true)
        host.presenceChanged(.active)
        await clock.advance(1)
        await ControlActor.barrier()
    }

    private func startAndSet(_ on: Bool) async {
        host.start()
        await clock.advance(0)
        let done = Flag()
        host.setHold(on) { _, _ in done.set() }
        await clock.advance(0)
        XCTAssertTrue(done.value)
    }

    /// The setting on, the controller on, and the hold held.
    private func held() async {
        await startAndSet(true)
        await turnOn()
        XCTAssertEqual(hold.state, .held)
    }

    /// Software mode comes up in the frames: the hold sees bit 0x02 of byte 15 set.
    private func bit(_ on: Bool) async {
        host.softwareModeChanged(on: on)
        await clock.advance(0)
    }

    private func wrote(_ name: String) -> Int { device.count(name) }

    // MARK: The setting

    func testNothingIsWrittenWhileTheSettingIsOff() async {
        host.start()
        await clock.advance(0)
        await turnOn()
        XCTAssertFalse(hold.setting)
        XCTAssertEqual(hold.state, .off)
        XCTAssertTrue(device.hardwareMode)
        XCTAssertEqual(wrote("set mode 2"), 0)
        XCTAssertEqual(wrote("write 0"), 0)
        XCTAssertEqual(wrote("write 1"), 0)
        XCTAssertFalse(inflight.exists)
        XCTAssertEqual(device.keyTable, ownerTable)
    }

    func testTheSettingIsStoredAndStartsOffAndASetupFollowsWhenItIsTurnedOnWhileTheControllerIsOn() async {
        host.start()
        await clock.advance(0)
        await turnOn()
        XCTAssertEqual(hold.state, .off)
        let done = Flag()
        host.setHold(true) { ok, _ in if ok { done.set() } }
        await clock.advance(2)
        XCTAssertTrue(done.value)
        XCTAssertTrue(hold.setting)
        XCTAssertEqual(hold.state, .held)
        XCTAssertTrue(holdStore.loadSetting(), "the engine stored it")
    }

    func testTheSettingLivesInAFileAndTheDefaultIsOff() throws {
        let setting = folder.appendingPathComponent("state/controller-hold.json")
        let setups = folder.appendingPathComponent("state/controller-hold-setups.json")
        let a = HoldStore(settingURL: setting, setUpsURL: setups)
        XCTAssertFalse(a.loadSetting())
        a.saveSetting(true)
        a.recordSetUp(now: 1_000, window: 120)
        a.recordSetUp(now: 1_050, window: 120)
        let b = HoldStore(settingURL: setting, setUpsURL: setups)
        XCTAssertTrue(b.loadSetting())
        XCTAssertEqual(b.recentSetUps(now: 1_060, window: 120), [1_000, 1_050], "the counter survives a new process")
        XCTAssertEqual(b.recentSetUps(now: 1_130, window: 120), [1_050], "and forgets what is older than the window")
        a.saveSetting(false)
        XCTAssertFalse(b.loadSetting())
        try? "{ not json".write(to: setting, atomically: true, encoding: .utf8)
        XCTAssertFalse(HoldStore(settingURL: setting, setUpsURL: setups).loadSetting(), "unreadable means off")
    }

    // MARK: Setting up

    func testTheHoldSetsUpWhenTheControllerTurnsOnWithTheSettingOn() async {
        await held()
        XCTAssertEqual(device.mode, 2, "software mode")
        XCTAssertEqual(device.keyTable, holdTable, "the owner's table with G1-G5 at 1 and every other byte as read")
        XCTAssertEqual(device.lighting.count, 27)
        XCTAssertEqual([device.lighting[0], device.lighting[9], device.lighting[18]], [1, 0xFF, 1], "LED index 0 is pure green (0 is raised to the lighting's lowest value, 1)")
        XCTAssertEqual(device.lighting[1], 1, "the other LEDs are dark (the lowest value)")
        XCTAssertTrue(status().controller.isChanged)
        XCTAssertTrue(inflight.exists, "the guard's in-flight file covers it")
        XCTAssertEqual(inflight.read()?.keyTableCopy, ownerTable, "the restore copy is the first accepted reading")
        XCTAssertFalse(status().controller.sleepControlHidden, "the sleep presets stay available under the hold")
        XCTAssertEqual(hold.colour, "#00FF00")
        XCTAssertEqual(hold.colourName, "Green")
        XCTAssertEqual(engaged.get(), [true])
        // The order of the steps: the table is read first, then software mode, then the table is written and read back, then the colour.
        let t = device.trace
        let readFirst = t.firstIndex(of: "read 1")!, mode = t.firstIndex(of: "set mode 2")!
        let write = t.firstIndex(of: "write 1")!, colour = t.firstIndex(of: "write 0")!
        XCTAssertLessThan(readFirst, mode)
        XCTAssertLessThan(mode, write)
        XCTAssertLessThan(write, colour)
        XCTAssertEqual(t.filter { $0 == "read 1" }.count, 2, "read once, and once more to read the written table back")
    }

    func testTheKeepAliveAndTheColourRewriteRunWhileHeld() async {
        await held()
        device.clearLog()
        await clock.advance(20)
        XCTAssertGreaterThanOrEqual(wrote("hb 08"), 1, "the keep-alive goes to the receiver")
        XCTAssertGreaterThanOrEqual(wrote("hb 09"), 1, "and to the controller")
        XCTAssertEqual(wrote("write 0"), 0, "row 19: no colour write in the first 30 s")
        await clock.advance(45)
        XCTAssertEqual(wrote("write 0"), 2, "the colour is written again every 30 s (at 30 and 60 s)")
        XCTAssertEqual(HoldParameters().lightRewriteEvery, 30)
        XCTAssertFalse(HoldParameters().giveBackKeepsLights, "row 19: the handle left open still gave the rainbow")
        XCTAssertEqual(device.mode, 2)
    }

    func testSettingUpAgainAfterThePowerIsCycled() async {
        await held()
        device.powerCycle(keyTableSurvives: true)
        device.keyTable = ownerTable                                          // switched off and on, the table is the controller's own again
        host.presenceChanged(.asleep)
        await clock.advance(1)
        XCTAssertEqual(hold.state, .off, "not holding while the controller is off")
        device.clearLog()
        host.presenceChanged(.active)
        await clock.advance(3)
        XCTAssertEqual(hold.state, .held)
        XCTAssertEqual(device.mode, 2)
        XCTAssertEqual(device.keyTable, holdTable)
        XCTAssertGreaterThanOrEqual(wrote("set mode 1"), 1, "the guard gave the controller back first, as for every restore")
        XCTAssertEqual(engaged.get().last, true)
    }

    func testSettingUpAgainAfterTheMacWakes() async throws {
        await held()
        let finished = Flag()
        host.macWillSleep { finished.set() }
        await clock.advance(3)
        XCTAssertTrue(finished.value)
        XCTAssertTrue(device.hardwareMode, "Mac sleep ends the hold: the controller is given back")
        XCTAssertEqual(device.keyTable, ownerTable, "with its own table")
        XCTAssertEqual(hold.state, .off)
        XCTAssertFalse(inflight.exists)
        await clock.advance(30)
        XCTAssertTrue(device.hardwareMode, "it does not set up again while the Mac sleeps")
        host.macDidWake()
        await clock.advance(3)
        XCTAssertEqual(hold.state, .held, "wake sets it up again")
        XCTAssertEqual(device.mode, 2)
        XCTAssertEqual(device.keyTable, holdTable)
    }

    func testTheHoldSetsUpAgainAtLaunchAfterACrashAndTheRestoreComesFirst() async throws {
        // An engine that crashed while holding left the controller in software mode with the hold's table and a file for its copy.
        device.mode = 2
        device.keyTable = holdTable
        try inflight.write(ControllerInflightFile(pid: 777, processStart: 1, state: ControllerChangeState(
            keyTableCopy: ownerTable, keyTableCopyRead: true, keyTableWritten: true, softwareMode: true, opened: [])))
        await startAndSet(true)
        await turnOn()
        XCTAssertEqual(hold.state, .held)
        let t = device.trace
        let giveBack = t.firstIndex(of: "set mode 1")!
        let setUp = t.lastIndex(of: "set mode 2")!
        XCTAssertLessThan(giveBack, setUp, "the dead copy's restore is first, then the set-up")
        XCTAssertEqual(inflight.read()?.keyTableCopy, ownerTable, "and the table the set-up read was the owner's again")
    }

    // MARK: The key table

    func testALaterReadingThatIsTheHoldsOwnTableIsOnlyReadBack() async {
        await held()
        await bit(true)                                    // software mode was seen in this set-up
        device.mode = 1                                    // the controller lapsed out of it; its table is still the one written
        await bit(false)
        device.clearLog()
        await clock.advance(11)
        XCTAssertEqual(hold.state, .held)
        XCTAssertEqual(device.mode, 2)
        XCTAssertEqual(wrote("write 1"), 0, "the table is still written: it is read, and read back, and not written again")
        XCTAssertEqual(wrote("read 1"), 2)
        XCTAssertEqual(device.keyTable, holdTable)
    }

    func testALaterReadingThatIsNeitherTheCopyNorTheHoldsOwnStopsTheHoldWithANoteAndGivesTheControllerBack() async {
        await held()
        await bit(true)
        device.mode = 1
        device.keyTable[3] = 0                             // somebody else changed the table meanwhile (iCUE)
        await bit(false)
        await clock.advance(11)
        XCTAssertEqual(hold.state, .stopped)
        XCTAssertNotNil(hold.note)
        XCTAssertTrue(hold.note?.contains("neither") == true, hold.note ?? "")
        XCTAssertTrue(device.hardwareMode)
        XCTAssertFalse(status().controller.isChanged)
        XCTAssertEqual(hold.menuLine?.hasPrefix("GDHub stopped holding the controller: "), true)
        await clock.advance(120)
        XCTAssertTrue(device.hardwareMode, "a stopped hold does not try again by itself")
    }

    func testAFirstReadingThatIsNotAcceptedStopsTheHoldAndNothingIsWritten() async {
        device.readOverride = [UInt8](repeating: 5, count: 32)                 // not a key table the guard accepts
        await startAndSet(true)
        await turnOn()
        XCTAssertEqual(hold.state, .stopped)
        XCTAssertTrue(hold.note?.contains("changed nothing") == true, hold.note ?? "")
        XCTAssertEqual(wrote("set mode 2"), 0)
        XCTAssertEqual(wrote("write 1"), 0)
        XCTAssertEqual(wrote("write 0"), 0)
        XCTAssertTrue(device.hardwareMode)
        XCTAssertEqual(device.keyTable, ownerTable)
    }

    func testATableThatDoesNotReadBackAsWrittenGivesTheControllerBackWithANote() async {
        // The controller answers every read with the owner's table, so the write cannot be read back.
        device.readOverride = ownerTable
        await startAndSet(true)
        await turnOn()
        XCTAssertEqual(hold.state, .stopped)
        XCTAssertTrue(hold.note?.contains("did not read back") == true, hold.note ?? "")
        XCTAssertTrue(device.hardwareMode, "given back")
        XCTAssertEqual(wrote("write 0"), 0, "and the colour was never written")
        XCTAssertEqual(engaged.get().last, false)
    }

    func testSoftwareModeThatIsRefusedGivesTheControllerBackWithANote() async {
        device.refuseSoftwareMode = true
        await startAndSet(true)
        await turnOn()
        XCTAssertEqual(hold.state, .stopped)
        XCTAssertTrue(hold.note?.contains("software mode") == true, hold.note ?? "")
        XCTAssertTrue(device.hardwareMode)
        XCTAssertEqual(device.keyTable, ownerTable)
    }

    // MARK: Lapses

    func testALapseIsOnlyCountedAfterSoftwareModeWasSeenSet() async {
        await held()
        device.mode = 1
        await bit(false)                                   // never seen set in this set-up: not a lapse
        await clock.advance(30)
        XCTAssertEqual(device.mode, 1, "nothing was set up again")
        XCTAssertEqual(hold.state, .held)
        XCTAssertEqual(hold.lapses, 0)
    }

    func testALapseSetsUpAgainButAtMostOncePerTenSeconds() async {
        await held()
        await bit(true)
        device.mode = 1
        await bit(false)
        XCTAssertEqual(hold.lapses, 1)
        XCTAssertEqual(hold.state, .settingUp)
        await clock.advance(5)
        XCTAssertEqual(device.mode, 1, "the first set-up was moments ago: it waits")
        await clock.advance(5)
        XCTAssertEqual(device.mode, 2, "and sets up again once ten seconds have passed since that set-up")
        XCTAssertEqual(hold.state, .held)
    }

    func testTheStatusCountsLapsesAndSetUpsSinceTheEngineStarted() async {
        await held()
        XCTAssertEqual(hold.setUpsTotal, 1)
        XCTAssertEqual(hold.lapsesTotal, 0)
        await bit(true); device.mode = 1; await bit(false)
        XCTAssertEqual(hold.lapsesTotal, 1)
        await clock.advance(11)
        XCTAssertEqual(hold.setUpsTotal, 2, "the set-up after the lapse is counted")
        await clock.advance(70)
        XCTAssertEqual(hold.lapsesTotal, 1, "the minute's count ages out, the total does not")
        XCTAssertEqual(hold.setUpsTotal, 2)
        // They cross the link and an older status without them reads as zero.
        let decoded = status().encoded().flatMap { EngineControllerStatus.decode($0) }
        XCTAssertEqual(decoded?.controller.hold.lapsesTotal, 1)
        XCTAssertEqual(decoded?.controller.hold.setUpsTotal, 2)
        let old = try? JSONDecoder().decode(HoldReadout.self, from: Data(#"{"setting":true,"state":"held","lapses":1}"#.utf8))
        XCTAssertEqual(old?.lapsesTotal, 0)
        XCTAssertEqual(old?.setUpsTotal, 0)
    }

    func testThreeLapsesInAMinuteStopTheHoldWithANote() async {
        await held()
        for round in 1...3 {
            await bit(true)
            device.mode = 1
            await bit(false)
            if round < 3 { await clock.advance(11); XCTAssertEqual(hold.state, .held, "after lapse \(round)") }
        }
        await clock.advance(2)
        XCTAssertEqual(hold.state, .stopped)
        XCTAssertTrue(hold.note?.contains("3 times in a minute") == true, hold.note ?? "")
        XCTAssertTrue(device.hardwareMode)
        XCTAssertEqual(device.keyTable, ownerTable)
        XCTAssertEqual(engaged.get().last, false)
    }

    func testLapsesAreForgottenAfterAMinute() async {
        await held()
        for _ in 1...2 {
            await bit(true); device.mode = 1; await bit(false)
            await clock.advance(11)
        }
        await clock.advance(60)
        await bit(true); device.mode = 1; await bit(false)
        await clock.advance(11)
        XCTAssertEqual(hold.state, .held, "the first two are older than a minute")
    }

    func testAPowerCycleIsNotALapse() async {
        await held()
        await bit(true)
        device.powerCycle(keyTableSurvives: true)
        device.keyTable = ownerTable
        host.presenceChanged(.asleep)
        await clock.advance(1)
        await bit(false)                                   // the reader sees the first report of the controller in its own mode
        host.presenceChanged(.active)
        await clock.advance(3)
        XCTAssertEqual(hold.state, .held)
        XCTAssertEqual(hold.lapses, 0)
    }

    // MARK: The set-up counter

    func testMoreThanFiveSetupsInTwoMinutesPauseTheHoldAndItLooksAgainLater() async {
        for i in 0..<5 { holdStore.recordSetUp(now: wallBase - Double(5 - i), window: 120) }
        await startAndSet(true)
        await turnOn()
        XCTAssertEqual(hold.state, .paused)
        XCTAssertTrue(hold.note?.contains("more than 5 times in 2 minutes") == true, hold.note ?? "")
        XCTAssertEqual(hold.menuLine?.hasPrefix("GDHub paused holding the controller: "), true)
        XCTAssertTrue(device.hardwareMode)
        XCTAssertEqual(wrote("set mode 2"), 0)
        XCTAssertFalse(status().controller.isChanged)
        await clock.advance(130)
        host.presenceChanged(.asleep)
        await clock.advance(1)
        host.presenceChanged(.active)
        await clock.advance(3)
        XCTAssertEqual(hold.state, .held, "two minutes later the next time the controller is on, it sets up")
    }

    func testEverySetupIsCountedIncludingTheOnesAfterALapse() async {
        await held()
        XCTAssertEqual(holdStore.recentSetUps(now: wallBase + clock.now, window: 120).count, 1)
        await bit(true); device.mode = 1; await bit(false)
        await clock.advance(11)
        XCTAssertEqual(holdStore.recentSetUps(now: wallBase + clock.now, window: 120).count, 2)
    }

    // MARK: What ends the hold

    func testSIGTERMGivesTheControllerBackAndItDoesNotSetUpAgain() async {
        await held()
        let host = host!
        let result = await Task.detached { host.restoreBeforeExit(budget: 5) }.value
        XCTAssertEqual(result, .done)
        XCTAssertTrue(device.hardwareMode)
        XCTAssertEqual(device.keyTable, ownerTable)
        XCTAssertFalse(inflight.exists)
        await clock.advance(30)
        XCTAssertTrue(device.hardwareMode, "the engine is going away: nothing sets up again")
        XCTAssertEqual(hold.state, .off)
        XCTAssertTrue(holdStore.loadSetting(), "the setting itself stays on for the next launch")
    }

    func testTheMenusGiveBackTurnsTheSettingOffAndGivesTheControllerBack() async {
        await held()
        let done = Locked<(Bool, String?)?>(nil)
        host.giveBack { ok, detail in done.update { $0 = (ok, detail) } }
        await clock.advance(3)
        XCTAssertEqual(done.get()?.0, true)
        XCTAssertTrue(device.hardwareMode)
        XCTAssertEqual(device.keyTable, ownerTable)
        XCTAssertFalse(hold.setting)
        XCTAssertFalse(holdStore.loadSetting())
        XCTAssertEqual(hold.state, .off)
        await clock.advance(60)
        XCTAssertTrue(device.hardwareMode, "and it does not come back")
        XCTAssertFalse(status().controller.showsGiveBack)
    }

    func testTurningTheSettingOffGivesTheControllerBackFirst() async {
        await held()
        let done = Flag()
        host.setHold(false) { _, _ in done.set() }
        await clock.advance(3)
        XCTAssertTrue(done.value)
        XCTAssertTrue(device.hardwareMode)
        XCTAssertEqual(device.keyTable, ownerTable)
        XCTAssertEqual(hold.state, .off)
        XCTAssertFalse(hold.setting)
        XCTAssertFalse(inflight.exists)
        XCTAssertEqual(engaged.get().last, false)
        // On again: sets up again.
        host.setHold(true) { _, _ in }
        await clock.advance(3)
        XCTAssertEqual(hold.state, .held)
    }

    func testTurningTheSettingOffAndOnAgainEndsAStop() async {
        device.refuseSoftwareMode = true
        await startAndSet(true)
        await turnOn()
        XCTAssertEqual(hold.state, .stopped)
        device.refuseSoftwareMode = false
        host.setHold(false) { _, _ in }
        await clock.advance(2)
        host.setHold(true) { _, _ in }
        await clock.advance(3)
        XCTAssertEqual(hold.state, .held)
        XCTAssertNil(hold.note)
    }

    func testAConsoleUserSwitchOutEndsTheHoldAndSwitchingBackSetsItUpAgain() async {
        await held()
        host.consoleChanged(allowed: false)
        await clock.advance(2)
        XCTAssertEqual(hold.state, .off)
        XCTAssertEqual(engaged.get().last, false)
        device.clearLog()
        await clock.advance(60)
        XCTAssertEqual(device.frames.count, 0, "nothing is sent while another user is at the console")
        host.consoleChanged(allowed: true)
        await clock.advance(4)
        XCTAssertEqual(hold.state, .held, "back at the console: restored, then set up again")
        XCTAssertEqual(device.mode, 2)
        XCTAssertEqual(device.keyTable, holdTable)
        XCTAssertEqual(inflight.read()?.keyTableCopy, ownerTable)
    }

    // MARK: Developer runs

    private func developerContext() -> EngineCallContext {
        EngineCallContext(peer: EnginePeer(pid: 7, executablePath: GDHubID.appExecutablePath), scope: ConnectionScopedState(),
                          mayChangeController: true)
    }

    @ControlActor
    private func leaseOwner() -> String? { host.takeover.lease?.owner }

    func testADeveloperRunThatChangesTheControllerEndsTheHoldFirstAndTheHoldComesBackWhenTheRunEnds() async {
        await held()
        let context = developerContext()
        let answers = Locked<[String?]>([])
        host.leaseBegin(owner: "developer run", context: context) { why in answers.update { $0.append(why) } }
        await clock.advance(3)
        XCTAssertEqual(answers.get().count, 1)
        XCTAssertNil(answers.get().first ?? "refused", "granted")
        XCTAssertTrue(device.hardwareMode, "the hold gave the controller back before the run's lease began")
        XCTAssertEqual(device.keyTable, ownerTable)
        XCTAssertEqual(hold.state, .off)
        XCTAssertFalse(status().controller.isChanged)
        let owner = await leaseOwner()
        XCTAssertEqual(owner, "developer run")
        XCTAssertEqual(engaged.get().last, false)
        await clock.advance(60)
        XCTAssertTrue(device.hardwareMode, "the hold waits for the run")
        host.leaseEnd(context: context) { _ in }
        await clock.advance(4)
        XCTAssertEqual(hold.state, .held, "it sets up again when the run ends")
        XCTAssertEqual(device.mode, 2)
        XCTAssertEqual(device.keyTable, holdTable)
    }

    func testADeveloperRunThatIsRefusedStillLetsTheHoldComeBackWhenTheOtherRunEnds() async {
        await held()
        let first = developerContext(), second = developerContext()
        let answers = Locked<[String?]>([])
        host.leaseBegin(owner: "developer run", context: first) { why in answers.update { $0.append(why) } }
        await clock.advance(3)
        host.leaseBegin(owner: "another run", context: second) { why in answers.update { $0.append(why) } }
        await clock.advance(3)
        XCTAssertEqual(answers.get().count, 2)
        XCTAssertNil(answers.get()[0] ?? nil, "the first run is granted")
        XCTAssertEqual(answers.get()[1], "Another run already holds the controller", "the second is refused in the guard's words")
        XCTAssertEqual(hold.state, .off)
        host.leaseEnd(context: first) { _ in }
        await clock.advance(4)
        XCTAssertEqual(hold.state, .held)
    }

    // MARK: The sleep timer and the slot reads

    func testASleepPresetIsWrittenInsideTheHoldWithoutTheClosingModeOneStep() async {
        await held()
        device.clearLog()
        let done = Locked<(Bool, String?)?>(nil)
        host.applySleep(.minutes(5)) { ok, detail in done.update { $0 = (ok, detail) } }
        await clock.advance(3)
        XCTAssertEqual(done.get()?.0, true, done.get()?.1 ?? "")
        XCTAssertEqual(wrote("set 0e"), 1, "the timer was written")
        XCTAssertEqual(wrote("set mode 1"), 0, "without the closing step that gives the controller back")
        XCTAssertEqual(device.mode, 2, "the controller is still in software mode")
        XCTAssertEqual(hold.state, .held)
    }

    func testASleepPresetOutsideTheHoldStillGivesTheControllerBackItsOwnMode() async {
        host.start()
        await clock.advance(0)
        await turnOn()
        device.clearLog()
        host.applySleep(.minutes(5)) { _, _ in }
        await clock.advance(3)
        XCTAssertEqual(wrote("set mode 2"), 1)
        XCTAssertEqual(wrote("set mode 1"), 1)
        XCTAssertTrue(device.hardwareMode)
    }

    /// The control's 60 s tick (its own real timer, which the fake clock does not drive).
    @ControlActor
    private func minuteTick() { host.control.refreshPeriodic() }

    func testTheSlotIsNotReadWhileHeldNeitherEveryMinuteNorAfterAProfileRelease() async {
        await held()
        device.clearLog()
        await minuteTick()
        await clock.advance(1)
        host.profileReleased()
        await clock.advance(3)
        XCTAssertEqual(wrote("get 6e"), 0, "no read of property 0x6E while held")
        XCTAssertGreaterThanOrEqual(wrote("get 0f"), 1, "the battery is still read")
    }

    func testTheSlotIsReadAgainOnceTheHoldIsOff() async {
        await held()
        host.setHold(false) { _, _ in }
        await clock.advance(3)
        device.clearLog()
        host.profileReleased()
        await clock.advance(3)
        XCTAssertGreaterThanOrEqual(wrote("get 6e"), 1)
        device.clearLog()
        await minuteTick()
        await clock.advance(1)
        XCTAssertGreaterThanOrEqual(wrote("get 6e"), 1, "and the 60 s read too")
    }

    // MARK: Status

    func testTheStatusSaysWhatTheHoldIsDoing() async {
        host.start()
        await clock.advance(0)
        XCTAssertEqual(hold, HoldReadout())
        host.setHold(true) { _, _ in }
        await clock.advance(0)
        XCTAssertTrue(hold.setting)
        XCTAssertEqual(hold.state, .off, "waiting for the controller")
        XCTAssertNil(hold.colour)
        await turnOn()
        XCTAssertEqual(hold.state, .held)
        XCTAssertEqual(hold.colour, "#00FF00")
        XCTAssertNil(hold.menuLine, "no line while it holds")
        // It crosses the link and the file as JSON.
        let encoded = status().encoded()
        let decoded = encoded.flatMap { EngineControllerStatus.decode($0) }
        XCTAssertEqual(decoded?.controller.hold, hold)
    }

    func testAnOldStatusFileWithoutTheHoldDecodesWithTheHoldOff() throws {
        let json = #"{"schema":1,"controller":{"batteryPercent":40}}"#
        let r = try XCTUnwrap(EngineControllerStatus.decode(Data(json.utf8)))
        XCTAssertEqual(r.controller.hold, HoldReadout())
        XCTAssertEqual(r.controller.batteryPercent, 40)
    }

    // MARK: The engine-side wiring

    func testTheHoldIsEngagedFromTheStartOfTheSetupToTheEndOfTheGiveBack() async {
        host.start()
        await clock.advance(0)
        await turnOn()
        XCTAssertEqual(engaged.get(), [])
        host.setHold(true) { _, _ in }
        await clock.advance(3)
        XCTAssertEqual(engaged.get(), [true])
        host.setHold(false) { _, _ in }
        await clock.advance(3)
        XCTAssertEqual(engaged.get(), [true, false], "each change once")
    }

    // MARK: P4: the bar follows the active profile

    private let blue = ProfileReadout(id: "B", name: "Racing", colour: "#0000FF")
    private let green = ProfileReadout(id: "A", name: "Default", colour: "#00FF00")
    /// LED index 0 of the lighting write: the red, green and blue planes' first byte.
    private var barBytes: [UInt8] { [device.lighting[0], device.lighting[9], device.lighting[18]] }

    func testTheStatusCarriesTheActiveProfile() throws {
        XCTAssertNil(status().controller.profile, "nothing before the engine says")
        host.activeProfileChanged(green)
        XCTAssertEqual(status().controller.profile, green)
        host.activeProfileChanged(blue)
        XCTAssertEqual(status().controller.profile, blue)
        // It crosses the link and the file as JSON, and an old file without it decodes with none.
        let decoded = status().encoded().flatMap { EngineControllerStatus.decode($0) }
        XCTAssertEqual(decoded?.controller.profile, blue)
        let old = try XCTUnwrap(EngineControllerStatus.decode(Data(#"{"schema":1,"controller":{"batteryPercent":40}}"#.utf8)))
        XCTAssertNil(old.controller.profile)
    }

    func testTheSetupShowsTheActiveProfilesColour() async {
        host.activeProfileChanged(blue)               // before the controller is on: the engine says it at its start
        await held()
        XCTAssertEqual(barBytes, [1, 1, 0xFF], "blue; the zeros are raised to the lighting's lowest value, 1, as before")
        XCTAssertEqual(hold.colour, "#0000FF")
        XCTAssertEqual(hold.colourName, "Blue")
    }

    func testAColourChangeWhileHeldWritesTheBarAgainAtOnce() async {
        await held()
        XCTAssertEqual(barBytes, [1, 0xFF, 1])
        let before = wrote("write 0")
        host.activeProfileChanged(blue)
        await clock.advance(1)
        await ControlActor.barrier()
        XCTAssertEqual(barBytes, [1, 1, 0xFF], "the bar is blue now")
        XCTAssertEqual(wrote("write 0"), before + 1, "one write, not waiting for the 30 s one")
        XCTAssertEqual(hold.colour, "#0000FF")
        XCTAssertEqual(hold.colourName, "Blue")
        XCTAssertEqual(hold.state, .held)
        // The 30 s rewrite keeps sending the new colour.
        await clock.advance(31)
        XCTAssertEqual(barBytes, [1, 1, 0xFF])
        // The same colour again writes nothing.
        let settled = wrote("write 0")
        host.activeProfileChanged(ProfileReadout(id: "C", name: "Another blue", colour: "#0000FF"))
        await clock.advance(1)
        XCTAssertEqual(wrote("write 0"), settled, "no extra write for a colour the bar already shows")
        XCTAssertEqual(barBytes, [1, 1, 0xFF])
    }

    func testAColourChangeWhileTheHoldIsOffOnlyChangesWhatTheNextSetupShows() async {
        host.start()
        await clock.advance(0)
        await turnOn()
        let before = wrote("write 0")
        host.activeProfileChanged(blue)
        await clock.advance(1)
        XCTAssertEqual(wrote("write 0"), before, "nothing is written while the hold is off")
        XCTAssertNil(hold.colour)
        let done = Flag()
        host.setHold(true) { _, _ in done.set() }
        await clock.advance(3)
        XCTAssertEqual(hold.state, .held)
        XCTAssertEqual(barBytes, [1, 1, 0xFF])
    }

    func testTheGreenProfileIsTodaysBar() async {
        host.activeProfileChanged(green)
        await held()
        XCTAssertEqual(barBytes, [1, 0xFF, 1])
        XCTAssertEqual(hold.colour, "#00FF00")
        XCTAssertEqual(hold.colourName, "Green")
    }
}

/// The pieces of the hold that need no controller: the edge reader's bit tests, the paddles and SAX keys composed for the hold, what the
/// driver and the echo filter then do, the template flag.
final class ControllerHoldPiecesTests: XCTestCase {
    private func frame(buttons: UInt32 = 0, extra: UInt16 = 0, hat: UInt8 = 8) -> GamepadFrame {
        var f = GamepadFrame()
        f.buttons = buttons
        f.extra = extra
        f.hat = hat
        return f
    }

    // MARK: The edge reader

    func testSoftwareModeIsByte15Bit02OfReport06() {
        var bytes = [UInt8](repeating: 0, count: 16)
        bytes[0] = 6
        bytes[11] = 0x80                                   // hat centred
        XCTAssertEqual(GamepadFrame.parse(bytes)?.softwareModeBit, false)
        bytes[15] = 0x02
        XCTAssertEqual(GamepadFrame.parse(bytes)?.softwareModeBit, true)
        bytes[15] = 0x01                                   // another bit of byte 15 is not it
        XCTAssertEqual(GamepadFrame.parse(bytes)?.softwareModeBit, false)
        bytes[15] = 0xFD
        XCTAssertEqual(GamepadFrame.parse(bytes)?.softwareModeBit, false)
    }

    func testTheEdgeReaderSaysOnlyWhenSoftwareModeChanges() {
        var edges = ControllerFrameEdges()
        XCTAssertEqual(edges.step(frame()), [])
        XCTAssertEqual(edges.step(frame(extra: 0x40)), .softwareModeOn)
        for _ in 0..<1000 { XCTAssertEqual(edges.step(frame(extra: 0x40 | 0x01)), []) }          // a paddle pressed: still nothing
        XCTAssertTrue(edges.softwareMode)
        XCTAssertEqual(edges.step(frame(extra: 0x01)), .softwareModeOff)
        XCTAssertFalse(edges.softwareMode)
        edges.reset()
        XCTAssertEqual(edges.step(frame(extra: 0x40)), .softwareModeOn, "a reset reader judges the next frame afresh")
    }

    func testTheEdgeReaderSeesProfileAndG1ToG5() {
        var edges = ControllerFrameEdges()
        // G1...G5 are buttons 12...16 (bits 11...15), Profile is button 17 (bit 16).
        for (i, g) in (12...16).enumerated() {
            let mask = UInt32(1) << UInt32(g - 1)
            XCTAssertEqual(edges.step(frame(buttons: mask)), .keys, "G\(i + 1) down")
            XCTAssertEqual(edges.gKeysDown, UInt8(1 << i))
            XCTAssertFalse(edges.profileDown)
            XCTAssertEqual(edges.step(frame(buttons: mask)), [])
            XCTAssertEqual(edges.step(frame()), .keys, "G\(i + 1) up")
        }
        XCTAssertEqual(edges.step(frame(buttons: 1 << 16)), .keys)
        XCTAssertTrue(edges.profileDown)
        XCTAssertEqual(edges.step(frame(buttons: 1 << 16 | 1 << 12)), .keys, "Profile and G2")
        XCTAssertEqual(edges.gKeysDown, 0b00010)
        XCTAssertEqual(edges.step(frame(buttons: 0x3FF)), .keys, "buttons 1...10 are not its business: only the keys changed here")
        XCTAssertEqual(edges.step(frame(buttons: 0x3FF | 1 << 18)), [], "nor are buttons 18 and 19")
    }

    func testTheEdgeReaderAndTheSoftwareModeBitCanChangeInOneFrame() {
        var edges = ControllerFrameEdges()
        XCTAssertEqual(edges.step(frame(buttons: 1 << 16, extra: 0x40)), [.softwareModeOn, .keys])
    }

    // MARK: The paddles and SAX keys composed for the hold

    func testTheSixKeysAreComposedIntoWhatTheirEchoWouldSend() {
        let stored = ControlMapping.default
        let composed = stored.composedForHold()
        XCTAssertEqual(composed.effectiveOutput("paddle_outer_right"), .pad(.dpad_right))
        XCTAssertEqual(composed.effectiveOutput("paddle_inner_right"), .pad(.dpad_down))
        XCTAssertEqual(composed.effectiveOutput("paddle_inner_left"), .pad(.dpad_up))
        XCTAssertEqual(composed.effectiveOutput("paddle_outer_left"), .pad(.dpad_left))
        XCTAssertEqual(composed.effectiveOutput("sax_left"), .pad(.a))
        XCTAssertEqual(composed.effectiveOutput("sax_right"), .pad(.b))
        XCTAssertTrue(stored.outputs.isEmpty, "the stored mapping is never changed")
        XCTAssertEqual(stored, ControlMapping.default)
        XCTAssertEqual(ProfileComposer.forHold(stored, holdEngaged: false), stored)
        XCTAssertEqual(ProfileComposer.forHold(stored, holdEngaged: true), composed)
    }

    func testAKeyTheOwnerRemappedIsLeftAlone() {
        var stored = ControlMapping.default
        stored.setOutput(.pad(.y), for: "paddle_outer_right")
        stored.setOutput(.nothing, for: "sax_left")
        let composed = stored.composedForHold()
        XCTAssertEqual(composed.effectiveOutput("paddle_outer_right"), .pad(.y))
        XCTAssertEqual(composed.effectiveOutput("sax_left"), .nothing)
        XCTAssertEqual(composed.effectiveOutput("sax_right"), .pad(.b), "only the keys on the controller's profile are composed")
    }

    func testAKeyUsesItsStoredEchoItem() {
        var stored = ControlMapping.default
        stored.buttons["paddle_inner_right"] = .button(3)               // the owner's profile makes this paddle send X
        XCTAssertEqual(stored.composedForHold().effectiveOutput("paddle_inner_right"), .pad(.x))
        stored.buttons["paddle_inner_right"] = .trigger("lt")           // something an echo cannot be: the key's factory item
        XCTAssertEqual(stored.composedForHold().effectiveOutput("paddle_inner_right"), .pad(.dpad_down))
        XCTAssertEqual(ControlMapping.padOutput(forEchoItem: 0), nil)
        XCTAssertEqual(ControlMapping.padOutput(forEchoItem: 15), nil)
        XCTAssertEqual(ControlMapping.padOutput(forEchoItem: 10), .r3)
        XCTAssertEqual(ControlMapping.padOutput(forEchoItem: 14), .dpad_left)
    }

    func testTheComposedMappingIsOneTheDriverCannotTakeSoTheEngineDrives() {
        let stored = ControlMapping.default
        XCTAssertNil(MapBlobEncoder.remapLimit(stored), "the stored mapping fits GDHM v1")
        let composed = stored.composedForHold()
        let why = MapBlobEncoder.remapLimit(composed)
        XCTAssertNotNil(why)
        XCTAssertTrue(why?.contains("cannot hide the controller's own press") == true, why ?? "")
        switch MapBlobEncoder.encode(composed, identity: XlateFixtures.identity, spec: XlateFixtures.spec, revision: 1) {
        case .unsupported: break
        case .blob: XCTFail("the encoder must refuse it")
        }
        switch MapBlobEncoder.encode(stored, identity: XlateFixtures.identity, spec: XlateFixtures.spec, revision: 1) {
        case .blob: break
        case .unsupported(let why): XCTFail("the stored mapping must encode: \(why)")
        }
    }

    func testTheSwiftMapperSendsAComposedKeyByItsOwnBitAloneInSoftwareMode() {
        let composed = ControlMapping.default.composedForHold()
        // Software mode: bit 6, and the paddle outer right's own bit; the controller adds no echo.
        let pad = PassthroughPadMapper.padState(frame(extra: 0x40 | 0x01), composed)
        XCTAssertEqual(pad.buttons, .dpadRight)
        let sax = PassthroughPadMapper.padState(frame(extra: 0x40 | 0x10), composed)
        XCTAssertEqual(sax.buttons, .a)
        // Un-composed, the same frame sends nothing: a key on "Controller's profile" reaches the pad only through the echo.
        XCTAssertEqual(PassthroughPadMapper.padState(frame(extra: 0x40 | 0x01), .default).buttons, [])
    }

    func testAComposedKeyIsStillHiddenWhenTheEchoComesBackAfterALapse() {
        // The filter has all six keys in its hide mask under the hold, so a lapse (the echo returns, no software bit) is cleaned as for any remapped key.
        let params = ControlMapping.default.composedForHold().echoParams
        XCTAssertEqual(params.hideMask, 0x3F)
        var state = EchoState()
        _ = state.step(params, buttons: 0, hat: 8, extra: 0)
        let word = state.step(params, buttons: 0, hat: 2, extra: 0x01)       // paddle outer right and the D-pad right it adds
        XCTAssertNotEqual(word & EchoFilter.wordApplied, 0)
        XCTAssertEqual((word >> 10) & 0xF, 8, "the echo is hidden: the hat reads centred")
    }

    // MARK: The link

    /// A Developer run's lease waits while the hold gives the controller back: its answer may take longer than a read's, on both ends.
    func testTheLeaseBeginHasALongerAnswerDeadlineThanAReadAndEveryOtherCommandKeepsTheReadDeadline() {
        XCTAssertEqual(EngineCommand.leaseBegin(owner: "x").replyDeadline, 15)
        XCTAssertGreaterThanOrEqual(EngineCommand.leaseBeginDeadline, EngineCommand.leaseRestoreDeadline + 5, "a restore of up to 10 s fits")
        for c in [EngineCommand.readStatus, .refreshProfile, .leaseConsent, .leaseEnd, .leasePowerStepSuspend(on: true), .hello(ipcVersion: 1)] {
            XCTAssertEqual(c.replyDeadline, EngineIPC.readDeadline)
        }
    }

    // MARK: The template flag

    func testTheTemplateFlagIsLeftOutOfTheFileWhenAbsentAndRefusedWithControllerOps() throws {
        let layout = try XCTUnwrap(ControlLayout.loadFromBundle())
        var t = try XCTUnwrap(DevBuiltins.generate(layout: layout).first { $0.id == "full" })
        XCTAssertNil(t.underHold)
        let plain = String(decoding: try JSONEncoder().encode(t), as: UTF8.self)
        XCTAssertFalse(plain.contains("underHold"), "existing templates keep their bytes")
        t.underHold = true
        let withFlag = try JSONEncoder().encode(t)
        XCTAssertTrue(String(decoding: withFlag, as: UTF8.self).contains("\"underHold\":true"))
        XCTAssertEqual(try JSONDecoder().decode(DevTemplate.self, from: withFlag).underHold, true)
        XCTAssertEqual(t.validation(layout: layout).errors, [], "a template that asks the controller for nothing may run under the hold")
        var ops = try XCTUnwrap(DevBuiltins.generate(layout: layout).first { $0.id == "hw-read" })
        XCTAssertTrue(ops.hasControllerOps)
        ops.underHold = true
        XCTAssertTrue(ops.validation(layout: layout).errors.contains { $0.contains("underHold") })
    }

}
