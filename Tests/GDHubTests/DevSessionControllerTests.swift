import XCTest
@testable import GDHub

/// K2, the shell: `DevSession` on a fake controller (the takeover tests' fake channel and clock), in-app mode, a private folder
/// for templates and reports. Never the owner's data folder.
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

    private func makeSession(_ steps: [DevStep], runnable: Bool = true) throws -> DevSession {
        let templates = work.appendingPathComponent("templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templates, withIntermediateDirectories: true)
        try DevTemplate(id: "ctl-session", title: "Controller session", steps: steps).encoded()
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
        let other = try XCTUnwrap(takeover.begin(owner: "another run"))
        session.start()
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.hint, "Another run already holds the controller")
        XCTAssertTrue(takeover.lease === other, "the other run keeps its hold")
        other.end()

        // Another copy of the app has changed the controller.
        alivePids = [7777]
        try writeFile(pid: 7777, state: ControllerChangeState(softwareMode: true))
        session.start()
        XCTAssertFalse(session.isRunning)
        XCTAssertEqual(session.hint, "Another copy of GDHub has changed the controller")
        XCTAssertNil(takeover.lease)
        XCTAssertEqual(device.frames.count, 0, "nothing was sent")
    }

    func testAnUnmetMappingRequirementBlocksStartAndNamesWhatToSet() throws {
        var needy = askStep("needy")
        var req = DevRequires(); req.mapping = ["g1": "y"]; needy.requires = req
        let session = try makeSession([consentStep(), needy, askStep(ops: [DevControllerOpSpec(op: "readMode")])], runnable: false)
        XCTAssertEqual(session.startBlockReason, "Needs G1 → Y: set it in Mapping first (leave Developer mode, press Mapping, pick, Done)")
        session.start()
        XCTAssertFalse(session.isRunning)
        XCTAssertNil(takeover.lease, "no lease was taken")
    }

    // MARK: Consent

    func testConsentIsGrantedOnlyByGoOnAndStopSendsNothing() async throws {
        let session = try makeSession([consentStep(), askStep(ops: writeOps)])
        session.start()
        XCTAssertTrue(session.isRunning)
        let lease = try XCTUnwrap(takeover.lease)
        XCTAssertFalse(lease.hasConsent)
        XCTAssertEqual(session.ask?.isConsent, true)
        XCTAssertEqual(session.ask?.choices, ["Go on", "Stop"])
        XCTAssertTrue(session.usesController)

        session.answer("Yes")                   // not one of its buttons
        session.skip()                          // Skip on the consent ask is Stop
        XCTAssertFalse(lease.hasConsent)
        XCTAssertFalse(session.isRunning)
        XCTAssertNil(takeover.lease, "the lease is given up when the run ends")
        await settle()
        XCTAssertEqual(device.frames.count, 0, "nothing was sent to the controller")
        XCTAssertEqual(device.mode, 1)

        // Stop (the button) and Esc do the same.
        session.start()
        let second = try XCTUnwrap(takeover.lease)
        session.answer("Stop")
        XCTAssertFalse(second.hasConsent)
        XCTAssertFalse(session.isRunning)
        session.start()
        let third = try XCTUnwrap(takeover.lease)
        session.stop()
        XCTAssertFalse(third.hasConsent)
        await settle()
        XCTAssertEqual(device.frames.count, 0)
    }

    func testGoOnLetsTheOpsThroughAndTheRunEndsWithTheControllerPutBack() async throws {
        let session = try makeSession([consentStep(), askStep(ops: writeOps)])
        session.start()
        let lease = try XCTUnwrap(takeover.lease)
        session.answer("Go on")
        XCTAssertTrue(lease.hasConsent)
        await settle(2)
        XCTAssertTrue(device.trace.contains("set mode 2"), "\(device.trace)")
        XCTAssertTrue(device.trace.contains("write 0"), "\(device.trace)")
        XCTAssertFalse(device.hardwareMode, "the controller is in software mode while the question is open")
        XCTAssertEqual(session.ask?.choices, ["Yes", "No"])
        XCTAssertTrue(takeover.isChanged)

        session.answer("Yes")
        XCTAssertTrue(session.isRestoring, "the report waits for the restore")
        XCTAssertTrue(reportFiles().isEmpty)
        await settle(2)
        XCTAssertFalse(session.isRunning)
        XCTAssertTrue(device.hardwareMode)
        XCTAssertFalse(takeover.isChanged)
        XCTAssertNil(takeover.lease)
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
        XCTAssertFalse(takeover.isChanged)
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
        XCTAssertFalse(takeover.isChanged)
    }

    // MARK: Back

    func testBackIsOfferedAndRedoesTheOpsOfTheStepItLandsOn() async throws {
        let read = DevControllerOpSpec(op: "readMode")
        let session = try makeSession([consentStep(), askStep("one", ops: writeOps), askStep("two", ops: [read])])
        session.start()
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
        XCTAssertTrue(takeover.isChanged)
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
        let lease = try XCTUnwrap(takeover.lease)
        session.answer("Go on")
        await settle(2)
        XCTAssertTrue(takeover.isChanged)
        session.back()
        await settle(2)
        XCTAssertEqual(session.ask?.isConsent, true, "the question is asked again")
        XCTAssertTrue(lease.hasConsent, "consent already given stays given")
        XCTAssertTrue(device.hardwareMode, "Back put the controller back before the question came again")
        XCTAssertFalse(takeover.isChanged)
        session.answer("Stop")
        XCTAssertTrue(session.isRestoring)
        await settle(2)
        XCTAssertFalse(session.isRunning)
        XCTAssertTrue(device.hardwareMode)
        XCTAssertFalse(takeover.isChanged)
        let report = try XCTUnwrap(session.lastReport)
        XCTAssertFalse(report.complete)
        XCTAssertEqual(report.header.restore?.ok, true)
        XCTAssertEqual(report.header.controllerChanged, false)
    }

    // MARK: Cmd-Q and the restore

    func testCmdQAfterTheGuardsRestoreWritesTheReportWithItsResultAndNoSecondOne() async throws {
        let session = try makeSession([consentStep(), askStep(ops: writeOps), askStep("later")])
        session.start()
        session.answer("Go on")
        await settle(2)
        XCTAssertTrue(takeover.isChanged)
        // `applicationShouldTerminate`: the gate restores with the reason `quit`, which ends the run through the lease.
        await takeover.restore(reason: .quit)
        XCTAssertFalse(session.isRunning, "the run ended synchronously with the restore")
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
        session.answer("Go on")
        await settle(2)
        XCTAssertTrue(takeover.isChanged)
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
        session.answer("Go on")
        await settle(2)
        XCTAssertEqual(session.ask?.choices, ["Yes", "No"])
        // Outside a power step: the guard restores when the controller is back, and the run ends there.
        device.powerCycle(keyTableSurvives: true)
        await control.statusChanged(.disconnected)
        await control.statusChanged(.active)
        await settle(2)
        XCTAssertFalse(session.isRunning)
        let report = try XCTUnwrap(session.lastReport)
        XCTAssertFalse(report.complete)
        XCTAssertTrue(report.notes.contains { $0.contains("the controller was switched off and on") }, "\(report.notes)")
        XCTAssertEqual(report.header.restore?.ok, true)

        // Inside a power step: the guard is told, and the controller coming back is not a reason to restore.
        let again = try makeSession([consentStep(), askStep(ops: writeOps), powerStep(), askStep("after")])
        again.start()
        again.answer("Go on")
        await settle(2)
        again.answer("Yes")
        XCTAssertEqual(again.currentStepIndexForTest, 2)
        XCTAssertTrue(again.isDialogueStep)
        await control.statusChanged(.disconnected)
        await control.statusChanged(.active)
        await settle(2)
        XCTAssertTrue(again.isRunning, "the power cycle in the owner's own step does not end the run")
        XCTAssertFalse(device.hardwareMode, "and nothing was put back behind its back")
        again.stop()
        await settle(2)
        XCTAssertTrue(device.hardwareMode)
    }
}

private extension DevSession {
    var currentStepIndexForTest: Int? { currentStepIndex }
}
