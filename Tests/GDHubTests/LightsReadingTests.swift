import XCTest
@testable import GDHub

// Phase L2 of docs/plans/lights-plan.md: reading the profile slot, the press hook, the stray-reply rules and the Mac's
// mute as a live value. Everything runs against fakes: a clock the test advances, a fake controller behind `send`, a fake
// volume observer, and a throw-away mapping folder. No hardware, no CoreAudio, no sleeping for real time.

/// A clock for `ControlScheduler`: work runs only when the test advances it, in time order (ties in scheduling order). The work
/// runs on `ControlActor`; the clock keeps its list behind a lock, so it is not tied to an actor: a test on the main actor and a
/// test on `ControlActor` use it the same way.
final class FakeControlClock: @unchecked Sendable {
    private struct Item { let id: Int; let at: TimeInterval; let work: @ControlActor () -> Void }
    private let lock = NSLock()
    private var current: TimeInterval = 0
    private var items: [Item] = []
    private var nextId = 0
    private var idleChecks: [() -> Bool] = []

    var now: TimeInterval { lock.withLock { current } }
    var pendingCount: Int { lock.withLock { items.count } }

    var scheduler: ControlScheduler {
        ControlScheduler { [unowned self] delay, work in self.add(delay, work) }
    }

    private func add(_ delay: TimeInterval, _ work: @escaping @ControlActor () -> Void) -> () -> Void {
        let id: Int = lock.withLock {
            nextId += 1
            items.append(Item(id: nextId, at: current + delay, work: work))
            return nextId
        }
        return { [weak self] in self?.lock.withLock { self?.items.removeAll { $0.id == id } } }
    }

    /// The control's work is done when it has no request queued or in flight; `pump` waits for that.
    func watch(_ control: EnvisionProControl) {
        lock.withLock { idleChecks.append { [weak control] in control?.isIdle ?? true } }
    }

    /// The takeover's work is done when it has no operation, restore or keep-alive turn running.
    func watch(_ takeover: ControllerTakeover) {
        lock.withLock { idleChecks.append { [weak takeover] in takeover?.isIdle ?? true } }
    }

    /// The controller-hold's work is done when its chain of set-up and give-back steps has nothing queued.
    func watch(_ hold: ControllerHold) {
        lock.withLock { idleChecks.append { [weak hold] in hold?.isIdle ?? true } }
    }

    private static let maxRounds = 300

    /// Lets the actor's work run to the end: every round is a barrier on the control's actor and one on the main actor (the
    /// status sinks hop there and back), so work that hops between them moves on by at least one hop per round. Stops when the
    /// watched controls and takeovers were idle for two rounds in a row (a request that waits for a timeout of this clock is not
    /// idle, so such a pump runs all its rounds, which is quick).
    func pump() async {
        var quiet = 0
        for _ in 0..<Self.maxRounds {
            await ControlActor.barrier()
            await MainActor.run {}
            await ControlActor.barrier()
            let checks = lock.withLock { idleChecks }
            if checks.allSatisfy({ $0() }) { quiet += 1; if quiet >= 2 { return } } else { quiet = 0 }
        }
    }

    private func takeNext(upTo target: TimeInterval) -> Item? {
        lock.withLock {
            guard let next = items.filter({ $0.at <= target + 1e-9 }).min(by: { ($0.at, $0.id) < ($1.at, $1.id) }) else { return nil }
            items.removeAll { $0.id == next.id }
            current = max(current, next.at)
            return next
        }
    }

    func advance(_ dt: TimeInterval) async {
        let target = now + dt
        await pump()
        while let next = takeNext(upTo: target) {
            await next.work()
            await pump()
        }
        lock.withLock { current = target }
        await pump()
    }
}

/// The statuses a control handed to its sink, in order (the sink is called on the control's actor; the test reads on its own).
final class StatusLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ControlStatus] = []
    func add(_ s: ControlStatus) { lock.withLock { items.append(s) } }
    var all: [ControlStatus] { lock.withLock { items } }
}

/// A controller behind `send`: answers GETs from `values` with `01 01 02 00 <value le32>` (the reply carries no property),
/// following a per-property script, and notes every request and when it was sent.
final class FakeBragiController {
    enum Behaviour: Equatable {
        case answer
        case silent
        case rejected
        case late(after: TimeInterval, value: UInt32)      // no answer now; this value arrives later
        case twice
        case failSend
    }

