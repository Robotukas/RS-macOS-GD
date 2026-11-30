import XCTest
@testable import GDHub

/// The app's end of the link against an engine in the same process (no Mach service): hello, the instance id, reconnects with
/// back-off, deadlines, and what the connection holds being released when the app's side ends.
final class EngineLinkTests: XCTestCase {
    private let hostQueue = DispatchQueue(label: "test.host")
    private let linkQueue = DispatchQueue(label: "test.link")
    private let clock = FakeIPCClock()
    private let handler = FakeEngineHandler()
    private let signals = Locked<[EngineLink.Signal]>([])
    private let events = Locked<[EngineEvent]>([])
    private var hostA: EngineLinkHost!
    private var launchd: FakeLaunchd!
    private var link: EngineLink!

    private func makeHost(pid: Int32, started: Int64) -> EngineLinkHost {
        EngineLinkHost(instance: EngineInstanceID(pid: pid, startedAtMs: started), handler: handler, clock: clock, queue: hostQueue)
    }

    override func setUp() {
        hostA = makeHost(pid: 100, started: 1000)
        launchd = FakeLaunchd(host: hostA)
        link = makeLink()
    }

    private func makeLink() -> EngineLink {
        let l = EngineLink(makeTransport: { [launchd] in launchd!.makeTransport() }, clock: clock, queue: linkQueue)
        l.onSignal = { [signals] s in signals.update { $0.append(s) } }
        l.onEvent = { [events] e in events.update { $0.append(e) } }
        return l
    }

    private func settle() { drain([linkQueue, hostQueue]) }
    private var state: EngineLink.State { linkQueue.sync { link.state } }

    private func ask(_ c: EngineCommand) -> EngineReply? {
        let box = Locked<EngineReply?>(nil)
        link.send(c) { r in box.update { $0 = r } }
        settle()
        return box.get()
    }

    // MARK: Hello

    func testTheLinkSaysHelloAtStartAndIsUp() throws {
        link.start(); settle()
        guard case .up(let hello) = state else { return XCTFail("state: \(state)") }
        XCTAssertEqual(hello.instance, EngineInstanceID(pid: 100, startedAtMs: 1000))
        XCTAssertEqual(hello.ipcVersion, EngineIPC.version)
        XCTAssertTrue(hello.mayChangeController)
        XCTAssertEqual(signals.get(), [.connected(hello)])
        XCTAssertEqual(hostA.connectionCount, 1)
    }

    func testARequestWhileTheLinkIsNotUpIsAnsweredWithAnError() {
        XCTAssertEqual(ask(.readStatus), .failure("engine not reachable"))
    }

    func testARequestGoesThroughTheLinkAndANeverAnsweredOneTimesOutAt3s() throws {
        link.start(); settle()
        XCTAssertEqual(ask(.readStatus)?.ok, true)
        handler.onRead = { _, _, _ in }                              // the engine never answers; the router would say "timeout" at 3 s as well
        let box = Locked<EngineReply?>(nil)
        link.send(.readStatus) { r in box.update { $0 = r } }
        settle()
        XCTAssertNil(box.get())
        clock.advance(by: 3.1); settle()
        XCTAssertNotNil(box.get())
        XCTAssertEqual(box.get()?.ok, false)
        XCTAssertEqual(box.get()?.error, "timeout")
    }

    func testAnOperationIsAcceptedAndItsResultArrivesAsAnEvent() throws {
        link.start(); settle()
        var finish: ((EngineOperationOutcome) -> Void)?
        handler.onBegin = { _, _, f in finish = f; return .accepted }
        let r = try XCTUnwrap(ask(.controllerOp(opID: "o1", name: "x", deadlineSeconds: 30)))
        XCTAssertTrue(r.accepted)
        XCTAssertEqual(events.get(), [])
        finish?(EngineOperationOutcome(ok: true, detail: "done")); settle()
        XCTAssertEqual(events.get(), [.operationFinished(opID: "o1", ok: true, detail: "done")])
    }

    // MARK: The engine restarting

    func testAChangedInstanceIdAfterAnInterruptionIsEngineRestarted() throws {
        link.start(); settle()
        guard case .up(let first) = state else { return XCTFail() }
        let hostB = makeHost(pid: 200, started: 2000)
        launchd.restartEngine(with: hostB); settle()
        XCTAssertEqual(state, .connecting, "interrupted: hello again in 1 s")
        clock.advance(by: 0.9); settle()
        XCTAssertEqual(state, .connecting)
        clock.advance(by: 0.2); settle()
        guard case .up(let second) = state else { return XCTFail("state: \(state)") }
        XCTAssertEqual(second.instance.pid, 200)
        XCTAssertEqual(signals.get(), [.connected(first), .lost,
                                       .engineRestarted(previous: first.instance, current: second.instance), .connected(second)])
        XCTAssertEqual(hostA.connectionCount, 0, "the old engine's side of the connection ended")
        XCTAssertEqual(hostB.connectionCount, 1)
    }

