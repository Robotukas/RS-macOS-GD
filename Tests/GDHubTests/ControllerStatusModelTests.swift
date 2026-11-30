import XCTest
import Combine
@testable import GDHub

// C1a of docs/plans/controller-in-engine-plan.md: the screens read a main-actor copy of what the control channel (on its own
// actor) knows. These tests check the copy: what it takes from a status, that a repeated profile reading is still a reading,
// and the way the user's actions reach the control.

@MainActor
final class ControllerStatusModelTests: XCTestCase {
    private var clock: FakeControlClock!
    private var fake: FakeBragiController!
    private var control: EnvisionProControl!
    private var model: ControllerStatusModel!

    override func setUp() async throws {
        clock = FakeControlClock()
        fake = FakeBragiController(clock: clock)
        control = EnvisionProControl(lights: .bundled, scheduler: clock.scheduler)
        clock.watch(control)
        fake.attach(to: control)
        model = ControllerStatusModel(control: control)
    }

    override func tearDown() async throws {
        await control.statusChanged(active: false)
    }

    func testTheModelStartsEmptyAndKnowsTheDescription() {
        XCTAssertNil(model.batteryPercent)
        XCTAssertNil(model.sleepSetting)
        XCTAssertNil(model.profileSlot)
        XCTAssertFalse(model.isBusy)
        XCTAssertNil(model.lastError)
        XCTAssertFalse(model.sleepControlHidden)
        XCTAssertEqual(model.lights.profile?.slots.count, 3)
    }

    func testAStatusIsCopiedFieldByField() {
        model.receive(ControlStatus(batteryPercent: 55, sleepSetting: .minutes(10), profileSlot: 2, profileReadings: 1,
                                    isBusy: true, lastError: "x"))
        XCTAssertEqual(model.batteryPercent, 55)
        XCTAssertEqual(model.sleepSetting, .minutes(10))
        XCTAssertEqual(model.profileSlot, 2)
        XCTAssertTrue(model.isBusy)
        XCTAssertEqual(model.lastError, "x")
    }

    /// Developer mode hears every reading of the slot through `$profileSlot`, one that repeats the value too; a change of
    /// something else is not a reading.
    func testARepeatedReadingIsPublishedAgainAndAnotherChangeIsNot() {
        var seen: [Int?] = []
        let sub = model.$profileSlot.dropFirst().sink { seen.append($0) }
        defer { sub.cancel() }
        var s = ControlStatus(profileSlot: 1, profileReadings: 1)
        model.receive(s)
        s.profileReadings = 2                       // the same slot, read again
        model.receive(s)
        s.batteryPercent = 40                       // the battery moved; the slot was not read
        model.receive(s)
        s.profileSlot = nil; s.profileReadings = 3  // the controller went quiet: cleared
        model.receive(s)
        XCTAssertEqual(seen, [1, 1, nil])
    }

    func testTheSleepControlIsHiddenOnlyWhenTheTakeoverSaysSo() {
        model.setSleepControlHidden(true)
        XCTAssertTrue(model.sleepControlHidden)
        model.receive(ControlStatus(batteryPercent: 1))
        XCTAssertTrue(model.sleepControlHidden, "the control's status does not touch it")
        model.setSleepControlHidden(false)
        XCTAssertFalse(model.sleepControlHidden)
    }

    // MARK: fed by a real control

    func testTheControlsReadsReachTheModel() async {
        fake.values[0x6E] = 2
        await control.statusChanged(active: true)
        await clock.advance(0)
        XCTAssertEqual(model.batteryPercent, 42.0)
        XCTAssertEqual(model.sleepSetting, .minutes(30))
        XCTAssertEqual(model.profileSlot, 2)
        XCTAssertFalse(model.isBusy)
        await control.statusChanged(active: false)
        await clock.advance(0)
        XCTAssertNil(model.batteryPercent, "cleared when the controller goes quiet")
        XCTAssertNil(model.profileSlot)
        XCTAssertNil(model.sleepSetting)
    }

    func testEveryReadingOfTheControlIsASetOfTheSlot() async {
        var seen: [Int?] = []
        let sub = model.$profileSlot.dropFirst().sink { seen.append($0) }
        defer { sub.cancel() }
        fake.values[0x6E] = 2
        await control.statusChanged(active: true)
        await clock.advance(0)
        await control.refreshPeriodic()             // the same value again
        await clock.advance(0)
        XCTAssertEqual(seen, [2, 2])
    }

    // MARK: the user's actions