    var values: [UInt8: UInt32] = [0x0D: 1, 0x0E: 1_800_000, 0x0F: 420, 0x6E: 0]
    var behaviour: [UInt8: Behaviour] = [:]
    private(set) var sent: [(property: UInt8, at: TimeInterval)] = []
    private(set) var overlaps = 0
    private var awaiting = false
    private let clock: FakeControlClock
    private weak var control: EnvisionProControl?

    /// Not tied to an actor: the test reads `sent` and the rest from its own side, between awaits; `receive` and `deliver` run on
    /// the control's actor, where the control calls them.
    init(clock: FakeControlClock) { self.clock = clock }

    var properties: [UInt8] { sent.map(\.property) }
    func count(of property: UInt8) -> Int { properties.filter { $0 == property }.count }

    static func reply(_ value: UInt32, status: UInt8 = 0) -> [UInt8] {
        [0x01, 0x01, 0x02, status] + BragiPacket.le32(value) + [UInt8](repeating: 0, count: 56)
    }

    func attach(to control: EnvisionProControl) {
        self.control = control
        control.send = { [unowned self] packet in self.receive(packet) }
    }

    @ControlActor
    private func receive(_ packet: [UInt8]) -> Bool {
        guard packet.count == 64, packet[0] == 0x02, packet[1] == BragiTarget.controller, packet[2] == BragiPacket.cmdGet else {
            XCTFail("the fake only answers GETs to the controller"); return false
        }
        let property = packet[3]
        let how = behaviour[property] ?? .answer
        if how == .failSend { return false }
        if awaiting { overlaps += 1 }
        awaiting = true
        sent.append((property, clock.now))
        let value = values[property] ?? 0
        switch how {
        case .answer:
            deliver(Self.reply(value)); awaiting = false
        case .twice:
            deliver(Self.reply(value)); awaiting = false
            deliver(Self.reply(value))
        case .rejected:
            deliver(Self.reply(value, status: 9)); awaiting = false
        case .silent:
            // the request counts as over once the control has given up on it
            _ = clock.scheduler.after(control?.timeout ?? 0.6) { [weak self] in self?.awaiting = false }
        case .late(let after, let late):
            _ = clock.scheduler.after(control?.timeout ?? 0.6) { [weak self] in self?.awaiting = false }
            _ = clock.scheduler.after(after) { [weak self] in self?.awaiting = false; self?.deliver(Self.reply(late)) }
        case .failSend:
            break
        }
        return true
    }

    @discardableResult @ControlActor
    func deliver(_ bytes: [UInt8]) -> Bool { control?.handleInputReport(bytes) ?? false }
}

/// Runs on `ControlActor`, where the control lives, so the tests read and drive it as they always did; the waits are
/// `await clock.advance(...)`, which let the actor's queue run.
@ControlActor
final class LightsReadingTests: XCTestCase {
    private var clock: FakeControlClock!
    private var fake: FakeBragiController!
    private var control: EnvisionProControl!

    override func setUp() async throws {
        clock = FakeControlClock()
        fake = FakeBragiController(clock: clock)
        control = makeControl()
    }

    override func tearDown() async throws {
        control.statusChanged(active: false)        // stops the 60 s timer a test started
    }

    private func makeControl(_ lights: LightsDescription = .bundled) -> EnvisionProControl {
        let c = EnvisionProControl(lights: lights, scheduler: clock.scheduler)
        fake.attach(to: c)
        clock.watch(c)
        return c
    }

    private func activate() async {
        control.statusChanged(active: true)
        await clock.advance(0)
    }

    // MARK: the bundled description says what is read

    func testBundledDescriptionNamesTheProfileRead() async {
        let p = LightsDescription.bundled.profile
        XCTAssertEqual(p?.readTarget, 9)
        XCTAssertEqual(p?.readProperty, 0x6E)
        XCTAssertEqual(p?.slots.count, 3)
    }

    // MARK: activation

    func testActivationReadsSleepThenBatteryThenProfile() async {
        fake.values[0x6E] = 2
        await activate()
        XCTAssertEqual(fake.properties, [0x0D, 0x0E, 0x0F, 0x6E])
        XCTAssertEqual(control.sleepSetting, .minutes(30))
        XCTAssertEqual(control.batteryPercent, 42.0)
        XCTAssertEqual(control.profileSlot, 2)
        XCTAssertEqual(fake.overlaps, 0)
    }

