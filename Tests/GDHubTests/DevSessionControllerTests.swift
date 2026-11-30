import XCTest
@testable import GDHub

/// K2, the shell: `DevSession` on a fake controller (the takeover tests' fake channel and clock), in-app mode, a private folder
/// for templates and reports. Never the owner's data folder. The session is on the main actor and the takeover on the control's
/// actor, so what a test reads of the takeover or a lease goes through `await` (the helpers below); a call the session made
/// into the lease is awaited with `session.waitForLeaseCalls()` before the test looks at its effect.
@MainActor
final class DevSessionControllerTests: ControllerTakeoverTestCase {
    private var work: URL!
    private var sessions: [DevSession] = []
    /// The session holds its device weakly.
    private var devices: [EnvisionProDevice] = []

    override func setUp() async throws {
        try await super.setUp()
        work = try XCTUnwrap(MappingStore.testSupportDirectory).appendingPathComponent("session-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        await activate()
    }

    override func tearDown() async throws {
        for s in sessions { s.shutDown() }
        sessions = []
        devices = []
        try? FileManager.default.removeItem(at: work)
        try await super.tearDown()
    }

    // MARK: Reading the takeover from the main actor

    private func expectChanged(_ on: Bool, _ message: String = "", line: UInt = #line) async {
        let changed = await takeover.isChanged
        XCTAssertEqual(changed, on, message, line: line)
    }

    private func expectNoLease(_ message: String = "", line: UInt = #line) async {
        let lease = await takeover.lease
        XCTAssertNil(lease, message, line: line)
    }

    private func currentLease(line: UInt = #line) async throws -> ControllerLease {
        let lease = await takeover.lease
        return try XCTUnwrap(lease, line: line)
    }

    private func beginOther(_ owner: String) async throws -> ControllerLease {
        let lease = await takeover.begin(owner: owner)
        return try XCTUnwrap(lease)
    }

    private func expectConsent(_ lease: ControllerLease, _ on: Bool, _ message: String = "", line: UInt = #line) async {
        let given = await lease.hasConsent
        XCTAssertEqual(given, on, message, line: line)
    }

    /// The base's settle, then every lease call the sessions made so far (they chain on the main actor and each one hops to the
    /// control's actor), until nothing moves.
    override func settle(_ seconds: TimeInterval = 1) async {
        await super.settle(seconds)
        for _ in 0..<4 {
            for s in sessions { await s.waitForLeaseCalls() }
            await super.settle(0)
        }
    }

    // MARK: Fixtures

    private var reports: URL { work.appendingPathComponent("reports", isDirectory: true) }

    private func reportFiles() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: reports, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
    }

    private func consentStep() -> DevStep {
        var s = DevStep(id: "consent", kind: .ask, title: "This test changes the controller. Go on?")
        s.consent = true
        return s
    }

    private func askStep(_ id: String = "q", ops: [DevControllerOpSpec]? = nil) -> DevStep {
        var s = DevStep(id: id, kind: .ask, title: "Which light is lit?")
        var e = DevExpect(); e.choices = .list(["Yes", "No"]); s.expect = e
        s.controller = ops
        return s
    }

    private func powerStep() -> DevStep { DevStep(id: "power", kind: .power, title: "Switch the controller off, then on") }

