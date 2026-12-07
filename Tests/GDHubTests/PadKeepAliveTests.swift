import XCTest
import IOKit
@testable import GDHub

/// D3 of docs/plans/ps-pad-identity-plan.md: the sink's keep-alive and stamping for a PlayStation pad, with the sink's fakes.
final class PadKeepAliveTests: XCTestCase {
    private var queue: DispatchQueue!
    private var env: ManualScheduler!
    private var transport: FakeTransport!
    private var defaults: UserDefaults!
    private var suite = ""
    private let ps = PadIdentity.dualSenseUSB

    override func setUp() {
        queue = DispatchQueue(label: "test.keepalive")
        env = ManualScheduler()
        transport = FakeTransport(env: env)
        suite = "gdhub.tests.keepalive.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func published(_ identity: PadIdentity? = nil) -> VirtualPadSink {
        let sink = VirtualPadSink(queue: queue, transport: transport, clock: { [env] in env!.now }, scheduler: env,
                                  config: .init(), defaults: defaults, duplicateCheck: { _ in nil })
        queue.sync { sink.transportConnected(); sink.publish(identity ?? ps, persist: false) }
        transport.clear()
        return sink
    }

    private func unstamped(_ b: [UInt8]) -> [UInt8] {
        var x = b
        x[7] = 0
        for i in 12...15 { x[i] = 0 }
        for i in 28...31 { x[i] = 0 }
        return x
    }
    private func ts(_ b: [UInt8], at i: Int = 12) -> UInt32 { UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24 }
    private var neutral: [UInt8] { ps.reports(for: .neutral)[0].bytes }

    // MARK: The keep-alive

    func testWithNothingSentTheKeepAliveSendsTheIdentitysNeutralAfter8ms() {
        let sink = published()
        XCTAssertTrue(queue.sync { sink.keepAliveRunning })
        queue.sync { env.advance(by: 7) }
        XCTAssertEqual(transport.posts.count, 0, "not before the silence is 8 ms")
        queue.sync { env.advance(by: 2) }
        XCTAssertEqual(transport.posts.count, 1)
        XCTAssertEqual(unstamped(transport.posts[0]), neutral)
        XCTAssertEqual(transport.posts[0].count, 64)
        XCTAssertEqual(queue.sync { sink.stats.keepAlives }, 1)
        XCTAssertEqual(queue.sync { sink.stats.posts }, 0, "a keep-alive is not a change post")
    }

    func testSilenceIsMeasuredFromTheLastPostOfAnyKind() {
        let sink = published()
        let s = PadState(buttons: .a)
        queue.sync { env.advance(by: 5); sink.submit(state: s); env.advance(by: 7) }
        XCTAssertEqual(transport.posts.count, 1, "the change post at 5 ms; 7 ms later is not yet 8 ms of silence")
        queue.sync { env.advance(by: 2) }
        XCTAssertEqual(transport.posts.count, 2, "8 ms after the change")
        XCTAssertEqual(unstamped(transport.posts[1]), ps.reports(for: s)[0].bytes, "it repeats the last report 0x01 that was sent")
        queue.sync { env.advance(by: 100) }
        XCTAssertEqual(transport.posts.count, 2 + 12, "one every 8 ms from then on")
    }

    func testAKeepAliveRepeatsTheHeldStateAndTheKeptCopyStaysUnstamped() {
        let sink = published()
        let s = PadState(buttons: [.a, .dpadUp], lx: 1)
        queue.sync { sink.submit(state: s); env.advance(by: 30) }
        let want = ps.reports(for: s)[0].bytes
        XCTAssertGreaterThanOrEqual(transport.posts.count, 3)
        for p in transport.posts { XCTAssertEqual(unstamped(p), want) }
        // The dedupe still compares unstamped bytes: the same state again posts nothing new as a change.
        let before = queue.sync { sink.stats.posts }
        queue.sync { env.advance(by: 20); sink.submit(state: s) }
        XCTAssertEqual(queue.sync { sink.stats.posts }, before)
    }

