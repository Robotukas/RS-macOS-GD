import XCTest
import Combine
@testable import GDHub

/// What the engine's controller side does for the app's commands, and how the app learns what the engine knows (C3a of
/// docs/plans/controller-in-engine-plan.md), over the in-process fake link of C2: the commands (sleep preset, give-back, "read the
/// slot soon") with their order, deadlines and the policy that only the installed app may change the controller; the status event
/// and the status file into `ControllerStatusModel` through `EngineControllerFeed`.

/// The engine's controller commands, recorded.
final class FakeCommands: ControllerCommanding, @unchecked Sendable {
    private let log = Locked<[String]>([])
    var applyResult: (Bool, String?) = (true, nil)
    var giveBackResult: (Bool, String?) = (true, nil)
    var calls: [String] { log.get() }

    func applySleep(_ setting: SleepSetting, completion: @escaping @Sendable (Bool, String?) -> Void) {
        log.update { $0.append("apply \(setting)") }
        completion(applyResult.0, applyResult.1)
    }

    func giveBack(completion: @escaping @Sendable (Bool, String?) -> Void) {
        log.update { $0.append("giveBack") }
        completion(giveBackResult.0, giveBackResult.1)
    }

    func refreshProfileSoon() { log.update { $0.append("refreshProfile") } }

    func setHold(_ on: Bool, completion: @escaping @Sendable (Bool, String?) -> Void) {
        log.update { $0.append(on ? "hold on" : "hold off") }
        completion(true, nil)
    }
}

final class EngineControllerLinkTests: XCTestCase {
    private let hostQueue = DispatchQueue(label: "test.ctl.host")
    private let linkQueue = DispatchQueue(label: "test.ctl.link")
    private let clock = FakeIPCClock()
    private let commands = FakeCommands()
    private let status = Locked(EngineControllerStatus())
    private let failures = Locked<[String]>([])
    private let events = Locked<[EngineEvent]>([])
    private var host: EngineLinkHost!
    private var launchd: FakeLaunchd!
    private var link: EngineLink!
    private var remote: EngineControllerRemote!
    private let instance = EngineInstanceID(pid: 100, startedAtMs: 1000)

    override func setUp() {
        status.update { $0.pid = 100; $0.holdsControlChannel = true }
        host = EngineLinkHost(instance: instance, handler: EngineControllerHandler(status: { [status] in status.get() }, commands: commands),
                              clock: clock, queue: hostQueue)
    }

    /// Connects an app copy whose executable is `path`.
    private func connect(path: String = GDHubID.appExecutablePath) {
        launchd = FakeLaunchd(host: host, peer: EnginePeer(pid: 7, executablePath: path))
        link = EngineLink(makeTransport: { [launchd] in launchd!.makeTransport() }, clock: clock, queue: linkQueue)
        link.onEvent = { [events] e in events.update { $0.append(e) } }
        remote = EngineControllerRemote(link: link, makeOpID: { "op-\(self.counter.update { $0 += 1; return $0 })" })
        remote.onFailure = { [failures] text in failures.update { $0.append(text) } }
        link.onEvent = { [events, remote] e in
            events.update { $0.append(e) }
            if case .operationFinished(let id, let ok, let detail) = e { remote?.noteOperationFinished(opID: id, ok: ok, detail: detail) }
        }
        link.start()
        settle()
    }

    private let counter = Locked(0)
    private func settle() { drain([linkQueue, hostQueue]) }

    // MARK: Commands

    func testASleepPresetAndTheGiveBackReachTheEngineInTheOrderTheyWereSent() {
        connect()
        remote.apply(.minutes(10))
        remote.giveBack()
        remote.apply(.off)
        remote.refreshProfileSoon()
        settle()
        XCTAssertEqual(commands.calls, ["apply minutes(10)", "giveBack", "apply off", "refreshProfile"])
        XCTAssertEqual(failures.get(), [])
        XCTAssertEqual(events.get().count, 3, "each operation reports its result as an event")
    }

