import XCTest
@testable import GDHub

/// The listening step kind in the run core (docs/plans/omega-plan.md §8, sub-step O1d): the ready gate, the window, the noise mask,
/// "No press seen", what an attempt stores, the questions of a listening run, Back / Skip / Pause / Stop / Continue, and a run shaped like
/// the plan's "Off, on, sleep and wake". A scripted clock and a synthetic stream; nothing is read from a device.
final class DevListeningCoreTests: XCTestCase {
    private typealias F = ListenFixtures

    private func hex(_ b: [UInt8]) -> String { DevRawReport.hex(b) }

    // MARK: The gate

    func testAListenStepWaitsForTheReceiverAndItsReportsThenRecordsItsWindow() throws {
        let rig = ListenRig()
        rig.start(F.template([F.listen("l", seconds: 2)]), attach: false)
        XCTAssertEqual(rig.core.state, .step(index: 0, phase: .ready))
        XCTAssertTrue(rig.core.isListening)
        rig.streaming = false
        rig.advance(300)
        XCTAssertEqual(rig.phase, .ready)
        XCTAssertTrue(try XCTUnwrap(rig.instruction).detail.contains("Waiting for the receiver: no listed device is plugged in"), rig.instruction?.detail ?? "")
        rig.attach(F.interface(src: 0))
        rig.advance(300)
        XCTAssertEqual(rig.phase, .ready, "an interface, but no report yet")
        XCTAssertTrue(try XCTUnwrap(rig.instruction).detail.contains("Waiting for the receiver's reports"))
        XCTAssertEqual(rig.liveListen?.waiting, "Waiting for the receiver's reports")
        rig.streaming = true
        rig.advance(20)
        XCTAssertEqual(rig.phase, .window, "reports within 250 ms open the window")
        rig.advance(2100)
        XCTAssertEqual(rig.core.state, .finished)
        let a = try XCTUnwrap(rig.attempt(0))
        XCTAssertEqual(a.verdict, .recorded("0 presses, 0 bytes changed besides presses, 250 reports/s"))
        XCTAssertEqual(a.metrics.detail, "0 presses, 0 bytes changed besides presses, 250 reports/s")
        XCTAssertEqual(a.windowEndNs - a.windowStartNs, 2_000_000_000)
        XCTAssertEqual(a.deviceReports?.count, 1, "the receiver repeating one report: only the first is kept")
        XCTAssertEqual(a.deviceSummary?.first?.reports, rig.core.results[0][0]?.attempts.last?.metrics.framesSeen)
    }

    func testTheGateAsksNothingOfThePadOrThePathOrTheControllersState() {
        let rig = ListenRig()
        // No `controllerActive`, no `status`, no `readerMatched` is ever sent: a listening run needs none of them.
        rig.start(F.template([F.listen("l", seconds: 1)]))
        rig.advance(100)
        XCTAssertEqual(rig.phase, .window)
        XCTAssertFalse((rig.instruction?.detail ?? "").localizedCaseInsensitiveContains("controller"))
        XCTAssertFalse((rig.instruction?.detail ?? "").localizedCaseInsensitiveContains("pad"))
    }

    func testReadySecondsHoldBackTheGoLikeAnyOtherStep() {
        let rig = ListenRig()
        rig.start(F.template([F.listen("l", seconds: 1, ready: 1)]))
        rig.advance(500)
        XCTAssertEqual(rig.phase, .ready)
        XCTAssertTrue((rig.instruction?.detail ?? "").hasPrefix("Read this first."))
        rig.advance(700)
        XCTAssertEqual(rig.phase, .window)
    }

    func testAQuestionHasNoGate() throws {
        let rig = ListenRig()
        // The receiver is not even plugged in: a question may be about exactly that.
        rig.start(F.template([F.ask("q", seconds: 2)]), attach: false)
        XCTAssertEqual(rig.core.state, .step(index: 0, phase: .ask))
        rig.streaming = false
        rig.advance(500)
        rig.send(.answer("Nothing changed"))
        XCTAssertEqual(rig.core.state, .finished)
        let a = try XCTUnwrap(rig.attempt(0))
        XCTAssertEqual(a.answer, "Nothing changed")
        XCTAssertEqual(a.deviceReports, [], "a question records too, here: nothing arrived")
        XCTAssertEqual(a.deviceSummary, [])
    }

