import XCTest
@testable import GDHub

/// C3b of docs/plans/controller-in-engine-plan.md: Developer mode's controller lease goes through the engine. The engine side is the real
/// `EngineControllerHost` (the control and the takeover on `ControlActor`) on a fake controller and a fake clock, behind the real
/// router and link host; the app side is the real `EngineLink` and `EngineLeaseSource`, joined by C2's in-process fake link. Nothing here
/// touches XPC, launchd or the owner's data folder.
final class EngineLeaseRig: @unchecked Sendable {
    let clock = FakeControlClock()
    let device = FakeCorsairDevice()
    let alive = PidSet()
    let ipcClock = FakeIPCClock()
    let hostQueue = DispatchQueue(label: "test.lease.host")
    let linkQueue = DispatchQueue(label: "test.lease.link")
    let store: ControllerInflightStore
    let folder: URL
    let ownPid: Int32 = 4242
    /// `CLOCK_UPTIME_RAW` as the engine's takeover sees it: a fixed base plus the fake clock, so a test says what time an op started.
    static let baseNs: UInt64 = 5_000_000_000_000
    var host: EngineControllerHost!
    var linkHost: EngineLinkHost!
    var launchd: FakeLaunchd!
    var link: EngineLink!
    var source: EngineLeaseSource!
    let events = Locked<[EngineEvent]>([])
    let signals = Locked<[EngineLink.Signal]>([])
    let counter = Locked(0)
    /// What the app side does with the link's events and signals (a test sets more).
    var onEvent: ((EngineEvent) -> Void)?

    /// `realTime`: the takeover's absolute clock is the real `CLOCK_UPTIME_RAW` (a Developer run's t0 is taken from it too); otherwise the
    /// base plus the fake clock, so a test says what time an op started.
    let realTime: Bool

    init(realTime: Bool = false) throws {
        self.realTime = realTime
        folder = try XCTUnwrap(MappingStore.testSupportDirectory).appendingPathComponent("lease-\(UUID().uuidString)", isDirectory: true)
        store = ControllerInflightStore(url: folder.appendingPathComponent("dev-runs/.controller-inflight"))
        XCTAssertTrue(store.url.path.hasPrefix(MappingStore.testSupportDirectory!.path))
        host = makeHost()
    }

    func makeHost() -> EngineControllerHost {
        let device = device, pids = alive, clock = clock
        let h = EngineControllerHost(send: { packet in device.transmit(packet) }, store: store, scheduler: clock.scheduler,
                                     now: { clock.now }, pid: ownPid, processStart: 1_000,
                                     isProcessAlive: { pid, _ in pids.value.contains(pid) },
                                     nowNs: { [realTime] in realTime ? LatencyMeter.nowNs() : EngineLeaseRig.baseNs + UInt64(clock.now * 1e9) })
        device.bindReplies(to: h.control)
        clock.watch(h.control)
        clock.watch(h.takeover)
        return h
    }

    /// An engine process: the link host in front of `host`, the way `EngineService` builds it.
    func makeLinkHost(instance: EngineInstanceID) -> EngineLinkHost {
        let h = EngineLinkHost(instance: instance, handler: EngineControllerHandler(status: { EngineControllerStatus() }, commands: host, leases: host),
                               clock: ipcClock, queue: hostQueue)
        host.onProfileSlot = { [weak h] slot, tNs in h?.broadcast(.profileSlot(slot: slot, tNs: tNs)) }
        return h
    }

    /// Connects an app copy whose executable is `path`.
    func connect(path: String = GDHubID.appExecutablePath, instance: EngineInstanceID = EngineInstanceID(pid: 100, startedAtMs: 1000)) {
        linkHost = makeLinkHost(instance: instance)
        launchd = FakeLaunchd(host: linkHost, peer: EnginePeer(pid: 7, executablePath: path))
        link = EngineLink(makeTransport: { [launchd] in launchd!.makeTransport() }, clock: ipcClock, queue: linkQueue)
        source = EngineLeaseSource(link: link, clock: ipcClock, makeOpID: { [counter] in
            EngineLeaseSource.opPrefix + "\(counter.update { $0 += 1; return $0 })"
        })
        link.onEvent = { [weak self] e in
            guard let self else { return }
            self.events.update { $0.append(e) }
            self.source.handle(e)
            self.onEvent?(e)
        }
        link.onSignal = { [weak self] s in
            self?.signals.update { $0.append(s) }
            self?.source.noteSignal(s)
        }
        link.start()
        settle()
    }

    func settle() { drain([linkQueue, secondQueue, hostQueue]) }

    /// Another app copy's link to the same engine (its own connection), already saying hello.
    let secondQueue = DispatchQueue(label: "test.lease.link2")
    func makeSecondLink() -> EngineLink {
        let second = EngineLink(makeTransport: { [launchd] in launchd!.makeTransport() }, clock: ipcClock, queue: secondQueue)
        second.start()
        settle()
        return second
    }

    /// The linked receiver is active, interface 4 is present, the console is this user's: the controller is on and its first reads
    /// are done (and forgotten).
    func turnOn() async {
        host.interfaceFourChanged(present: true)
        host.presenceChanged(.active)
        await clock.advance(1)
        await ControlActor.barrier()
        device.clearLog()
    }

    func tearDown() async {
        link?.stop()
        settle()
        host.presenceChanged(.asleep)
        await clock.advance(30)
        try? FileManager.default.removeItem(at: folder)
    }

    /// Lets everything that was started finish: the actor's work and timers, the router's queue, the link's queue, and what those queued.
    func flush() async {
        for _ in 0..<2 {
            await clock.advance(2)
            await ControlActor.barrier()
            settle()
            await ControlActor.barrier()
            settle()
        }
    }

    func takeoverChanged() async -> Bool { await host.takeover.isChanged }
    func takeoverHasLease() async -> Bool { await host.takeover.lease != nil }
}

final class EngineLeaseTests: XCTestCase {
    private var rig: EngineLeaseRig!
    private let early = Locked<[(ControllerRestoreReason, ControllerRestoreResult)]>([])

    override func setUp() async throws { rig = try EngineLeaseRig() }
    override func tearDown() async throws { await rig.tearDown() }