    /// P2: "Let GDHub run the controller" is a command like the others: ordered, installed app only, and refused by an engine with no
    /// control channel.
    func testTheHoldSettingReachesTheEngineInOrderAndOnlyFromTheInstalledApp() {
        connect()
        remote.setHold(true)
        remote.apply(.off)
        remote.setHold(false)
        settle()
        XCTAssertEqual(commands.calls, ["hold on", "apply off", "hold off"])
        XCTAssertEqual(failures.get(), [])
        link.stop(); settle()
        connect(path: "/tmp/build/GDHub.app/Contents/MacOS/GDHub")
        remote.setHold(true)
        settle()
        XCTAssertEqual(commands.calls.count, 3, "a display-only copy's command never reaches the engine")
        XCTAssertTrue(failures.get().last?.contains("not allowed") == true, "\(failures.get())")
    }

    func testTheHoldSettingHasItsOwnDeadlineAndSurvivesTheWire() throws {
        let c = EngineCommand.holdSetting(opID: "h", on: true)
        XCTAssertEqual(try EngineIPC.decode(EngineCommand.self, from: try EngineIPC.encode(c)), c)
        XCTAssertEqual(c.kind, .operation)
        let seen = Locked<[String]>([])
        let h = FakeEngineHandler()
        h.onBegin = { op, _, _ in seen.update { $0.append("\(op.name) \(op.deadline)") }; return .accepted }
        let router = EngineRouter(peer: EnginePeer(pid: 1, executablePath: GDHubID.appExecutablePath), policy: .standard, instance: instance,
                                  handler: h, clock: clock, queue: hostQueue) { _ in }
        router.receive(try EngineIPC.encode(c)) { _ in }
        hostQueue.sync {}
        XCTAssertEqual(seen.get(), ["holdSetting 20.0"])
    }

    func testAnEngineWithNoControlChannelRefusesTheHoldSettingToo() {
        host = EngineLinkHost(instance: instance, handler: EngineControllerHandler(status: { [status] in status.get() }, commands: nil),
                              clock: clock, queue: hostQueue)
        connect()
        remote.setHold(true)
        settle()
        XCTAssertEqual(failures.get(), ["The engine did not take the setting: the engine does not hold the controller"])
    }

    func testAnOperationThatFailsInTheEngineIsReportedToTheApp() {
        commands.giveBackResult = (false, "another copy of GDHub holds the controller")
        connect()
        remote.giveBack()
        settle()
        XCTAssertEqual(failures.get(), ["The controller change did not finish: another copy of GDHub holds the controller"])
    }

    /// The policy (C2's `EnginePeerPolicy`): another copy of the app, such as a display-only build from `bundle.sh`, gets reads only.
    func testAnotherCopyOfTheAppMayNotChangeTheControllerButItsReadsGoThrough() {
        connect(path: "/tmp/build/GDHub.app/Contents/MacOS/GDHub")
        remote.apply(.minutes(5))
        remote.giveBack()
        settle()
        XCTAssertEqual(commands.calls, [], "the engine's commands never saw them")
        XCTAssertEqual(failures.get().count, 2)
        XCTAssertTrue(failures.get().allSatisfy { $0.contains("not allowed") }, "\(failures.get())")
        remote.refreshProfileSoon()
        settle()
        XCTAssertEqual(commands.calls, ["refreshProfile"], "a read is not a change")
        let box = Locked<EngineReply?>(nil)
        link.send(.readStatus) { r in box.update { $0 = r } }
        settle()
        XCTAssertEqual(box.get()?.status?.pid, 100)
    }

    func testAnEngineWithNoControlChannelRefusesTheCommands() {
        host = EngineLinkHost(instance: instance, handler: EngineControllerHandler(status: { [status] in status.get() }, commands: nil),
                              clock: clock, queue: hostQueue)
        connect()
        remote.apply(.off)
        remote.refreshProfileSoon()
        settle()
        XCTAssertEqual(failures.get(), ["The engine did not take the sleep setting: the engine does not hold the controller"])
    }

    func testTheSleepAndGiveBackOperationsHaveTheirOwnDeadlines() throws {
        connect()
        // An operation that never finishes is told "deadline" by the router, with the deadline of its kind.
        let slow = Locked<[String]>([])
        let h = FakeEngineHandler()
        h.onBegin = { op, _, _ in slow.update { $0.append("\(op.name) \(op.deadline)") }; return .accepted }
        let router = EngineRouter(peer: EnginePeer(pid: 1, executablePath: GDHubID.appExecutablePath), policy: .standard, instance: instance,
                                  handler: h, clock: clock, queue: hostQueue) { _ in }
        for c in [EngineCommand.applySleep(opID: "a", setting: .off), .giveBack(opID: "g")] {
            router.receive(try EngineIPC.encode(c)) { _ in }
        }
        hostQueue.sync {}
        XCTAssertEqual(slow.get(), ["applySleep 30.0", "giveBack 20.0"])
        XCTAssertEqual(h.calls, ["begin a", "begin g"])
    }