    func testAQuestionRecordsWhatArrivedWhileItWasOpen() throws {
        let rig = ListenRig()
        rig.perReport = { rig, n in rig.current = F.moving(n) }
        rig.start(F.template([F.ask("q", seconds: 2)]))
        rig.advance(1000)
        rig.send(.answer("Something else"))
        let a = try XCTUnwrap(rig.attempt(0))
        XCTAssertEqual(a.deviceSummary?.first?.reports, 250)
        XCTAssertTrue((a.deviceReports?.count ?? 0) >= 20, "motion, every tenth")
        XCTAssertTrue(a.deviceReports?.first.map { $0.t >= 0 && $0.t < 10 } ?? false, "times run from the question's start")
        XCTAssertEqual(try XCTUnwrap(a.answeredMs), 1000, accuracy: 10)
    }

    func testAStreamThatStopsAfterGoWaitsAgainWithoutLosingTheStep() {
        let rig = ListenRig()
        rig.start(F.template([F.listen("l", seconds: 1, noPress: 30)]))
        rig.advance(100)
        XCTAssertEqual(rig.phase, .ready, "waiting for a press, after Go")
        XCTAssertTrue((rig.instruction?.detail ?? "").hasPrefix("Your turn: do it now."))
        rig.streaming = false
        rig.advance(500)
        XCTAssertTrue((rig.instruction?.detail ?? "").contains("Waiting for the receiver's reports"), rig.instruction?.detail ?? "")
        rig.streaming = true
        rig.perReport = { rig, n in if n > 0 { rig.current = F.report(F.button2) } }
        rig.advance(100)
        XCTAssertEqual(rig.phase, .window)
    }

    // MARK: The window, the mask and presses

    func testAHandsStillStepLearnsTheNoiseAndALaterPressStepIgnoresItButSeesAPress() throws {
        let rig = ListenRig()
        rig.perReport = { rig, n in rig.current = F.moving(n) }
        rig.start(F.template([F.listen("still", seconds: 2, learn: true), F.listen("press", seconds: 1, noPress: 30)]))
        rig.advance(100)
        XCTAssertEqual(rig.core.state, .step(index: 0, phase: .window))
        rig.advance(2100)
        let learned = try XCTUnwrap(rig.attempt(0))
        XCTAssertEqual(learned.learnedNoise?.count, 1)
        XCTAssertEqual(learned.learnedNoise?.first?.src, 0)
        XCTAssertEqual(learned.learnedNoise?.first?.id, 1)
        XCTAssertTrue(rig.core.notes.contains { $0.contains("Step still (hands still): bytes") && $0.contains("move by themselves") }, "\(rig.core.notes)")
        // The motion goes on: no window opens, the step waits for a press.
        rig.advance(3000)
        XCTAssertEqual(rig.core.state, .step(index: 1, phase: .ready))
        XCTAssertTrue(rig.liveListen?.whatMoved.contains("move by themselves") == true, rig.liveListen?.whatMoved ?? "")
        XCTAssertTrue(rig.liveListen?.whatMoved.contains("bytes") == true)
        // A press opens it, on that very report.
        rig.perReport = { rig, n in rig.current = F.moving(n, F.button2) }
        rig.advance(40)
        XCTAssertEqual(rig.phase, .window)
        rig.advance(300)
        XCTAssertEqual(rig.liveListen?.whatMoved.hasPrefix("byte 8 bit 5 (Button 2) off → on"), true, rig.liveListen?.whatMoved ?? "")
        rig.advance(800)
        XCTAssertEqual(rig.core.state, .finished)
        let a = try XCTUnwrap(rig.attempt(1))
        guard case .recorded(let text) = a.verdict else { return XCTFail("not recorded") }
        XCTAssertTrue(text.hasPrefix("1 press, "), text)
        // The press report was kept whole, and at time zero (the window opened on it).
        let press = try XCTUnwrap(a.deviceReports?.first { $0.t == 0 })
        let bytes = press.hex.split(separator: " ").compactMap { UInt8($0, radix: 16) }
        XCTAssertEqual(bytes.count, 64)
        XCTAssertEqual(bytes[8] & 0x20, 0x20)
        XCTAssertEqual(press.src, 0)
        XCTAssertEqual(press.id, 1)
        XCTAssertFalse(DevRunCore.noPressRecorded(rig.core.results[0][1], kind: .listen))
    }