    func testNoProfileReadWhenTheDescriptionHasNone() async {
        for description in [LightsDescription.empty,
                            LightsDescription(profile: .init(readTarget: nil, readProperty: nil, button: "profile",
                                                             slots: [.init(name: "Blue", color: "#3d8bff")]))] {
            fake = FakeBragiController(clock: clock)
            control = makeControl(description)
            await activate()
            XCTAssertEqual(fake.properties, [0x0D, 0x0E, 0x0F], "no read of the slot")
            XCTAssertNil(control.profileSlot)
            control.refreshProfileSoon()
            control.refreshPeriodic()
            await clock.advance(5)
            XCTAssertEqual(fake.count(of: 0x6E), 0)
            XCTAssertNil(control.profileSlot)
            control.statusChanged(active: false)
        }
    }

    func testTheReadsUseTheDescriptionsPropertyNotAConstant() async {
        // A description that reads another property: that property is what goes out.
        let other = LightsDescription(profile: .init(readTarget: 9, readProperty: 0x20, button: "profile",
                                                     slots: [.init(name: "A", color: "#000000"), .init(name: "B", color: "#ffffff")]))
        fake = FakeBragiController(clock: clock)
        fake.values[0x20] = 1
        control = makeControl(other)
        await activate()
        XCTAssertEqual(fake.properties, [0x0D, 0x0E, 0x0F, 0x20])
        XCTAssertEqual(control.profileSlot, 1)
    }

    // MARK: every reading reaches Developer mode

    /// A Developer run needs a reading that repeats the value too (the light came back to where it was, with nothing between).
    func testEverySuccessfulReadIsPublishedAlsoWhenTheValueRepeats() async {
        // The control's status carries a count of the readings, so the screens' copy (`ControllerStatusModel`) can tell a repeated
        // reading from no reading; it sets the slot, and so tells Developer mode, once per count.
        let log = StatusLog()
        control.statusSink = { log.add($0) }
        fake.values[0x6E] = 2
        await activate()
        control.refreshPeriodic()
        await clock.advance(0)
        var counts: [Int] = []
        for s in log.all where s.profileSlot != nil && counts.last != s.profileReadings { counts.append(s.profileReadings) }
        XCTAssertEqual(counts.count, 2, "the first read on activation and the periodic one, both with the same value")
        XCTAssertEqual(log.all.last?.profileSlot, 2)
        XCTAssertEqual(Set(log.all.compactMap(\.profileSlot)), [2])
    }

    func testTheStatusSinkHearsEveryChangeAndNothingElse() async {
        let log = StatusLog()
        control.statusSink = { log.add($0) }
        await activate()
        let last = try? XCTUnwrap(log.all.last)
        XCTAssertEqual(last?.batteryPercent, 42.0)
        XCTAssertEqual(last?.sleepSetting, .minutes(30))
        XCTAssertEqual(last?.profileSlot, 0)
        XCTAssertEqual(last?.isBusy, false, "busy ends with the last request")
        XCTAssertTrue(log.all.contains { $0.isBusy }, "and it was set while they ran")
        for (a, b) in zip(log.all, log.all.dropFirst()) { XCTAssertNotEqual(a, b, "a sink call is a change") }
        let count = log.all.count
        control.refreshBattery()                    // the same battery value again: busy goes up and down, nothing else
        await clock.advance(0)
        XCTAssertTrue(log.all[count...].allSatisfy { $0.batteryPercent == 42.0 })
        control.statusChanged(active: false)
        XCTAssertEqual(log.all.last, ControlStatus(batteryPercent: nil, sleepSetting: nil, profileSlot: nil,
                                                    profileReadings: log.all.last?.profileReadings ?? 0, isBusy: false, lastError: nil))
    }

    // MARK: the 60 s tick

    func testPeriodicTickReadsBatteryThenProfile() async {
        await activate()
        let before = fake.sent.count
        fake.values[0x0F] = 400; fake.values[0x6E] = 1
        control.refreshPeriodic()
        await clock.advance(0)
        XCTAssertEqual(Array(fake.properties[before...]), [0x0F, 0x6E])
        XCTAssertEqual(control.batteryPercent, 40.0)
        XCTAssertEqual(control.profileSlot, 1)
    }

