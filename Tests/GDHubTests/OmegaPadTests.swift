import XCTest
@testable import GDHub

/// The Omega's merged state (docs/plans/omega-plan.md V3.3, V3.8): the last Xbox-protocol packet and the G-key bits in one frame, the rule for
/// when a key change makes a frame, what clears the G-keys, who may put a frame into the pad, and that a held control never makes the Omega "off" (O7g: only the interface going away does).
final class OmegaPadTests: XCTestCase {
    private let envision = "envision-pro", omega = "omega"

    private final class Recorder: PadArbiterEffects {
        var calls: [String] = []
        func releaseHeldOutputs() { calls.append("release") }
        func padNeutral() { calls.append("neutral") }
        func resetEchoState() { calls.append("echo") }
        func setMapping(forDevice id: String) { calls.append("mapping:\(id)") }
        func controllerStatus(_ status: ControllerStatus) { calls.append("status:\(status.rawValue)") }
        func invalidateMapping() { calls.append("invalidate") }
        func driverChanged(from: String?, to: String?) { calls.append("driver:\(from ?? "")>\(to ?? "")") }
        func take() -> [String] { defer { calls = [] }; return calls }
    }
    private final class Clock: @unchecked Sendable { var ns: UInt64 = 10_000_000_000 }

    private var env = ManualScheduler()
    private var fx = Recorder()
    private var clock = Clock()
    private var arbiter: PadArbiter!
    private var pad: OmegaPad!
    private var delivered: [GamepadFrame] = []

    override func setUp() {
        env = ManualScheduler(); fx = Recorder(); clock = Clock(); delivered = []
        arbiter = PadArbiter(devices: [.init(id: envision, displayName: "SCUF Envision Pro", hasDriverPath: true),
                                       .init(id: omega, displayName: "SCUF Omega", hasDriverPath: false)], scheduler: env, effects: fx)
        let c = clock
        pad = OmegaPad(id: omega, displayName: "SCUF Omega", queue: nil, arbiter: arbiter, clock: { c.ns })
        pad.deliver = { [unowned self] f, _ in delivered.append(f) }
    }

    private func frame(a: Bool = false, x: Int16 = 0) -> GamepadFrame {
        var f = GamepadFrame(); if a { f.buttons = 1 }; f.x = x; return f
    }

    /// The reader opened and one packet arrived.
    private func up(_ f: GamepadFrame = GamepadFrame()) {
        pad.xinputOpenChanged(true)
        pad.keyboardOpenChanged(true)
        send(f)
    }

    private func send(_ f: GamepadFrame) {
        clock.ns += 2_000_000
        pad.xinput(frame: f, atNs: clock.ns)
    }

    // MARK: The merged frame