    func testAMaskedPressBitDoesNotOpenAWindowAndTheStepEndsWithAFinding() throws {
        let rig = ListenRig()
        // Hands still: a button bit (Button 5) flickers by itself.
        rig.perReport = { rig, n in rig.current = F.moving(n) { if n % 3 == 0 { $0[9] |= 0x01 } } }
        rig.start(F.template([F.listen("still", seconds: 1, learn: true), F.listen("press", seconds: 1, noPress: 2), F.ask("after")]))
        rig.advance(1200)
        XCTAssertEqual(rig.core.state, .step(index: 1, phase: .ready))
        rig.advance(1500)
        XCTAssertEqual(rig.phase, .ready, "the flicker is noise now")
        rig.advance(800)
        XCTAssertEqual(rig.core.state, .step(index: 2, phase: .ask), "No press seen in 2 s: a finding, the run goes on")
        let a = try XCTUnwrap(rig.attempt(1))
        XCTAssertEqual(a.verdict, .recorded("No press seen in 2 s"))
        XCTAssertEqual(a.timedOut, true)
        XCTAssertTrue(DevRunCore.noPressRecorded(rig.core.results[0][1], kind: .listen), "amber, not red and not green")
        XCTAssertNotNil(a.deviceSummary?.first)
    }

    func testAStepWithoutNoPressSecondsRecordsFromItsGoForItsWholeSeconds() throws {
        let rig = ListenRig()
        rig.start(F.template([F.listen("l", seconds: 3)]))
        rig.advance(100)
        XCTAssertEqual(rig.phase, .window, "no press needed to open it")
        rig.perReport = { rig, n in if n > 500 { rig.current = F.report(F.button2) } }
        rig.advance(3200)
        XCTAssertEqual(rig.core.state, .finished)
        let a = try XCTUnwrap(rig.attempt(0))
        XCTAssertEqual(a.windowStartNs, a.readyNs, "the window opens at Go")
        XCTAssertEqual(a.windowEndNs - a.windowStartNs, 3_000_000_000)
        guard case .recorded(let text) = a.verdict else { return XCTFail() }
        XCTAssertTrue(text.hasPrefix("1 press, "), text)
    }

    func testPressesAreKeptWholeAndMotionEveryNthInsideTheCore() throws {
        let rig = ListenRig()
        func made(_ n: Int) -> [UInt8] {
            F.moving(n) { b in
                if (125..<250).contains(n) { b[8] |= 0x20 }
                if (500..<510).contains(n) { b[8] = (b[8] & 0xF0) | 0x01 }
            }
        }
        rig.perReport = { rig, n in rig.current = made(n) }
        rig.start(F.template([F.listen("l", seconds: 4)]))
        rig.advance(4200)
        let a = try XCTUnwrap(rig.attempt(0))
        let reports = try XCTUnwrap(a.deviceReports)
        XCTAssertTrue((100...125).contains(reports.count), "about 25 a second for 4 s, and the presses: \(reports.count)")
        // The four press-class reports are there whole, exactly as they came: Button 2 down and up, the hat to NE and back.
        for n in [125, 250, 500, 510] {
            XCTAssertTrue(reports.contains { $0.hex == hex(made(n)) }, "report \(n) kept whole")
        }
        guard case .recorded(let text) = a.verdict else { return XCTFail() }
        XCTAssertTrue(text.hasPrefix("2 presses, "), text)
        XCTAssertEqual(a.metrics.values["listen.presses"], 2)
    }

    // MARK: Events