    func testPeriodicTickDoesNothingWhenNotActive() async {
        control.refreshPeriodic()
        control.refreshProfileSoon()
        await clock.advance(5)
        XCTAssertTrue(fake.sent.isEmpty)
        XCTAssertEqual(clock.pendingCount, 0)
    }

    // MARK: the press-triggered read

    func testReleaseReadsOnceAfterTheDelay() async {
        await activate()
        let base = fake.count(of: 0x6E)
        fake.values[0x6E] = 1
        control.refreshProfileSoon()
        await clock.advance(0.24)
        XCTAssertEqual(fake.count(of: 0x6E), base, "not before the delay")
        XCTAssertEqual(control.profileSlot, 0)
        await clock.advance(0.02)
        XCTAssertEqual(fake.count(of: 0x6E), base + 1)
        XCTAssertEqual(control.profileSlot, 1)
        await clock.advance(5)
        XCTAssertEqual(fake.count(of: 0x6E), base + 1, "the value moved: no follow-up")
    }

    func testSeveralReleasesInsideTheWindowGiveOneRead() async {
        await activate()
        let base = fake.count(of: 0x6E)
        fake.values[0x6E] = 2
        control.refreshProfileSoon()
        await clock.advance(0.1)
        control.refreshProfileSoon()
        await clock.advance(0.1)
        control.refreshProfileSoon()
        await clock.advance(0.2)
        XCTAssertEqual(fake.count(of: 0x6E), base, "each release restarts the window")
        await clock.advance(0.1)
        XCTAssertEqual(fake.count(of: 0x6E), base + 1)
        XCTAssertEqual(control.profileSlot, 2)
        await clock.advance(5)
        XCTAssertEqual(fake.count(of: 0x6E), base + 1)
    }

    func testFollowUpReadOnlyWhenTheValueHasNotMoved() async {
        await activate()
        let base = fake.count(of: 0x6E)
        control.refreshProfileSoon()
        await clock.advance(0.26)
        XCTAssertEqual(fake.count(of: 0x6E), base + 1)
        XCTAssertEqual(control.profileSlot, 0, "the controller has not changed it yet")
        fake.values[0x6E] = 1                      // it changes a little later
        await clock.advance(0.9)
        XCTAssertEqual(fake.count(of: 0x6E), base + 1, "the follow-up is about 1 s after the read")
        await clock.advance(0.2)
        XCTAssertEqual(fake.count(of: 0x6E), base + 2)
        XCTAssertEqual(control.profileSlot, 1)
        await clock.advance(10)
        XCTAssertEqual(fake.count(of: 0x6E), base + 2, "one follow-up only")
    }

    func testANewReleaseReplacesAPendingFollowUp() async {
        await activate()
        let base = fake.count(of: 0x6E)
        control.refreshProfileSoon()
        await clock.advance(0.3)                   // read done, unchanged, follow-up pending
        XCTAssertEqual(fake.count(of: 0x6E), base + 1)
        control.refreshProfileSoon()               // pressed again before the follow-up (due at 1.25)
        fake.values[0x6E] = 2
        await clock.advance(0.2)
        XCTAssertEqual(fake.count(of: 0x6E), base + 1, "the new window is still open")
        await clock.advance(0.1)
        XCTAssertEqual(fake.count(of: 0x6E), base + 2)
        XCTAssertEqual(control.profileSlot, 2)
        await clock.advance(10)
        XCTAssertEqual(fake.count(of: 0x6E), base + 2, "the old follow-up is gone and the value moved")
    }

    func testPressReadAndBatteryNeverOverlap() async {
        await activate()
        control.refreshPeriodic()
        control.refreshProfileSoon()
        await clock.advance(0.25)
        control.refreshPeriodic()
        await clock.advance(3)
        XCTAssertEqual(fake.overlaps, 0)
    }

    // MARK: implausible and failed reads keep the last value

    func testOutOfRangeSlotKeepsTheLastValue() async {
        fake.values[0x6E] = 1
        await activate()
        XCTAssertEqual(control.profileSlot, 1)
        fake.values[0x6E] = 3                       // the description has slots 0...2
        control.refreshProfileSoon()
        await clock.advance(0.3)
        XCTAssertEqual(control.profileSlot, 1)
        fake.values[0x6E] = 0xFFFF_FFFF
        control.refreshPeriodic()
        await clock.advance(0.1)
        XCTAssertEqual(control.profileSlot, 1)
    }