    // MARK: Status events

    func testABroadcastStatusReachesEveryConnectionAsAnEvent() {
        connect()
        var report = EngineControllerStatus()
        report.pid = 100; report.controller.batteryPercent = 80; report.updatedAt = 5
        host.broadcast(.controllerStatus(report))
        settle()
        XCTAssertEqual(events.get(), [.controllerStatus(report)])
    }

    func testAConnectionThatEndedGetsNoMoreEvents() {
        connect()
        link.stop(); settle()
        host.broadcast(.controllerStatus(EngineControllerStatus()))
        settle()
        XCTAssertEqual(events.get(), [])
    }

    func testThePublisherAnnouncesASignificantChangeOnceAndNotACountOnlyOne() {
        let q = DispatchQueue(label: "test.ctlpub.announce")
        var first = EngineControllerStatus()
        first.interfaceFour.replies = 1                                            // "a reply was seen" is already part of the report
        let state = Locked(first)
        let announced = Locked<[EngineControllerStatus]>([])
        let p = EngineControllerStatusPublisher(queue: q, now: { 9 }, build: { state.get() }, write: { _ in true })
        p.onSignificantChange = { r in announced.update { $0.append(r) } }
        p.changed(); q.sync {}
        XCTAssertEqual(announced.get().count, 1, "the first report is announced")
        XCTAssertEqual(announced.get().first?.updatedAt, 9)
        p.changed(); q.sync {}
        XCTAssertEqual(announced.get().count, 1, "nothing changed")
        state.update { $0.interfaceFour.replies = 99 }
        p.changed(); q.sync {}
        XCTAssertEqual(announced.get().count, 1, "a count alone waits for the periodic rewrite")
        state.update { $0.controller.batteryPercent = 41 }
        p.changed(); q.sync {}
        XCTAssertEqual(announced.get().count, 2)
        XCTAssertEqual(announced.get().last?.controller.batteryPercent, 41)
        state.update { $0.controller.profileReadings += 1 }                        // the same slot read again
        p.changed(); q.sync {}
        XCTAssertEqual(announced.get().count, 3, "a repeated slot reading is a change: the reading counter")
    }

    func testAFailedWriteDoesNotAnnounceTheSameReportTwice() {
        let q = DispatchQueue(label: "test.ctlpub.announce2")
        let announced = Locked(0)
        let fail = Locked(1)
        let p = EngineControllerStatusPublisher(queue: q, retryAfter: 0.02, build: { EngineControllerStatus() },
                                                write: { _ in fail.update { n in if n > 0 { n -= 1; return false }; return true } })
        p.onSignificantChange = { _ in announced.update { $0 += 1 } }
        p.changed(); q.sync {}
        Thread.sleep(forTimeInterval: 0.2); q.sync {}
        XCTAssertEqual(announced.get(), 1)
    }
}

/// The app's copy of what the engine says: `ControllerStatusModel` fed by `EngineControllerFeed` from events and the file.
@MainActor
final class EngineControllerModelTests: XCTestCase {
    private var now = 1_000.0
    private var model: ControllerStatusModel!
    private var feed: EngineControllerFeed!

    override func setUp() async throws {
        model = ControllerStatusModel(lights: .bundled, remote: nil)
        feed = EngineControllerFeed(model: model, now: { [unowned self] in self.now })
    }

    private func report(instance: String = "100-1", at: Double? = nil, _ edit: (inout EngineControllerReadout) -> Void = { _ in }) -> EngineControllerStatus {
        var r = EngineControllerStatus()
        r.pid = 100; r.instanceID = instance; r.holdsControlChannel = true; r.updatedAt = at ?? now
        edit(&r.controller)
        return r
    }