    func testADevicePresentAtTheStartLandsInTheFirstStepAsPresentAndIsNotANote() throws {
        let rig = ListenRig()
        rig.start(F.template([F.ask("q1"), F.ask("q2")]), attach: false)
        // The first step opens as the run starts, and the watcher reports what is plugged in right then.
        rig.send(.usbObservation(DevUSBObservation(arrived: true, present: true, vendorId: F.vendorId, productId: F.productId,
                                                   productString: F.productName), tNs: rig.now))
        rig.send(.answer("Not sure"))
        rig.send(.answer("Not sure"))
        let first = try XCTUnwrap(rig.attempt(0)?.usbEvents)
        XCTAssertEqual(first.map(\.event), ["present"])
        XCTAssertEqual(first.first?.productId, DevMatch.hex(F.productId))
        XCTAssertTrue(first.first?.listed == true)
        XCTAssertNil(rig.attempt(1)?.usbEvents, "only the first step gets it")
        XCTAssertFalse(rig.core.notes.contains { $0.contains("USB") })
    }

    func testUSBAndInterfaceEventsAreRecordedInTheOpenStep() throws {
        let rig = ListenRig()
        rig.start(F.template([F.listen("l", seconds: 2)]))
        rig.advance(500)
        rig.detach(0)
        rig.send(.usbObservation(DevUSBObservation(arrived: false, vendorId: F.vendorId, productId: F.productId, productString: "X"), tNs: rig.now))
        rig.advance(300)
        rig.send(.usbObservation(DevUSBObservation(arrived: true, vendorId: F.vendorId, productId: F.otherProductId, productString: "Y",
                                                   bcdDevice: 0x0100, interfaces: [DevUSBInterfaceClass(number: 0, interfaceClass: 3, subClass: 0, interfaceProtocol: 0)]),
                                 tNs: rig.now))
        rig.send(.usbObservation(DevUSBObservation(arrived: true, vendorId: F.vendorId, productId: 0x9999, productString: "Z"), tNs: rig.now))
        rig.attach(F.interface(src: 1, product: F.otherProductId))
        rig.src = 1
        rig.advance(1500)
        let a = try XCTUnwrap(rig.attempt(0))
        XCTAssertEqual(a.interfaceEvents?.map(\.event), ["attached", "detached", "attached"], "the receiver's own attach came with the step")
        XCTAssertEqual(a.usbEvents?.map(\.event), ["left", "arrived", "arrived"])
        XCTAssertEqual(a.usbEvents?.map(\.listed), [true, true, false], "the third is a product the template does not list")
        XCTAssertEqual(a.usbEvents?[1].interfaces.first?.interfaceClass, 3)
        XCTAssertTrue((a.usbEvents?[0].t ?? 0) > 0, "ms from the window start")
        XCTAssertEqual(Set(a.deviceSummary?.map(\.src) ?? []), [0, 1], "both interfaces' reports are summarised")
    }

    func testEventsBetweenStepsGoToTheRunsNotes() {
        let rig = ListenRig()
        rig.start(F.template([F.listen("l", seconds: 2)]))
        rig.advance(300)
        rig.send(.pause)
        rig.send(.usbObservation(DevUSBObservation(arrived: true, vendorId: F.vendorId, productId: F.productId, productString: "X"), tNs: rig.now))
        rig.detach(0)
        XCTAssertTrue(rig.core.notes.contains { $0.contains("USB arrival while no step was open: 1B1C:3A29") }, "\(rig.core.notes)")
        XCTAssertTrue(rig.core.notes.contains { $0.contains("Interface detached while no step was open") })
    }

    // MARK: Back, Skip, Pause, Stop, Continue