    func testTheSameInstanceAfterAnInterruptionIsNotARestart() throws {
        link.start(); settle()
        guard case .up(let first) = state else { return XCTFail() }
        launchd.restartEngine(with: hostA); settle()                 // a blip: same engine
        clock.advance(by: 1.1); settle()
        XCTAssertEqual(signals.get(), [.connected(first), .lost, .connected(first)])
    }

    func testAnEngineThatIsGoneIsRetriedWithBackoffAndTheLinkComesUpWhenItIsBack() throws {
        launchd.restartEngine(with: nil)
        link.start(); settle()
        XCTAssertEqual(state, .backingOff(seconds: 1))
        clock.advance(by: 1.01); settle()
        XCTAssertEqual(state, .backingOff(seconds: 2))
        clock.advance(by: 2.01); settle()
        XCTAssertEqual(state, .backingOff(seconds: 4))
        clock.advance(by: 4.01); settle()
        XCTAssertEqual(state, .backingOff(seconds: 8))
        clock.advance(by: 8.01); settle()
        XCTAssertEqual(state, .backingOff(seconds: 15))
        clock.advance(by: 15.01); settle()
        XCTAssertEqual(state, .backingOff(seconds: 15), "capped")
        launchd.restartEngine(with: hostA)
        clock.advance(by: 15.01); settle()
        guard case .up = state else { return XCTFail("state: \(state)") }
        launchd.restartEngine(with: nil); settle()                    // lost again: the back-off starts over
        clock.advance(by: 1.1); settle()
        XCTAssertEqual(state, .backingOff(seconds: 1))
    }

    func testAChangedInstanceAfterTheConnectionWasInvalidatedIsEngineRestartedToo() throws {
        link.start(); settle()
        guard case .up(let first) = state else { return XCTFail() }
        launchd.restartEngine(with: nil); settle()
        clock.advance(by: 1.1); settle()                              // hello fails (no engine): invalidated, back-off
        let hostC = makeHost(pid: 300, started: 3000)
        launchd.restartEngine(with: hostC)
        clock.advance(by: 20); settle()
        guard case .up(let again) = state else { return XCTFail("state: \(state)") }
        XCTAssertTrue(signals.get().contains(.engineRestarted(previous: first.instance, current: again.instance)))
        XCTAssertGreaterThan(launchd.transportsMade, 1, "a new connection was made")
    }

    // MARK: Version

    func testAnEngineThatRefusesTheVersionIsReportedAndRetriedNotTreatedAsUp() throws {
        // The engine here speaks another version: a transport that answers hello the way the router does for a mismatch.
        final class Refusing: EngineTransport, @unchecked Sendable {
            var onEvent: ((Data) -> Void)?; var onInterrupted: (() -> Void)?; var onInvalidated: (() -> Void)?
            func resume() {}
            func send(_ payload: Data, reply: @escaping (Data?) -> Void) { reply(try? EngineIPC.encode(EngineReply.failure("unsupported ipcVersion 1"))) }
            func invalidate() {}
        }
        let l = EngineLink(makeTransport: { Refusing() }, clock: clock, queue: linkQueue)
        l.onSignal = { [signals] s in signals.update { $0.append(s) } }
        l.start(); drain([linkQueue])
        XCTAssertEqual(signals.get(), [.versionMismatch("unsupported ipcVersion 1")])
        XCTAssertEqual(linkQueue.sync { l.state }, .backingOff(seconds: 1))
    }

    // MARK: Stop, and what the connection holds

    func testStoppingTheLinkEndsTheConnectionAndTheEngineReleasesWhatItHeld() throws {
        let released = Locked(0)
        handler.onBegin = { op, ctx, _ in
            ctx.scope.hold("lease") { released.update { $0 += 1 } }
            return .accepted
        }
        link.start(); settle()
        XCTAssertEqual(ask(.controllerOp(opID: "L", name: "lease", deadlineSeconds: 60))?.accepted, true)
        XCTAssertEqual(released.get(), 0)
        link.stop(); settle()
        XCTAssertEqual(state, .stopped)
        XCTAssertEqual(released.get(), 1, "invalidation released the lease")
        XCTAssertEqual(hostA.connectionCount, 0)
        XCTAssertEqual(ask(.readStatus), .failure("engine not reachable"))
    }

    func testTheEngineGoingAwayReleasesWhatTheOldConnectionHeld() throws {
        let released = Locked(0)
        handler.onBegin = { _, ctx, _ in ctx.scope.hold("editing") { released.update { $0 += 1 } }; return .accepted }
        link.start(); settle()
        _ = ask(.controllerOp(opID: "E", name: "editing", deadlineSeconds: 60))
        launchd.restartEngine(with: makeHost(pid: 9, started: 9)); settle()
        XCTAssertEqual(released.get(), 1)
    }

    func testStartTwiceMakesOneConnection() {
        link.start(); link.start(); settle()
        XCTAssertEqual(launchd.transportsMade, 1)
    }
}