    func testTheEnginesReadingsReachTheModelFieldByField() {
        feed.receive(report {
            $0.batteryPercent = 55; $0.sleepSetting = .minutes(10); $0.profileSlot = 2; $0.profileReadings = 1
            $0.isBusy = true; $0.lastError = "x"; $0.isChanged = true; $0.externallyChanged = true
            $0.showsGiveBack = true; $0.sleepControlHidden = true
        })
        XCTAssertEqual(model.batteryPercent, 55)
        XCTAssertEqual(model.sleepSetting, .minutes(10))
        XCTAssertEqual(model.profileSlot, 2)
        XCTAssertTrue(model.isBusy)
        XCTAssertEqual(model.lastError, "x")
        XCTAssertTrue(model.isChanged)
        XCTAssertTrue(model.externallyChanged)
        XCTAssertTrue(model.showsGiveBack)
        XCTAssertTrue(model.sleepControlHidden)
    }

    /// Developer mode hears every reading of the slot, one that repeats the value too: the counter moved, the value did not.
    func testARepeatedSlotReadingIsPublishedAgain() {
        var seen: [Int?] = []
        let sub = model.$profileSlot.dropFirst().sink { seen.append($0) }
        defer { sub.cancel() }
        feed.receive(report(at: 1_000) { $0.profileSlot = 1; $0.profileReadings = 1 })
        feed.receive(report(at: 1_001) { $0.profileSlot = 1; $0.profileReadings = 2 })
        feed.receive(report(at: 1_002) { $0.profileSlot = 1; $0.profileReadings = 2; $0.batteryPercent = 40 })
        feed.receive(report(at: 1_003) { $0.profileSlot = nil; $0.profileReadings = 3 })
        XCTAssertEqual(seen, [1, 1, nil])
    }

    func testTheNewestReportWinsWhicheverSourceDeliversItLast() {
        feed.receive(report(at: 1_000) { $0.batteryPercent = 50 })                    // an event
        feed.receive(report(at: 990) { $0.batteryPercent = 70 })                      // the file, read late, older
        XCTAssertEqual(model.batteryPercent, 50, "the older report does not override the newer")
        feed.receive(report(at: 1_000) { $0.batteryPercent = 50 })
        feed.receive(report(at: 1_010) { $0.batteryPercent = 49 })
        XCTAssertEqual(model.batteryPercent, 49)
    }

    func testAnotherEngineInstanceWinsEvenWithAnEarlierStamp() {
        feed.receive(report(instance: "100-1", at: 1_000) { $0.batteryPercent = 50 })
        feed.receive(report(instance: "200-2", at: 999) { $0.batteryPercent = 33 })
        XCTAssertEqual(model.batteryPercent, 33)
    }

    func testAStatusNobodyRenewsGoesStaleAndTheModelShowsUnknown() {
        feed.receive(report { $0.batteryPercent = 50; $0.profileSlot = 1; $0.profileReadings = 1 })
        now += EngineControllerFeed.staleAfter - 1
        feed.tick()
        XCTAssertEqual(model.batteryPercent, 50, "30 s rewrites keep it fresh; not stale yet")
        now += 2
        feed.tick()
        XCTAssertNil(model.batteryPercent)
        XCTAssertNil(model.profileSlot)
    }

    func testAnOldFileOfADeadEngineIsNotShown() {
        feed.receive(report(at: now - 500) { $0.batteryPercent = 50 })
        XCTAssertNil(model.batteryPercent)
        feed.receive(nil)                                                              // no file: no news
        XCTAssertNil(model.batteryPercent)
    }

    // MARK: Who may change

    func testADisplayOnlyCopyReadsAndChangesNothing() {
        XCTAssertFalse(model.canChange)
        XCTAssertFalse(model.holdSettingAvailable, "hidden in display-only mode")
        model.setHold(true)
        model.apply(.minutes(5))
        model.giveBack()
        model.refreshProfileSoon()                                                     // nothing to send them to; nothing crashes
    }