    func testASleepPresetGoesToTheControl() async {
        let device = FakeCorsairDevice()
        device.attach(to: control)
        await control.statusChanged(active: true)
        await clock.advance(1)
        device.clearLog()
        model.apply(.minutes(5))
        await clock.advance(1)
        XCTAssertEqual(device.count("set mode 2"), 1, "the control ran its apply sequence")
        XCTAssertEqual(device.count("set 0e"), 1, "the timer was written")
        XCTAssertTrue(device.hardwareMode, "and the controller is back in its own mode")
        XCTAssertEqual(model.sleepSetting, .minutes(30), "the model shows what the controller reports after the apply (the fake keeps its own timer)")
    }

    func testAProfileReleaseReadsTheSlotSoon() async {
        fake.values[0x6E] = 0
        await control.statusChanged(active: true)
        await clock.advance(0)
        fake.values[0x6E] = 1
        model.refreshProfileSoon()
        await clock.advance(0.5)
        XCTAssertEqual(model.profileSlot, 1)
    }
}

// C1b: what the screens read of the takeover (the menu's "Give back", the hidden sleep control) is a main-actor copy, fed from the
// takeover on the control's actor through its status sink.

@MainActor
final class ControllerTakeoverMirrorTests: ControllerTakeoverTestCase {
    private var model: ControllerStatusModel!

    override func setUp() async throws {
        try await super.setUp()
        model = ControllerStatusModel(control: control, takeover: takeover)
        await settle(0)
        await activate()
    }

    func testAChangedControllerShowsGiveBackAndHidesSleepUntilItIsPutBack() async throws {
        XCTAssertFalse(model.showsGiveBack)
        XCTAssertFalse(model.isChanged)
        XCTAssertFalse(model.sleepControlHidden)
        let lease = try await beginLease()
        let result = await lease.perform(.softwareMode)
        XCTAssertTrue(result.isOK)
        await settle(0)
        XCTAssertTrue(model.isChanged)
        XCTAssertTrue(model.showsGiveBack)
        XCTAssertTrue(model.sleepControlHidden)
        XCTAssertFalse(model.externallyChanged)
        let back = await lease.restore()
        XCTAssertTrue(back.ok)
        await settle(0)
        XCTAssertFalse(model.isChanged)
        XCTAssertFalse(model.showsGiveBack)
        XCTAssertFalse(model.sleepControlHidden)
        await lease.end()
    }

    func testTheFileOfADeadCopyOffersGiveBackUntilTheLaunchRestoreHasRun() async throws {
        let lease = try await beginLease()
        _ = await lease.perform(.softwareMode)
        await lease.end()                                    // ends with the controller changed: restored by the guard
        await settle(2)
        // A second change that is left in the file by a copy of this app that died.
        await deactivate()
        try writeFile(pid: 555, state: ControllerChangeState(softwareMode: true))
        takeover = await makeTakeover()
        model = ControllerStatusModel(control: control, takeover: takeover)
        await settle(0)
        XCTAssertTrue(model.showsGiveBack, "the file of a dead process waits to be given back")
        XCTAssertTrue(model.sleepControlHidden)
        XCTAssertFalse(model.externallyChanged)
        await setActive(true)
        await settle(2)
        XCTAssertTrue(device.hardwareMode)
        XCTAssertFalse(model.showsGiveBack, "the launch restore put it back")
    }

    func testAnotherLiveCopyHidesSleepButOffersNoGiveBack() async throws {
        alivePids = [777]
        try writeFile(pid: 777, state: ControllerChangeState(softwareMode: true))
        takeover = await makeTakeover()
        model = ControllerStatusModel(control: control, takeover: takeover)
        await settle(0)
        XCTAssertTrue(model.externallyChanged)
        XCTAssertTrue(model.sleepControlHidden)
        XCTAssertFalse(model.showsGiveBack, "the other copy owns it")
        model.giveBack()
        await settle(1)
        XCTAssertEqual(device.frames.count, 0, "nothing is sent to a controller another copy holds")
    }

    func testGiveBackFromTheMenuRestoresWhatThisCopyChanged() async throws {
        let lease = try await beginLease()
        _ = await lease.perform(.softwareMode)
        await settle(0)
        XCTAssertTrue(model.showsGiveBack)
        model.giveBack()
        await settle(2)
        XCTAssertTrue(device.hardwareMode)
        XCTAssertFalse(model.showsGiveBack)
        XCTAssertFalse(model.isChanged)
    }
}