    func testBackSkipPauseAndStopWorkAsForOtherTemplates() throws {
        let rig = ListenRig()
        rig.perReport = { rig, n in rig.current = F.moving(n) }
        rig.start(F.template([F.ask("q1"), F.listen("l1", seconds: 4), F.listen("l2", seconds: 4), F.ask("q2")]))
        XCTAssertEqual(rig.core.state, .step(index: 0, phase: .ask))
        rig.send(.answer("Nothing changed"))
        rig.advance(100)
        XCTAssertEqual(rig.core.state, .step(index: 1, phase: .window))
        XCTAssertTrue(rig.core.canGoToPreviousStep)
        // Back early in the window goes to the question before it.
        rig.send(.back)
        XCTAssertEqual(rig.core.state, .step(index: 0, phase: .ask))
        rig.send(.answer("Not sure"))
        rig.advance(100)
        // Pause stops the window (the listen step takes a pause) and Resume starts it again.
        XCTAssertFalse(rig.core.isDialogueStep)
        rig.send(.pause)
        if case .paused(let i, _) = rig.core.state { XCTAssertEqual(i, 1) } else { XCTFail("\(rig.core.state)") }
        rig.send(.resume)
        rig.advance(100)
        XCTAssertEqual(rig.core.state, .step(index: 1, phase: .window))
        XCTAssertEqual(rig.core.results[0][1]?.attempts.first?.superseded, true, "the paused window is kept, superseded")
        XCTAssertNotNil(rig.core.results[0][1]?.attempts.first?.deviceSummary, "and what it heard stays with it")
        // Skip marks the step skipped and goes on.
        rig.send(.skip)
        XCTAssertEqual(rig.core.currentStepIndex, 2)
        XCTAssertEqual(rig.core.results[0][1]?.attempts.last?.verdict, .skipped("by user"))
        rig.advance(1000)
        rig.send(.stop)
        XCTAssertEqual(rig.core.state, .finished)
        let stopped = try XCTUnwrap(rig.core.results[0][2]?.attempts.last)
        XCTAssertEqual(stopped.verdict, .invalid("stopped"))
        XCTAssertNotNil(stopped.deviceSummary, "a stop keeps what was heard so far")
        XCTAssertEqual(rig.reports.count, 1)
        XCTAssertFalse(rig.reports[0].complete)
        XCTAssertEqual(rig.core.unfinishedSteps(), [2, 3], "Continue offers what the run did not finish")
        XCTAssertEqual(rig.log.filter { $0 == .setCapture(true) }.count, 1)
        XCTAssertEqual(rig.log.filter { $0 == .setCapture(false) }.count, 1)
    }

    func testContinueAfterAStopOpensTheTapAgainAndKeepsEarlierResults() throws {
        let rig = ListenRig()
        rig.start(F.template([F.ask("q1"), F.listen("l1", seconds: 1), F.ask("q2")]))
        rig.send(.answer("Nothing changed"))
        rig.advance(100)
        rig.send(.stop)
        XCTAssertEqual(rig.core.state, .finished)
        rig.send(.continueRun())
        XCTAssertEqual(rig.log.filter { $0 == .setCapture(true) }.count, 2, "the session opens the tap again for the continued steps")
        XCTAssertTrue(rig.core.isRunning)
        rig.attach(F.interface(src: 1))
        rig.src = 1
        rig.advance(1300)
        rig.send(.answer("Nothing changed"))
        XCTAssertEqual(rig.core.state, .finished)
        XCTAssertEqual(rig.core.results[0][0]?.attempts.last?.answer, "Nothing changed")
        XCTAssertNotNil(rig.core.results[0][1]?.attempts.last?.deviceSummary)
        XCTAssertTrue(rig.forbiddenActions.isEmpty, "\(rig.forbiddenActions)")
    }

    func testTheConsentAskGoOnLetsTheRunGoOnAndStopEndsItWithNothingLost() throws {
        let go = ListenRig()
        go.start(F.template([F.ask("consent", consent: true), F.listen("l", seconds: 1)]))
        XCTAssertEqual(go.core.currentAsk?.choices, DevChoices.consentAnswers)
        XCTAssertEqual(go.core.currentAsk?.isConsent, true)
        go.send(.answer(DevChoices.goOn))
        go.advance(1300)
        XCTAssertEqual(go.core.state, .finished)
        XCTAssertTrue(go.reports[0].complete)
        XCTAssertTrue(go.forbiddenActions.isEmpty, "Go on holds nothing to grant: a listening run has no lease")

        let stop = ListenRig()
        stop.start(F.template([F.ask("consent", consent: true), F.listen("l", seconds: 1)]))
        stop.send(.answer(DevChoices.stop))
        XCTAssertEqual(stop.core.state, .finished)
        let report = try XCTUnwrap(stop.reports.first)
        XCTAssertFalse(report.complete)
        XCTAssertEqual(report.steps.first?.attempts.last?.answer, DevChoices.stop, "the answer is in the report")
        XCTAssertTrue(report.notes.contains { $0.contains("nothing was written to the controller") }, "\(report.notes)")
        XCTAssertTrue(stop.forbiddenActions.isEmpty)
    }