    func testAKeyChangeMakesANewFrameAtOnceWithTheLastPacketsSticksAndButtons() {
        up(frame(a: true, x: 12000))
        delivered = []
        pad.keys(reportID: 1, bits: 0b00001)
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered[0].buttons, 1 | (1 << 11), "A and G1 (button 12)")
        XCTAssertEqual(delivered[0].x, 12000)
        pad.keys(reportID: 1, bits: 0b10010)
        XCTAssertEqual(delivered[1].buttons, 1 | (1 << 12) | (1 << 15), "G2 and G5 on buttons 13 and 16")
        pad.keys(reportID: 1, bits: 0)
        XCTAssertEqual(delivered[2].buttons, 1)
        XCTAssertEqual(delivered.count, 3)
    }

    func testAPacketCarriesTheHeldGKeysAlong() {
        up()
        pad.keys(reportID: 1, bits: 0b00100)
        send(frame(a: true))
        XCTAssertEqual(delivered.last?.buttons, 1 | (1 << 13))
    }

    func testTheKeyListAndTheFactoryConsumerReportAddUp() {
        up()
        pad.keys(reportID: 1, bits: 0b00001)
        pad.keys(reportID: 3, bits: 0b01000)
        XCTAssertEqual(delivered.last?.buttons, (1 << 11) | (1 << 14))
        pad.keys(reportID: 1, bits: 0)
        XCTAssertEqual(delivered.last?.buttons, 1 << 14, "the other report still holds G4")
    }

    // MARK: When a key change is a frame

    func testKeysBeforeTheXboxReaderIsOpenAndLiveAreDroppedAndCounted() {
        pad.keyboardOpenChanged(true)
        pad.keys(reportID: 1, bits: 1)
        XCTAssertEqual(pad.droppedKeyChanges, 1); XCTAssertEqual(pad.heldGKeys, 0); XCTAssertTrue(delivered.isEmpty)
        pad.xinputOpenChanged(true)                     // open, but no packet yet: not live
        pad.keys(reportID: 1, bits: 1)
        XCTAssertEqual(pad.droppedKeyChanges, 2); XCTAssertEqual(pad.heldGKeys, 0)
        send(frame())
        pad.keys(reportID: 1, bits: 1)
        XCTAssertEqual(pad.heldGKeys, 1); XCTAssertEqual(pad.droppedKeyChanges, 2)
    }

    func testALeaseWithSticksAndAHeldThenAKeyIsNoFrameAndAfterItNeutralSticksUntilTheFirstNewPacket() {
        up(frame(a: true, x: 20000))
        fx.calls = []; delivered = []
        // The lease: the reader destroys the interface, presence goes disconnected, the arbiter lets go.
        pad.xinputOpenChanged(false)
        XCTAssertEqual(fx.take(), ["driver:omega>", "release", "status:disconnected"])
        pad.keys(reportID: 1, bits: 1)
        XCTAssertTrue(delivered.isEmpty, "G1 pressed during the lease: no frame")
        XCTAssertEqual(pad.droppedKeyChanges, 1)
        // The lease ends: the reader reopens. G1 is pressed before any packet:
        pad.xinputOpenChanged(true)
        pad.keys(reportID: 1, bits: 1)
        XCTAssertTrue(delivered.isEmpty); XCTAssertEqual(pad.droppedKeyChanges, 2)
        XCTAssertEqual(pad.mergedFrame, GamepadFrame(), "neutral sticks and nothing held until the first new packet")
        send(frame(x: 0))
        XCTAssertEqual(delivered.last?.x, 0); XCTAssertEqual(delivered.last?.buttons, 0)
    }

    func testPresenceLeavingActiveClearsTheGKeysAndTheLastPacket() {
        up(frame(a: true))
        pad.keys(reportID: 1, bits: 0b10)
        fx.calls = []
        clock.ns += 300_000_000
        pad.presence.tick()
        XCTAssertEqual(pad.presence.status, .asleep)
        XCTAssertEqual(pad.heldGKeys, 0); XCTAssertEqual(pad.mergedFrame, GamepadFrame())
        XCTAssertEqual(fx.take(), ["driver:omega>", "release", "status:asleep"], "the pad goes neutral through the arbiter")
    }

    func testTheKeyboardInterfaceGoingAwayClearsTheGKeysAndLetsGoOfThePad() {
        up(frame(a: true))
        pad.keys(reportID: 1, bits: 0b10)
        delivered = []
        pad.keyboardOpenChanged(false)
        XCTAssertEqual(pad.heldGKeys, 0)
        XCTAssertEqual(delivered.last?.buttons, 1, "the frame without the G-key, the A still held")
        pad.keys(reportID: 1, bits: 0b10)
        XCTAssertEqual(pad.heldGKeys, 0, "a key report after it is only trusted once it is open again")
    }

    func testWakeClearsTheGKeysAndPresenceIsAsleep() {
        up(frame(a: true))
        pad.keys(reportID: 1, bits: 1)
        pad.didWake()
        XCTAssertEqual(pad.heldGKeys, 0); XCTAssertEqual(pad.presence.status, .asleep)
        pad.keys(reportID: 1, bits: 1)
        XCTAssertEqual(pad.heldGKeys, 0, "only a fresh key-list report after live packets sets them again")
        send(frame())
        pad.keys(reportID: 1, bits: 1)
        XCTAssertEqual(pad.heldGKeys, 1)
    }

    func testLosingThePadClearsTheGKeysSoNoneIsStaleWhenItDrivesAgain() {
        arbiter.presence(envision, .active)
        up()
        arbiter.activity(omega)
        pad.keys(reportID: 1, bits: 1)
        XCTAssertEqual(pad.heldGKeys, 1)
        arbiter.activity(envision)
        pad.driverChanged(from: omega, to: envision)
        XCTAssertEqual(pad.heldGKeys, 0)
        delivered = []
        pad.keys(reportID: 1, bits: 0)                  // the release arrives while the Envision drives
        XCTAssertTrue(delivered.isEmpty)
    }

    // MARK: Who may put a frame into the pad

    func testWhileTheEnvisionDrivesTheOmegaSendsNothingUntilItIsPressed() {
        arbiter.presence(envision, .active)
        up()
        XCTAssertEqual(arbiter.driver, envision)
        XCTAssertTrue(delivered.isEmpty, "a controller that does not drive sends no pad frame")
        send(frame())                                    // still at rest
        pad.keys(reportID: 1, bits: 0)
        XCTAssertTrue(delivered.isEmpty); XCTAssertEqual(arbiter.driver, envision)
        fx.calls = []
        send(frame(a: true))
        XCTAssertEqual(arbiter.driver, omega, "the controller last pressed drives")
        XCTAssertEqual(delivered.count, 1); XCTAssertEqual(delivered[0].buttons, 1, "the press that made it the driver is the first frame")
        XCTAssertEqual(fx.take(), ["driver:envision-pro>omega", "release", "neutral", "echo", "mapping:omega", "status:active", "invalidate"],
                       "everything let go and neutral before the first Omega frame")
    }

    func testAGKeyPressMakesTheOmegaTheDriverAndTheFrame() {
        arbiter.presence(envision, .active)
        up()
        pad.keys(reportID: 1, bits: 0b100)
        XCTAssertEqual(arbiter.driver, omega)
        XCTAssertEqual(delivered.last?.buttons, 1 << 13)
        XCTAssertEqual(pad.droppedKeyChanges, 0)
    }

    func testAStickMoveOver4000MakesItTheDriverAndASmallOneDoesNot() {
        arbiter.presence(envision, .active)
        up()
        send(frame(x: 3000)); send(frame(x: 4000))
        XCTAssertEqual(arbiter.driver, envision)
        send(frame(x: 4500))
        XCTAssertEqual(arbiter.driver, omega)
    }

    func testTheOmegaAloneDrivesWithoutAPress() {
        up()
        XCTAssertEqual(arbiter.driver, omega)
        XCTAssertEqual(delivered.count, 1)
    }

    // MARK: A held control is never "off" (O7g)

    private final class RouterPoster: OutputPosting {
        let pointerInput = PointerInput()
        var events: [String] = []
        func press(source: String, output: PostedOutput, down: Bool) { events.append("\(down ? "down" : "up") \(source) \(output.controlOutput.string)") }
        func pointerWake() {}
        func releaseAll(_ reason: ReleaseReason, wait: Bool) { events.append("release \(reason.rawValue)") }
        func setNeeded(_ needed: Bool) {}
        func take() -> [String] { defer { events = [] }; return events }
    }

    /// `seconds` of identical packets at 100 per second, the presence timer's tick every tenth.
    private func run(seconds: Double, f: GamepadFrame) {
        let n = Int(seconds * 100)
        for i in 0..<n {
            clock.ns += 10_000_000
            pad.xinput(frame: f, atNs: clock.ns)
            if i % 10 == 0 { pad.presence.tick() }
        }
    }

    func testAHeldAWithIdenticalPacketsStaysActiveForTenMinutesAndNothingIsLetGo() {
        up(frame(a: true))
        fx.calls = []
        run(seconds: 600, f: frame(a: true))
        XCTAssertEqual(fx.take(), [], "no neutral, no release, no status change")
        XCTAssertEqual(pad.presence.status, .active)
        XCTAssertEqual(arbiter.driver, omega)
    }

    func testAHeldGKeyWithIdenticalPacketsStaysHeldForTenMinutes() {
        up(frame())
        pad.keys(reportID: 1, bits: 1)
        fx.calls = []
        run(seconds: 600, f: frame())
        XCTAssertEqual(fx.take(), [])
        XCTAssertEqual(pad.presence.status, .active)
        XCTAssertEqual(pad.heldGKeys, 1)
    }

    func testALearnedKeyHeldAloneForTenMinutesKeepsTheSilenceArmedAndTheShifterLayerOn() throws {
        var armed: [Bool] = []
        let learnedUsage = 0x68
        pad.setLearned(buttonsByUsage: [learnedUsage: LearnedKeyPlan.firstButton])
        up(frame())
        pad.onArmedChange = { armed.append($0) }
        pad.keys(reportID: 1, bits: 1)                                   // G1 is Button Shifter 1 below
        pad.keys(reportID: 1, bits: 1, usages: [learnedUsage])           // and a learned key is held with it: a key-list report, no Xbox change
        XCTAssertNotEqual(pad.heldLearned, 0)
        let poster = RouterPoster()
        let router = OutputRouter(poster: poster)
        var m = ControlMapping.default
        m.outputs = ["g1": .shifter(1)]
        m.layers = [1: ["y": .key(KeyChord.key(20)!)]]
        router.setMapping(m)
        router.step(pad.mergedFrame)
        XCTAssertEqual(router.activeLayer, 1)
        _ = poster.take()
        fx.calls = []
        run(seconds: 600, f: frame())
        XCTAssertEqual(pad.presence.status, .active)
        XCTAssertTrue(pad.armed)
        XCTAssertFalse(armed.contains(false), "the key silence is never disarmed while the key is held")
        XCTAssertEqual(fx.take(), [])
        XCTAssertNotEqual(pad.heldLearned, 0, "the learned key is still in the pad's state")
        var y = pad.mergedFrame
        y.buttons |= 8                                                    // Y
        router.step(y)
        XCTAssertEqual(router.activeLayer, 1, "the shifter's layer is still on")
        XCTAssertEqual(poster.take(), ["down y key:7:20"], "Y is Q in Shift 1")
    }

    func testSilenceStillMakesItAsleepAndLetsGoAndTheInterfaceGoingMakesItDisconnected() {
        up(frame(a: true))
        fx.calls = []
        clock.ns += 300_000_000; pad.presence.tick()
        XCTAssertEqual(pad.presence.status, .asleep)
        XCTAssertEqual(fx.take(), ["driver:omega>", "release", "status:asleep"], "250 ms of silence lets go, as before")
        send(frame(a: true))
        XCTAssertEqual(pad.presence.status, .active)
        pad.xinputOpenChanged(false)
        XCTAssertEqual(pad.presence.status, .disconnected)
    }

    // MARK: Status and the shape of the file

    func testTheLayoutIsKnownOnlyWhenBothGuardsAreSatisfied() {
        XCTAssertTrue(pad.layoutKnown)
        pad.keyboardLayoutKnown(false); XCTAssertFalse(pad.layoutKnown)
        pad.keyboardLayoutKnown(true); pad.xinputLayoutKnown(false); XCTAssertFalse(pad.layoutKnown)
        pad.xinputLayoutKnown(true); XCTAssertTrue(pad.layoutKnown)
    }

    func testThePadsFilesNeverSendAndOnlyKeyMuteSetsAnything() throws {
        let root = ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Engine/Omega")
        for name in try FileManager.default.contentsOfDirectory(atPath: root.path) where name.hasSuffix(".swift") {
            let text = try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
            if name != "KeyMute.swift" { XCTAssertFalse(text.contains("UserKeyMapping"), "\(name): only KeyMute.swift (O3b) writes the key silence") }
            XCTAssertFalse(text.contains("IOHIDDeviceSetReport") || text.contains("IOHIDDeviceGetReport"), name)
            // O7m: the one seize in GDHub is the reader's exclusive open of the receiver's keyboard interface (the owner's word, 2026-12-10 09:09,
            // "Yes, engine first"); no other file of the Omega's path names it (`ListeningSafetyTests` pins it across the whole source tree).
            if name != "KeyListReader.swift" { XCTAssertFalse(text.contains("SeizeDevice"), name) }
        }
    }

    // MARK: What the key silence is told (V3.3: armed only while both readers are open and receiving; never mid-press)

    func testArmedOnlyWhileBothReadersAreOpenAndTheStreamIsLive() {
        var changes: [Bool] = []
        pad.onArmedChange = { changes.append($0) }
        pad.xinputOpenChanged(true)
        XCTAssertEqual(changes, [], "the Xbox reader alone: not armed")
        pad.keyboardOpenChanged(true)
        XCTAssertEqual(changes, [], "both open but no packet yet: nothing is receiving")
        send(frame())
        XCTAssertEqual(changes, [true])
        pad.keyboardOpenChanged(false)
        XCTAssertEqual(changes, [true, false], "the key list reader closed: cleared")
        pad.keyboardOpenChanged(true)
        XCTAssertEqual(changes, [true, false, true])
        pad.xinputOpenChanged(false)
        XCTAssertEqual(changes, [true, false, true, false], "the Xbox reader closed: cleared")
    }

    func testPresenceLeavingActiveDisarmsAndAWakeDoes() {
        var changes: [Bool] = []
        up()
        pad.onArmedChange = { changes.append($0) }
        XCTAssertTrue(pad.armed)
        pad.didWake()
        XCTAssertEqual(changes, [false], "a wake starts asleep until real packets arrive")
        send(frame())
        XCTAssertEqual(changes, [false, true])
    }

    func testTheHeldReportComesFromTheKeyListWhoeverDrivesTheGate() {
        var held: [Bool] = []
        pad.onGKeysHeldChange = { held.append($0) }
        pad.xinputOpenChanged(true); pad.keyboardOpenChanged(true)         // not live: the key change is dropped for the pad ...
        pad.keys(reportID: 1, bits: 0b00001)
        XCTAssertEqual(held, [true], "... but the key is physically down, so the silence must not write now")
        pad.keys(reportID: 3, bits: 0b01000)
        XCTAssertEqual(held, [true], "still down: no new edge")
        pad.keys(reportID: 1, bits: 0)
        XCTAssertEqual(held, [true], "the other report still holds G4")
        pad.keys(reportID: 3, bits: 0)
        XCTAssertEqual(held, [true, false])
        pad.keys(reportID: 1, bits: 0b10000)
        pad.keyboardOpenChanged(false)
        XCTAssertEqual(held, [true, false, true, false], "the keyboard interface gone: nothing is held")
    }
}
