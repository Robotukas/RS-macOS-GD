import XCTest
@testable import GDHub

/// docs/plans/omega-plan.md §4 and V3.8: the pad arbiter. Who drives, "the controller last pressed", the start rule, the order of what a change
/// of driver does, the gate, the stand-down and its 2 s re-arm, and that with the Envision alone it does exactly what `presence.onChange` did.
final class PadArbiterTests: XCTestCase {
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

    private var env = ManualScheduler()
    private var fx = Recorder()

    override func setUp() { env = ManualScheduler(); fx = Recorder() }

    private func both() -> PadArbiter {
        PadArbiter(devices: [.init(id: envision, displayName: "SCUF Envision Pro", hasDriverPath: true),
                             .init(id: omega, displayName: "SCUF Omega", hasDriverPath: false)], scheduler: env, effects: fx)
    }

    private func alone() -> PadArbiter {
        PadArbiter(devices: [.init(id: envision, displayName: "SCUF Envision Pro", hasDriverPath: true)], scheduler: env, effects: fx)
    }

    // MARK: The Envision alone: what the engine did before there was an arbiter

    func testWithTheEnvisionAloneTheSequencesAreTheOldOnes() {
        let a = alone()
        a.presence(envision, .asleep)
        XCTAssertEqual(fx.take(), ["release", "status:asleep"], "the interface came up: what the engine always did, the core hears it")
        a.presence(envision, .active)
        XCTAssertEqual(fx.take(), ["driver:>envision-pro", "status:active"],
                       "becoming active tells the core `.active`: no release, no mapping, no invalidation")
        a.presence(envision, .asleep)
        XCTAssertEqual(fx.take(), ["driver:envision-pro>", "release", "status:asleep"], "router and poster let go, then the core hears the status")
        a.presence(envision, .active); _ = fx.take()
        a.presence(envision, .disconnected)
        XCTAssertEqual(fx.take(), ["driver:envision-pro>", "release", "status:disconnected"])
        a.presence(envision, .asleep)
        XCTAssertEqual(fx.take(), ["release", "status:asleep"])
        a.presence(envision, .disconnected)
        XCTAssertEqual(fx.take(), ["release", "status:disconnected"], "every presence change reaches the core, as before")
        XCTAssertNil(a.standDownReason)
        XCTAssertFalse(a.hasRivals)
        XCTAssertEqual(a.driverChanges, 4)
    }

    func testWithTheEnvisionAloneNothingEverStandsDown() {
        let a = alone()
        for _ in 0..<5 { a.presence(envision, .active); a.presence(envision, .asleep) }
        XCTAssertNil(a.standDownReason)
        XCTAssertFalse(a.standDown)
        XCTAssertEqual(env.activeTimers, 0)
        XCTAssertEqual(a.mappingOwner, envision)
    }

    // MARK: The start rule

    func testTheOnlyActiveControllerDrivesWithoutAPress() {
        let a = both()
        a.presence(omega, .active)
        XCTAssertEqual(a.driver, omega)
        XCTAssertEqual(fx.take(), ["driver:>omega", "echo", "mapping:omega", "status:active", "invalidate"])
        XCTAssertTrue(a.gate(for: omega).drives); XCTAssertFalse(a.gate(for: envision).drives)
        XCTAssertEqual(a.standDownReason, "the SCUF Omega drives the game pad; it has no driver path")
    }

    func testWithNoneActiveNobodyDrivesAndThePadIsToldNotActive() {
        let a = both()
        a.presence(envision, .active); _ = fx.take()
        a.presence(envision, .asleep)
        XCTAssertNil(a.driver)
        XCTAssertEqual(fx.take(), ["driver:envision-pro>", "release", "status:asleep"])
        XCTAssertFalse(a.gate(for: envision).drives); XCTAssertFalse(a.gate(for: omega).drives)
    }