    func testATypedAnswerIsKeptWithItsRecording() throws {
        let rig = ListenRig()
        rig.start(F.template([F.ask("q")]))
        rig.advance(200)
        rig.send(.typingStarted)
        rig.send(.typedAnswer("the light blinked twice"))
        let a = try XCTUnwrap(rig.attempt(0))
        XCTAssertEqual(a.typed, true)
        XCTAssertEqual(a.answer, "the light blinked twice")
        XCTAssertNotNil(a.deviceSummary)
    }

    func testATimedQuestionRunsOutAsANoChangeAnswerAndRecordsThroughout() throws {
        let rig = ListenRig()
        rig.start(F.template([F.ask("q", seconds: 3), F.listen("l", seconds: 1)]))
        rig.advance(3200)
        let a = try XCTUnwrap(rig.attempt(0))
        XCTAssertEqual(a.timedOut, true)
        XCTAssertEqual(a.verdict, .recorded("No change in 3 s."))
        XCTAssertEqual(a.deviceSummary?.first?.reports, 750)
    }

    // MARK: A run shaped like "Off, on, sleep and wake"

    func testARunLikeOffOnSleepAndWakeCompletesOnAStreamThatRepeatsStopsAndComesBackAsAnotherProduct() throws {
        let rig = ListenRig()
        let steps = [
            F.ask("consent", consent: true),
            F.ask("how", choices: ["Hold PS", "A power switch or button", "Something else", "Not sure"]),
            F.listen("still", seconds: 2, learn: true),
            F.ask("off", seconds: 4, choices: ["Nothing changed", "The light went off", "Something else", "Not sure"]),
            F.listen("quiet", seconds: 2, noPress: 2),
            F.ask("on", seconds: 4, choices: ["The light came on steady", "It did not come on", "Something else", "Not sure"]),
            F.listen("back", seconds: 2),
            F.ask("end", choices: ["Back as it was", "Still the other identity", "Something else", "Not sure"]),
        ]
        rig.start(F.template(steps))
        // The receiver repeats the same report for as long as the controller is on (and off, and asleep).
        rig.send(.answer(DevChoices.goOn))
        rig.send(.answer("Hold PS"))
        rig.advance(2300)                                   // hands still
        XCTAssertEqual(rig.core.currentStepIndex, 3)
        // "Off": the stream stops, the receiver goes quiet, the question runs out by itself.
        rig.advance(1000)
        rig.streaming = false
        rig.detach(0)
        rig.send(.usbObservation(DevUSBObservation(arrived: false, vendorId: F.vendorId, productId: F.productId, productString: F.productName), tNs: rig.now))
        rig.advance(3300)
        XCTAssertEqual(try XCTUnwrap(rig.attempt(3)).timedOut, true)
        // The listen step finds no press: it ends by itself with the finding, though nothing arrives at all (its gate cannot be met,
        // so it is the owner's Skip or the receiver coming back that moves it on).
        XCTAssertEqual(rig.core.state, .step(index: 4, phase: .ready))
        XCTAssertTrue((rig.instruction?.detail ?? "").contains("Waiting for the receiver"))
        // The receiver comes back as another product, with another report.
        rig.send(.usbObservation(DevUSBObservation(arrived: true, vendorId: F.vendorId, productId: F.otherProductId, productString: "OTHER",
                                                   bcdDevice: 0x0101), tNs: rig.now))
        rig.attach(F.interface(src: 1, product: F.otherProductId, descriptor: F.vendorChannel, name: "OTHER", usagePage: 0xff42, usage: 1))
        rig.src = 1; rig.id = 0
        rig.streaming = true
        rig.current = [UInt8](repeating: 7, count: 64)
        rig.advance(2600)
        XCTAssertEqual(rig.core.currentStepIndex, 5, "No press seen in 2 s, then the next question")
        XCTAssertEqual(try XCTUnwrap(rig.attempt(4)).verdict, .recorded("No press seen in 2 s"))
        rig.send(.answer("The light came on steady"))
        rig.advance(2300)
        rig.send(.answer("Still the other identity"))
        XCTAssertEqual(rig.core.state, .finished)

        let report = try XCTUnwrap(rig.reports.last)
        XCTAssertTrue(report.complete)
        XCTAssertEqual(report.requestedPath, "none")
        XCTAssertEqual(report.effectivePath, "none")
        XCTAssertTrue(report.pathEvents.isEmpty)
        XCTAssertEqual(report.steps.count, 8)
        for r in report.steps {
            let a = try XCTUnwrap(r.attempts.last)
            if case .recorded = a.verdict {} else { XCTFail("step \(r.stepId): \(a.verdict)") }
            XCTAssertNotNil(a.deviceSummary, "every step of a listening run records, asks too: \(r.stepId)")
            XCTAssertNotNil(a.deviceReports, r.stepId)
        }
        // The header says what was read: the first identity, and the other one that came back.
        let first = try XCTUnwrap(report.header.usbDevice)
        XCTAssertEqual(first.vendorId, "0x1b1c")
        XCTAssertEqual(first.productId, "0x3a29")
        XCTAssertEqual(first.product, F.productName)
        XCTAssertEqual(first.bcdDevice, "0x0402")
        XCTAssertEqual(first.interfaces.count, 1)
        XCTAssertEqual(first.interfaces[0].usagePage, "0x0001")
        XCTAssertEqual(first.interfaces[0].usage, "0x0005")
        XCTAssertEqual(first.interfaces[0].usagePairs, ["0x0001:0x0005"])
        XCTAssertEqual(first.interfaces[0].descriptorSha256, String(repeating: "ab", count: 32))
        XCTAssertEqual([first.interfaces[0].maxInputReportSize, first.interfaces[0].maxOutputReportSize, first.interfaces[0].maxFeatureReportSize], [64, 64, 63])
        XCTAssertEqual(first.interfaces[0].otherPrograms, ["Some Program"])
        XCTAssertEqual(report.header.otherUsbDevices?.map(\.productId), ["0x3a2a"])
        XCTAssertEqual(report.header.otherUsbDevices?.first?.interfaces.first?.usagePage, "0xff42")
        // The report names the learned noise, the identity change and the interface that went and came, and carries no unit identifier.
        XCTAssertTrue(report.steps[3].attempts.last?.interfaceEvents?.contains { $0.event == "detached" } == true)
        XCTAssertTrue(report.steps[3].attempts.last?.usbEvents?.contains { $0.event == "left" } == true)
        XCTAssertTrue(report.steps[4].attempts.last?.usbEvents?.contains { $0.event == "arrived" && $0.productId == "0x3a2a" } == true)
        XCTAssertTrue(report.steps[4].attempts.last?.interfaceEvents?.contains { $0.event == "attached" && $0.productId == "0x3a2a" } == true)
        XCTAssertEqual(report.steps[6].attempts.last?.deviceSummary?.first?.src, 1)
        XCTAssertEqual(report.steps[6].attempts.last?.deviceSummary?.first?.id, 0)
        let json = String(decoding: try report.encoded(), as: UTF8.self)
        XCTAssertFalse(json.localizedCaseInsensitiveContains("serial"))
        XCTAssertTrue(json.contains("\"deviceReports\""))
        XCTAssertTrue(json.contains("\"deviceSummary\""))
        XCTAssertTrue(json.contains("\"usbEvents\""))
        XCTAssertFalse(json.contains("\"receiver\""), "the Envision's key is not used")
        XCTAssertFalse(json.contains("Users"), "no home path")
        // And the run did none of what a driving run does.
        XCTAssertTrue(rig.forbiddenActions.isEmpty, "\(rig.forbiddenActions)")
        XCTAssertEqual(rig.log.filter { $0 == .setCapture(true) }.count, 1)
        XCTAssertEqual(rig.log.filter { $0 == .setCapture(false) }.count, 1)
        // The report round-trips.
        XCTAssertEqual(DevRunReport.decode(try report.encoded()), report)
    }

