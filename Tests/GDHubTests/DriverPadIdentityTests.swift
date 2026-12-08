import XCTest
import IOKit
@testable import GDHub

/// PS5a of docs/plans/ps-pad-identity-plan.md: the pad shows the identity of the controller that drives it (data of the controller), after a
/// churn guard, never during a pad trial, never saved; and a PlayStation pad's keep-alive runs only while the driving controller is active.
/// With the engine's fakes: a real `PadArbiter`, `EngineCore`, `VirtualPadSink` and `DriverPadIdentity`.
final class DriverPadIdentityTests: XCTestCase {
    private let envision = DeviceRegistry.envisionID
    private let omega = "omega"
    private let ps = PadIdentity.dualSenseUSB
    private let xbox = PadIdentity.default
    private let connected = DextClient.State.connected(dextBuild: 25)

    private var queue: DispatchQueue!
    private var env: ManualScheduler!
    private var transport: FakeTransport!
    private var dext: FakeDext!
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() {
        queue = DispatchQueue(label: "test.driverpadidentity")
        env = ManualScheduler()
        transport = FakeTransport(env: env)
        dext = FakeDext()
        suite = "gdhub.tests.driverpadidentity.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    /// What the arbiter does to the engine, as `EnginePadEffects` does it: the status to the core, the neutral to the sink, the change of driver to the policy.
    private final class Effects: PadArbiterEffects {
        let core: EngineCore
        var policy: DriverPadIdentity?
        init(core: EngineCore) { self.core = core }
        func releaseHeldOutputs() {}
        func padNeutral() { core.sink.neutral(force: false) }
        func resetEchoState() {}
        func setMapping(forDevice id: String) {}
        func controllerStatus(_ status: ControllerStatus) { core.controllerStatus(status) }
        func invalidateMapping() {}
        func driverChanged(from: String?, to: String?) { policy?.driverChanged(from: from, to: to) }
    }

    private struct Rig {
        let core: EngineCore
        let arbiter: PadArbiter
        let policy: DriverPadIdentity?
        let effects: AnyObject          // the arbiter holds its effects weakly
    }

    /// An engine core with the dext connected. `rivals`: the Omega is registered too and the policy exists (as `EngineService` makes them).
    private func rig(rivals: Bool = true, declared: ((String) -> PadIdentity?)? = nil) -> Rig {
        let sink = VirtualPadSink(queue: queue, transport: transport, clock: { [env] in env!.now }, scheduler: env, defaults: defaults,
                                  duplicateCheck: { _ in nil })
        let core = EngineCore(queue: queue, dext: dext, sink: sink, scheduler: env, defaults: defaults, mapping: .default)
        let fx = Effects(core: core)
        var devices = [PadArbiter.Device(id: envision, displayName: "SCUF Envision Pro", hasDriverPath: true)]
        if rivals { devices.append(PadArbiter.Device(id: omega, displayName: "SCUF Omega", hasDriverPath: false)) }
        let arbiter = PadArbiter(devices: devices, scheduler: env, effects: fx)
        var policy: DriverPadIdentity?
        if rivals {
            policy = DriverPadIdentity(core: core, scheduler: env, clock: { [env] in env!.now },
                                       declared: declared ?? { id in DeviceRegistry.all.first { $0.id == id }?.declaredPadIdentity })
            fx.policy = policy
        }
        queue.sync { core.handleDextState(connected) }
        return Rig(core: core, arbiter: arbiter, policy: policy, effects: fx)
    }

    private func ms(_ n: Int) { queue.sync { env.advance(by: n) } }
    private func on(_ body: () -> Void) { queue.sync(execute: body) }
    private func desired(_ r: Rig) -> PadIdentity? { queue.sync { r.core.sink.desiredIdentity } }
    private func creates() -> [UInt32] { transport.creates.compactMap { if case .create(let p) = $0.call { return p } else { return nil } } }

    /// The Envision is on and drives, the Xbox pad is published; the Omega is on too.
    private func envisionDrives(_ r: Rig) {
        on { r.arbiter.presence(envision, .active); r.arbiter.presence(omega, .active) }
        XCTAssertEqual(r.arbiter.driver, envision)
        XCTAssertEqual(r.core.padState, .published(xbox.id))
    }

    private func omegaPressed(_ r: Rig) { on { r.arbiter.activity(omega) } }
    private func envisionPressed(_ r: Rig) { on { r.arbiter.activity(envision) } }

    // MARK: The description: identity as data

    func testTheOmegaDescriptionNamesTheDualSenseAndTheEnvisionNamesNothing() throws {
        let o = try XCTUnwrap(DeviceRegistry.all.first { $0.id == omega })
        XCTAssertEqual(o.padIdentity, "dualsense-usb")
        XCTAssertEqual(o.declaredPadIdentity, PadIdentity.dualSenseUSB)
        XCTAssertNil(DeviceRegistry.envision.padIdentity)
        XCTAssertNil(DeviceRegistry.envision.declaredPadIdentity)
        XCTAssertEqual(try JSONDecoder().decode(DeviceDescription.self, from: JSONEncoder().encode(o)), o)
    }

    func testAnUnknownIdOrNoKeyFallsBackAndAnOlderFileStillDecodes() throws {
        let base = #"{"id":"x","displayName":"X","identities":[{"vendorId":"0x1","productId":"0x2","role":"linked"}]"#
        let none = try JSONDecoder().decode(DeviceDescription.self, from: Data((base + "}").utf8))
        XCTAssertNil(none.padIdentity); XCTAssertNil(none.declaredPadIdentity)
        let unknown = try JSONDecoder().decode(DeviceDescription.self, from: Data((base + #","padIdentity":"a-pad-from-the-future"}"#).utf8))
        XCTAssertEqual(unknown.padIdentity, "a-pad-from-the-future", "kept as written")
        XCTAssertNil(unknown.declaredPadIdentity, "but not an identity this build has")
        XCTAssertNil(unknown.problem, "never makes the description unusable")
        // The engine then uses what it uses without one: the saved identity, else the default.
        let r = rig(declared: { _ in unknown.declaredPadIdentity })
        XCTAssertEqual(r.policy?.identity(forDevice: omega), xbox)
        defaults.set(PadIdentity.xboxBT16.id, forKey: VirtualPadSink.identityKey)
        XCTAssertEqual(r.policy?.identity(forDevice: omega), PadIdentity.xboxBT16)
        XCTAssertEqual(r.policy?.identity(forDevice: envision), PadIdentity.xboxBT16, "a controller without one: the saved identity")
    }

    func testNothingInSwiftNamesTheDevice() throws {
        let root = ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub")
        let policy = try String(contentsOf: root.appendingPathComponent("Engine/DriverPadIdentity.swift"), encoding: .utf8)
        XCTAssertFalse(policy.lowercased().contains("omega"))
        XCTAssertFalse(policy.contains("dualsense"), "the identity comes from the description")
        let service = try String(contentsOf: root.appendingPathComponent("Engine/EngineService.swift"), encoding: .utf8)
        let make = try XCTUnwrap(service.range(of: "DriverPadIdentity("))
        let guardRange = try XCTUnwrap(service.range(of: "padArbiter.hasRivals, options.publishPad == nil, options.switchPadAfter == nil"))
        XCTAssertLessThan(guardRange.lowerBound, make.lowerBound, "made only with rivals, and never over a hand-published pad")
    }

    // MARK: The wanted identity follows the driver, after 2 s with nothing held

    func testTheOmegaDrivingChangesTheIdentityAfter2sSteadyAndNotBefore() {
        let r = rig()
        envisionDrives(r)
        omegaPressed(r)
        XCTAssertEqual(r.arbiter.driver, omega)
        ms(1900)
        XCTAssertEqual(desired(r), xbox, "not before 2 s")
        XCTAssertEqual(r.core.padState, .published(xbox.id))
        ms(200)
        XCTAssertEqual(desired(r), ps, "after 2 s of steady driving with nothing held")
        ms(301)
        XCTAssertEqual(r.core.padState, .published(ps.id))
        XCTAssertEqual(r.policy?.switches, 1)
        XCTAssertEqual(r.core.padIdentityDevice, omega, "the status says whose identity it is")
        XCTAssertEqual(creates().last, ps.productID)
    }

    func testAHeldButtonKeepsTheWaitingAndTheNewDriversFramesGoToTheCurrentPad() {
        let r = rig()
        envisionDrives(r)
        omegaPressed(r)
        ms(500)
        transport.clear()
        on { r.core.sink.submit(state: PadState(buttons: .a)) }
        XCTAssertEqual(transport.posts.count, 1, "the new driver's frame goes to the pad as it is")
        XCTAssertEqual(transport.posts.last, xbox.reports(for: PadState(buttons: .a))[0].bytes, "in the current (Xbox) identity")
        ms(5000)
        XCTAssertEqual(desired(r), xbox, "held for 5 s: nothing changes")
        on { r.core.sink.submit(state: .neutral) }
        ms(1900)
        XCTAssertEqual(desired(r), xbox, "the 2 s count again from the release")
        ms(200)
        XCTAssertEqual(desired(r), ps)
    }

    func testSwitchingBackToTheEnvisionReturnsItsIdentityAfter2s() {
        let r = rig()
        envisionDrives(r)
        omegaPressed(r); ms(2200); ms(400)
        XCTAssertEqual(r.core.padState, .published(ps.id))
        envisionPressed(r)
        ms(1900)
        XCTAssertEqual(desired(r), ps)
        ms(200)
        XCTAssertEqual(desired(r), xbox)
        ms(400)
        XCTAssertEqual(r.core.padState, .published(xbox.id))
        XCTAssertEqual(r.policy?.switches, 2)
        XCTAssertEqual(r.core.padIdentityDevice, envision)
    }

    func testTheEnvisionKeepsItsSavedIdentityNotTheDefault() {
        defaults.set(PadIdentity.xboxBT16.id, forKey: VirtualPadSink.identityKey)
        defaults.set(true, forKey: VirtualPadSink.enabledKey)
        let r = rig()
        on { r.arbiter.presence(envision, .active); r.arbiter.presence(omega, .active) }
        XCTAssertEqual(r.core.padState, .published("xbox-bt16"))
        omegaPressed(r); ms(2200); ms(400)
        XCTAssertEqual(r.core.padState, .published(ps.id))
        envisionPressed(r); ms(2200); ms(400)
        XCTAssertEqual(r.core.padState, .published("xbox-bt16"), "back to the Envision's saved identity")
        XCTAssertEqual(defaults.string(forKey: VirtualPadSink.identityKey), "xbox-bt16", "nothing persisted")
        XCTAssertEqual(defaults.object(forKey: VirtualPadSink.enabledKey) as? Bool, true)
    }

    func testFiftyQuickSwitchesGiveABoundedNumberOfIdentityChanges() {
        let r = rig()
        envisionDrives(r)
        let before = creates().count
        for i in 0..<50 {
            if i % 2 == 0 { omegaPressed(r) } else { envisionPressed(r) }
            ms(300)                                               // each driver drives 0.3 s: never the 2 s
        }
        XCTAssertEqual(r.policy?.switches, 0, "no driver drove long enough")
        XCTAssertEqual(creates().count, before, "no replug at all")
        ms(2300)
        XCTAssertLessThanOrEqual(r.policy?.switches ?? 99, 1, "one settled change at most")
        // The last one pressed (the 50th: the Envision, i = 49) drives the Xbox pad it already has.
        XCTAssertEqual(r.arbiter.driver, envision)
        XCTAssertEqual(desired(r), xbox)
        // Many cycles each of 2.2 s still change the identity once per settled switch, never faster.
        var changes = 0
        for _ in 0..<10 {
            omegaPressed(r); ms(2300); changes += 1
            envisionPressed(r); ms(2300); changes += 1
        }
        XCTAssertEqual(r.policy?.switches, changes, "one change per settled switch")
    }

    func testTheDriverGoingAwayCancelsTheWaitAndKeepsTheIdentity() {
        let r = rig()
        envisionDrives(r)
        omegaPressed(r); ms(1000)
        on { r.arbiter.presence(omega, .asleep) }          // the Omega was the driver and sleeps: the Envision drives again
        XCTAssertEqual(r.arbiter.driver, envision)
        ms(5000)
        XCTAssertEqual(desired(r), xbox)
        XCTAssertEqual(r.policy?.switches, 0)
        on { r.arbiter.presence(envision, .asleep) }
        ms(5000)
        XCTAssertNil(r.arbiter.driver)
        XCTAssertEqual(desired(r), xbox, "nobody drives: the pad keeps what it has")
    }

    func testWithNoPadWantedTheDriversIdentityIsPublishedAtOnceByAutoPublish() {
        let r = rig()
        on { r.arbiter.presence(omega, .active) }          // the Omega alone is on: the start rule
        XCTAssertEqual(r.arbiter.driver, omega)
        XCTAssertEqual(r.core.padState, .published(ps.id), "nothing to replug: the pad made is the Omega's")
        XCTAssertEqual(creates(), [ps.productID])
        XCTAssertEqual(r.policy?.switches, 0)
        XCTAssertEqual(r.core.padIdentityDevice, omega)
        XCTAssertNil(defaults.object(forKey: VirtualPadSink.identityKey), "never saved")
        XCTAssertNil(defaults.object(forKey: VirtualPadSink.enabledKey))
    }

    func testARefusedPlayStationPadStillFallsBackToXboxAndSaysWhy() {
        let sink = VirtualPadSink(queue: queue, transport: transport, clock: { [env] in env!.now }, scheduler: env, defaults: defaults,
                                  duplicateCheck: { id in id.vendorID == 0x054C ? "another" : nil })
        let core = EngineCore(queue: queue, dext: dext, sink: sink, scheduler: env, defaults: defaults, mapping: .default)
        queue.sync { core.handleDextState(connected) }
        let fx = Effects(core: core)
        let arbiter = PadArbiter(devices: [.init(id: envision, displayName: "E", hasDriverPath: true), .init(id: omega, displayName: "O", hasDriverPath: false)],
                                 scheduler: env, effects: fx)
        let policy = DriverPadIdentity(core: core, scheduler: env, clock: { [env] in env!.now }, declared: { $0 == self.omega ? self.ps : nil })
        fx.policy = policy
        defer { withExtendedLifetime((fx, policy)) {} }
        on { arbiter.presence(omega, .active) }
        XCTAssertEqual(core.padState, .published(xbox.id), "the Xbox pad runs instead")
        XCTAssertNotNil(core.padNote)
        XCTAssertNil(core.padIdentityDevice, "the pad is not the identity the Omega has")
    }

    // MARK: A Developer pad trial wins

    private func trialController(_ r: Rig) -> PadTrialController { PadTrialController(core: r.core, scheduler: env) }
    private final class Replies: @unchecked Sendable { var all: [EngineReply] = [] }
    private func trial(_ t: PadTrialController, _ identity: String?, _ scope: ConnectionScopedState) {
        let ctx = EngineCallContext(peer: EnginePeer(pid: 1, executablePath: nil), scope: scope, mayChangeController: true)
        t.padTrial(identity: identity, pattern: .off, context: ctx) { _ in }
        queue.sync {}
    }

    func testAPadTrialOverridesAndTheDriversIdentityComesBackAfterIt() {
        let r = rig()
        envisionDrives(r)
        let t = trialController(r), scope = ConnectionScopedState()
        trial(t, PadIdentity.xboxBT16.id, scope)           // a trial pad that is not the Omega's
        ms(400)
        XCTAssertEqual(r.core.padState, .published("xbox-bt16"))
        omegaPressed(r)
        ms(10_000)
        XCTAssertEqual(r.core.padState, .published("xbox-bt16"), "the trial's identity wins while it runs, however long the Omega drives")
        XCTAssertEqual(desired(r), PadIdentity.xboxBT16)
        trial(t, nil, scope)                                // the trial ends: the pad it replaced is put back
        ms(300)
        XCTAssertEqual(r.core.padState, .published(xbox.id), "the earlier pad is back first")
        ms(1600)
        XCTAssertEqual(desired(r), xbox, "the driver's identity waits its 2 s from the end of the trial")
        ms(200)
        XCTAssertEqual(desired(r), ps, "then the driver's identity applies, after the guard")
        ms(400)
        XCTAssertEqual(r.core.padState, .published(ps.id))
        XCTAssertNil(defaults.object(forKey: VirtualPadSink.identityKey), "nothing of it was saved")
    }

    func testATrialThatEndsWhenTheDriverAlreadyHasItsIdentityLeavesItAlone() {
        let r = rig()
        envisionDrives(r)
        omegaPressed(r); ms(2200); ms(400)
        XCTAssertEqual(r.core.padState, .published(ps.id))
        let t = trialController(r), scope = ConnectionScopedState()
        trial(t, PadIdentity.xboxBT16.id, scope); ms(400)
        trial(t, nil, scope); ms(400)
        XCTAssertEqual(r.core.padState, .published(ps.id), "put back as it was")
        XCTAssertEqual(desired(r), ps)
        ms(3000)
        XCTAssertEqual(r.policy?.switches, 1, "no second change")
    }

    // MARK: The keep-alive follows the driving controller

    func testTheKeepAliveRunsOnlyWhileTheDrivingControllerIsActive() {
        let r = rig()
        on { r.arbiter.presence(omega, .active) }            // a PlayStation pad, the Omega drives
        XCTAssertEqual(r.core.padState, .published(ps.id))
        XCTAssertTrue(queue.sync { r.core.sink.keepAliveRunning })
        // The driver goes to sleep: nobody drives; the pad goes neutral and the keep-alive stops, so the Mac sleeps as usual.
        on { r.arbiter.presence(omega, .asleep) }
        XCTAssertNil(r.arbiter.driver)
        XCTAssertFalse(queue.sync { r.core.sink.keepAliveRunning })
        transport.clear()
        ms(1000)
        XCTAssertEqual(transport.posts.count, 0, "nothing is posted while nobody drives")
        // It wakes: the keep-alive starts again.
        on { r.arbiter.presence(omega, .active) }
        XCTAssertTrue(queue.sync { r.core.sink.keepAliveRunning })
        ms(1000)
        XCTAssertGreaterThan(transport.posts.count, 100)
        // Disconnected stops it too.
        on { r.arbiter.presence(omega, .disconnected) }
        XCTAssertFalse(queue.sync { r.core.sink.keepAliveRunning })
        on { r.arbiter.presence(omega, .active) }
        XCTAssertTrue(queue.sync { r.core.sink.keepAliveRunning })
    }

    func testNoKeepAliveBeforeAnyControllerIsActiveAndTheCoreStatusIsTheInput() {
        let r = rig(rivals: false)
        queue.sync { r.core.publish(ps) }
        XCTAssertEqual(r.core.padState, .published(ps.id))
        XCTAssertFalse(queue.sync { r.core.sink.keepAliveRunning }, "no active controller: no keep-alive")
        queue.sync { r.core.controllerStatus(.active) }
        XCTAssertTrue(queue.sync { r.core.sink.keepAliveRunning })
        queue.sync { r.core.controllerStatus(.asleep) }
        XCTAssertFalse(queue.sync { r.core.sink.keepAliveRunning })
        queue.sync { r.core.controllerStatus(.active) }
        XCTAssertTrue(queue.sync { r.core.sink.keepAliveRunning })
        queue.sync { r.core.controllerStatus(.disconnected) }
        XCTAssertFalse(queue.sync { r.core.sink.keepAliveRunning })
    }

    func testAnIdentitySwitchWhileTheControllerIsActiveStartsTheNewPadsKeepAliveAndAnXboxPadHasNone() {
        let r = rig()
        envisionDrives(r)
        XCTAssertFalse(queue.sync { r.core.sink.keepAliveRunning }, "the Xbox pad has none")
        omegaPressed(r); ms(2200); ms(400)
        XCTAssertEqual(r.core.padState, .published(ps.id))
        XCTAssertTrue(queue.sync { r.core.sink.keepAliveRunning }, "the new pad's keep-alive runs")
        envisionPressed(r); ms(2200); ms(400)
        XCTAssertEqual(r.core.padState, .published(xbox.id))
        XCTAssertFalse(queue.sync { r.core.sink.keepAliveRunning })
    }

    func testAStandaloneSinkNobodyTellsKeepsItsOldBehaviour() {
        let sink = VirtualPadSink(queue: queue, transport: transport, clock: { [env] in env!.now }, scheduler: env, defaults: defaults,
                                  duplicateCheck: { _ in nil })
        queue.sync { sink.transportConnected(); sink.publish(ps, persist: false) }
        XCTAssertTrue(queue.sync { sink.keepAliveRunning }, "the app's own sink and the sink's tests: true until told")
        queue.sync { sink.setControllerActive(false) }
        XCTAssertFalse(queue.sync { sink.keepAliveRunning })
        queue.sync { sink.setControllerActive(true) }
        XCTAssertTrue(queue.sync { sink.keepAliveRunning })
    }

    // MARK: With the Envision alone, nothing is different

    func testWithTheEnvisionAloneTheIdentityAndThePostsAreWhatTheyWereAndNothingIsMade() throws {
        let r = rig(rivals: false)
        XCTAssertNil(r.policy)
        on { r.arbiter.presence(envision, .active) }
        XCTAssertEqual(r.core.padState, .published(xbox.id))
        XCTAssertNil(r.core.driverIdentity, "nothing settled: auto-publish used the stored or default identity as before")
        XCTAssertNil(r.core.padIdentityDevice, "the status adds nothing")
        XCTAssertEqual(creates(), [xbox.productID])
        transport.clear()
        on { r.core.sink.submit(state: PadState(buttons: .a)) }
        on { r.core.sink.submit(state: .neutral) }
        ms(1000)
        XCTAssertEqual(transport.posts, [xbox.reports(for: PadState(buttons: .a))[0].bytes, xbox.reports(for: .neutral)[0].bytes],
                       "exactly the two changed reports, no keep-alive, no identity stamp")
        XCTAssertFalse(queue.sync { r.core.sink.keepAliveRunning })
        XCTAssertNil(defaults.object(forKey: VirtualPadSink.identityKey))
        // The engine makes the policy only with rivals.
        let service = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Engine/EngineService.swift"), encoding: .utf8)
        XCTAssertTrue(service.contains("if padArbiter.hasRivals, options.publishPad == nil"))
    }

    func testTheStoredIdentityIsStillWhatAutoPublishUsesWithTheEnvisionAlone() {
        defaults.set(PadIdentity.xboxBT16.id, forKey: VirtualPadSink.identityKey)
        let r = rig(rivals: false)
        on { r.arbiter.presence(envision, .active) }
        XCTAssertEqual(r.core.padState, .published("xbox-bt16"))
    }

    // MARK: The status

    func testTheStatusCarriesWhoseIdentityItIsAndTheMenuSaysSo() throws {
        var status = EngineControllerStatus()
        status.padIdentity = ps.id
        status.padIdentityDevice = omega
        XCTAssertEqual(try JSONDecoder().decode(EngineControllerStatus.self, from: JSONEncoder().encode(status)).padIdentityDevice, omega)
        XCTAssertEqual(EngineControllerStatusMenu.gamePadIdentity(report: status), "Game pad: DualSense (PlayStation), for the SCUF Omega")
        status.padIdentity = xbox.id; status.padIdentityDevice = envision
        XCTAssertEqual(EngineControllerStatusMenu.gamePadIdentity(report: status), "Game pad: Xbox, for the SCUF Envision Pro")
        status.padIdentityDevice = nil
        XCTAssertNil(EngineControllerStatusMenu.gamePadIdentity(report: status), "a trial, a fallback or the Envision alone: no line")
        XCTAssertNil(EngineControllerStatusMenu.gamePadIdentity(report: nil))
        // An older engine's file has no such key.
        let old = try JSONDecoder().decode(EngineControllerStatus.self, from: Data(#"{"schema":1,"padIdentity":"dualsense-usb"}"#.utf8))
        XCTAssertNil(old.padIdentityDevice)
        XCTAssertNil(EngineControllerStatusMenu.gamePadIdentity(report: old))
    }

    func testTheCoreTellsTheEngineWhenWhoseIdentityItIsChanges() {
        let r = rig()
        var seen: [(String?, String?)] = []
        r.core.onPadIdentity = { [unowned core = r.core] id, _ in seen.append((id, core.padIdentityDevice)) }
        on { r.arbiter.presence(omega, .active) }
        XCTAssertEqual(seen.last?.0, ps.id)
        XCTAssertEqual(seen.last?.1, omega)
    }
}
