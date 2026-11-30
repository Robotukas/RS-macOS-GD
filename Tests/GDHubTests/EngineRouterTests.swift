import XCTest
@testable import GDHub

/// The engine's end of the link without a Mach service: the router's ordering, deadlines, accepted-then-event pattern, the
/// peer policy, and what a connection holds. A fake handler and a fake clock stand in for the control channel and for time.
final class EngineRouterTests: XCTestCase {
    private let queue = DispatchQueue(label: "test.router")
    private let clock = FakeIPCClock()
    private let handler = FakeEngineHandler()
    private let instance = EngineInstanceID(pid: 100, startedAtMs: 1_700_000_000_000)
    private let wire = Locked<[String]>([])                       // replies and events, in the order they went out
    private var router: EngineRouter!

    override func setUp() { router = makeRouter() }

    private func makeRouter(path: String? = GDHubID.appExecutablePath) -> EngineRouter {
        EngineRouter(peer: EnginePeer(pid: 7, executablePath: path), policy: .standard, instance: instance, handler: handler,
                     clock: clock, queue: queue) { [wire] data in
            if let e = try? EngineIPC.decode(EngineEvent.self, from: data) { wire.update { $0.append("event \(e)") } }
        }
    }

    /// Sends one command; returns its reply once the router's queue has run (nil: not answered yet).
    @discardableResult
    private func send(_ c: EngineCommand, via r: EngineRouter? = nil, tag: String? = nil) -> EngineReply? {
        let box = Locked<EngineReply?>(nil)
        (r ?? router).receive(try! EngineIPC.encode(c)) { [wire] data in
            let reply = try? EngineIPC.decode(EngineReply.self, from: data)
            box.update { $0 = reply }
            wire.update { $0.append("reply \(tag ?? String(describing: c))") }
        }
        queue.sync {}
        return box.get()
    }

    // MARK: hello

    func testHelloReturnsTheInstanceAndTheProtocolVersion() throws {
        let r = try XCTUnwrap(send(.hello(ipcVersion: EngineIPC.version)))
        XCTAssertTrue(r.ok)
        XCTAssertEqual(r.hello?.instance, instance)
        XCTAssertEqual(r.hello?.ipcVersion, EngineIPC.version)
        XCTAssertEqual(r.hello?.mayChangeController, true)
    }

    func testHelloOfAnotherVersionIsRefused() throws {
        let r = try XCTUnwrap(send(.hello(ipcVersion: EngineIPC.version + 1)))
        XCTAssertFalse(r.ok)
        XCTAssertEqual(r.error, "unsupported ipcVersion \(EngineIPC.version + 1)")
        XCTAssertNil(r.hello)
    }

    func testHelloTellsAnotherCopyItMayOnlyRead() throws {
        let other = makeRouter(path: "/tmp/GDHub.app/Contents/MacOS/GDHub")
        let r = try XCTUnwrap(send(.hello(ipcVersion: EngineIPC.version), via: other))
        XCTAssertEqual(r.hello?.mayChangeController, false)
        XCTAssertTrue(r.ok, "the peer is still welcome to read")
    }

    func testBytesThatAreNoCommandAreAnswered() throws {
        let box = Locked<EngineReply?>(nil)
        router.receive(Data("{\"nope\":1}".utf8)) { if let r = try? EngineIPC.decode(EngineReply.self, from: $0) { box.update { $0 = r } } }
        queue.sync {}
        XCTAssertEqual(box.get(), EngineReply.failure("unsupported command"))
        XCTAssertTrue(handler.calls.isEmpty)
    }

    // MARK: Order

    func testCommandsReachTheHandlerInTheOrderTheyWereSent() {
        let ops = (0..<50).map { "op\($0)" }
        send(.readStatus)
        for id in ops { send(.controllerOp(opID: id, name: "x", deadlineSeconds: 10)) }
        send(.readStatus)
        XCTAssertEqual(handler.calls, ["read readStatus"] + ops.map { "begin \($0)" } + ["read readStatus"])
    }

