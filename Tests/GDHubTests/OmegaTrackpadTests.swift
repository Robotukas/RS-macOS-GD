import XCTest
@testable import GDHub

/// O7d of docs/plans/omega-plan.md: the Omega's pad with the touchpad as a trackpad. What the touch does is the active profile's (`TouchPlan`): in
/// Trackpad mode the fingers move the Mac's pointer (through the trackpad's driver and the poster) and the game pad gets no finger and no click of
/// an unpicked half; a half with a pick does its pick; PlayStation touchpad mode is O7c's behaviour (OmegaTouchTests); Off gives the fingers to
/// nobody. Only the driving controller, only while both readers are open and the Xbox stream is live, never during a Developer pad trial.
final class OmegaTrackpadTests: XCTestCase {
    private let envision = "envision-pro", omega = "omega"
    private let desc: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!

    private final class Effects: PadArbiterEffects {
        func releaseHeldOutputs() {}
        func padNeutral() {}
        func resetEchoState() {}
        func setMapping(forDevice id: String) {}
        func controllerStatus(_ status: ControllerStatus) {}
        func invalidateMapping() {}
        func driverChanged(from: String?, to: String?) {}
    }
    private final class Clock: @unchecked Sendable { var ns: UInt64 = 10_000_000_000 }

    private var clock = Clock()
    private var arbiter: PadArbiter!
    private var pad: OmegaPad!
    private var posted = TrackpadOutputTests.RecordingTrackpad()
    private var delivered: [GamepadFrame] = []
    private var layout: TouchLayout { desc.touchLayout! }
    private let leftBit: UInt32 = 1 << 25, rightBit: UInt32 = 1 << 26

    override func setUp() {
        clock = Clock(); delivered = []; posted = TrackpadOutputTests.RecordingTrackpad()
        arbiter = PadArbiter(devices: [.init(id: envision, displayName: "SCUF Envision Pro", hasDriverPath: true),
                                       .init(id: omega, displayName: "SCUF Omega", hasDriverPath: false)], scheduler: ManualScheduler(), effects: Effects())
        let c = clock
        pad = OmegaPad(id: omega, displayName: "SCUF Omega", queue: nil, arbiter: arbiter, clock: { c.ns })
        pad.deliver = { [unowned self] f, _ in delivered.append(f) }
        pad.setTouch(layout: layout, buttons: desc.touchControls.compactMap { desc.touchButtons[$0] })
        pad.trackpad = TrackpadDriver(poster: posted, macNatural: { true })
        pad.xinputOpenChanged(true)
        pad.keyboardOpenChanged(true)
        clock.ns += 2_000_000
        pad.xinput(frame: GamepadFrame(), atNs: clock.ns, fingerprint: 1)
        delivered = []
    }

    /// One touch report, `ms` after the last.
    private func touch(_ f1: (x: Int, y: Int)? = nil, _ f2: (x: Int, y: Int)? = nil, click: Bool = false, ms: Double = 2) {
        clock.ns += UInt64(ms * 1_000_000)
        pad.touch(layout.sample(TouchReportTests.report(f1, f2, click: click))!)
    }

    /// The plan of a profile: Trackpad by default; `picks` are the halves (left, right) the profile gives a pick of their own.
    private func plan(_ settings: TouchSettings = .standard, picks: [Bool] = [false, false]) -> TouchPlan {
        TouchPlan(settings: settings, pickedHalves: picks)
    }

    // MARK: Trackpad mode

    func testInTrackpadModeAFingerSlidingMovesThePointerAndTheGamePadGetsNoFinger() {
        pad.setTouchPlan(plan())
        touch((500, 500))
        for i in 1...30 { touch((500 + i * 12, 500), ms: 4) }
        touch()
        XCTAssertGreaterThan(posted.moves.dx, 20)
        XCTAssertEqual(posted.moves.dy, 0)
        XCTAssertTrue(delivered.allSatisfy { $0.touch == PadTouch.none }, "no finger reaches the game pad")
        XCTAssertEqual(pad.mirrorFrame.touch, PadTouch.none, "and the mirror sees the pad as the receiver reports it: nothing is on it now")
    }

