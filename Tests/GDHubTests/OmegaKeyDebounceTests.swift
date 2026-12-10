import XCTest
@testable import GDHub

/// O7l of docs/plans/omega-plan.md: the Omega receiver's key list sends presses of 2 ms and release/press pairs 2 ms apart that never happened on the
/// button (the owner's recording of 2026-12-10). What reaches the pad's key state is the debounced one: an element is down once its raw press held 10 ms,
/// up once its raw release held 30 ms. The mirror, Learn and the key silence's "held" flag keep the raw reports. A fake clock and scheduler drive it.
final class OmegaKeyDebounceTests: XCTestCase {
    private let envision = "envision-pro", omega = "omega"
    private let f13 = 0x68, f14 = 0x69

    private final class Recorder: PadArbiterEffects {
        func releaseHeldOutputs() {}
        func padNeutral() {}
        func resetEchoState() {}
        func setMapping(forDevice id: String) {}
        func controllerStatus(_ status: ControllerStatus) {}
        func invalidateMapping() {}
        func driverChanged(from: String?, to: String?) {}
    }

    private final class Poster: OutputPosting {
        let pointerInput = PointerInput()
        var events: [String] = []
        func press(source: String, output: PostedOutput, down: Bool) { events.append("\(down ? "down" : "up") \(source) \(output.controlOutput.string)") }
        func pointerWake() {}
        func releaseAll(_ reason: ReleaseReason, wait: Bool) {}
        func setNeeded(_ needed: Bool) {}
        func take() -> [String] { defer { events = [] }; return events }
    }

    private let desc: DeviceDescription = {
        var d = DeviceRegistry.all.first { $0.id == "omega" }!
        d.engineRead?.keyList.touch = nil
        return d
    }()
    private var groups: [[String]] { desc.learnableGroups }

    private var env = ManualScheduler()
    private var arbiter: PadArbiter!
    private var pad: OmegaPad!
    private var mirror: InputMirror!
    private var t0: UInt64 = 0
    /// Every frame the pad delivered: when (ms from `t0`) and its buttons.
    private var log: [(ms: Int, buttons: UInt32)] = []
    private var held: [Bool] = []
    private var got: [EngineInputEntry] = []

    override func setUp() {
        env = ManualScheduler(); log = []; held = []; got = []
        arbiter = PadArbiter(devices: [.init(id: envision, displayName: "SCUF Envision Pro", hasDriverPath: true),
                                       .init(id: omega, displayName: "SCUF Omega", hasDriverPath: false)], scheduler: env, effects: Recorder())
        let e = env
        pad = OmegaPad(id: omega, displayName: "SCUF Omega", queue: nil, arbiter: arbiter, clock: { e.now }, keyScheduler: e)
        pad.deliver = { [unowned self] f, _ in log.append((ms(), f.buttons)) }
        pad.onGKeysHeldChange = { [unowned self] h in held.append(h) }
        mirror = InputMirror(device: omega, map: OmegaPadParts.mirrorMap(desc, .none), clock: { e.now })
        pad.attach(mirror)
        pad.setGKeyUsages(Set(GKeySources.derive(from: desc).filter { $0.page == 7 }.map(\.usage)))
        pad.xinputOpenChanged(true)
        pad.keyboardOpenChanged(true)
        env.advance(by: 2)
        pad.xinput(frame: GamepadFrame(), atNs: env.now)
        t0 = env.now
        log = []
    }

    private func ms() -> Int { Int((env.now - t0) / 1_000_000) }
    /// Moves the clock to `ms` after `t0` (timers due on the way fire in order).
    private func at(_ ms: Int) { env.advance(to: t0 + UInt64(ms) * 1_000_000) }
    private func learn(_ pairs: [(group: Int, usage: Int)]) -> LearnedKeyPlan {
        var keys = LearnedKeys()
        for p in pairs { keys = keys.assigning(p.usage, to: groups[p.group], in: groups) }
        let plan = LearnedKeyPlan(groups: groups, keys: keys)
        pad.setLearned(buttonsByUsage: plan.buttonsByUsage)
        mirror.setMap(OmegaPadParts.mirrorMap(desc, plan))
        return plan
    }
    private func subscribe() { mirror.add(token: "t") { [unowned self] in got += $0 } }
    /// What the frames said, as "ms:up/down" for the one learned button (frame button `b`, 1-based).
    private func edges(button b: Int) -> [String] {
        var was = false, out: [String] = []
        for f in log {
            let now = f.buttons & (1 << UInt32(b - 1)) != 0
            if now != was { out.append("\(f.ms):\(now ? "down" : "up")"); was = now }
        }
        return out
    }
    private var g1Edges: [String] { edges(button: 12) }
    private func key(_ bits: UInt8 = 0, usages: [Int] = []) { pad.keys(reportID: 1, bits: bits, usages: usages) }
    private var learnedButton: Int { LearnedKeyPlan.firstButton + 1 }      // group 1 of `learn([(1, f13)])`