    private func makeSession(_ steps: [DevStep], runnable: Bool = true, underHold: Bool? = nil,
                             requires: DevTemplateRequires? = nil) throws -> DevSession {
        let templates = work.appendingPathComponent("templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templates, withIntermediateDirectories: true)
        try DevTemplate(id: "ctl-session", title: "Controller session", underHold: underHold, requires: requires, steps: steps).encoded()
            .write(to: templates.appendingPathComponent("ctl-session.json"))
        let envision = EnvisionProDevice(layout: ControlLayout.loadFromBundle(), store: MappingStore(url: work.appendingPathComponent("mapping.json")))
        envision.takeoverForDeveloper = takeover
        devices.append(envision)
        let plist = work.appendingPathComponent("agent.plist")
        FileManager.default.createFile(atPath: plist.path, contents: Data("x".utf8))
        let shell = FakeShell()
        shell.respond = { _ in (0, LaunchctlSamples.running) }
        let driver = DriverManager(mode: .inApp, dext: RecordingDext(), agent: EngineAgent(shell: shell, installedPlistURL: plist),
                                   embeddedBuild: "17", arguments: [])
        let defaults = UserDefaults(suiteName: "gdhub-session-test-\(UUID().uuidString)")!
        let session = DevSession(device: envision, driver: driver, reader: VirtualPadReader(),
                                 pathControl: DevInputPathControl(defaults: defaults, markerURL: work.appendingPathComponent("marker.json")),
                                 defaults: defaults, templateFolder: templates, reportDirectory: reports)
        session.selectedTemplateID = "ctl-session"
        sessions.append(session)
        if runnable { XCTAssertNil(session.startBlockReason, "the template must be runnable: \(session.templateProblems)") }
        return session
    }

    private var writeOps: [DevControllerOpSpec] { [DevControllerOpSpec(op: "softwareMode"), DevControllerOpSpec(op: "lights", all: "#ff00ff")] }

    // MARK: Begin

    func testStartIsRefusedWithTheGuardsReasonWhileAnotherRunHoldsTheController() async throws {
        let session = try makeSession([consentStep(), askStep(ops: writeOps)])
        let other = try await beginOther("another run")
        session.start()
        await session.waitForStart()
        XCTAssertFalse(session.isRunning)
        XCTAssertFalse(session.isStarting)
        XCTAssertEqual(session.hint, "Another run already holds the controller")
        let holder = await takeover.lease
        XCTAssertTrue(holder === other, "the other run keeps its hold")
        await other.end()

        // Another copy of the app has changed the controller.
        alivePids = [7777]
        try writeFile(pid: 7777, state: ControllerChangeState(softwareMode: true))
        session.start()
        await session.waitForStart()
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.hint, "Another copy of GDHub has changed the controller")
        await expectNoLease()
        XCTAssertEqual(device.frames.count, 0, "nothing was sent")
    }

    func testAnUnmetMappingRequirementBlocksStartAndNamesWhatToSet() async throws {
        var needy = askStep("needy")
        var req = DevRequires(); req.mapping = ["g1": "y"]; needy.requires = req
        let session = try makeSession([consentStep(), needy, askStep(ops: [DevControllerOpSpec(op: "readMode")])], runnable: false)
        XCTAssertEqual(session.startBlockReason, "Needs G1 → Y: set it in Mapping first (leave Developer mode, press Mapping, pick, Done)")
        session.start()
        await session.waitForStart()
        XCTAssertFalse(session.isRunning)
        await expectNoLease("no lease was taken")
    }

    // MARK: Row 21: a run under the hold

    private func holdStatus(_ state: HoldReadout.State, lapsesTotal: Int = 0, setUps: Int) -> HoldReadout {
        var r = HoldReadout()
        r.setting = true
        r.state = state
        r.lapsesTotal = lapsesTotal
        r.setUpsTotal = setUps
        return r
    }