    func testThePressOfAnUnpickedHalfIsALeftClickAndThePadGetsNoTouchpadClick() {
        pad.setTouchPlan(plan())
        touch((300, 500))
        touch((300, 500), click: true)
        touch((300, 500))
        XCTAssertEqual(posted.calls, [.button(.left, true), .button(.left, false)])
        XCTAssertTrue(delivered.allSatisfy { $0.buttons == 0 }, "the half's frame bit is not set: the pad's touchpad click is the PlayStation mode's")
        XCTAssertEqual(pad.mirrorFrame.buttons & leftBit, 0, "released now")
    }

    func testTheMirrorStillSeesTheHalfPressedInTrackpadMode() {
        pad.setTouchPlan(plan())
        touch((300, 500), click: true)
        XCTAssertEqual(pad.mirrorFrame.buttons, leftBit, "the drawing lights the half")
        XCTAssertEqual(pad.mergedFrame.buttons, 0)
        XCTAssertEqual(pad.mirrorFrame.touch.first, PadTouchPoint(id: 2, x: 300, y: 500))
    }

    func testTwoFingersAndAPressAreARightClickOnEitherHalf() {
        pad.setTouchPlan(plan())
        touch((300, 500), (1500, 500))
        touch((300, 500), (1500, 500), click: true)
        touch((300, 500), (1500, 500))
        XCTAssertEqual(posted.calls, [.button(.right, true), .button(.right, false)])
    }

    func testATapAndATwoFingerTapClickAndTapToClickOffClicksNothing() {
        pad.setTouchPlan(plan())
        touch((500, 500)); touch(ms: 60)
        XCTAssertEqual(posted.calls, [.tap(.left)])
        touch((500, 500)); touch((500, 500), (900, 500), ms: 10); touch((500, 500), (900, 500), ms: 30); touch((500, 500), ms: 30); touch(ms: 5)
        XCTAssertEqual(posted.calls, [.tap(.left), .tap(.right)])
        posted.calls = []
        pad.setTouchPlan(plan(TouchSettings(tapToClick: false)))
        touch((500, 500)); touch(ms: 60)
        XCTAssertTrue(posted.calls.isEmpty)
    }

    func testTwoFingersSlidingScrollAndTheirSettingsAreTheProfilesOwn() {
        pad.setTouchPlan(plan(TouchSettings(naturalScrolling: false)))
        touch((800, 500), (1000, 500))
        for i in 1...30 { touch((800, 500 + i * 10), (1000, 500 + i * 10), ms: 10) }
        touch((800, 800)); touch()
        XCTAssertLessThan(posted.scrolled.dy, -100, "natural off: the page goes against the fingers")
        posted.calls = []
        pad.setTouchPlan(plan(TouchSettings(twoFingerScroll: false)))
        touch((800, 500), (1000, 500))
        for i in 1...30 { touch((800, 500 + i * 10), (1000, 500), ms: 10) }
        touch()
        XCTAssertEqual(posted.scrolled.dy, 0, "two-finger scroll off")
        XCTAssertGreaterThan(posted.moves.dy, 0, "the finger that moves moves the pointer")
    }

    // MARK: A half with a pick of its own

    func testAHalfWithAPickOfItsOwnIsHandedToTheRouterAsBeforeAndTheTrackpadDoesNotClickOrTap() {
        pad.setTouchPlan(plan(picks: [true, false]))
        touch((300, 500))
        touch((300, 500), click: true)
        XCTAssertEqual(delivered.last?.buttons, leftBit, "the half is a frame button: the mapping does its pick")
        touch((300, 500))
        XCTAssertEqual(delivered.last?.buttons, 0)
        touch(ms: 40)
        XCTAssertTrue(posted.calls.isEmpty, "no left click of ours, and the lift after a press is no tap")
        touch((1500, 500), click: true)                                      // the other half has no pick: the trackpad's click
        XCTAssertEqual(delivered.last?.buttons, 0)
        XCTAssertEqual(posted.calls, [.button(.left, true)])
        touch((1500, 500))
        XCTAssertEqual(posted.calls, [.button(.left, true), .button(.left, false)])
    }