    // MARK: The owner's three patterns

    func testATwoMillisecondPressIsNeverSeen() {
        _ = learn([(1, f13)])
        at(0); key(usages: [f13])
        at(2); key()
        at(500)
        XCTAssertTrue(log.isEmpty, "a press shorter than 10 ms is ignored entirely")
        XCTAssertEqual(pad.heldLearned, 0)
        XCTAssertEqual(env.activeTimers, 1, "only the notice window's timer is left, no key timer")
    }

    func testAReleaseAndPressTwoMillisecondsApartWhileHeldIsOneContinuousHold() {
        _ = learn([(1, f13)])
        at(0); key(usages: [f13])
        at(1574); key()                  // the owner's 11.788
        at(1576); key(usages: [f13])     // and 2 ms later it is down again
        at(2000)
        XCTAssertEqual(edges(button: learnedButton), ["10:down"], "down after 10 ms and never up in between")
        XCTAssertEqual(pad.heldLearned, 2)
        at(3000); key()
        at(3029); XCTAssertEqual(pad.heldLearned, 2, "29 ms after the release it is still down")
        at(3030)
        XCTAssertEqual(edges(button: learnedButton), ["10:down", "3030:up"])
        XCTAssertEqual(pad.heldLearned, 0)
    }

    func testANormalPressIsDownAfterTenMillisecondsAndUpThirtyAfterTheRelease() {
        _ = learn([(1, f13)])
        at(100); key(usages: [f13])
        at(109); XCTAssertTrue(log.isEmpty)
        at(110); XCTAssertEqual(edges(button: learnedButton), ["110:down"])
        at(1100); key()
        at(1129); XCTAssertEqual(edges(button: learnedButton), ["110:down"])
        at(1130); XCTAssertEqual(edges(button: learnedButton), ["110:down", "1130:up"])
        at(5000)
        XCTAssertEqual(log.count, 2)
        XCTAssertEqual(env.activeTimers, 0, "no timer while nothing is pending and nothing was ignored")
    }

    func testTheOwnersThirdPatternAgainAfterAHold() {
        _ = learn([(1, f13)])
        at(0); key(usages: [f13])
        at(2); key()
        at(1000); key(usages: [f13])
        at(1002); key()
        at(2000)
        XCTAssertTrue(log.isEmpty)
    }

    func testARealSixtyMillisecondTapIsOnePress() {
        _ = learn([(1, f13)])
        at(0); key(usages: [f13])
        at(60); key()
        at(500)
        XCTAssertEqual(edges(button: learnedButton), ["10:down", "90:up"])
        XCTAssertEqual(log.count, 2)
    }

    // MARK: Elements are independent

    func testTwoKeysAreIndependent() {
        _ = learn([(1, f13), (2, f14)])
        at(0); key(usages: [f13])
        at(4); key(usages: [f13, f14])        // the second goes down at 4
        at(6); key(usages: [f13])             // and is a 2 ms phantom
        at(8); key(usages: [f13, f14])        // and again, this time it holds
        at(100)
        XCTAssertEqual(edges(button: LearnedKeyPlan.firstButton + 1), ["10:down"])
        XCTAssertEqual(edges(button: LearnedKeyPlan.firstButton + 2), ["18:down"], "from its last raw press at 8 ms")
        at(200); key(usages: [f14])           // the first lets go; the second stays
        at(300)
        XCTAssertEqual(edges(button: LearnedKeyPlan.firstButton + 1), ["10:down", "230:up"])
        XCTAssertEqual(edges(button: LearnedKeyPlan.firstButton + 2), ["18:down"])
    }

    func testAGKeyBitIsAnElement() {
        at(0); key(0b00001)
        at(2); key(0)
        at(100)
        XCTAssertTrue(g1Edges.isEmpty)
        at(200); key(0b00001)
        at(205); key(0b00001 | 0b00100)       // G3 comes in at 205
        at(300)
        XCTAssertEqual(g1Edges, ["210:down"])
        XCTAssertEqual(pad.heldGKeys, 0b00101)
        at(400); key(0b00100)
        at(430)
        XCTAssertEqual(g1Edges, ["210:down", "430:up"])
        XCTAssertEqual(pad.heldGKeys, 0b00100)
    }