    private func begin(owner: String = "developer run") async -> DevControllerLeasing? {
        let early = early
        let grant = await rig.source.begin(owner: owner) { reason, result in early.update { $0.append((reason, result)) } }
        if case .granted(let l) = grant { return l }
        return nil
    }

    private func granted(owner: String = "developer run", line: UInt = #line) async throws -> DevControllerLeasing {
        let lease = await begin(owner: owner)
        return try XCTUnwrap(lease, line: line)
    }

    private func refusal(owner: String = "developer run") async -> String? {
        let grant = await rig.source.begin(owner: owner) { _, _ in }
        if case .refused(let why) = grant { return why }
        return nil
    }

    // MARK: The wire and the router

    private func roundTrip<T: Codable & Equatable>(_ v: T, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try EngineIPC.decode(T.self, from: try EngineIPC.encode(v)), v, file: file, line: line)
    }

    func testTheLeaseCommandsAndEventsRoundTripAndHaveTheirKinds() throws {
        let colours = [LEDColor](repeating: LEDColor(r: 255, g: 0, b: 128), count: 9)
        let ops: [ControllerOp] = [.softwareMode, .heartbeat(on: false), .lights(colours), .keysToApp(["profile", "g2"]), .keysToController(["g3"]),
                                   .readKeyTable, .readMode, .readProfile, .quiet(on: true), .restore, .restoreKeepingLights,
                                   .lightRewrite(every: 5), .lightRewrite(every: nil)]
        for op in ops { try roundTrip(EngineCommand.leaseOp(opID: "o", op: op)) }
        for c in [EngineCommand.leaseBegin(owner: "developer run"), .leaseConsent, .leaseRestore(opID: "r"), .leasePowerStepSuspend(on: true),
                  .leasePowerStepSuspend(on: false), .leaseEnd] { try roundTrip(c) }
        XCTAssertEqual(EngineCommand.leaseOp(opID: "o", op: .readMode).kind, .operation)
        XCTAssertEqual(EngineCommand.leaseRestore(opID: "r").kind, .operation)
        for c in [EngineCommand.leaseBegin(owner: "x"), .leaseConsent, .leasePowerStepSuspend(on: true), .leaseEnd] {
            XCTAssertEqual(c.kind, .lease, "\(c)")
        }
        var opResult = ControllerOpResult(op: "readKeyTable", sent: "09 02", status: 0, tMs: 12, startedAtNs: 99, value: 3, raw: ["a", "b"],
                                          table: [1, 0, 1], accepted: true, note: "n")
        opResult.frames = [ControllerFrame(step: "x", sent: [1], status: 0, reply: nil)]
        let record = EngineLeaseOpRecord(opResult)
        try roundTrip(EngineEvent.operationResult(opID: "o", result: .op(record)))
        XCTAssertEqual(record.result(originNs: nil).table, [1, 0, 1])
        XCTAssertEqual(record.result(originNs: nil).raw, ["a", "b"])
        XCTAssertEqual(record.result(originNs: nil).value, 3)
        var restore = ControllerRestoreResult(ok: false, readBack: "mode: 2", note: "n", reason: .powerCycle)
        restore.wroteKeyTable = true; restore.lightsHandleLeftOpen = true
        try roundTrip(EngineEvent.operationResult(opID: "r", result: .restore(EngineLeaseRestoreRecord(restore))))
        try roundTrip(EngineEvent.restoredEarly(reason: "powerCycle", record: EngineLeaseRestoreRecord(restore)))
        XCTAssertEqual(EngineLeaseRestoreRecord(restore).result, restore)
        try roundTrip(EngineEvent.profileSlot(slot: 2, tNs: 123_456))
        try roundTrip(EngineEvent.profileSlot(slot: nil, tNs: 7))
        XCTAssertEqual(EngineIPC.version, 1, "additive: an older end never sees these")
    }

    /// The router's rules for the lease: the synchronous ones answer like a read but only for the peer that may change the controller;
    /// the two accepted-then-event ones have the run's deadlines; a result goes out as `operationResult`.
    func testTheRouterRefusesTheLeaseToAPeerThatMayOnlyReadAndGivesTheOpsTheirDeadlines() throws {
        let wire = Locked<[String]>([])
        let h = FakeEngineHandler()
        let seen = Locked<[String]>([])
        var finish: ((EngineOperationOutcome) -> Void)?
        h.onBegin = { op, _, f in seen.update { $0.append("\(op.name) \(op.deadline)") }; finish = f; return .accepted }
        let queue = DispatchQueue(label: "test.lease.router")
        func router(_ path: String) -> EngineRouter {
            EngineRouter(peer: EnginePeer(pid: 1, executablePath: path), policy: .standard, instance: EngineInstanceID(pid: 1, startedAtMs: 1),
                         handler: h, clock: rig.ipcClock, queue: queue) { data in
                wire.update { $0.append("event " + String(decoding: data, as: UTF8.self)) }
            }
        }
        let other = router("/tmp/GDHub.app/Contents/MacOS/GDHub")
        for c in [EngineCommand.leaseBegin(owner: "x"), .leaseConsent, .leasePowerStepSuspend(on: true), .leaseEnd,
                  .leaseOp(opID: "o", op: .readMode), .leaseRestore(opID: "r")] {
            other.receive(try EngineIPC.encode(c)) { data in
                let r = try? EngineIPC.decode(EngineReply.self, from: data)
                wire.update { $0.append("\(r?.ok == false ? "refused: " + (r?.error ?? "") : "ok")") }
            }
        }
        drain([queue])
        XCTAssertEqual(Set(wire.get()), ["refused: not allowed: this app copy may only read the controller"])
        XCTAssertEqual(wire.get().count, 6)
        XCTAssertEqual(h.calls, [], "the handler never saw any of them")

        wire.update { $0 = [] }
        let installed = router(GDHubID.appExecutablePath)
        for c in [EngineCommand.leaseOp(opID: "o", op: .readMode), .leaseRestore(opID: "r")] {
            installed.receive(try EngineIPC.encode(c)) { _ in }
        }
        drain([queue])
        XCTAssertEqual(seen.get(), ["leaseOp 60.0", "leaseRestore 10.0"])
        let result = EngineLeaseResult.restore(EngineLeaseRestoreRecord(ControllerRestoreResult(ok: true, readBack: "ok", note: "", reason: .runEnd)))
        finish?(EngineOperationOutcome(ok: true, detail: nil, result: result))
        drain([queue])
        XCTAssertTrue(wire.get().last?.contains("operationResult") == true, "\(wire.get())")
        XCTAssertFalse(wire.get().contains { $0.contains("operationFinished") })
        // The op that never finished reports `operationFinished` with "deadline" at its own 60 s, since there is no result then.
        rig.ipcClock.advance(by: 61)
        drain([queue])
        XCTAssertTrue(wire.get().contains { $0.contains("operationFinished") && $0.contains("deadline") }, "\(wire.get())")
    }

    // MARK: In order

    func testBeginConsentOpsRestoreAndEndReachTheControllerInTheOrderTheyWereSent() async throws {
        rig.connect()
        await rig.turnOn()
        let lease = try await granted()
        let hasLease = await rig.takeoverHasLease()
        XCTAssertTrue(hasLease, "the engine's takeover holds it")

        // No consent yet: a write is refused, nothing is sent.
        let refused = await lease.perform(.softwareMode)
        XCTAssertEqual(refused.status, ControllerOpStatus.noConsent)
        XCTAssertEqual(rig.device.frames.count, 0)

        await lease.grantConsent()
        let table = await lease.perform(.readKeyTable)
        XCTAssertEqual(table.status, 0)
        XCTAssertEqual(table.accepted, true)
        XCTAssertEqual(table.table, [UInt8](repeating: 1, count: 32), "the key table came back over the link")
        let software = await lease.perform(.softwareMode)
        XCTAssertEqual(software.status, 0)
        XCTAssertEqual(software.sent.isEmpty, false, "the frames came back as hex")
        let keys = await lease.perform(.keysToApp(["profile"]))
        XCTAssertEqual(keys.status, 0)
        XCTAssertFalse(rig.device.hardwareMode)
        let changed = await rig.takeoverChanged()
        XCTAssertTrue(changed)

        let trace = rig.device.trace
        XCTAssertLessThan(try XCTUnwrap(trace.firstIndex(of: "probe 1")), try XCTUnwrap(trace.firstIndex(of: "set mode 2")),
                          "the table was read before software mode: \(trace)")
        XCTAssertLessThan(try XCTUnwrap(trace.firstIndex(of: "set mode 2")), try XCTUnwrap(trace.lastIndex(of: "write 1")),
                          "and the key table was written after it: \(trace)")

        let restore = await lease.restoreAtRunEnd()
        XCTAssertTrue(restore.ok, restore.note)
        XCTAssertEqual(restore.reason, .runEnd)
        XCTAssertTrue(rig.device.hardwareMode)
        let stillChanged = await rig.takeoverChanged()
        XCTAssertFalse(stillChanged)
        let heldAfterRestore = await rig.takeoverHasLease()
        XCTAssertTrue(heldAfterRestore, "the lease goes on after the run's own restore")

        await lease.end()
        let heldAfterEnd = await rig.takeoverHasLease()
        XCTAssertFalse(heldAfterEnd)
        XCTAssertTrue(early.get().isEmpty)
        XCTAssertFalse(rig.store.exists)
        let again = await begin(owner: "the next run")
        XCTAssertNotNil(again, "a new lease can begin")
    }

    // MARK: Who may

    func testACopyThatIsNotTheInstalledAppIsRefusedWithWordsThePickerShows() async {
        rig.connect(path: "/tmp/build/GDHub.app/Contents/MacOS/GDHub")
        await rig.turnOn()
        let why = await refusal()
        XCTAssertEqual(why, EngineLeaseSource.notInstalledText)
        XCTAssertTrue(why?.contains("only the installed app") == true)
        XCTAssertEqual(rig.source.startBlock, EngineLeaseSource.notInstalledText, "the hello already says it, so the picker can show it")
        let held = await rig.takeoverHasLease()
        XCTAssertFalse(held)
        XCTAssertEqual(rig.device.frames.count, 0)
        // The controller's status is still readable from this copy.
        let box = Locked<EngineReply?>(nil)
        rig.link.send(.readStatus) { r in box.update { $0 = r } }
        rig.settle()
        XCTAssertEqual(box.get()?.ok, true)
    }

    func testTheInstalledAppHasNoStartBlockAndAnUnreachableEngineIsSaidInWords() async {
        rig.connect()
        XCTAssertNil(rig.source.startBlock)
        rig.link.stop()
        rig.settle()
        let why = await refusal()
        XCTAssertEqual(why, "The background engine did not answer (engine not reachable), so the controller cannot be asked for anything now.")
    }

    func testTheGuardsOwnRefusalsAreTheWordsOfBeginRefusal() async throws {
        rig.connect()
        await rig.turnOn()
        let first = try await granted()
        let busy = await refusal(owner: "second")
        XCTAssertEqual(busy, "Another run already holds the controller")
        await first.end()
        // Another running copy has changed the controller.
        rig.alive.value = [7777]
        try rig.store.write(ControllerInflightFile(pid: 7777, processStart: 1, state: ControllerChangeState(softwareMode: true)))
        let other = await refusal()
        XCTAssertEqual(other, "Another copy of GDHub has changed the controller")
        XCTAssertEqual(rig.device.frames.count, 0)
    }

    func testACommandOfAnotherConnectionFindsNoLease() async throws {
        rig.connect()
        await rig.turnOn()
        let lease = try await granted()
        // A second app copy (the installed path too) connects and tries to use the first one's lease.
        let second = rig.makeSecondLink()
        let consent = await second.request(.leaseConsent)
        XCTAssertEqual(consent.ok, false)
        XCTAssertEqual(consent.error, EngineLeaseRunner.noLeaseText)
        let end = await second.request(.leaseEnd)
        XCTAssertEqual(end.ok, true, "ending what it does not hold is not an error ...")
        let held = await rig.takeoverHasLease()
        XCTAssertTrue(held, "... and does not end the other's lease")
        second.stop()
        await lease.end()
    }

    // MARK: Bound to the connection

    func testTheConnectionEndingRestoresTheControllerAndFreesTheLease() async throws {
        rig.connect()
        await rig.turnOn()
        let lease = try await granted()
        await lease.grantConsent()
        _ = await lease.perform(.softwareMode)
        _ = await lease.perform(.lights([LEDColor](repeating: LEDColor(r: 255, g: 0, b: 255), count: 9)))
        let changed = await rig.takeoverChanged()
        XCTAssertTrue(changed)
        XCTAssertTrue(rig.store.exists)

        rig.link.stop()                                   // the app quit or crashed: the engine's side of the connection ends
        await rig.flush()
        XCTAssertTrue(rig.device.hardwareMode, "restored")
        let stillChanged = await rig.takeoverChanged()
        XCTAssertFalse(stillChanged)
        let held = await rig.takeoverHasLease()
        XCTAssertFalse(held)
        XCTAssertFalse(rig.store.exists)
        XCTAssertEqual(rig.linkHost.connectionCount, 0)
    }

    func testANormalEndLeavesNothingBoundToTheConnection() async throws {
        rig.connect()
        await rig.turnOn()
        let lease = try await granted()
        await lease.end()
        // Another connection takes a lease; the first connection ending afterwards must not end it.
        let second = rig.makeSecondLink()
        let granted = await second.request(.leaseBegin(owner: "second"))
        XCTAssertTrue(granted.ok, granted.error ?? "")
        rig.link.stop()
        await rig.flush()
        var held = await rig.takeoverHasLease()
        XCTAssertTrue(held, "the second connection's lease is its own")
        second.stop()
        await rig.flush()
        held = await rig.takeoverHasLease()
        XCTAssertFalse(held, "and ends with its connection")
    }

    // MARK: The engine restarts

    func testANewEngineInstanceMidRunEndsTheRunWithEngineRestarted() async throws {
        rig.connect()
        await rig.turnOn()
        let lease = try await granted()
        await lease.grantConsent()
        _ = await lease.perform(.softwareMode)

        // The engine process dies and another one (another instance id) takes its place; the old one's connection ends first.
        let newHost = rig.makeLinkHost(instance: EngineInstanceID(pid: 200, startedAtMs: 2000))
        rig.launchd.restartEngine(with: newHost)
        rig.settle()
        rig.ipcClock.advance(by: EngineLink.helloAfterInterruption)       // the link says hello again
        rig.settle()
        await ControlActor.barrier()
        let seen = rig.signals.get()
        XCTAssertTrue(seen.contains { if case .engineRestarted = $0 { return true } else { return false } }, "\(seen)")
        let events = early.get()
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.0, .engineRestarted)
        XCTAssertEqual(events.first?.1.ok, false)
        XCTAssertTrue(events.first?.1.note.contains("restarted") == true)
        XCTAssertEqual(DevControllerOps.words(.engineRestarted), "the background engine was restarted")

        // The lease is over: nothing more is sent through it, and ending it is quiet.
        await rig.flush()
        let framesBefore = rig.device.frames.count
        let after = await lease.perform(.lights([LEDColor](repeating: .black, count: 9)))
        XCTAssertEqual(after.status, ControllerOpStatus.leaseEnded)
        let restore = await lease.restoreAtRunEnd()
        XCTAssertFalse(restore.ok)
        await lease.end()
        XCTAssertEqual(rig.device.frames.count, framesBefore, "the dead lease sent nothing")
    }

    func testAnOpWaitingForTheEngineWhenTheLinkBreaksIsAnsweredAndTheChainGoesOn() async throws {
        rig.connect()
        await rig.turnOn()
        // An engine that accepts an op and never finishes it: the link breaks meanwhile.
        let stuck = FakeEngineHandler()
        stuck.onRead = { command, _, reply in
            if case .leaseBegin = command { reply(EngineReply(ok: true)) } else { reply(EngineReply(ok: true)) }
        }
        stuck.onBegin = { _, _, _ in .accepted }
        let dead = EngineLinkHost(instance: EngineInstanceID(pid: 300, startedAtMs: 3000), handler: stuck, clock: rig.ipcClock, queue: rig.hostQueue)
        rig.launchd.restartEngine(with: dead)
        rig.settle()
        rig.ipcClock.advance(by: EngineLink.helloAfterInterruption)
        rig.settle()
        let lease = try await granted()
        let result = Locked<ControllerOpResult?>(nil)
        let task = Task { result.update { $0 = nil }; let r = await lease.perform(.readMode); result.update { $0 = r } }
        try await Task.sleep(nanoseconds: 50_000_000)
        rig.settle()
        XCTAssertNil(result.get(), "waiting for the event")
        rig.launchd.restartEngine(with: nil)                         // the engine is gone: the connection is lost
        rig.settle()
        await task.value
        XCTAssertEqual(result.get()?.status, ControllerOpStatus.leaseEnded)
        XCTAssertEqual(result.get()?.note, "the link to the engine was lost")
        let restore = await lease.restoreAtRunEnd()
        XCTAssertFalse(restore.ok, "the restore is answered too, so the run's chain is never stuck")
    }

    // MARK: Times

    func testAnOpsTMsCountsFromTheRunsT0NotFromTheEnginesLeaseStart() async throws {
        rig.connect()
        await rig.turnOn()
        let lease = try await granted()                                     // the engine's lease starts at engine time 1 s
        await rig.clock.advance(3)
        let t0 = EngineLeaseRig.baseNs + UInt64(rig.clock.now * 1e9)                 // the run's t0, 3 s after the lease began
        lease.markRunStart(atNs: t0)
        await lease.grantConsent()
        await rig.clock.advance(2)                                                   // the op starts 2 s after t0
        let first = await lease.perform(.readKeyTable)
        XCTAssertEqual(first.tMs, 2000, "from the run's t0")
        XCTAssertEqual(first.startedAtNs, t0 + 2_000_000_000)
        await rig.clock.advance(0.5)
        let second = await lease.perform(.readMode)
        XCTAssertEqual(second.tMs, 2500)
        XCTAssertEqual(second.value, 1, "the value read came back as it did locally")
        // What the engine itself recorded counts from its own lease start (still in the wire record, for anything without a run).
        let record = rig.events.get().compactMap { e -> EngineLeaseOpRecord? in
            if case .operationResult(_, .op(let r)) = e, r.op == "readKeyTable" { return r } else { return nil }
        }.first
        XCTAssertEqual(record?.tMs, 5000, "5 s since the engine's lease began")
        XCTAssertEqual(record?.startedAtNs, t0 + 2_000_000_000)
        // An op that started before the origin counts as 0, not a negative figure.
        let late = EngineLeaseOpRecord(ControllerOpResult(op: "x", sent: "", status: 0, tMs: 7, startedAtNs: t0 - 1_000_000_000))
        XCTAssertEqual(late.result(originNs: t0).tMs, 0)
        XCTAssertEqual(late.result(originNs: nil).tMs, 7, "no origin: the engine's figure")
    }

    // MARK: Slot readings

    func testEverySlotReadingReachesTheAppWithTheEnginesTime() async {
        rig.connect()
        let slots = Locked<[(Int?, UInt64)]>([])
        rig.onEvent = { e in if case .profileSlot(let slot, let t) = e { slots.update { $0.append((slot, t)) } } }
        await rig.turnOn()                                                          // the first reads include the slot
        rig.settle()
        XCTAssertEqual(slots.get().map { $0.0 }, [1])
        let first = try? XCTUnwrap(slots.get().first?.1)
        XCTAssertTrue((EngineLeaseRig.baseNs...(EngineLeaseRig.baseNs + 2_000_000_000)).contains(first ?? 0), "engine time on CLOCK_UPTIME_RAW: \(String(describing: first))")
        await rig.clock.advance(5)
        rig.host.profileReleased()                                                  // a Profile press: the slot is read again (same value)
        await rig.clock.advance(1)
        rig.settle()
        XCTAssertEqual(slots.get().map { $0.0 }, [1, 1], "a repeated reading counts")
        XCTAssertGreaterThan(slots.get()[1].1, slots.get()[0].1)
        // The controller going away clears it: that is a reading too (nil).
        rig.host.presenceChanged(.asleep)
        await rig.clock.advance(1)
        rig.settle()
        XCTAssertEqual(slots.get().map { $0.0 }, [1, 1, nil])
    }

    // MARK: The power step (the 2026-11-29 race, now with the engine's own "on" as the clock)

    /// The receiver goes quiet (the engine's control is off). The test says when it comes back.
    private func goOff() async {
        rig.host.presenceChanged(.asleep)
        await rig.clock.advance(1)
        await ControlActor.barrier()
    }

    private func changedLease() async throws -> DevControllerLeasing {
        let lease = try await granted()
        await lease.grantConsent()
        let r = await lease.perform(.softwareMode)
        XCTAssertEqual(r.status, 0)
        return lease
    }

    /// The run hears "back" first (the device's status reaches the app at once): its step ends while the engine still has the controller
    /// off. The engine's "on" that follows is the end of the owner's own cycle, not a reason to restore; the next cycle is.
    func testAPowerStepThatEndsBeforeTheEnginesOnDoesNotRestoreAndTheNextCycleDoes() async throws {
        rig.connect()
        await rig.turnOn()
        let lease = try await changedLease()
        await lease.suspendPowerCycleRestore(true)                                  // the power step opens
        await goOff()                                                     // off
        await lease.suspendPowerCycleRestore(false)                                 // the run's step ends: the engine's control is still off
        rig.host.presenceChanged(.active)                                           // now the engine's "on"
        await rig.clock.advance(2)
        await ControlActor.barrier()
        XCTAssertFalse(rig.device.hardwareMode, "nothing was put back behind the run's back")
        var changed = await rig.takeoverChanged()
        XCTAssertTrue(changed)
        XCTAssertTrue(early.get().isEmpty)

        await goOff()                                                     // the next cycle is nobody's step
        rig.host.presenceChanged(.active)
        await rig.clock.advance(2)
        rig.settle()
        XCTAssertTrue(rig.device.hardwareMode, "restored")
        changed = await rig.takeoverChanged()
        XCTAssertFalse(changed)
        let events = early.get()
        XCTAssertEqual(events.map { $0.0 }, [.powerCycle])
        XCTAssertEqual(events.first?.1.ok, true)
        let after = await lease.perform(.readMode)
        XCTAssertEqual(after.status, ControllerOpStatus.leaseEnded, "the run is over: the early restore ended the lease")
    }

    /// The engine's "on" comes inside the step (the other order): the cycle is the owner's own, and ending the step afterwards changes nothing.
    func testAPowerStepWhoseCycleEndsInsideItDoesNotRestoreEither() async throws {
        rig.connect()
        await rig.turnOn()
        let lease = try await changedLease()
        await lease.suspendPowerCycleRestore(true)
        await goOff()
        rig.host.presenceChanged(.active)                                           // the engine's "on" first
        await rig.clock.advance(2)
        await ControlActor.barrier()
        await lease.suspendPowerCycleRestore(false)                                 // then the step ends
        await rig.clock.advance(2)
        XCTAssertFalse(rig.device.hardwareMode)
        let changed = await rig.takeoverChanged()
        XCTAssertTrue(changed)
        XCTAssertTrue(early.get().isEmpty)
        // And a power cycle outside a step restores, ending the lease.
        await goOff()
        rig.host.presenceChanged(.active)
        await rig.clock.advance(2)
        rig.settle()
        XCTAssertTrue(rig.device.hardwareMode)
        XCTAssertEqual(early.get().map { $0.0 }, [.powerCycle])
    }

    // MARK: Early restores reach the run that held the lease only

    func testTheMenusGiveBackEndsTheLeaseAndOnlyTheHoldingConnectionIsTold() async throws {
        rig.connect()
        await rig.turnOn()
        let lease = try await changedLease()
        // A display-only style second connection sees no such event.
        let otherEvents = Locked<[EngineEvent]>([])
        let second = rig.makeSecondLink()
        second.onEvent = { e in otherEvents.update { $0.append(e) } }
        let done = Locked<Bool?>(nil)
        rig.host.giveBack { ok, _ in done.update { $0 = ok } }
        await rig.clock.advance(2)
        rig.settle()
        XCTAssertEqual(done.get(), true)
        XCTAssertEqual(early.get().map { $0.0 }, [.menu])
        XCTAssertFalse(otherEvents.get().contains { if case .restoredEarly = $0 { return true } else { return false } })
        let held = await rig.takeoverHasLease()
        XCTAssertFalse(held)
        await lease.end()
        second.stop()
    }
}