    func testTheRateCapAndTheEqualFrameDropAreUnchanged() {
        let sink = published()
        queue.sync {
            sink.submit(state: PadState(lx: 0.2)); sink.submit(state: PadState(lx: 0.2)); sink.submit(state: PadState(lx: 0.2))
        }
        XCTAssertEqual(transport.posts.count, 1, "an equal state is dropped, keep-alive or not")
        queue.sync { sink.submit(state: PadState(lx: 0.9)) }
        XCTAssertEqual(transport.posts.count, 1, "inside the 4 ms cap interval the change waits for the trailing flush")
        queue.sync { env.advance(by: 4) }
        XCTAssertEqual(transport.posts.count, 2)
        XCTAssertEqual(queue.sync { sink.stats.posts }, 2)
    }

    func testAFireMoreThan2sLateSendsTheNeutralInsteadOfTheHeldState() {
        let sink = published()
        queue.sync { sink.submit(state: PadState(buttons: .a)) }
        transport.clear()
        queue.sync { env.stall(until: env.now + 3_000_000_000) }
        XCTAssertEqual(transport.posts.count, 1)
        XCTAssertEqual(unstamped(transport.posts[0]), neutral, "never a stale held state over the driver watchdog's neutral")
        // Afterwards the next keep-alive is the neutral too, until a new state arrives.
        queue.sync { env.advance(by: 9) }
        XCTAssertEqual(unstamped(transport.posts.last!), neutral)
        queue.sync { sink.submit(state: PadState(buttons: .a)) }
        XCTAssertEqual(unstamped(transport.posts.last!), ps.reports(for: PadState(buttons: .a))[0].bytes, "the held state goes out in full again")
    }

    func testAShortLateFireIsJustATick() {
        let sink = published()
        queue.sync { sink.submit(state: PadState(buttons: .a)) }
        transport.clear()
        queue.sync { env.stall(until: env.now + 500_000_000) }
        XCTAssertEqual(unstamped(transport.posts[0]), ps.reports(for: PadState(buttons: .a))[0].bytes)
    }

    func testSwitchingBackToXboxStopsItAndXboxPostsAreUnchanged() {
        let sink = published()
        queue.sync { sink.publish(.default, persist: false); env.advance(by: 400) }      // destroy, 300 ms gap, create
        XCTAssertEqual(queue.sync { sink.createdPad?.identity.id }, "xbox-bt16-02e0")
        XCTAssertFalse(queue.sync { sink.keepAliveRunning })
        transport.clear()
        queue.sync { env.advance(by: 1000) }
        XCTAssertEqual(transport.posts.count, 0, "an idle Xbox pad sends nothing")
        let s = PadState(buttons: .a, lx: 0.5)
        queue.sync { sink.submit(state: s); env.advance(by: 100) }
        XCTAssertEqual(transport.posts, [PadIdentity.default.reports(for: s)[0].bytes], "the builder's bytes, byte for byte, no stamp")
    }

    func testXboxNeverStartsOne() {
        let sink = published(.default)
        XCTAssertFalse(queue.sync { sink.keepAliveRunning })
        queue.sync { env.advance(by: 1000) }
        XCTAssertEqual(transport.posts.count, 0)
        XCTAssertEqual(queue.sync { sink.stats.keepAlives }, 0)
    }

    func testTheGateClosingStopsItAndOpeningRestartsIt() {
        let sink = published()
        queue.sync { sink.setDriverDrives(true) }
        XCTAssertFalse(queue.sync { sink.keepAliveRunning })
        transport.clear()
        queue.sync { env.advance(by: 500) }
        XCTAssertEqual(transport.posts.count, 0, "the driver drives the pad: the engine posts nothing")
        queue.sync { sink.setDriverDrives(false) }
        XCTAssertTrue(queue.sync { sink.keepAliveRunning })
        queue.sync { env.advance(by: 9) }
        XCTAssertEqual(transport.posts.count, 1)
    }

    func testSleepStopsItAfterTheNeutralAndWakeRestartsIt() {
        let sink = published()
        queue.sync { sink.submit(state: PadState(buttons: .a)); sink.systemWillSleep() }
        XCTAssertEqual(transport.neutrals, 1, "the sleep neutral first")
        XCTAssertFalse(queue.sync { sink.keepAliveRunning })
        transport.clear()
        queue.sync { env.advance(by: 200) }
        XCTAssertEqual(transport.posts.count, 0, "nothing posts into a sleeping Mac")
        queue.sync { sink.systemDidWake() }
        XCTAssertTrue(queue.sync { sink.keepAliveRunning })
        queue.sync { env.advance(by: 9) }
        XCTAssertEqual(transport.posts.count, 1)
        XCTAssertEqual(unstamped(transport.posts[0]), neutral, "after the sleep neutral, the keep-alive is the neutral")
    }