    func testThePickOfAHalfDecidesAtTheDownEdgeAndTheReleaseLetsGoOfThatHalf() {
        pad.setTouchPlan(plan(picks: [false, true]))
        touch((300, 500), click: true)                         // left: the trackpad's
        touch((1700, 500), click: true)                        // slid across to the right half while pressed: still the left half's press
        touch((1700, 500))
        let clicks = posted.calls.filter { if case .move = $0 { return false } else { return true } }
        XCTAssertEqual(clicks, [.button(.left, true), .button(.left, false)], "a drag in between: the slide moved the pointer with the button down")
        XCTAssertTrue(delivered.allSatisfy { $0.buttons == 0 })
    }

    // MARK: The other modes

    func testPlayStationTouchpadModeIsTheO7cBehaviourAndPostsNoMouse() {
        pad.setTouchPlan(plan(TouchSettings(mode: .playstation)))
        touch((784, 540))
        XCTAssertEqual(delivered.last?.touch.first, PadTouchPoint(id: 2, x: 784, y: 540))
        touch((784, 540), click: true)
        XCTAssertEqual(delivered.last?.buttons, leftBit)
        for i in 1...20 { touch((784 + i * 20, 540), click: true, ms: 5) }
        touch()
        XCTAssertTrue(posted.calls.isEmpty, "no mouse at all")
    }

    func testOffGivesTheFingersToNobodyAndPostsNoMouseButTheClickIsWhatItWas() {
        pad.setTouchPlan(plan(TouchSettings(mode: .off)))
        touch((784, 540))
        touch((784, 540), click: true)
        XCTAssertEqual(delivered.last?.buttons, leftBit, "the half's click does what Mapping says (here: the pad's touchpad click)")
        touch((784, 540))
        for i in 1...20 { touch((784 + i * 20, 540), ms: 5) }
        touch(ms: 40)
        XCTAssertTrue(delivered.allSatisfy { $0.touch == PadTouch.none }, "no finger to the pad")
        XCTAssertTrue(posted.calls.isEmpty)
    }

    func testChangingTheModeInTheMiddleOfATouchLetsGoOfWhatWasHeldAndGivesThePadItsNewShare() {
        pad.setTouchPlan(plan())
        touch((300, 500)); touch((300, 500), click: true)
        XCTAssertEqual(posted.calls, [.button(.left, true)])
        pad.setTouchPlan(plan(TouchSettings(mode: .playstation)))
        XCTAssertEqual(posted.calls, [.button(.left, true), .button(.left, false)], "the held click comes up")
        XCTAssertEqual(delivered.last?.touch.first, PadTouchPoint(id: 2, x: 300, y: 500), "the pad is given the finger at once")
        XCTAssertEqual(delivered.last?.buttons, leftBit)
        pad.setTouchPlan(plan(TouchSettings(mode: .off)))
        XCTAssertEqual(delivered.last?.touch, PadTouch.none)
    }

    // MARK: Only the driver, only while live

    func testNothingIsPostedWhileTheOmegaDoesNotDrive() {
        arbiter.presence(envision, .active)
        arbiter.activity(envision)
        pad.setTouchPlan(plan())
        touch((500, 500))
        for i in 1...20 { touch((500 + i * 15, 500), ms: 4) }
        touch(ms: 50)
        XCTAssertTrue(posted.calls.isEmpty)
        XCTAssertGreaterThan(pad.droppedTouchChanges, 0)
    }

    func testAPressMakesTheOmegaTheDriverAndTheTrackpadWorksFromThere() {
        arbiter.presence(envision, .active)
        arbiter.activity(envision)
        pad.setTouchPlan(plan())
        touch((500, 500))
        touch((500, 500), (900, 500))
        XCTAssertTrue(posted.calls.isEmpty, "a finger alone is never activity")
        touch((500, 500), (900, 500), click: true)
        XCTAssertEqual(arbiter.driver, omega)
        XCTAssertEqual(posted.calls, [.button(.right, true)])
    }