    func testCommandsFromManyThreadsStillRunOneAtATimeInArrivalOrder() {
        let running = Locked(0); let maxRunning = Locked(0); let order = Locked<[Int]>([])
        handler.onRead = { _, _, reply in
            let n = running.update { $0 += 1; return $0 }
            maxRunning.update { $0 = max($0, n) }
            Thread.sleep(forTimeInterval: 0.001)
            running.update { $0 -= 1 }
            reply(EngineReply(ok: true))
        }
        let done = expectation(description: "all answered"); done.expectedFulfillmentCount = 40
        for i in 0..<40 {
            router.receive(try! EngineIPC.encode(EngineCommand.readStatus)) { _ in order.update { $0.append(i) }; done.fulfill() }
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(maxRunning.get(), 1, "one handler call at a time")
        XCTAssertEqual(order.get(), Array(0..<40), "answered in the order sent")
    }

    func testAReadWithNoAnswerYetDoesNotHoldBackTheNextCommand() {
        var pending: [(EngineReply) -> Void] = []
        handler.onRead = { _, _, reply in pending.append(reply) }
        XCTAssertNil(send(.readStatus))
        XCTAssertNil(send(.readStatus))
        XCTAssertEqual(handler.calls.count, 2, "the second command was handled although the first has not been answered")
    }

    // MARK: Deadlines

    func testAReadIsAnsweredOnceAndItsDeadlineIsCancelled() throws {
        let r = try XCTUnwrap(send(.readStatus))
        XCTAssertTrue(r.ok)
        XCTAssertEqual(clock.pendingCount, 0, "the 3 s timer is gone once the handler answered")
        clock.advance(by: 10); drain([queue])
        XCTAssertEqual(wire.get(), ["reply readStatus"])
    }

    func testAReadThatIsNotAnsweredGetsTimeoutAt3sAndALateAnswerIsDropped() throws {
        var late: ((EngineReply) -> Void)?
        handler.onRead = { _, _, reply in late = reply }
        let box = Locked<EngineReply?>(nil)
        router.receive(try EngineIPC.encode(EngineCommand.readStatus)) { data in
            if let r = try? EngineIPC.decode(EngineReply.self, from: data) { box.update { $0 = r } }
            self.wire.update { $0.append("reply") }
        }
        queue.sync {}
        clock.advance(by: 2.9); drain([queue])
        XCTAssertEqual(wire.get(), [], "not yet")
        clock.advance(by: 0.2); drain([queue])
        XCTAssertEqual(wire.get(), ["reply"])
        XCTAssertEqual(box.get(), EngineReply.failure("timeout"))
        late?(EngineReply(ok: true)); drain([queue])
        XCTAssertEqual(wire.get(), ["reply"], "one reply only")
    }

    func testTheReadDeadlineIsThreeSeconds() { XCTAssertEqual(EngineIPC.readDeadline, 3) }

    // MARK: Accepted, then an event

    func testAnOperationIsAcceptedAtOnceAndItsResultComesLaterAsAnEvent() throws {
        var finish: ((EngineOperationOutcome) -> Void)?
        handler.onBegin = { _, _, f in finish = f; return .accepted }
        let r = try XCTUnwrap(send(.controllerOp(opID: "a1", name: "restore", deadlineSeconds: 10), tag: "a1"))
        XCTAssertTrue(r.ok); XCTAssertTrue(r.accepted); XCTAssertEqual(r.opID, "a1")
        XCTAssertEqual(wire.get(), ["reply a1"], "no event yet")
        finish?(EngineOperationOutcome(ok: true, detail: "slot 2")); drain([queue])
        XCTAssertEqual(wire.get(), ["reply a1", "event operationFinished(opID: \"a1\", ok: true, detail: Optional(\"slot 2\"))"],
                       "the accepted reply goes out before the event")
        XCTAssertEqual(clock.pendingCount, 0, "the op's deadline timer is gone")
    }

    func testAnOperationThatFinishesInsideBeginStillGetsItsReplyFirst() throws {
        handler.onBegin = { _, _, f in f(EngineOperationOutcome(ok: false, detail: "busy")); return .accepted }
        send(.controllerOp(opID: "q", name: "x", deadlineSeconds: 10), tag: "q"); drain([queue])
        XCTAssertEqual(wire.get().first, "reply q")
        XCTAssertEqual(wire.get().count, 2)
    }

    func testAnOperationThatMissesItsDeadlineIsReportedOnceAndALateResultIsDropped() throws {
        var finish: ((EngineOperationOutcome) -> Void)?
        handler.onBegin = { _, _, f in finish = f; return .accepted }
        send(.controllerOp(opID: "slow", name: "x", deadlineSeconds: 60), tag: "slow")
        clock.advance(by: 59); drain([queue])
        XCTAssertEqual(wire.get(), ["reply slow"])
        clock.advance(by: 1.1); drain([queue])
        XCTAssertEqual(wire.get().last, "event operationFinished(opID: \"slow\", ok: false, detail: Optional(\"deadline\"))")
        finish?(EngineOperationOutcome(ok: true, detail: nil)); drain([queue])
        XCTAssertEqual(wire.get().count, 2, "the late result is not reported")
    }

    func testAnOperationsDeadlineIsKeptWithinBounds() {
        var seen: [TimeInterval] = []
        handler.onBegin = { op, _, _ in seen.append(op.deadline); return .accepted }
        send(.controllerOp(opID: "a", name: "x", deadlineSeconds: 9999))
        send(.controllerOp(opID: "b", name: "x", deadlineSeconds: -5))
        XCTAssertEqual(seen, [EngineIPC.maxOperationDeadline, 0.1])
    }

    func testARefusedOperationHasNoEventAndItsIdCanBeUsedAgain() throws {
        var refuse = true
        handler.onBegin = { _, _, _ in refuse ? .refused("busy") : .accepted }
        let r = try XCTUnwrap(send(.controllerOp(opID: "x", name: "n", deadlineSeconds: 5)))
        XCTAssertFalse(r.ok); XCTAssertEqual(r.error, "busy"); XCTAssertFalse(r.accepted)
        XCTAssertEqual(clock.pendingCount, 0)
        refuse = false
        XCTAssertEqual(send(.controllerOp(opID: "x", name: "n", deadlineSeconds: 5))?.accepted, true)
    }

    func testTheSameOperationIdWhileItRunsIsRefused() throws {
        handler.onBegin = { _, _, _ in .accepted }
        XCTAssertEqual(send(.controllerOp(opID: "dup", name: "n", deadlineSeconds: 5))?.accepted, true)
        let again = try XCTUnwrap(send(.controllerOp(opID: "dup", name: "n", deadlineSeconds: 5)))
        XCTAssertFalse(again.ok)
        XCTAssertEqual(handler.calls.filter { $0 == "begin dup" }.count, 1)
        XCTAssertEqual(send(.controllerOp(opID: "", name: "n", deadlineSeconds: 5))?.ok, false)
    }

    // MARK: Who may change the controller

    func testAnotherCopyMayReadButItsOperationsNeverReachTheHandler() throws {
        let other = makeRouter(path: "/Users/x/GDHub/.build/GDHub.app/Contents/MacOS/GDHub")
        XCTAssertEqual(send(.readStatus, via: other)?.ok, true)
        let r = try XCTUnwrap(send(.controllerOp(opID: "w", name: "n", deadlineSeconds: 5), via: other))
        XCTAssertFalse(r.ok)
        XCTAssertTrue(r.error?.hasPrefix("not allowed") == true)
        XCTAssertEqual(handler.calls, ["read readStatus"])
    }

    func testAPeerWhosePathIsUnknownMayNotChangeIt() {
        XCTAssertEqual(send(.controllerOp(opID: "w", name: "n", deadlineSeconds: 5), via: makeRouter(path: nil))?.ok, false)
    }

    func testThePolicyAnswersForInjectedPaths() {
        let policy = EnginePeerPolicy(controllerPath: "/Applications/GDHub.app/Contents/MacOS/GDHub")
        XCTAssertTrue(policy.mayChangeController(EnginePeer(pid: 1, executablePath: "/Applications/GDHub.app/Contents/MacOS/GDHub")))
        XCTAssertFalse(policy.mayChangeController(EnginePeer(pid: 1, executablePath: "/Applications/GDHub.app/Contents/MacOS/GDHub2")))
        XCTAssertFalse(policy.mayChangeController(EnginePeer(pid: 1, executablePath: "/Users/x/.build/GDHub.app/Contents/MacOS/GDHub")))
        XCTAssertFalse(policy.mayChangeController(EnginePeer(pid: 1, executablePath: "/Applications/GDHub.app/Contents/MacOS/GDHub/../GDHub")))
        XCTAssertFalse(policy.mayChangeController(EnginePeer(pid: 1, executablePath: nil)))
        XCTAssertEqual(EnginePeerPolicy.standard.controllerPath, GDHubID.appExecutablePath)
        XCTAssertEqual(GDHubID.appExecutablePath, "/Applications/GDHub.app/Contents/MacOS/GDHub")
    }

    func testResolvingOurOwnPidFindsOurExecutable() {
        let me = EnginePeer.resolve(pid: getpid())
        XCTAssertNotNil(me.executablePath)
        XCTAssertNil(EnginePeer.resolve(pid: 0).executablePath)
    }

    // MARK: Bound to the connection

    func testWhenTheConnectionEndsWhatItHeldIsReleasedLatestFirstAndItsOperationsStopTimers() throws {
        let released = Locked<[String]>([])
        handler.onBegin = { op, ctx, _ in
            ctx.scope.hold("lease:\(op.opID)") { released.update { $0.append(op.opID) } }
            return .accepted
        }
        send(.controllerOp(opID: "L1", name: "lease", deadlineSeconds: 60))
        send(.controllerOp(opID: "L2", name: "edit", deadlineSeconds: 60))
        XCTAssertEqual(clock.pendingCount, 2)
        router.connectionEnded(); drain([queue])
        XCTAssertEqual(released.get(), ["L2", "L1"])
        XCTAssertEqual(clock.pendingCount, 0)
        XCTAssertTrue(router.scope.isInvalidated)
    }

    func testNothingIsReportedAfterTheConnectionEndedAndNewCommandsAreRefused() throws {
        var finish: ((EngineOperationOutcome) -> Void)?
        handler.onBegin = { _, _, f in finish = f; return .accepted }
        send(.controllerOp(opID: "g", name: "n", deadlineSeconds: 60), tag: "g")
        router.connectionEnded(); drain([queue])
        finish?(EngineOperationOutcome(ok: true, detail: nil)); drain([queue])
        XCTAssertEqual(wire.get(), ["reply g"], "no event for a peer that is gone")
        XCTAssertEqual(send(.readStatus)?.error, "connection closed")
        XCTAssertEqual(handler.calls, ["begin g"])
    }

    func testAHandlerThatGivesTheLeaseBackNormallyIsNotReleasedAgain() {
        let released = Locked(0)
        handler.onBegin = { op, ctx, finished in
            ctx.scope.hold("lease") { released.update { $0 += 1 } }
            finished(EngineOperationOutcome(ok: true, detail: nil))
            ctx.scope.drop("lease")
            return .accepted
        }
        send(.controllerOp(opID: "n", name: "lease", deadlineSeconds: 60))
        router.connectionEnded(); drain([queue])
        XCTAssertEqual(released.get(), 0)
    }

    func testConnectionScopedStateBasics() {
        let s = ConnectionScopedState()
        let order = Locked<[String]>([])
        s.hold("a") { order.update { $0.append("a") } }
        s.hold("b") { order.update { $0.append("b") } }
        s.hold("a") { order.update { $0.append("a2") } }                  // replaces, the first is not run
        s.hold("c") { order.update { $0.append("c") } }
        s.drop("c")
        XCTAssertTrue(s.holds("a")); XCTAssertFalse(s.holds("c"))
        XCTAssertEqual(s.invalidate(), ["a", "b"])
        XCTAssertEqual(order.get(), ["a2", "b"])
        XCTAssertEqual(s.invalidate(), [], "once")
        s.hold("late") { order.update { $0.append("late") } }             // a registration after the end is released at once
        XCTAssertEqual(order.get(), ["a2", "b", "late"])
        XCTAssertFalse(s.holds("late"))
    }

    func testAReleaseMayCallBackIntoTheScope() {
        let s = ConnectionScopedState()
        let n = Locked(0)
        s.hold("x") { s.drop("y"); n.update { $0 += 1 } }
        s.hold("y") { n.update { $0 += 10 } }
        s.invalidate()                                                     // would deadlock if it ran releases under its lock
        XCTAssertEqual(n.get() % 10, 1)
    }

    // MARK: Host

    func testTheHostCountsConnectionsAndClosesEachOnce() {
        let changes = Locked(0)
        let host = EngineLinkHost(instance: instance, handler: handler, clock: clock, queue: queue)
        host.onConnectionsChanged = { changes.update { $0 += 1 } }
        let a = host.openSession(peer: EnginePeer(pid: 1, executablePath: nil)) { _ in }
        let b = host.openSession(peer: EnginePeer(pid: 2, executablePath: nil)) { _ in }
        XCTAssertEqual(host.connectionCount, 2)
        a.close(); a.close()
        XCTAssertEqual(host.connectionCount, 1)
        b.close()
        XCTAssertEqual(host.connectionCount, 0)
        XCTAssertEqual(changes.get(), 4)
    }

    func testTheEnginesOwnHandlerAnswersTheStatusReadAndRefusesOperationsWhenItHoldsNoControlChannel() throws {
        var status = EngineControllerStatus(); status.pid = 55
        let host = EngineLinkHost(instance: instance, handler: EngineControllerHandler(status: { status }), clock: clock, queue: queue)
        let events = Locked<[Data]>([])
        let session = host.openSession(peer: EnginePeer(pid: 1, executablePath: GDHubID.appExecutablePath)) { d in events.update { $0.append(d) } }
        func ask(_ c: EngineCommand) throws -> EngineReply? {
            let box = Locked<EngineReply?>(nil)
            session.receive(try EngineIPC.encode(c)) { data in box.update { $0 = try? EngineIPC.decode(EngineReply.self, from: data) } }
            queue.sync {}
            return box.get()
        }
        let refused = try ask(.controllerOp(opID: "o", name: "n", deadlineSeconds: 5))
        XCTAssertEqual(refused?.ok, false)
        XCTAssertEqual(refused?.error, "the engine does not hold the controller")      // C3a: was "does not change the controller yet"
        XCTAssertEqual(try ask(.readStatus)?.status?.pid, 55)
        XCTAssertEqual(try ask(.hello(ipcVersion: EngineIPC.version))?.hello?.instance, instance)
        XCTAssertTrue(events.get().isEmpty)
    }
}