    func testFailedReadsKeepTheLastValue() async {
        fake.values[0x6E] = 2
        await activate()
        for how in [FakeBragiController.Behaviour.silent, .rejected, .failSend] {
            fake.behaviour[0x6E] = how
            control.refreshProfileSoon()
            await clock.advance(1.3)
            XCTAssertEqual(control.profileSlot, 2, "\(how)")
        }
        fake.behaviour[0x6E] = .answer
        fake.values[0x6E] = 0
        control.refreshProfileSoon()
        await clock.advance(0.3)
        XCTAssertEqual(control.profileSlot, 0, "reads work again afterwards")
    }

    func testAFailedFirstReadLeavesTheSlotUnknown() async {
        fake.behaviour[0x6E] = .rejected
        await activate()
        XCTAssertNil(control.profileSlot)
        XCTAssertEqual(control.batteryPercent, 42.0, "the other reads are unaffected")
    }

    // MARK: leaving the active state

    func testLeavingActiveClearsAndCancelsWhatWasPending() async {
        fake.values[0x6E] = 1
        await activate()
        XCTAssertEqual(control.profileSlot, 1)
        control.refreshProfileSoon()                // a press read is waiting
        control.statusChanged(active: false)
        XCTAssertNil(control.profileSlot)
        XCTAssertNil(control.batteryPercent)
        let sent = fake.sent.count
        await clock.advance(5)
        XCTAssertEqual(fake.sent.count, sent, "nothing is read after the controller went quiet")
        XCTAssertNil(control.profileSlot)
    }

    func testALateReadAfterLeavingActiveDoesNotBringTheValueBack() async {
        await activate()
        fake.behaviour[0x6E] = .late(after: 0.2, value: 2)
        control.refreshProfileSoon()
        await clock.advance(0.26)                   // the request is out, unanswered
        XCTAssertEqual(fake.count(of: 0x6E), 2)
        control.statusChanged(active: false)
        XCTAssertNil(control.profileSlot)
        await clock.advance(0.5)                    // the answer arrives now
        XCTAssertNil(control.profileSlot)
        XCTAssertNil(control.batteryPercent)
    }

    func testAnAnswerThatArrivesAfterSleepDoesNotSetTheBattery() async {
        // The request is in flight when the controller goes quiet; its answer still resolves the request but sets nothing.
        fake.behaviour[0x0F] = .late(after: 0.2, value: 500)
        control.statusChanged(active: true)
        await clock.advance(0.1)                    // 0x0D, 0x0E answered; the battery request is out
        XCTAssertEqual(fake.properties.last, 0x0F)
        control.statusChanged(active: false)
        await clock.advance(0.5)
        XCTAssertNil(control.batteryPercent)
        XCTAssertNil(control.profileSlot)
    }

    // MARK: battery plausibility

    func testBatteryOutsideZeroToAThousandPerMilleIsNoReading() async {
        fake.values[0x0F] = 1001
        await activate()
        XCTAssertNil(control.batteryPercent, "no earlier value to keep")
        fake.values[0x0F] = 1000
        control.refreshPeriodic(); await clock.advance(0.1)
        XCTAssertEqual(control.batteryPercent, 100.0)
        fake.values[0x0F] = 0
        control.refreshPeriodic(); await clock.advance(0.1)
        XCTAssertEqual(control.batteryPercent, 0.0)
        fake.values[0x0F] = 420
        control.refreshPeriodic(); await clock.advance(0.1)
        fake.values[0x0F] = 65_000
        control.refreshPeriodic(); await clock.advance(0.1)
        XCTAssertEqual(control.batteryPercent, 42.0, "the last value stays")
    }

    // MARK: stray replies