    // MARK: The header

    func testTheHeaderBlockIsPresentForListeningRunsAndAbsentForOthers() throws {
        let rig = ListenRig()
        rig.start(F.template([F.ask("q"), F.listen("l", seconds: 1)]), attach: false)
        rig.send(.answer("Nothing changed"))
        rig.send(.stop)
        let empty = try XCTUnwrap(rig.reports.first?.header.usbDevice)
        XCTAssertEqual(empty.vendorId, "0x1b1c", "no interface ever appeared: the vendor of the match, nothing else")
        XCTAssertNil(empty.productId)
        XCTAssertEqual(empty.interfaces, [])
        // An Envision header never carries it.
        let json = String(decoding: try JSONEncoder().encode(DevRunHeader()), as: UTF8.self)
        XCTAssertFalse(json.contains("usbDevice"))
        XCTAssertFalse(json.contains("otherUsbDevices"))
        let back = try JSONDecoder().decode(DevRunHeader.self, from: Data("{}".utf8))
        XCTAssertNil(back.usbDevice)
    }

    func testARerunOfAListeningStepResetsWhatTheTapSaysAndKeepsTheNoiseMask() throws {
        let rig = ListenRig()
        rig.perReport = { rig, n in rig.current = F.moving(n) }
        rig.start(F.template([F.listen("still", seconds: 1, learn: true), F.listen("l", seconds: 1)]))
        rig.advance(2500)
        XCTAssertEqual(rig.core.state, .finished)
        rig.send(.rerun(1))
        XCTAssertEqual(rig.log.filter { $0 == .setCapture(true) }.count, 2)
        XCTAssertEqual(rig.core.state, .step(index: 1, phase: .ready))
        XCTAssertTrue((rig.instruction?.detail ?? "").contains("Waiting for the receiver: no listed device is plugged in"), "the tap has to say what it finds again")
        rig.attach(F.interface(src: 5))
        rig.src = 5
        rig.advance(1400)
        XCTAssertEqual(rig.core.state, .finished)
        XCTAssertEqual(rig.core.results[0][1]?.attempts.count, 2)
        XCTAssertEqual(rig.core.results[0][1]?.attempts.first?.superseded, true)
    }