    func testTwoActiveAtStartKeepTheFirstThatBecameActive() {
        let a = both()
        a.presence(envision, .active); _ = fx.take()
        a.presence(omega, .active)
        XCTAssertEqual(a.driver, envision, "a second controller that comes up does not take the pad without a press")
        XCTAssertEqual(fx.take(), [])
    }

    // MARK: Last pressed

    func testTheControllerLastPressedDrivesAndAChangeGoesInTheOrderOfSection4() {
        let a = both()
        a.presence(envision, .active); a.presence(omega, .active); _ = fx.take()
        a.activity(omega)
        XCTAssertEqual(a.driver, omega)
        XCTAssertEqual(fx.take(), ["driver:envision-pro>omega", "release", "neutral", "echo", "mapping:omega", "status:active", "invalidate"])
        a.activity(envision)
        XCTAssertEqual(a.driver, envision)
        XCTAssertEqual(fx.take(), ["driver:omega>envision-pro", "release", "neutral", "echo", "mapping:envision-pro", "status:active", "invalidate"])
        a.activity(envision)
        XCTAssertEqual(fx.take(), [], "activity of the driver changes nothing")
    }

    func testActivityOfAControllerThatIsNotActiveDoesNothing() {
        let a = both()
        a.presence(envision, .active); _ = fx.take()
        a.activity(omega)
        XCTAssertEqual(a.driver, envision)
        XCTAssertEqual(fx.take(), [])
    }

    func testTheDriverGoingAwayHandsThePadToTheOtherActiveControllerWithTheFullSequence() {
        let a = both()
        a.presence(envision, .active); a.presence(omega, .active); _ = fx.take()
        a.presence(envision, .asleep)
        XCTAssertEqual(a.driver, omega)
        XCTAssertEqual(fx.take(), ["driver:envision-pro>omega", "release", "neutral", "echo", "mapping:omega", "status:active", "invalidate"])
    }

    func testAControllerThatDoesNotDriveGoingQuietTouchesNothing() {
        let a = both()
        a.presence(envision, .active); a.presence(omega, .active); a.activity(omega); _ = fx.take()
        a.presence(envision, .asleep)
        XCTAssertEqual(fx.take(), [], "no release, no neutral, no change to what the core thinks is active")
        a.presence(envision, .disconnected)
        XCTAssertEqual(fx.take(), [])
        XCTAssertEqual(a.driver, omega)
        XCTAssertEqual(a.ignoredPresence, 3, "the Omega coming up while the Envision drove, then the Envision going quiet twice")
    }

    func testTheMappingIsSetOnlyWhenTheOwnerChanges() {
        let a = both()
        a.presence(omega, .active); _ = fx.take()
        a.presence(omega, .asleep); _ = fx.take()
        a.presence(omega, .active)
        XCTAssertEqual(fx.take(), ["driver:>omega", "status:active"],
                       "the core still holds its mapping: only the status")
        a.presence(omega, .asleep); _ = fx.take()
        a.presence(envision, .active)
        XCTAssertEqual(fx.take(), ["driver:>envision-pro", "echo", "mapping:envision-pro", "status:active", "invalidate"])
    }

    func testTheMoreRecentlyActiveOfTwoTakesTheDriversPlace() {
        let a = both()
        a.presence(envision, .active); a.presence(omega, .active); a.activity(omega); a.activity(envision)
        XCTAssertEqual(a.driver, envision)
        a.presence(envision, .asleep)
        XCTAssertEqual(a.driver, omega)
    }

    // MARK: The stand-down