    func testTheKeyListAndTheConsumerReportAreSeparateElements() {
        at(0); key(0b00001)
        pad.keys(reportID: 3, bits: 0b00001)         // the same bit in another report is another element
        at(10)
        XCTAssertEqual(pad.heldGKeys, 0b00001)
        key(0)
        at(40)
        XCTAssertEqual(pad.heldGKeys, 0b00001, "the other report still holds it")
        pad.keys(reportID: 3, bits: 0)
        at(70)
        XCTAssertEqual(pad.heldGKeys, 0)
    }

    // MARK: A Button Shifter through a dropout

    func testAButtonShifterHeldThroughATwoMillisecondDropoutKeepsItsLayer() throws {
        let plan = learn([(1, f13)])
        let poster = Poster()
        let router = OutputRouter(poster: poster)
        var m = ControlMapping.default
        m.ownButtons = plan.ownButtons
        m.outputs["paddle_inner_left"] = .shifter(1)
        m.layers = [1: ["y": .key(KeyChord.key(20)!)]]
        router.setMapping(m)
        router.step(GamepadFrame())
        _ = poster.take()
        pad.deliver = { [unowned self] f, _ in log.append((ms(), f.buttons)); router.step(f) }
        func send(y: Bool) { var f = GamepadFrame(); f.buttons = y ? 8 : 0; pad.xinput(frame: f, atNs: env.now) }

        at(0); key(usages: [f13])
        at(10); XCTAssertEqual(router.activeLayer, 1)
        at(2400); key()                          // the receiver's phantom release ...
        at(2401); send(y: true)                  // Y is pressed in the gap
        at(2402); key(usages: [f13])             // ... and the press, 2 ms after the release
        XCTAssertEqual(router.activeLayer, 1, "the shifter never dropped")
        XCTAssertEqual(poster.take(), ["down y key:7:20"], "Y goes to the layer, not to Base")
        at(2500); send(y: false)
        XCTAssertEqual(poster.take(), ["up y key:7:20"])
    }

    // MARK: Raw stays raw

    func testTheMirrorAndTheHeldFlagSeeTheRawSequence() {
        _ = learn([(1, f13)])
        subscribe()
        got = []; held = []
        at(0); key(0, usages: [f13, 0xE1])       // a learned key and a modifier nobody owns
        XCTAssertEqual(got.filter { $0.usage == nil }.map(\.down), [true], "the control at once, not after 10 ms")
        XCTAssertEqual(got.filter { $0.usage != nil }.map(\.usage), [0xE1])
        XCTAssertEqual(held, [true])
        XCTAssertTrue(log.isEmpty, "the pad has not been told yet")
        at(2); key()
        XCTAssertEqual(got.filter { $0.usage == nil }.map(\.down), [true, false], "the 2 ms press is in the mirror")
        XCTAssertEqual(got.filter { $0.usage != nil }.map(\.down), [true, false])
        XCTAssertEqual(held, [true, false], "the key silence sees the release at once")
        at(10); key(usages: [f13])
        at(12); key()
        at(14); key(usages: [f13])
        XCTAssertEqual(held, [true, false, true, false, true], "every raw edge")
        XCTAssertEqual(got.filter { $0.usage == nil }.map(\.down), [true, false, true, false, true])
        XCTAssertTrue(log.isEmpty)
    }

    func testLearnSeesTheFirstRawPressAtOnce() {
        subscribe()
        got = []
        at(0); key(0, usages: [0x70])              // Learn is waiting for a key nobody owns
        XCTAssertEqual(got.map(\.usage), [0x70])
        XCTAssertEqual(got.map(\.down), [true])
        XCTAssertTrue(log.isEmpty, "and the pad has seen nothing")
    }

    // MARK: Clearing

    func testClearingKeysDropsPendingStateAndFiresNothingLater() {
        _ = learn([(1, f13)])
        at(0); key(usages: [f13])
        pad.keyboardOpenChanged(false)
        pad.keyboardOpenChanged(true)
        at(500)
        XCTAssertTrue(log.isEmpty, "a press pending when the keyboard interface went away is gone")
        XCTAssertEqual(env.activeTimers, 0)
        // And a held key's pending release does not come back as a press or a release later.
        key(usages: [f13]); at(520)
        XCTAssertEqual(edges(button: learnedButton), ["510:down"])
        key()
        pad.keyboardOpenChanged(false)
        let count = log.count
        at(1000)
        XCTAssertEqual(log.count, count, "nothing fires after the clear")
        XCTAssertEqual(pad.heldLearned, 0)
    }