    func testALateReplyAfterATimeoutIsDroppedAndTheNextRequestWaits() async {
        // GET 0x0D gets no answer in time; its answer (1) arrives 0.1 s after the timeout.
        fake.behaviour[0x0D] = .late(after: 0.7, value: 1)
        control.statusChanged(active: true)
        await clock.advance(0.59)
        XCTAssertEqual(fake.properties, [0x0D])
        await clock.advance(0.2)                    // t = 0.79: timed out at 0.6, the late answer came at 0.7
        XCTAssertEqual(fake.properties, [0x0D], "the next request waits 0.3 s after the timeout")
        await clock.advance(0.2)                    // t = 0.99
        XCTAssertEqual(fake.properties, [0x0D, 0x0E, 0x0F, 0x6E])
        XCTAssertEqual(fake.sent[1].at, 0.9, accuracy: 1e-6)
        XCTAssertEqual(control.batteryPercent, 42.0, "not the late answer's value")
        XCTAssertEqual(control.profileSlot, 0)
        XCTAssertNil(control.sleepSetting, "the first read failed, so the sleep setting is not guessed")
        XCTAssertEqual(control.lastError, "Could not read the controller's sleep setting")
    }

    func testTheLateReplyIsConsumedNotPassedOn() async {
        fake.behaviour[0x0D] = .silent
        control.statusChanged(active: true)
        await clock.advance(0.7)                    // timed out, draining
        XCTAssertTrue(fake.deliver(FakeBragiController.reply(1)), "a stray reply is taken so nothing else logs it")
        await clock.advance(1)
        XCTAssertFalse(fake.deliver(FakeBragiController.reply(1)), "nothing in flight, drain over: not ours")
    }

    func testStrayRepliesFromTwoTimedOutRequestsAreNeverCredited() async {
        // Two requests in a row time out; each answer comes late, inside the pause that follows its own timeout.
        fake.behaviour[0x0D] = .late(after: 0.8, value: 1)             // sent 0, timed out 0.6, answer 0.8
        fake.behaviour[0x0E] = .late(after: 0.7, value: 1_800_000)     // sent 0.9, timed out 1.5, answer 1.6
        fake.values[0x0F] = 777; fake.values[0x6E] = 2
        control.statusChanged(active: true)
        await clock.advance(3)
        XCTAssertEqual(fake.properties, [0x0D, 0x0E, 0x0F, 0x6E])
        XCTAssertEqual(fake.sent.map(\.at)[0...2].map { ($0 * 10).rounded() / 10 }, [0, 0.9, 1.8])
        XCTAssertEqual(control.batteryPercent, 77.7)
        XCTAssertEqual(control.profileSlot, 2)
        XCTAssertNil(control.sleepSetting)
        XCTAssertEqual(fake.overlaps, 0)
    }

    func testALateProfileReplyIsNotTakenForTheNextRead() async {
        await activate()
        fake.behaviour[0x6E] = .late(after: 0.7, value: 2)    // the first press read is answered late, with the old/new value
        control.refreshProfileSoon()
        await clock.advance(0.25 + 0.65)           // timed out at 0.85, late answer at 0.95
        fake.behaviour[0x6E] = .answer
        fake.values[0x6E] = 1
        await clock.advance(0.2)                    // the answer came inside the pause: dropped
        XCTAssertEqual(control.profileSlot, 0, "nothing credited yet")
        await clock.advance(1.5)                    // the follow-up read reaches the controller after the pause
        XCTAssertEqual(control.profileSlot, 1)
        XCTAssertEqual(fake.overlaps, 0)
    }

    func testAnAnswerThatComesTwiceIsTakenOnce() async {
        for p: UInt8 in [0x0D, 0x0E, 0x0F, 0x6E] { fake.behaviour[p] = .twice }
        fake.values[0x6E] = 2
        await activate()
        XCTAssertEqual(fake.properties, [0x0D, 0x0E, 0x0F, 0x6E], "the repeat does not stand in for another request")
        XCTAssertEqual(control.sleepSetting, .minutes(30))
        XCTAssertEqual(control.batteryPercent, 42.0)
        XCTAssertEqual(control.profileSlot, 2)
    }

    func testAnAnswerAfterTheRequestWasDoneIsNotAReply() async {
        await activate()
        XCTAssertFalse(fake.deliver(FakeBragiController.reply(2)), "no request in flight, no drain: not handled")
        XCTAssertEqual(control.profileSlot, 0)
        XCTAssertEqual(control.batteryPercent, 42.0)
    }

    func testAFailedSendStartsNoPause() async {
        fake.behaviour[0x0D] = .failSend
        control.statusChanged(active: true)
        await clock.advance(0.01)
        XCTAssertEqual(fake.properties, [0x0E, 0x0F, 0x6E], "a request that never left is not waited for")
    }
}