    func testATemplateThatNeedsTheHoldIsRefusedInTheBarWithItsReasonAndNoLeaseIsTaken() async throws {
        let session = try makeSession([askStep("q")], runnable: false, requires: DevTemplateRequires(hold: true))
        // In-app mode has no engine and so no hold, whatever the mirror says.
        XCTAssertEqual(session.startBlockReason,
                       "This test needs GDHub to hold the controller, which only the installed app with its background engine does.")
        let envision = try XCTUnwrap(devices.last)
        envision.noteHold(holdStatus(.held, setUps: 1))
        XCTAssertNotNil(session.startBlockReason)
        session.start()
        await session.waitForStart()
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.hint, session.startBlockReason)
        await expectNoLease()
        // The same template without the requirement starts.
        let plain = try makeSession([askStep("q")], runnable: true)
        XCTAssertNil(plain.startBlockReason)
    }

    func testARunUnderTheHoldTakesNoLeaseSurvivesThePowerCycleAndKeepsTheHoldsStatusPerStep() async throws {
        let session = try makeSession([askStep("q"), powerStep(), askStep("after")], underHold: true)
        let envision = try XCTUnwrap(devices.last)
        controllerUp(envision)
        envision.noteHold(holdStatus(.held, setUps: 1))
        session.start()
        await session.waitForStart()
        XCTAssertTrue(session.isRunning)
        XCTAssertFalse(session.usesController, "no controller ops: no lease")
        await expectNoLease("the run does not take the controller's channel: the hold keeps it")
        session.answer("Yes")
        XCTAssertEqual(session.currentStepIndexForTest, 1)
        controllerDown(envision)
        envision.noteHold(holdStatus(.off, setUps: 1))
        envision.noteHold(holdStatus(.settingUp, lapsesTotal: 1, setUps: 2))
        controllerUp(envision)
        XCTAssertEqual(session.currentStepIndexForTest, 2)
        XCTAssertTrue(session.isRunning, "the power cycle in the owner's own step does not end the run")
        envision.noteHold(holdStatus(.held, lapsesTotal: 1, setUps: 2))
        session.answer("Yes")
        await settle(2)
        XCTAssertFalse(session.isRunning)
        let report = try XCTUnwrap(session.lastReport)
        XCTAssertTrue(report.complete)
        XCTAssertNil(report.header.controllerChanged)
        func hold(_ i: Int) -> DevAttemptHold? { report.steps[i].attempts.last?.hold }
        XCTAssertEqual(hold(0)?.atStart?.state, "held")
        XCTAssertEqual(hold(0)?.atStart?.setUps, 1)
        XCTAssertEqual(hold(0)?.atEnd?.setUps, 1)
        XCTAssertEqual(hold(1)?.atStart?.setUps, 1)
        XCTAssertEqual(hold(1)?.atEnd?.state, "settingUp")
        XCTAssertEqual(hold(1)?.atEnd?.setUps, 2)
        XCTAssertEqual(hold(1)?.atEnd?.lapsesTotal, 1)
        XCTAssertEqual(hold(2)?.atStart?.state, "settingUp")
        XCTAssertEqual(hold(2)?.atEnd?.state, "held")
        await expectNoLease()
        XCTAssertEqual(device.frames.count, 0, "nothing was sent to the controller")
    }

    func testAnOrdinaryRunKeepsNoHoldRecord() async throws {
        let session = try makeSession([askStep("q")])
        let envision = try XCTUnwrap(devices.last)
        envision.noteHold(holdStatus(.held, setUps: 1))
        session.start()
        await session.waitForStart()
        session.answer("Yes")
        await settle(1)
        let report = try XCTUnwrap(session.lastReport)
        XCTAssertNil(report.steps[0].attempts.last?.hold)
    }

    // MARK: Consent

    func testConsentIsGrantedOnlyByGoOnAndStopSendsNothing() async throws {
        let session = try makeSession([consentStep(), askStep(ops: writeOps)])
        session.start()
        await session.waitForStart()
        XCTAssertTrue(session.isRunning)
        let lease = try await currentLease()
        await expectConsent(lease, false)
        XCTAssertEqual(session.ask?.isConsent, true)
        XCTAssertEqual(session.ask?.choices, ["Go on", "Stop"])
        XCTAssertTrue(session.usesController)

        session.answer("Yes")                   // not one of its buttons
        session.skip()                          // Skip on the consent ask is Stop
        await expectConsent(lease, false)
        XCTAssertFalse(session.isRunning)
        await session.waitForLeaseCalls()
        await expectNoLease("the lease is given up when the run ends")
        await settle()
        XCTAssertEqual(device.frames.count, 0, "nothing was sent to the controller")
        XCTAssertEqual(device.mode, 1)

        // Stop (the button) and Esc do the same.
        session.start()
        await session.waitForStart()
        let second = try await currentLease()
        session.answer("Stop")
        await expectConsent(second, false)
        XCTAssertFalse(session.isRunning)
        session.start()
        await session.waitForStart()
        let third = try await currentLease()
        session.stop()
        await expectConsent(third, false)
        await settle()
        XCTAssertEqual(device.frames.count, 0)
    }

    func testGoOnLetsTheOpsThroughAndTheRunEndsWithTheControllerPutBack() async throws {
        let session = try makeSession([consentStep(), askStep(ops: writeOps)])
        session.start()
        await session.waitForStart()
        let lease = try await currentLease()
        session.answer("Go on")
        await session.waitForLeaseCalls()
        await expectConsent(lease, true)
        await settle(2)
        XCTAssertTrue(device.trace.contains("set mode 2"), "\(device.trace)")
        XCTAssertTrue(device.trace.contains("write 0"), "\(device.trace)")
        XCTAssertFalse(device.hardwareMode, "the controller is in software mode while the question is open")
        XCTAssertEqual(session.ask?.choices, ["Yes", "No"])
        await expectChanged(true)

        session.answer("Yes")
        XCTAssertTrue(session.isRestoring, "the report waits for the restore")
        XCTAssertTrue(reportFiles().isEmpty)
        await settle(2)
        XCTAssertFalse(session.isRunning)
        XCTAssertTrue(device.hardwareMode)
        await expectChanged(false)
        await expectNoLease()
        let report = try XCTUnwrap(session.lastReport)
        XCTAssertTrue(report.complete)
        XCTAssertEqual(report.header.controllerChanged, false)
        XCTAssertEqual(report.header.restore?.ok, true)
        XCTAssertEqual(reportFiles().count, 1)
        let ops = report.steps[1].attempts.last?.controller
        XCTAssertEqual(ops?.map(\.op), ["softwareMode", "lights"])
        XCTAssertEqual(ops?.map(\.status), [0, 0])
        XCTAssertEqual(report.steps[1].attempts.last?.answer, "Yes")
        XCTAssertTrue(session.hint?.contains("Controller put back") == true, session.hint ?? "nil")
    }

    func testLightRewriteAndAKeepLightsRestoreRunThroughTheSession() async throws {
        let first = askStep("colour", ops: writeOps + [DevControllerOpSpec(op: "lightRewrite", seconds: 5)])
        let second = askStep("open", ops: [DevControllerOpSpec(op: "lightRewrite"), DevControllerOpSpec(op: "restore", keepLights: true)])
        let third = askStep("closed", ops: [DevControllerOpSpec(op: "restore")])
        let session = try makeSession([consentStep(), first, second, third])
        session.start()
        await session.waitForStart()
        session.answer("Go on")
        await settle(2)
        XCTAssertTrue(device.trace.contains("write 0"), "\(device.trace)")
        device.clearLog()
        await clock.advance(11)
        XCTAssertEqual(device.trace.filter { $0 == "write 0" }.count, 2, "the colour is sent again at 5 s and 10 s: \(device.trace)")
        session.answer("Yes")
        await settle(2)
        XCTAssertTrue(device.hardwareMode, "the controller has its own mode back")
        XCTAssertNotNil(device.openHandles[0], "and the lights handle is still open (keepLights)")
        await expectChanged(false)
        session.answer("Yes")
        await settle(2)
        XCTAssertNil(device.openHandles[0], "the next restore closes it")
        session.answer("No")
        await settle(2)
        XCTAssertFalse(session.isRunning)
        let report = try XCTUnwrap(session.lastReport)
        XCTAssertTrue(report.complete)
        XCTAssertEqual(report.header.controllerChanged, false)
        XCTAssertEqual(report.header.restore?.ok, true)
        let opened = try XCTUnwrap(report.steps[1].attempts.last?.controller)
        XCTAssertEqual(opened.map(\.op), ["softwareMode", "lights", "lightRewrite"])
        XCTAssertEqual(opened.last?.note, "every 5 s")
        let kept = try XCTUnwrap(report.steps[2].attempts.last?.controller)
        XCTAssertEqual(kept.map(\.op), ["lightRewrite", "restore"])
        XCTAssertEqual(kept[0].note, "off; 2 rewrites, 0 refused")
        XCTAssertEqual(kept[1].status, 0)
        XCTAssertEqual(kept[1].raw, ["mode: the controller's own; lights handle left open"])
        let closed = try XCTUnwrap(report.steps[3].attempts.last?.controller)
        XCTAssertEqual(closed[0].raw?.first?.contains("lights handle closed (left open before)"), true)
    }

    func testARefusedWriteEndsTheRunAndGivesTheControllerBack() async throws {
        device.refuseSoftwareMode = true
        let session = try makeSession([consentStep(), askStep(ops: writeOps), askStep("never")])
        session.start()
        await session.waitForStart()
        session.answer("Go on")
        await settle(3)
        XCTAssertFalse(session.isRunning)
        let report = try XCTUnwrap(session.lastReport)
        XCTAssertFalse(report.complete)
        XCTAssertEqual(report.steps.map(\.stepId), ["consent", "q"])
        XCTAssertEqual(report.steps[1].attempts.last?.verdict, .fail("the controller did not accept: softwareMode (status 9)"))
        XCTAssertEqual(report.steps[1].attempts.last?.controller?.count, 1, "the lights were not tried after a refused software mode")
        XCTAssertFalse(device.trace.contains { $0.hasPrefix("write") })
        XCTAssertTrue(device.hardwareMode)
        await expectChanged(false)
    }

    // MARK: Back

    func testBackIsOfferedAndRedoesTheOpsOfTheStepItLandsOn() async throws {
        let read = DevControllerOpSpec(op: "readMode")
        let session = try makeSession([consentStep(), askStep("one", ops: writeOps), askStep("two", ops: [read])])
        session.start()
        await session.waitForStart()
        XCTAssertTrue(session.usesController)
        XCTAssertFalse(session.canGoToPreviousStep, "nothing before the consent ask")
        session.answer("Go on")
        await settle(2)
        XCTAssertTrue(session.canGoToPreviousStep, "Back is there for a run with ops")
        session.answer("Yes")
        await settle(2)
        XCTAssertEqual(session.currentStepIndexForTest, 2)
        let writesBefore = device.count("write 0")
        XCTAssertEqual(writesBefore, 1)
        session.back()
        await settle(2)
        XCTAssertEqual(session.currentStepIndexForTest, 1)
        XCTAssertEqual(device.count("write 0"), writesBefore + 1, "the lights of that step were set again: \(device.trace)")
        XCTAssertEqual(session.ask?.choices, ["Yes", "No"])
        XCTAssertFalse(device.hardwareMode, "Back put it back, then made step one's changes again")
        await expectChanged(true)
        XCTAssertTrue(session.isRunning)
        session.answer("No")
        await settle(2)
        XCTAssertEqual(session.currentStepIndexForTest, 2)
        session.answer("Yes")
        await settle(2)
        XCTAssertFalse(session.isRunning)
        let report = try XCTUnwrap(session.lastReport)
        XCTAssertTrue(report.complete)
        XCTAssertEqual(report.steps[1].attempts.filter { !$0.superseded }.map(\.answer), ["No"], "the answer given after going back counts")
        XCTAssertTrue(report.notes.contains { $0.contains("went back to step one after the controller had been changed") }, "\(report.notes)")
        XCTAssertTrue(device.hardwareMode)
        // A finished run offers no re-run.
        session.rerun(index: 1)
        XCTAssertFalse(session.isRunning)
    }

    func testBackToTheConsentAskKeepsConsentAndStopThereGivesTheControllerBack() async throws {
        let session = try makeSession([consentStep(), askStep("one", ops: writeOps)])
        session.start()
        await session.waitForStart()
        let lease = try await currentLease()
        session.answer("Go on")
        await settle(2)
        await expectChanged(true)
        session.back()
        await settle(2)
        XCTAssertEqual(session.ask?.isConsent, true, "the question is asked again")
        await expectConsent(lease, true, "consent already given stays given")
        XCTAssertTrue(device.hardwareMode, "Back put the controller back before the question came again")
        await expectChanged(false)
        session.answer("Stop")
        XCTAssertTrue(session.isRestoring)
        await settle(2)
        XCTAssertFalse(session.isRunning)
        XCTAssertTrue(device.hardwareMode)
        await expectChanged(false)
        let report = try XCTUnwrap(session.lastReport)
        XCTAssertFalse(report.complete)
        XCTAssertEqual(report.header.restore?.ok, true)
        XCTAssertEqual(report.header.controllerChanged, false)
    }

    // MARK: Cmd-Q and the restore

    func testCmdQAfterTheGuardsRestoreWritesTheReportWithItsResultAndNoSecondOne() async throws {
        let session = try makeSession([consentStep(), askStep(ops: writeOps), askStep("later")])
        session.start()
        await session.waitForStart()
        session.answer("Go on")
        await settle(2)
        await expectChanged(true)
        // `applicationShouldTerminate`: the gate restores with the reason `quit`, which ends the run through the lease.
        await takeover.restore(reason: .quit)
        XCTAssertFalse(session.isRunning, "the run ended before the restore call returned to the main actor (the lease's hand-over to main is queued ahead of it, and the main queue is FIFO)")
        let files = reportFiles()
        XCTAssertEqual(files.count, 1, "the report is on disk before the app terminates")
        let report = try XCTUnwrap(DevRunReport.decode(try Data(contentsOf: files[0])))
        XCTAssertFalse(report.complete)
        XCTAssertEqual(report.header.restore?.ok, true)
        XCTAssertEqual(report.header.controllerChanged, false)
        XCTAssertTrue(report.notes.contains { $0.contains("the app was quit") }, "\(report.notes)")
        // `willTerminate` follows: nothing left to write.
        session.finishForTermination()
        XCTAssertEqual(reportFiles().count, 1)
    }

    func testCmdQWhenTheRestoreCouldNotFinishWritesTheReportSynchronouslyAsNotConfirmed() async throws {
        let session = try makeSession([consentStep(), askStep(ops: writeOps)])
        session.start()
        await session.waitForStart()
        session.answer("Go on")
        await settle(2)
        await expectChanged(true)
        session.finishForTermination()                 // the 3 s deadline passed: willTerminate with no restore result
        XCTAssertEqual(reportFiles().count, 1, "written before this returns")
        let report = try XCTUnwrap(DevRunReport.decode(try Data(contentsOf: reportFiles()[0])))
        XCTAssertEqual(report.header.restore?.ok, false)
        XCTAssertEqual(report.header.controllerChanged, true)
        XCTAssertTrue(report.notes.contains("the app was quit during the run"))
        XCTAssertFalse(session.isRunning)
    }

    func testThePowerCycleOutsideAPowerStepEndsTheRunAndInsideItDoesNot() async throws {
        let session = try makeSession([consentStep(), askStep(ops: writeOps), powerStep(), askStep("after")])
        session.start()
        await session.waitForStart()
        session.answer("Go on")
        await settle(2)
        XCTAssertEqual(session.ask?.choices, ["Yes", "No"])
        // Outside a power step: the guard restores when the controller is back, and the run ends there.
        device.powerCycle(keyTableSurvives: true)
        await setActive(false)
        await setActive(true)
        await settle(2)
        XCTAssertFalse(session.isRunning)
        let report = try XCTUnwrap(session.lastReport)
        XCTAssertFalse(report.complete)
        XCTAssertTrue(report.notes.contains { $0.contains("the controller was switched off and on") }, "\(report.notes)")
        XCTAssertEqual(report.header.restore?.ok, true)

        // Inside a power step: the guard is told, and the controller coming back is not a reason to restore.
        let again = try makeSession([consentStep(), askStep(ops: writeOps), powerStep(), askStep("after")])
        again.start()
        await again.waitForStart()
        again.answer("Go on")
        await settle(2)
        again.answer("Yes")
        XCTAssertEqual(again.currentStepIndexForTest, 2)
        XCTAssertTrue(again.isDialogueStep)
        await setActive(false)
        await setActive(true)
        await settle(2)
        XCTAssertTrue(again.isRunning, "the power cycle in the owner's own step does not end the run")
        XCTAssertFalse(device.hardwareMode, "and nothing was put back behind its back")
        again.stop()
        await settle(2)
        XCTAssertTrue(device.hardwareMode)
    }

    // MARK: The power step through the session (H6's race, 2026-11-29)

    private func controllerUp(_ d: EnvisionProDevice) {
        d.interfaceConnected(usagePage: EnvisionProDevice.gamepadUsagePage, productId: EnvisionProDevice.linkedProductId)
        d.handle(reportID: 6, bytes: GamepadFrame().rawBytes, usagePage: EnvisionProDevice.gamepadUsagePage)
    }

    private func controllerDown(_ d: EnvisionProDevice) {
        d.interfaceDisconnected(usagePage: EnvisionProDevice.gamepadUsagePage)
    }

    /// The run hears that the controller is back before the control channel does (the device's status reaches the session at
    /// once and the channel a main-queue turn and an actor hop later), so the run's power step ends while the channel still has
    /// the controller off. That "active" is the end of the owner's own power cycle, not a reason to restore; the next cycle is.
    /// The order is forced here: the session's lease calls are awaited before the channel is told.
    func testAPowerStepThatEndsBeforeTheChannelHearsTheControllerIsBackDoesNotRestoreAndTheNextCycleDoes() async throws {
        let session = try makeSession([consentStep(), askStep(ops: writeOps), powerStep(), askStep("after")])
        let envision = try XCTUnwrap(devices.last)
        controllerUp(envision)
        session.start()
        await session.waitForStart()
        session.answer("Go on")
        await settle(2)
        session.answer("Yes")
        await settle(2)
        XCTAssertEqual(session.currentStepIndexForTest, 2)
        XCTAssertTrue(session.isDialogueStep, "the power step is open")

        controllerDown(envision)
        await deactivate()
        await settle()
        controllerUp(envision)                         // the run hears it first: its power step ends
        await session.waitForLeaseCalls()              // and the guard is told the step is over, the channel still has it off
        XCTAssertEqual(session.currentStepIndexForTest, 3, "the power step ended")
        await setActive(true)                          // now the channel hears it
        await settle(2)
        XCTAssertTrue(session.isRunning, "the owner's own power cycle does not end the run")
        XCTAssertFalse(device.hardwareMode, "and nothing was put back behind its back")
        await expectChanged(true)

        // The next cycle is nobody's step: the guard restores and the run ends.
        controllerDown(envision)
        await deactivate()
        await settle()
        controllerUp(envision)
        await setActive(true)
        await settle(2)
        XCTAssertFalse(session.isRunning)
        let report = try XCTUnwrap(session.lastReport)
        XCTAssertFalse(report.complete)
        XCTAssertTrue(report.notes.contains { $0.contains("the controller was switched off and on") }, "\(report.notes)")
        XCTAssertEqual(report.header.restore?.ok, true)
        XCTAssertTrue(device.hardwareMode)
    }

    // MARK: Starting

    func testAStartWaitsForTheGuardAndANewStartMeanwhileIsRefused() async throws {
        let session = try makeSession([consentStep(), askStep(ops: writeOps)])
        session.start()
        XCTAssertTrue(session.isStarting, "the guard is on its own actor: the answer comes later")
        XCTAssertEqual(session.hint, "Starting…")
        XCTAssertFalse(session.canStart)
        XCTAssertFalse(session.isRunning)
        session.start()                                // a second click while the first is pending
        await session.waitForStart()
        XCTAssertFalse(session.isStarting)
        XCTAssertTrue(session.isRunning)
        XCTAssertNil(session.hint)
        let first = try await currentLease()
        session.stop()
        await settle(2)
        XCTAssertFalse(session.isRunning)
        await expectNoLease()
        _ = first
    }

    /// A session that is shut down while its start is pending gives the lease back at once.
    func testAStartThatIsOvertakenByShutDownGivesTheLeaseBack() async throws {
        let session = try makeSession([consentStep(), askStep(ops: writeOps)])
        session.start()
        session.shutDown()
        await session.waitForStart()
        await settle()
        XCTAssertFalse(session.isRunning)
        XCTAssertFalse(session.isStarting)
        await expectNoLease("the lease taken for the run that never began is ended")
    }
}

private extension DevSession {
    var currentStepIndexForTest: Int? { currentStepIndex }
}