    func testNothingIsPostedBeforeBothReadersAreOpenAndTheStreamIsLiveAndALostReaderLetsGo() {
        pad.setTouchPlan(plan())
        touch((500, 500)); touch((500, 500), click: true)
        XCTAssertEqual(posted.calls, [.button(.left, true)])
        pad.keyboardOpenChanged(false)
        XCTAssertEqual(posted.calls, [.button(.left, true), .button(.left, false)], "the keyboard reader went: the click is let go")
        posted.calls = []
        touch((500, 500)); touch((500, 500), click: true)
        XCTAssertTrue(posted.calls.isEmpty, "dropped while a reader is closed")
        pad.keyboardOpenChanged(true)
        touch((500, 500)); touch((500, 500), click: true)
        XCTAssertEqual(posted.calls, [.button(.left, true)])
        pad.didWake()
        XCTAssertEqual(posted.calls.last, .button(.left, false), "wake lets go too")
    }

    func testTheDriverChangingAwayLetsGoOfTheClick() {
        arbiter.presence(envision, .active)
        arbiter.activity(omega)
        pad.setTouchPlan(plan())
        touch((500, 500), click: true)
        XCTAssertEqual(posted.calls, [.button(.left, true)])
        arbiter.activity(envision)
        pad.driverChanged(from: omega, to: envision)
        XCTAssertEqual(posted.calls, [.button(.left, true), .button(.left, false)])
    }

    func testNothingIsPostedDuringADeveloperPadTrial() {
        let trial = Locked(true)
        pad.trackpadSuspended = { trial.get() }
        pad.setTouchPlan(plan())
        touch((500, 500)); touch((500, 500), click: true); touch((500, 500))
        touch(ms: 40)
        XCTAssertTrue(posted.calls.isEmpty)
        trial.update { $0 = false }
        touch((500, 500)); touch((500, 500), click: true)
        XCTAssertEqual(posted.calls, [.button(.left, true)])
    }

    func testAPadWithNoTrackpadDriverKeepsTheO7cBehaviourWhateverThePlanSays() {
        pad.trackpad = nil
        pad.setTouchPlan(plan())
        touch((784, 540))
        XCTAssertNil(delivered.last, "Trackpad mode: no finger to the pad, and nowhere to post: nothing")
        pad.setTouchPlan(plan(TouchSettings(mode: .playstation)))
        XCTAssertEqual(delivered.last?.touch.first?.x, 784)
    }

    // MARK: The plan

    func testThePlanIsMadeFromTheComposedMapping() {
        var m = ControlMapping.default
        m.extraControlIDs = desc.ownExtraControls
        m.ownDefaults = desc.ownDefaultOutputs
        m.touch = TouchSettings(speed: .fast)
        m.outputs["touchpad_right"] = .mouse(.middle)
        let p = TouchPlan(mapping: m, halves: desc.touchControls)
        XCTAssertEqual(p.settings, TouchSettings(speed: .fast))
        XCTAssertEqual(p.pickedHalves, [false, true])
        XCTAssertFalse(p.picked(0)); XCTAssertTrue(p.picked(1)); XCTAssertFalse(p.picked(2)); XCTAssertFalse(p.picked(-1))
        XCTAssertEqual(TouchPlan(mapping: .default, halves: []).settings, .standard)
        XCTAssertEqual(TouchPlan.playstation.settings.mode, .playstation, "what the pad does until the engine has said anything")
    }

    func testAPadThatHasNotBeenToldAnythingIsTheO7cPad() {
        let fresh = OmegaPad(id: omega, displayName: "SCUF Omega", queue: nil, arbiter: arbiter, clock: { [clock] in clock.ns })
        var out: [GamepadFrame] = []
        fresh.deliver = { f, _ in out.append(f) }
        fresh.setTouch(layout: layout, buttons: [26, 27])
        fresh.trackpad = TrackpadDriver(poster: posted)
        fresh.xinputOpenChanged(true); fresh.keyboardOpenChanged(true)
        clock.ns += 2_000_000
        fresh.xinput(frame: GamepadFrame(), atNs: clock.ns, fingerprint: 1)
        out = []
        fresh.touch(layout.sample(TouchReportTests.report((300, 500), click: true))!)
        XCTAssertEqual(out.last?.buttons, leftBit)
        XCTAssertEqual(out.last?.touch.first?.x, 300)
        XCTAssertTrue(posted.calls.isEmpty)
    }
}