// MARK: - The release hook

@MainActor
final class ProfileReleaseHookTests: XCTestCase {
    private var dir: URL!
    private var store: MappingStore!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-lights-hook-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        store = MappingStore(url: dir.appendingPathComponent("envision-pro-mapping.json"))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func frame(buttons: [Int] = [], x: Int16 = 0) -> GamepadFrame {
        var f = GamepadFrame()
        f.x = x
        for n in buttons { f.buttons |= 1 << UInt32(n - 1) }
        return f
    }

    private func feed(_ device: EnvisionProDevice, _ f: GamepadFrame) {
        device.handle(reportID: 6, bytes: f.rawBytes, usagePage: EnvisionProDevice.gamepadUsagePage)
    }

    func testPureReleaseHelperUsesTheLearnedBinding() {
        let m = ControlMapping.default                     // profile = button 17
        XCTAssertTrue(m.wasReleased("profile", from: frame(buttons: [17]), to: frame()))
        XCTAssertFalse(m.wasReleased("profile", from: frame(), to: frame(buttons: [17])), "a press is not a release")
        XCTAssertFalse(m.wasReleased("profile", from: frame(buttons: [17]), to: frame(buttons: [17], x: 900)), "still held")
        XCTAssertFalse(m.wasReleased("profile", from: frame(buttons: [3]), to: frame()), "another button")
        var learned = m
        learned.buttons["profile"] = .button(9)
        XCTAssertTrue(learned.wasReleased("profile", from: frame(buttons: [9]), to: frame()))
        XCTAssertFalse(learned.wasReleased("profile", from: frame(buttons: [17]), to: frame()), "button 17 is no longer the Profile button")
    }

    func testTheHookFiresOncePerPressAndRelease() {
        let device = EnvisionProDevice(layout: nil, store: store)
        var releases = 0
        device.onProfileButtonReleased = { releases += 1 }
        feed(device, frame())
        feed(device, frame(buttons: [17]))
        XCTAssertEqual(releases, 0, "the press alone does nothing")
        feed(device, frame(buttons: [17], x: 500))          // held, a stick moves
        feed(device, frame(buttons: [17], x: 500))          // the same report again
        XCTAssertEqual(releases, 0)
        feed(device, frame(x: 500))
        XCTAssertEqual(releases, 1)
        feed(device, frame(x: 500))
        feed(device, frame())
        XCTAssertEqual(releases, 1, "nothing more without another press")
        feed(device, frame(buttons: [17]))
        feed(device, frame())
        XCTAssertEqual(releases, 2)
        feed(device, frame(buttons: [3]))
        feed(device, frame())
        XCTAssertEqual(releases, 2, "another button")
    }

    func testTheHookFollowsTheLearnedBinding() {
        let device = EnvisionProDevice(layout: nil, store: store)
        device.mapping.buttons["profile"] = .button(9)
        var releases = 0
        device.onProfileButtonReleased = { releases += 1 }
        feed(device, frame(buttons: [17])); feed(device, frame())
        XCTAssertEqual(releases, 0)
        feed(device, frame(buttons: [9])); feed(device, frame())
        XCTAssertEqual(releases, 1)
    }

    func testNoHookWithoutAProfileButtonInTheDescription() {
        let device = EnvisionProDevice(layout: nil, store: store, lights: .empty)
        var releases = 0
        device.onProfileButtonReleased = { releases += 1 }
        feed(device, frame(buttons: [17])); feed(device, frame())
        XCTAssertEqual(releases, 0)
    }

    func testTheDescriptionsButtonIsWhatIsWatched() {
        let d = LightsDescription(profile: .init(readTarget: 9, readProperty: 110, button: "g4", slots: []))
        let device = EnvisionProDevice(layout: nil, store: store, lights: d)
        var releases = 0
        device.onProfileButtonReleased = { releases += 1 }
        feed(device, frame(buttons: [17])); feed(device, frame())
        XCTAssertEqual(releases, 0, "the Profile button is not this description's button")
        feed(device, frame(buttons: [15])); feed(device, frame())
        XCTAssertEqual(releases, 1)
    }
}

// MARK: - The Mac's output mute