    /// Review fix (2026-12-07): the sleep hook must leave the Xbox pad exactly as before (no neutral of its own at sleep), and never force a
    /// neutral while the driver drives (that would set the driver's hold, `setDriverDrives`).
    func testSleepSendsNoNeutralForTheXboxPadNorWhileTheDriverDrives() {
        let xbox = published(.default)
        transport.clear()
        queue.sync { xbox.submit(state: PadState(buttons: .a)); xbox.systemWillSleep() }
        XCTAssertEqual(transport.neutrals, 0, "the Xbox pad keeps its sleep behaviour: no neutral from this hook")
        let gated = published()
        transport.clear()
        queue.sync { gated.setDriverDrives(true); gated.systemWillSleep() }
        XCTAssertEqual(transport.neutrals, 0, "the driver drives: no neutral, forced or not")
    }

    func testWakeDoesNotStartItWhereItIsNotWanted() {
        let xbox = published(.default)
        queue.sync { xbox.systemWillSleep(); xbox.systemDidWake() }
        XCTAssertFalse(queue.sync { xbox.keepAliveRunning })
        let gated = published()
        queue.sync { gated.setDriverDrives(true); gated.systemWillSleep(); gated.systemDidWake() }
        XCTAssertFalse(queue.sync { gated.keepAliveRunning }, "the driver drives: a wake does not start it")
    }

    func testUnpublishDeviceLostAndConnectionLostStopIt() {
        var sink = published()
        queue.sync { sink.unpublish(persist: false) }
        XCTAssertFalse(queue.sync { sink.keepAliveRunning })
        sink = published()
        queue.sync { sink.transportLost() }
        XCTAssertFalse(queue.sync { sink.keepAliveRunning })
        sink = published()
        transport.postResult = DextProtocol.krNotReady
        queue.sync { env.advance(by: 9) }                                  // the keep-alive's post fails: the device is lost
        XCTAssertFalse(queue.sync { sink.keepAliveRunning })
        transport.postResult = KERN_SUCCESS
        queue.sync { env.advance(by: 1100) }                               // recreated after 1 s
        XCTAssertTrue(queue.sync { sink.keepAliveRunning }, "a new device starts it again")
    }

    // MARK: Stamping

    func testByte7RisesByOnePerPostAndTheTimestampsOnlyGrow() {
        let sink = published()
        queue.sync {
            sink.submit(state: PadState(buttons: .a)); env.advance(by: 5)
            sink.submit(state: PadState(buttons: .b)); env.advance(by: 40)
        }
        let posts = transport.posts
        XCTAssertGreaterThanOrEqual(posts.count, 6)
        XCTAssertEqual(posts.map { $0[7] }, (1...posts.count).map { UInt8($0) }, "+1 per post, change or keep-alive")
        let stamps = posts.map { ts($0) }
        for (a, b) in zip(stamps, stamps.dropFirst()) { XCTAssertGreaterThan(b, a, "only grows") }
        for p in posts { XCTAssertEqual(ts(p, at: 28), ts(p, at: 12), "both timestamp fields carry the post time") }
        XCTAssertEqual(Double(stamps[1] - stamps[0]), 3000 * 5, accuracy: 3000, "0.33 µs units: about 3000 a millisecond")
    }

    func testTheTimestampGrowsEvenWhenTwoPostsShareAnInstant() {
        let sink = published()
        queue.sync { sink.submit(state: PadState(lx: 0.3)); env.advance(by: 4); sink.submit(state: PadState(lx: 0.6)) }
        queue.sync { env.advance(by: 4); sink.submit(state: PadState(lx: 0.9)) }
        let stamps = transport.posts.map { ts($0) }
        XCTAssertEqual(stamps, stamps.sorted())
        XCTAssertEqual(Set(stamps).count, stamps.count)
    }