    func testPresenceLeavingClearsPendingState() {
        _ = learn([(1, f13)])
        at(0); key(usages: [f13])
        at(5)
        pad.xinputOpenChanged(false)          // the interface goes: presence leaves active
        at(500)
        XCTAssertTrue(log.isEmpty)
        XCTAssertEqual(pad.heldLearned, 0)
        XCTAssertEqual(env.activeTimers, 0)
    }

    func testAWakeClearsPendingState() {
        _ = learn([(1, f13)])
        at(0); key(usages: [f13])
        at(40)
        XCTAssertEqual(pad.heldLearned, 2)
        key(); at(50)                          // release pending
        pad.didWake()
        at(500)
        XCTAssertEqual(pad.heldLearned, 0)
        XCTAssertEqual(env.activeTimers, 0)
    }

    func testALostDriverClearsPendingState() {
        _ = learn([(1, f13)])
        at(0); key(usages: [f13])
        at(20)
        XCTAssertEqual(pad.heldLearned, 2)
        key()                                  // the release is pending
        at(25)
        pad.driverChanged(from: omega, to: envision)
        let count = log.count
        at(500)
        XCTAssertEqual(log.count, count, "the pending release does not fire after the driver changed")
        XCTAssertEqual(pad.heldLearned, 0)
    }

    // MARK: The notice

    func testTheNoticeIsOneLineOnceAMinute() {
        _ = learn([(1, f13)])
        var notices: [String] = []
        // The pad logs through os.Logger; the debounce's own hook is what is checked here.
        let d = OmegaKeyDebounce(scheduler: env, clock: { [env] in env.now })
        d.notice = { notices.append($0) }
        var effective: [(Int, UInt8, [Int])] = []
        d.onEffective = { effective.append(($0, $1, $2)) }
        let start = env.now
        func go(_ s: Double) { env.advance(to: start + UInt64(s * 1_000_000_000)) }
        d.report(id: 1, bits: 0, usages: [5]); go(0.002); d.report(id: 1, bits: 0, usages: [])      // a phantom press
        go(0.5); d.report(id: 1, bits: 0, usages: [5]); go(0.52)                                       // a real press, down
        d.report(id: 1, bits: 0, usages: []); go(0.522); d.report(id: 1, bits: 0, usages: [5])        // a phantom release
        go(30)
        d.report(id: 1, bits: 1, usages: [5]); go(30.001); d.report(id: 1, bits: 0, usages: [5])      // another phantom press (a G-key bit)
        go(59.9)
        XCTAssertTrue(notices.isEmpty, "nothing per report, nothing before the minute is over")
        go(60.1)
        XCTAssertEqual(notices, ["keys: ignored 2 phantom presses and 1 phantom releases in the last minute (under 10 ms down / 30 ms up)"])
        go(130)
        XCTAssertEqual(notices.count, 1, "nothing ignored, nothing said")
        XCTAssertEqual(effective.count, 1, "the real press was the only change the pad was told of")
        d.report(id: 1, bits: 0, usages: [5, 6]); go(130.001); d.report(id: 1, bits: 0, usages: [5])
        go(200)
        XCTAssertEqual(notices.last, "keys: ignored 1 phantom presses and 0 phantom releases in the last minute (under 10 ms down / 30 ms up)")
        XCTAssertEqual(OmegaKeyDebounce.noticeText(presses: 3, releases: 4),
                       "keys: ignored 3 phantom presses and 4 phantom releases in the last minute (under 10 ms down / 30 ms up)")
    }

    func testNoTimerWhileNothingIsPending() {
        let d = OmegaKeyDebounce(scheduler: env, clock: { [env] in env.now })
        XCTAssertEqual(env.activeTimers, 0)
        d.report(id: 1, bits: 0, usages: [5])
        XCTAssertEqual(env.activeTimers, 1)
        env.advance(by: 20)
        XCTAssertEqual(env.activeTimers, 0)
        d.report(id: 1, bits: 0, usages: [5])               // the same report again: no change, no timer
        XCTAssertEqual(env.activeTimers, 0)
        d.report(id: 1, bits: 0, usages: [])
        XCTAssertEqual(env.activeTimers, 1)
        d.reset()
        XCTAssertEqual(env.activeTimers, 0)
    }
}