    func testTheLiveLineNamesTheReceiverItsRateAndTheOthersHoldingIt() {
        let rig = ListenRig()
        rig.perReport = { rig, n in rig.current = F.moving(n) }
        rig.start(F.template([F.listen("l", seconds: 3)]))
        rig.attach(F.interface(src: 1, descriptor: F.vendorChannel, programs: ["Some Program", "Another"], usagePage: 0xff42, usage: 1))
        rig.advance(1500)
        let l = rig.liveListen
        XCTAssertEqual(l?.product, F.productName)
        XCTAssertEqual(l?.ids, "1B1C:3A29")
        XCTAssertEqual(l?.interfaces, 2)
        XCTAssertEqual(l?.holders, 2, "two programs, each counted once")
        XCTAssertEqual(l?.reportsPerSecond ?? 0, 250, accuracy: 30)
        XCTAssertEqual(rig.log.compactMap { if case .setLiveStrip(let s) = $0 { return s.target } else { return nil } }.last, "none")
    }
}

// MARK: - The descriptor in the header

extension DevListeningCoreTests {
    func testTheHeaderCarriesTheDescriptorAsLowercaseHexAndLeavesItOutWhenEmpty() throws {
        let hex = ListenFixtures.descriptorHex("scuf-omega/captures/desc_if0_gamepad.hex")
        XCTAssertTrue(hex.hasPrefix("05010905a101"))
        XCTAssertFalse(hex.contains(" "))
        let with = DevUSBInterfaceBlock(ListenFixtures.interface(descriptorHex: hex))
        XCTAssertEqual(with.descriptor, hex)
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(with), as: UTF8.self).contains("\"descriptor\":\"\(hex)\""))
        let without = DevUSBInterfaceBlock(ListenFixtures.interface())
        XCTAssertNil(without.descriptor)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(without), as: UTF8.self).contains("\"descriptor\""))
        // A header written before the field existed still decodes.
        let old = Data(#"{"usagePage":"0x0001","usage":"0x0005","usagePairs":[],"descriptorSha256":"","maxInputReportSize":64,"maxOutputReportSize":64,"maxFeatureReportSize":0,"otherPrograms":[]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(DevUSBInterfaceBlock.self, from: old).descriptor)
    }
}