/// The whole path of a Developer run in engine mode: `DevSession` on the engine's lease (the real `EngineLeaseSource` on the in-process
/// fake link, the real `EngineControllerHost` on the fake controller), exactly what the in-app tests of `DevSessionControllerTests` do on
/// the local lease. The session is on the main actor; the engine's side runs on its own queues and `ControlActor`.
@MainActor
final class DevSessionEngineModeTests: XCTestCase {
    private var rig: EngineLeaseRig!
    private var work: URL!
    private var sessions: [DevSession] = []
    private var devices: [EnvisionProDevice] = []
    private var drivers: [DriverManager] = []
    private var plist: URL!

    override func setUp() async throws {
        rig = try EngineLeaseRig(realTime: true)
        work = try XCTUnwrap(MappingStore.testSupportDirectory).appendingPathComponent("session-engine-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        plist = work.appendingPathComponent("agent.plist")
        FileManager.default.createFile(atPath: plist.path, contents: Data("x".utf8))
    }

    override func tearDown() async throws {
        for s in sessions { s.shutDown() }
        sessions = []
        await rig.tearDown()
        devices = []
        drivers = []
        try? FileManager.default.removeItem(at: work)
    }

    // MARK: Fixtures

    private var reports: URL { work.appendingPathComponent("reports", isDirectory: true) }

    private func consentStep() -> DevStep {
        var s = DevStep(id: "consent", kind: .ask, title: "This test changes the controller. Go on?")
        s.consent = true
        return s
    }

    private func askStep(_ id: String = "q", ops: [DevControllerOpSpec]? = nil) -> DevStep {
        var s = DevStep(id: id, kind: .ask, title: "Which light is lit?")
        var e = DevExpect(); e.choices = .list(["Yes", "No"]); s.expect = e
        s.controller = ops
        return s
    }

    private func powerStep() -> DevStep { DevStep(id: "power", kind: .power, title: "Switch the controller off, then on") }

    private var writeOps: [DevControllerOpSpec] { [DevControllerOpSpec(op: "softwareMode"), DevControllerOpSpec(op: "lights", all: "#ff00ff")] }

    /// A session in engine mode: no local takeover, the lease from the link. `connect` says which executable the engine sees.
    private func makeSession(_ steps: [DevStep], path: String = GDHubID.appExecutablePath, runnable: Bool = true) async throws -> DevSession {
        rig.connect(path: path)
        let templates = work.appendingPathComponent("templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templates, withIntermediateDirectories: true)
        try DevTemplate(id: "ctl-engine", title: "Controller engine session", steps: steps).encoded()
            .write(to: templates.appendingPathComponent("ctl-engine.json"))
        let envision = EnvisionProDevice(layout: ControlLayout.loadFromBundle(), store: MappingStore(url: work.appendingPathComponent("mapping.json")))
        envision.developerLeaseSource = rig.source                      // and no takeover: the app has none in engine mode
        devices.append(envision)
        let shell = FakeShell()
        shell.respond = { _ in (0, LaunchctlSamples.running) }
        let driver = DriverManager(mode: .engine, dext: RecordingDext(), agent: EngineAgent(shell: shell, installedPlistURL: plist),
                                   embeddedBuild: "17", arguments: [])
        drivers.append(driver)
        driver.start()
        for _ in 0..<100 where driver.runningEnginePid == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertNotNil(driver.runningEnginePid, "the fake launchctl says the engine is running")
        let defaults = UserDefaults(suiteName: "gdhub-session-engine-test-\(UUID().uuidString)")!
        let session = DevSession(device: envision, driver: driver, reader: VirtualPadReader(),
                                 pathControl: DevInputPathControl(defaults: defaults, markerURL: work.appendingPathComponent("marker.json")),
                                 defaults: defaults, templateFolder: templates, reportDirectory: reports)
        session.selectedTemplateID = "ctl-engine"
        // The lease does not depend on the run's input-path target; the engine targets wait for the tap's INERT report (the engine's other
        // job), which none of this is about. `.inApp` starts straight away.
        session.selectedTarget = .inApp
        sessions.append(session)
        // The app's wiring of the engine's events (App.swift): the slot readings reach the device with the engine's time.
        rig.onEvent = { [weak envision] e in
            if case .profileSlot(let slot, let tNs) = e {
                DispatchQueue.main.async { MainActor.assumeIsolated { envision?.noteProfileSlot(slot, tNs: tNs) } }
            }
        }
        if runnable { XCTAssertNil(session.startBlockReason, "the template must be runnable: \(session.templateProblems)") }
        return session
    }

    private func settle(_ session: DevSession, _ seconds: TimeInterval = 1) async {
        for _ in 0..<4 {
            await rig.clock.advance(seconds)
            await session.waitForLeaseCalls()
            rig.settle()
            await ControlActor.barrier()
            await Task.yield()
        }
    }

    private func controllerUp(_ d: EnvisionProDevice) {
        d.interfaceConnected(usagePage: EnvisionProDevice.gamepadUsagePage, productId: EnvisionProDevice.linkedProductId)
        d.handle(reportID: 6, bytes: GamepadFrame().rawBytes, usagePage: EnvisionProDevice.gamepadUsagePage)
    }

    private func controllerDown(_ d: EnvisionProDevice) {
        d.interfaceDisconnected(usagePage: EnvisionProDevice.gamepadUsagePage)
    }

    private func reportFiles() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: reports, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
    }

    // MARK: A whole small template (a row-16-like run)

    func testASmallControllerTemplateRunsThroughTheEngineAndEndsWithTheControllerPutBack() async throws {
        await rig.turnOn()
        let table = askStep("table", ops: [DevControllerOpSpec(op: "readKeyTable")])
        let software = askStep("software", ops: [DevControllerOpSpec(op: "softwareMode")])
        let profile = askStep("profile", ops: [DevControllerOpSpec(op: "keysToApp", controls: ["profile"])])
        let back = askStep("back", ops: [DevControllerOpSpec(op: "restore")])
        let session = try await makeSession([consentStep(), table, software, profile, back])
        XCTAssertNil(devices.last?.takeoverForDeveloper, "engine mode: this app has no takeover")
        session.start()
        XCTAssertTrue(session.isStarting)
        await session.waitForStart()
        XCTAssertTrue(session.isRunning, session.hint ?? "")
        XCTAssertTrue(session.usesController)
        let held = await rig.takeoverHasLease()
        XCTAssertTrue(held, "the engine holds the lease")
        XCTAssertEqual(session.ask?.isConsent, true)
        XCTAssertEqual(rig.device.frames.count, 0, "nothing is sent before the owner says yes")

        session.answer("Go on")
        await settle(session)
        XCTAssertEqual(session.ask?.choices, ["Yes", "No"], "the table step's ops ran and its question is open")
        XCTAssertTrue(rig.device.trace.contains("probe 1"), "the key table was read (\(rig.device.trace))")
        XCTAssertTrue(rig.device.hardwareMode, "software mode is the next step's")
        session.answer("Yes")                                                         // the table step: software mode comes next
        await settle(session)
        XCTAssertFalse(rig.device.hardwareMode)
        let changed = await rig.takeoverChanged()
        XCTAssertTrue(changed)
        session.answer("Yes")                                                         // the software step: Profile's key goes to the app
        await settle(session)
        XCTAssertEqual(rig.device.keyTable[31], 0, "Profile's key was handed to the app")
        session.answer("Yes")                                                         // the profile step: the next step restores
        await settle(session, 2)
        XCTAssertTrue(rig.device.hardwareMode, "the step's own restore put it back")
        let afterRestore = await rig.takeoverChanged()
        XCTAssertFalse(afterRestore)
        XCTAssertTrue(session.isRunning)
        session.answer("Yes")                                                         // the last question
        await settle(session, 2)
        XCTAssertFalse(session.isRunning)
        let report = try XCTUnwrap(session.lastReport)
        XCTAssertTrue(report.complete)
        XCTAssertEqual(report.header.controllerChanged, false)
        XCTAssertEqual(report.header.restore?.ok, true)
        XCTAssertEqual(reportFiles().count, 1)
        let tables = try XCTUnwrap(report.steps[1].attempts.last?.controller)
        XCTAssertEqual(tables.map(\.op), ["readKeyTable"])
        XCTAssertEqual(tables.first?.accepted, true)
        XCTAssertEqual(tables.first?.status, 0)
        XCTAssertEqual(report.steps[2].attempts.last?.controller?.map(\.status), [0])
        XCTAssertEqual(report.steps[3].attempts.last?.controller?.map(\.op), ["keysToApp"])
        XCTAssertEqual(report.steps[4].attempts.last?.controller?.map(\.op), ["restore"])
        // tMs counts from the run's t0 (not the engine's lease start): small and in the order the steps ran.
        let times = (1...4).compactMap { report.steps[$0].attempts.last?.controller?.first?.tMs }
        XCTAssertEqual(times.count, 4)
        XCTAssertTrue(times.allSatisfy { (0...60_000).contains($0) }, "\(times)")
        XCTAssertEqual(times, times.sorted(), "later steps started later")
        let heldAfter = await rig.takeoverHasLease()
        XCTAssertFalse(heldAfter, "the lease is given up when the run ends")
        let stillChanged = await rig.takeoverChanged()
        XCTAssertFalse(stillChanged)
        XCTAssertFalse(rig.store.exists)
        XCTAssertTrue(session.hint?.contains("Controller put back") == true, session.hint ?? "nil")
    }

    func testStopOnTheConsentAskSendsNothingAndGivesTheLeaseBack() async throws {
        await rig.turnOn()
        let session = try await makeSession([consentStep(), askStep(ops: writeOps)])
        session.start()
        await session.waitForStart()
        session.answer("Stop")
        await settle(session)
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(rig.device.frames.count, 0)
        let held = await rig.takeoverHasLease()
        XCTAssertFalse(held)
    }

    // MARK: Who may

    func testACopyThatIsNotTheInstalledAppCannotStartAControllerRunAndThePickerSaysWhy() async throws {
        await rig.turnOn()
        let session = try await makeSession([consentStep(), askStep(ops: writeOps)], path: "/tmp/build/GDHub.app/Contents/MacOS/GDHub",
                                             runnable: false)
        XCTAssertEqual(session.startBlockReason, EngineLeaseSource.notInstalledText)
        session.start()
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.hint, EngineLeaseSource.notInstalledText)
        let held = await rig.takeoverHasLease()
        XCTAssertFalse(held)
        XCTAssertEqual(rig.device.frames.count, 0)
    }