    func testTheEngineModelSendsTheUsersActionsOverTheLink() {
        final class Remote: ControllerRemote, @unchecked Sendable {
            let log = Locked<[String]>([])
            func apply(_ setting: SleepSetting) { log.update { $0.append("apply \(setting)") } }
            func giveBack() { log.update { $0.append("giveBack") } }
            func refreshProfileSoon() { log.update { $0.append("refresh") } }
            func setHold(_ on: Bool) { log.update { $0.append("hold \(on)") } }
        }
        let remote = Remote()
        let engineModel = ControllerStatusModel(lights: .bundled, remote: remote)
        XCTAssertTrue(engineModel.canChange)
        XCTAssertTrue(engineModel.holdSettingAvailable, "the Controller menu shows the setting in engine mode")
        engineModel.apply(.minutes(15)); engineModel.giveBack(); engineModel.refreshProfileSoon(); engineModel.setHold(true)
        XCTAssertEqual(remote.log.get(), ["apply minutes(15)", "giveBack", "refresh", "hold true"])
        engineModel.noteCommandFailure("The engine did not take the sleep setting: x")
        XCTAssertEqual(engineModel.lastError, "The engine did not take the sleep setting: x")
    }

    /// In-app mode (and the E1 fall-back to it) feeds the model from a local control, as before C3.
    func testTheInAppModelStillBuildsOnALocalControl() async {
        let clock = FakeControlClock()
        let control = EnvisionProControl(lights: .bundled, scheduler: clock.scheduler)
        let local = ControllerStatusModel(control: control)
        XCTAssertTrue(local.canChange)
        local.receive(ControlStatus(batteryPercent: 61))
        XCTAssertEqual(local.batteryPercent, 61)
    }

    func testTheHoldSettingIsHiddenInInAppModeAndTheHoldReadoutFollowsTheEngine() async {
        let clock = FakeControlClock()
        let control = EnvisionProControl(lights: .bundled, scheduler: clock.scheduler)
        let local = ControllerStatusModel(control: control)
        XCTAssertFalse(local.holdSettingAvailable, "in-app mode has no hold")
        local.setHold(true)                                                           // goes nowhere
        let remote = EngineControllerRemote(link: EngineLink(makeTransport: { FakeLaunchd(host: nil).makeTransport() }))
        let m = ControllerStatusModel(lights: .bundled, remote: remote)
        let f = EngineControllerFeed(model: m, now: { [unowned self] in self.now })
        f.receive(report { $0.hold.setting = true; $0.hold.state = .stopped; $0.hold.note = "x" })
        XCTAssertEqual(m.hold.state, .stopped)
        XCTAssertEqual(m.hold.menuLine, "GDHub stopped holding the controller: x")
        f.receive(report(at: now + 1) { $0.hold.setting = true; $0.hold.state = .held; $0.hold.colour = "#39C16C"; $0.hold.colourName = "Green" })
        XCTAssertNil(m.hold.menuLine)
        XCTAssertEqual(LightColors.profileDisplay(description: .bundled, slot: 1, hold: m.hold)?.menuText, "Bar colour: Green",
                       "the menu shows the hold's colour instead of the slot")
        XCTAssertEqual(LightColors.profileDisplay(description: .bundled, slot: 1, hold: HoldReadout())?.menuText,
                       LightColors.profileDisplay(description: .bundled, slot: 1)?.menuText, "no hold: the slot as before")
        m.attachLocal(control: control)
        XCTAssertEqual(m.hold, HoldReadout(), "the engine's last word is gone")
    }

    func testAFallBackToInAppDropsWhatTheEngineLastSaidAndFeedsFromTheLocalControl() async {
        let remote = EngineControllerRemote(link: EngineLink(makeTransport: { FakeLaunchd(host: nil).makeTransport() }))
        let m = ControllerStatusModel(lights: .bundled, remote: remote)
        let f = EngineControllerFeed(model: m, now: { [unowned self] in self.now })
        f.receive(report { $0.batteryPercent = 70; $0.showsGiveBack = true })
        XCTAssertEqual(m.batteryPercent, 70)
        let clock = FakeControlClock()
        let control = EnvisionProControl(lights: .bundled, scheduler: clock.scheduler)
        m.attachLocal(control: control)
        XCTAssertNil(m.batteryPercent, "the engine's last word is gone")
        XCTAssertFalse(m.showsGiveBack)
        XCTAssertTrue(m.canChange)
        let fake = FakeCorsairDevice()
        fake.attach(to: control)
        await control.statusChanged(active: true)
        await clock.advance(1)
        XCTAssertEqual(m.batteryPercent, 42.0, "now fed by the local control")
        await control.statusChanged(active: false)
        await clock.advance(0)
    }
}