@MainActor
final class HostAudioStateTests: XCTestCase {
    private func eventually(_ cond: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let end = Date().addingTimeInterval(2)
        while !cond(), Date() < end { try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(cond(), "did not settle", file: file, line: line)
    }

    private func settle() async { try? await Task.sleep(nanoseconds: 40_000_000) }

    func testInitialStateComesFromTheObserver() {
        let fake = FakeVolumeObserver()
        fake.state = .device(muted: true)
        XCTAssertEqual(HostAudioState(observer: fake).outputMuted, true)
        fake.state = .device(muted: false)
        XCTAssertEqual(HostAudioState(observer: fake).outputMuted, false)
        XCTAssertEqual(fake.starts, 0, "listening starts with start()")
    }

    func testMuteOnAndOffFollowTheEvents() async {
        let fake = FakeVolumeObserver()
        let host = HostAudioState(observer: fake)
        host.start()
        XCTAssertEqual(fake.starts, 1)
        XCTAssertEqual(host.outputMuted, false)
        fake.emit(VolumeEvent(tNs: 1, kind: .mute, state: .device(muted: true)))
        await eventually { host.outputMuted == true }
        fake.emit(VolumeEvent(tNs: 2, kind: .mute, state: .device(muted: false)))
        await eventually { host.outputMuted == false }
    }

    func testEventsFromAnotherThreadHopToTheMainActorInOrder() async {
        let fake = FakeVolumeObserver()
        let host = HostAudioState(observer: fake)
        host.start()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                for i in 0..<50 {
                    fake.emit(VolumeEvent(tNs: UInt64(i), kind: .mute, state: .device(muted: i % 2 == 0)))
                }
                done.resume()
            }
        }
        await eventually { host.outputMuted == false }          // the 50th event (i = 49) is "not muted"
        await settle()
        XCTAssertEqual(host.outputMuted, false, "the last event wins")
    }

    func testADeviceWithoutAMuteSwitchIsNil() async {
        let fake = FakeVolumeObserver()
        fake.state = VolumeState(deviceID: 7, hasVolume: true, hasMute: false, scalar: 0.5, muted: nil)
        let host = HostAudioState(observer: fake)
        XCTAssertNil(host.outputMuted)
        host.start()
        XCTAssertNil(host.outputMuted)
        fake.emit(VolumeEvent(tNs: 1, kind: .device, state: .device(8, muted: true)))
        await eventually { host.outputMuted == true }
        fake.emit(VolumeEvent(tNs: 2, kind: .device, state: VolumeState(deviceID: 9, hasVolume: false, hasMute: false)))
        await eventually { host.outputMuted == nil }
        fake.emit(VolumeEvent(tNs: 3, kind: .device, state: VolumeState()))         // no default output at all
        await settle()
        XCTAssertNil(host.outputMuted)
    }

    func testDefaultDeviceChangeTakesTheNewDevicesMute() async {
        let fake = FakeVolumeObserver()
        fake.state = .device(1, muted: false)
        let host = HostAudioState(observer: fake)
        host.start()
        fake.emit(VolumeEvent(tNs: 1, kind: .device, state: .device(2, muted: true)))
        await eventually { host.outputMuted == true }
        fake.emit(VolumeEvent(tNs: 2, kind: .device, state: .device(1, muted: false)))
        await eventually { host.outputMuted == false }
    }

    func testStartTwiceListensOnceAndStopIgnoresLaterEvents() async {
        let fake = FakeVolumeObserver()
        let host = HostAudioState(observer: fake)
        host.start(); host.start()
        XCTAssertEqual(fake.starts, 1)
        host.stop()
        XCTAssertEqual(fake.stops, 1)
        fake.emit(VolumeEvent(tNs: 1, kind: .mute, state: .device(muted: true)))
        await settle()
        XCTAssertEqual(host.outputMuted, false)
    }

    func testEachInstanceUsesItsOwnObserver() async {
        let a = FakeVolumeObserver(), b = FakeVolumeObserver()
        let one = HostAudioState(observer: a), two = HostAudioState(observer: b)
        one.start(); two.start()
        XCTAssertEqual(a.starts, 1); XCTAssertEqual(b.starts, 1)
        a.emit(VolumeEvent(tNs: 1, kind: .mute, state: .device(muted: true)))
        await eventually { one.outputMuted == true }
        XCTAssertEqual(two.outputMuted, false)
    }
}