    func testAnEngineThatRefusesTheLeaseIsSaidAtStart() async throws {
        await rig.turnOn()
        // The engine's takeover already has a lease (another run, in the engine): the refusal text is the guard's own.
        let session = try await makeSession([consentStep(), askStep(ops: writeOps)])
        let other = await rig.source.begin(owner: "another run") { _, _ in }
        guard case .granted(let theirs) = other else { return XCTFail("granted") }
        session.start()
        await session.waitForStart()
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.hint, "Another run already holds the controller")
        await theirs.end()
    }

    // MARK: Early restores and the engine going away

    func testTheEngineRestartingMidRunEndsTheRunWithAReportThatSaysSo() async throws {
        await rig.turnOn()
        let session = try await makeSession([consentStep(), askStep(ops: writeOps), askStep("later")])
        session.start()
        await session.waitForStart()
        session.answer("Go on")
        await settle(session)
        XCTAssertTrue(session.isRunning)
        let changed = await rig.takeoverChanged()
        XCTAssertTrue(changed)

        rig.launchd.restartEngine(with: rig.makeLinkHost(instance: EngineInstanceID(pid: 200, startedAtMs: 2000)))
        rig.settle()
        rig.ipcClock.advance(by: EngineLink.helloAfterInterruption)
        await settle(session)
        XCTAssertFalse(session.isRunning, "the run ended there")
        let report = try XCTUnwrap(session.lastReport)
        XCTAssertFalse(report.complete)
        XCTAssertTrue(report.notes.contains { $0.contains("the background engine was restarted") }, "\(report.notes)")
        XCTAssertEqual(report.header.restore?.ok, false)
        XCTAssertEqual(reportFiles().count, 1)
        XCTAssertTrue(rig.device.hardwareMode, "the old engine's connection ended with a restore")
    }

    func testThePowerCycleOutsideAPowerStepEndsTheRunThroughTheEngine() async throws {
        await rig.turnOn()
        let session = try await makeSession([consentStep(), askStep(ops: writeOps), askStep("after")])
        session.start()
        await session.waitForStart()
        session.answer("Go on")
        await settle(session)
        rig.host.presenceChanged(.asleep)
        await settle(session)
        rig.host.presenceChanged(.active)
        await settle(session, 2)
        XCTAssertFalse(session.isRunning)
        let report = try XCTUnwrap(session.lastReport)
        XCTAssertFalse(report.complete)
        XCTAssertTrue(report.notes.contains { $0.contains("the controller was switched off and on") }, "\(report.notes)")
        XCTAssertEqual(report.header.restore?.ok, true)
        XCTAssertTrue(rig.device.hardwareMode)
    }

    // MARK: The power step through the session (H6's race, 2026-11-29), both arrival orders

    /// The run hears that the controller is back before the engine's control does: its power step ends while the engine still has the
    /// controller off. That "on" is the end of the owner's own cycle, not a reason to restore; the next cycle is.
    func testAPowerStepThatEndsBeforeTheEnginesOnDoesNotRestoreAndTheNextCycleDoes() async throws {
        await rig.turnOn()
        let session = try await makeSession([consentStep(), askStep(ops: writeOps), powerStep(), askStep("after")])
        let envision = try XCTUnwrap(devices.last)
        controllerUp(envision)
        session.start()
        await session.waitForStart()
        session.answer("Go on")
        await settle(session)
        session.answer("Yes")
        await settle(session)
        XCTAssertEqual(session.currentStepIndexForTest, 2)
        XCTAssertTrue(session.isDialogueStep, "the power step is open")

        controllerDown(envision)
        rig.host.presenceChanged(.asleep)
        await settle(session)
        controllerUp(envision)                                   // the run hears it first: its power step ends
        await session.waitForLeaseCalls()                        // the engine is told the step is over, its control still has it off
        XCTAssertEqual(session.currentStepIndexForTest, 3, "the power step ended")
        rig.host.presenceChanged(.active)                        // now the engine's "on"
        await settle(session, 2)
        XCTAssertTrue(session.isRunning, "the owner's own power cycle does not end the run")
        XCTAssertFalse(rig.device.hardwareMode, "and nothing was put back behind its back")
        let changed = await rig.takeoverChanged()
        XCTAssertTrue(changed)

        controllerDown(envision)                                 // the next cycle is nobody's step
        rig.host.presenceChanged(.asleep)
        await settle(session)
        controllerUp(envision)
        rig.host.presenceChanged(.active)
        await settle(session, 2)
        XCTAssertFalse(session.isRunning)
        let report = try XCTUnwrap(session.lastReport)
        XCTAssertFalse(report.complete)
        XCTAssertTrue(report.notes.contains { $0.contains("the controller was switched off and on") }, "\(report.notes)")
        XCTAssertEqual(report.header.restore?.ok, true)
        XCTAssertTrue(rig.device.hardwareMode)
    }

    /// The other order: the engine's "on" comes first, inside the step; ending the step afterwards restores nothing.
    func testAPowerStepWhoseEngineOnComesFirstDoesNotRestoreEither() async throws {
        await rig.turnOn()
        let session = try await makeSession([consentStep(), askStep(ops: writeOps), powerStep(), askStep("after")])
        let envision = try XCTUnwrap(devices.last)
        controllerUp(envision)
        session.start()
        await session.waitForStart()
        session.answer("Go on")
        await settle(session)
        session.answer("Yes")
        await settle(session)
        XCTAssertTrue(session.isDialogueStep)
        controllerDown(envision)
        rig.host.presenceChanged(.asleep)
        await settle(session)
        rig.host.presenceChanged(.active)                        // the engine's "on" first
        await settle(session, 2)
        XCTAssertTrue(session.isRunning)
        controllerUp(envision)                                   // then the run hears it
        await settle(session, 2)
        XCTAssertEqual(session.currentStepIndexForTest, 3)
        XCTAssertTrue(session.isRunning, "the owner's own power cycle does not end the run")
        XCTAssertFalse(rig.device.hardwareMode)
        session.stop()
        await settle(session, 2)
        XCTAssertTrue(rig.device.hardwareMode)
        XCTAssertFalse(session.isRunning)
    }

    // MARK: Slot readings

    func testTheEnginesSlotReadingsFeedTheRunsStartSlotAndItsLeftoverProfileNote() async throws {
        let session = try await makeSession([consentStep(), askStep(ops: writeOps)])
        let envision = try XCTUnwrap(devices.last)
        await rig.turnOn()                                       // the first reads, with the link up: the slot is 1
        rig.settle()
        for _ in 0..<20 where envision.lastProfileSlot == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(envision.lastProfileSlot, 1, "the reading reached the device from the link event")
        session.start()
        await session.waitForStart()
        session.answer("Go on")
        await settle(session)
        // Mid-run the controller changes slot and the Profile press is read: the event carries the reading to the run.
        rig.device.properties[0x6E] = 2
        rig.host.profileReleased()
        await settle(session)
        for _ in 0..<20 where envision.lastProfileSlot != 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(envision.lastProfileSlot, 2)
        session.stop()
        await settle(session, 2)
        XCTAssertFalse(session.isRunning)
        let report = try XCTUnwrap(session.lastReport)
        XCTAssertEqual(report.header.profileAtStart, 1)
        XCTAssertTrue(report.notes.contains { $0.contains("now; it began on") }, "\(report.notes)")
    }
}

private extension DevSession {
    var currentStepIndexForTest: Int? { currentStepIndex }
}