    func testOneCounterPerCreatedPadResetAtCreate() {
        let sink = published()
        queue.sync { env.advance(by: 40) }
        XCTAssertGreaterThan(transport.posts.last![7], 3)
        queue.sync { sink.publish(.default, persist: false); env.advance(by: 400); sink.publish(ps, persist: false); env.advance(by: 301) }      // created at +300 ms
        transport.clear()
        queue.sync { env.advance(by: 9) }
        XCTAssertEqual(transport.posts[0][7], 1, "a new pad counts from 1")
        XCTAssertLessThan(ts(transport.posts[0]), 3000 * 12, "and its clock from its creation")
    }

    func testOtherBytesAreNotTouchedByTheStamp() {
        let sink = published()
        let s = PadState(buttons: [.a, .guide], lx: -1, lt: 1)
        queue.sync { sink.submit(state: s) }
        XCTAssertEqual(unstamped(transport.posts[0]), ps.reports(for: s)[0].bytes)
    }

    func testTheKeepAliveIsDataOfTheIdentityNotAnIdTest() throws {
        let text = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Output/VirtualPad/VirtualPadSink.swift"), encoding: .utf8)
        XCTAssertFalse(text.contains("\"dualsense-usb\""), "the sink asks the identity, never its id")
        XCTAssertTrue(text.contains("keepAlive"))
    }

    // MARK: The pattern without Guide, and one Guide press

    func testThePatternWithoutGuideLeavesGuideOutAndIsShorter() {
        var seen: [PadButtons] = []
        var ms = 0
        while let s = VirtualPadSink.testPatternState(atMs: ms, guide: false) {
            if !s.buttons.isEmpty, seen.last != s.buttons { seen.append(s.buttons) }
            XCTAssertFalse(s.buttons.contains(.guide)); ms += 10
        }
        XCTAssertEqual(seen, [.a, .b, .x, .y, .lb, .rb, .view, .menu, .ls, .rs, .dpadUp, .dpadRight, .dpadDown, .dpadLeft])
        XCTAssertEqual(ms, VirtualPadSink.testPatternDurationMs(guide: false))
        XCTAssertEqual(VirtualPadSink.testPatternDurationMs(guide: true) - ms, 300)
        XCTAssertEqual(VirtualPadSink.testPatternDurationMs, VirtualPadSink.testPatternDurationMs(guide: true), "the default is unchanged")
    }

    func testRunningThePatternOnceWithoutGuideNeverPostsTheGuideBit() {
        let sink = published()
        queue.sync { sink.runTestPattern(loop: false, guide: false); env.advance(by: VirtualPadSink.testPatternDurationMs(guide: false) + 100) }
        XCTAssertFalse(queue.sync { sink.isPatternRunning })
        XCTAssertGreaterThan(transport.posts.count, 20)
        for p in transport.posts { XCTAssertEqual(p[10] & 1, 0, "no PS press in the pattern") }
    }

    func testOneGuidePressIsAboutThreeHundredMillisecondsThenNeutral() {
        let sink = published()
        XCTAssertTrue(queue.sync { sink.pressGuideOnce() })
        XCTAssertEqual(transport.posts.filter { $0[10] & 1 == 1 }.count, 1)
        queue.sync { env.advance(by: 250) }
        let held = transport.posts.filter { $0[10] & 1 == 1 }.count
        XCTAssertGreaterThanOrEqual(held, 1, "held while it lasts (keep-alives repeat it)")
        queue.sync { env.advance(by: 100) }
        XCTAssertEqual(transport.posts.last![10] & 1, 0, "then let go")
        let pressedAt = transport.calls.first { if case .post(let b) = $0.call { return b[10] & 1 == 1 } else { return false } }!.at
        let releasedAt = transport.calls.last { if case .post(let b) = $0.call { return b[10] & 1 == 0 } else { return false } }!.at
        XCTAssertGreaterThanOrEqual(releasedAt - pressedAt, 300_000_000)
    }

    func testGuidePressIsRefusedWhileTheDriverDrivesOrWithoutAPad() {
        let sink = published()
        queue.sync { sink.setDriverDrives(true) }
        XCTAssertFalse(queue.sync { sink.pressGuideOnce() })
        let none = VirtualPadSink(queue: queue, transport: transport, clock: { [env] in env!.now }, scheduler: env, defaults: defaults, duplicateCheck: { _ in nil })
        XCTAssertFalse(queue.sync { none.pressGuideOnce() })
    }
}