    func testTheEnvisionRearmsOnlyAfterItHasDrivenTwoSecondsWithoutABreak() {
        let a = both()
        a.presence(envision, .active); a.presence(omega, .active); a.activity(omega)
        XCTAssertTrue(a.standDown)
        a.activity(envision); _ = fx.take()
        XCTAssertNotNil(a.standDownReason, "the offer stays `.unsupported` while the Envision has not driven for 2 s")
        env.advance(by: 1_900_000_000 as UInt64)
        XCTAssertNotNil(a.standDownReason); XCTAssertEqual(fx.take(), [])
        env.advance(by: 200_000_000 as UInt64)
        XCTAssertNil(a.standDownReason)
        XCTAssertEqual(fx.take(), ["invalidate"], "one `invalidateMapping` arms it")
        env.advance(by: 10_000_000_000 as UInt64)
        XCTAssertEqual(fx.take(), [], "and no more")
    }

    func testABreakInTheEnvisionsDrivingStartsTheTwoSecondsAgain() {
        let a = both()
        a.presence(envision, .active); a.presence(omega, .active); a.activity(omega); a.activity(envision)
        env.advance(by: 1_500_000_000 as UInt64)
        a.activity(omega)                                   // the Omega takes the pad for a moment
        a.activity(envision); _ = fx.take()
        env.advance(by: 1_500_000_000 as UInt64)
        XCTAssertNotNil(a.standDownReason, "1.5 s since the last change of driver, not 3")
        env.advance(by: 600_000_000 as UInt64)
        XCTAssertNil(a.standDownReason)
    }

    func testNobodyDrivingBreaksTheTwoSeconds() {
        let a = both()
        a.presence(envision, .active); a.presence(omega, .active); a.activity(omega); a.activity(envision)
        env.advance(by: 1_000_000_000 as UInt64)
        a.presence(envision, .asleep)                       // the Omega is active: it takes the pad
        a.presence(omega, .asleep)
        XCTAssertNil(a.driver)
        env.advance(by: 5_000_000_000 as UInt64)
        XCTAssertNotNil(a.standDownReason, "no re-arm while nobody drives")
        a.presence(envision, .active)
        env.advance(by: 2_100_000_000 as UInt64)
        XCTAssertNil(a.standDownReason)
    }

    func testFiftyQuickSwitchesLeaveOneTimerAtMost() {
        let a = both()
        a.presence(envision, .active); a.presence(omega, .active)
        for i in 0..<50 { a.activity(i % 2 == 0 ? omega : envision) }
        XCTAssertLessThanOrEqual(env.activeTimers, 1)
        XCTAssertEqual(a.driverChanges, 51)
    }

    // MARK: Activity

    func testActivityIsAButtonHatOrExtraChangeATriggerOver80OrAStickOver4000() {
        var d = ControllerActivityDetector()
        XCTAssertFalse(d.step(GamepadFrame()), "a controller at rest")
        var f = GamepadFrame(); f.buttons = 1
        XCTAssertTrue(d.step(f)); XCTAssertFalse(d.step(f), "held is not activity again")
        f.buttons = 0; XCTAssertTrue(d.step(f), "a release is a change")
        f.hat = 0; XCTAssertTrue(d.step(f))
        f.hat = 8; _ = d.step(f)
        f.extra = 1; XCTAssertTrue(d.step(f))
        f.extra = 1 | GamepadFrame.softwareModeExtraMask; XCTAssertFalse(d.step(f), "the software-mode flag is the controller's own state")
        f.lt = 80; XCTAssertFalse(d.step(f)); f.lt = 81; XCTAssertTrue(d.step(f))
        f.rt = 400; XCTAssertTrue(d.step(f))
        f.x = 4000; XCTAssertFalse(d.step(f)); f.x = 4001; XCTAssertTrue(d.step(f))
        f.y = -5000; XCTAssertTrue(d.step(f)); f.rz = 100; XCTAssertFalse(d.step(f))
        d.reset()
        XCTAssertFalse(d.step(GamepadFrame()))
    }

    func testASlowDriftAddsUp() {
        var d = ControllerActivityDetector()
        var f = GamepadFrame(); var fired = false
        for v in stride(from: 0, through: 6000, by: 500) { f.x = Int16(v); if d.step(f) { fired = true } }
        XCTAssertTrue(fired)
    }
}
