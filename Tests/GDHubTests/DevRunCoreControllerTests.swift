import XCTest
@testable import GDHub

/// K2, the run core with controller ops: scripted events, a fake clock, no controller. The core hands ops out as actions and the
/// test plays the shell (the results, the restore).
private final class CRig {
    var core = DevRunCore()
    var now: UInt64 = 10_000_000_000
    var log: [DevRunCore.Action] = []
    static let layout = ControlLayout.loadFromBundle()!

    @discardableResult
    func send(_ e: DevRunCore.Event) -> [DevRunCore.Action] {
        let a = core.handle(e, now: now)
        log += a
        return a
    }

    func advance(_ ms: Double, step: Double = 50) {
        var left = ms
        while left > 0 {
            let d = min(step, left)
            now += UInt64(d * 1e6)
            send(.frame(.idle, tNs: now))
            send(.tick(now))
            left -= d
        }
    }

    // MARK: Steps

    static func consent(_ id: String = "consent") -> DevStep {
        var s = DevStep(id: id, kind: .ask, title: "This test changes the controller. Go on?")
        s.consent = true
        return s
    }

    static func ask(_ id: String, _ choices: [String], seconds: Double? = nil, ops: [DevControllerOpSpec]? = nil) -> DevStep {
        var s = DevStep(id: id, kind: .ask, title: "Which one is lit?", seconds: seconds)
        var e = DevExpect(); e.choices = .list(choices); s.expect = e
        s.controller = ops
        return s
    }

    static func rest(_ id: String, ops: [DevControllerOpSpec]? = nil) -> DevStep {
        var s = DevStep(id: id, kind: .rest, title: "Hands off", seconds: 2, readySeconds: 1)
        s.controller = ops
        return s
    }

    static func power(_ id: String = "power", seconds: Double? = nil) -> DevStep {
        DevStep(id: id, kind: .power, title: "Switch the controller off, then on", seconds: seconds)
    }

    static let software = DevControllerOpSpec(op: "softwareMode")
    static let lightsAll = DevControllerOpSpec(op: "lights", all: "#ff00ff")
    static let readMode = DevControllerOpSpec(op: "readMode")

    /// The key table's indexes as the bundled hardware description has them (Profile 31, A 5).
    static let keyTable = ["a": 5, "profile": 31]

    func setup(_ steps: [DevStep], recordReceiver: Bool? = nil, profileNames: [String] = [], profileStart: Int? = nil,
               mapping: ControlMapping = .default, keyTable: [String: Int] = [:], underHold: Bool? = nil,
               holdAtStart: DevHoldStatus? = nil) -> DevRunSetup {
        let t = DevTemplate(id: "ctl", title: "Controller", recordReceiver: recordReceiver, underHold: underHold, steps: steps)
        var header = DevRunHeader()
        header.profileAtStart = profileStart
        var setup = DevRunSetup(target: .inApp, template: t,
                           steps: DevResolvedStep.resolve(template: t, mapping: mapping, layout: Self.layout),
                           mapping: mapping, allControlIDs: Self.layout.controlsByOrder.map(\.id), header: header,
                           startedAt: Date(timeIntervalSince1970: 1_700_000_000), nowNs: now, padSeed: .neutral,
                           profileSlotNames: profileNames, keyTableIndexes: keyTable)
        setup.holdAtStart = holdAtStart
        return setup
    }

    func start(_ steps: [DevStep], recordReceiver: Bool? = nil, profileNames: [String] = [], profileStart: Int? = nil,
               keyTable: [String: Int] = [:], underHold: Bool? = nil, holdAtStart: DevHoldStatus? = nil) {
        send(.controllerActive(true))
        send(.readerMatched(1))
        advance(400)
        send(.start(setup(steps, recordReceiver: recordReceiver, profileNames: profileNames, profileStart: profileStart,
                          keyTable: keyTable, underHold: underHold, holdAtStart: holdAtStart)))
    }

    // MARK: Press steps

    static func press(_ id: String = "press", rises: Int = 1, noPress: Double? = nil, ops: [DevControllerOpSpec]? = nil) -> DevStep {
        var s = DevStep(id: id, kind: .record, controls: ["profile"], title: "Press Profile once", seconds: 6, readySeconds: 1)
        var e = DevExpect(); e.rises = rises; e.noPressSeconds = noPress; s.expect = e
        s.controller = ops
        return s
    }

    /// Software events as the controller sends them: `03 01 02 <mask, little-endian>`.
    static func event(_ mask: UInt32) -> String {
        "03 01 02 " + (0..<4).map { String(format: "%02x", (mask >> UInt32(8 * $0)) & 0xFF) }.joined(separator: " ")
    }
    static let profileDown = event(1 << 31)
    static let up = event(0)

    /// Runs the clock until the step has its Go.
    func untilGo(limitMs: Double = 8000) {
        var spent = 0.0
        while !core.isGo, spent < limitMs { advance(10, step: 10); spent += 10 }
        XCTAssertTrue(core.isGo, "never reached Go; state \(core.state)")
    }

    /// Sends a frame with Profile down (extra bit 0x01 is not Profile: the mapping reads Profile as button 17) or up.
    func frame(profile down: Bool) {
        var f = GamepadFrame.idle
        if down { f.buttons = 1 << 16 }
        send(.frame(f, tNs: now))
    }

    func event(_ hex: String, after ms: Double = 0) {
        now += UInt64(ms * 1e6)
        send(.softwareEvent(hex: hex, tNs: now))
    }

    /// Time moves on with the pad idle, in small steps, so ticks run.
    func idle(_ ms: Double) { advance(ms, step: 10) }

    /// Profile held in the receiver reports for `ms`.
    func holdProfile(_ ms: Double) {
        var left = ms
        while left > 0 {
            now += 10_000_000
            frame(profile: true)
            send(.tick(now))
            left -= 10
        }
    }


    // MARK: Looking

    var opBatches: [(step: Int, ops: [DevControllerOpSpec])] {
        log.compactMap { if case .controllerOps(let s, let o) = $0 { return (s, o) } else { return nil } }
    }
    func count(_ match: (DevRunCore.Action) -> Bool) -> Int { log.filter(match).count }
    var reports: [DevRunReport] { log.compactMap { if case .writeReport(let r, _) = $0 { return r } else { return nil } } }
    var restores: Int { count { $0 == .restoreController } }
    var consents: Int { count { $0 == .grantConsent } }
    var suspends: [Bool] { log.compactMap { if case .setPowerCycleSuspended(let on) = $0 { return on } else { return nil } } }
    var dones: Int { count { $0 == .done } }
    func attempt(_ index: Int) -> DevAttempt? { core.results[0][index]?.attempts.last }
    func verdict(_ index: Int) -> DevVerdict? { DevRunCore.latestVerdict(core.results[0][index]) }

    func index(of match: (DevRunCore.Action) -> Bool) -> Int? { log.firstIndex(where: match) }

    /// The shell's answer for the ops of a step: every op accepted unless `statuses` says otherwise.
    func answerOps(step: Int, statuses: [Int]? = nil) {
        guard let batch = opBatches.last(where: { $0.step == step }) else { return XCTFail("no ops were handed out for step \(step)") }
        let records = batch.ops.enumerated().map { (i, spec) in
            DevControllerOpRecord(op: spec.op, hex: "09 \(i)", status: statuses.map { $0.indices.contains(i) ? $0[i] : 0 } ?? 0, tMs: i * 10,
                                  value: spec.op == "readMode" ? 2 : nil)
        }
        let n = statuses.map { min($0.count, records.count) } ?? records.count
        send(.controllerOpResult(step: step, results: Array(records.prefix(n)), tNs: now))
    }

    func goOn() {
        XCTAssertEqual(core.currentAsk?.isConsent, true)
        send(.answer("Go on"))
    }

    static let restoredOK = DevControllerRestoreRecord(ok: true, readBack: "mode: the controller's own")
}

final class DevRunCoreControllerTests: XCTestCase {
    private typealias R = CRig

    // MARK: Consent (rule 3)

    func testNoWriteOpIsHandedOutBeforeGoOn() {
        let r = CRig()
        r.start([R.consent(), R.rest("ops", ops: [R.software, R.lightsAll])])
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ask))
        XCTAssertEqual(r.core.currentAsk, DevRunCore.AskInfo(step: 0, choices: ["Go on", "Stop"], isConsent: true, seconds: nil))
        r.advance(3000)
        XCTAssertEqual(r.opBatches.count, 0, "the question has no clock: nothing is sent while it waits")
        XCTAssertEqual(r.consents, 0)
        // Words that are not one of its buttons do nothing.
        r.send(.answer("Yes"))
        r.send(.answer("go on"))
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ask))
        XCTAssertFalse(r.core.consentGiven)
        r.send(.answer("Go on"))
        XCTAssertTrue(r.core.consentGiven)
        XCTAssertEqual(r.consents, 1)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller))
        XCTAssertEqual(r.opBatches.count, 1)
        XCTAssertEqual(r.opBatches[0].step, 1)
        XCTAssertEqual(r.opBatches[0].ops, [R.software, R.lightsAll])
        XCTAssertLessThan(try XCTUnwrap(r.index { $0 == .grantConsent }), try XCTUnwrap(r.index { if case .controllerOps = $0 { return true } else { return false } }),
                          "consent is granted before the first op goes out")
    }

    func testStopSkipEscAndTheRunEndingOnTheConsentAskWriteNothing() {
        let cases: [(String, DevRunCore.Event)] = [
            ("answer Stop", .answer("Stop")), ("Stop / Esc", .stop), ("Skip", .skip),
            ("terminate", .terminate), ("abort", .abort("the mode flipped")),
        ]
        for (name, event) in cases {
            let r = CRig()
            r.start([R.consent(), R.rest("ops", ops: [R.software, R.lightsAll])])
            r.send(event)
            XCTAssertEqual(r.core.state, .finished, name)
            XCTAssertEqual(r.opBatches.count, 0, name)
            XCTAssertEqual(r.consents, 0, name)
            XCTAssertEqual(r.restores, 0, "\(name): nothing was sent, so nothing is put back")
            XCTAssertEqual(r.dones, 1, name)
            XCTAssertFalse(r.core.consentGiven, name)
            if let report = r.reports.first {
                XCTAssertFalse(report.complete, name)
                XCTAssertEqual(report.header.controllerChanged, false, name)
                XCTAssertEqual(report.header.restore, .nothingChanged, name)
            }
        }
        // The Stop button of the question leaves its answer in the report.
        let r = CRig()
        r.start([R.consent(), R.rest("ops", ops: [R.software])])
        r.send(.answer("Stop"))
        XCTAssertEqual(r.reports.count, 1)
        XCTAssertEqual(r.reports[0].steps[0].attempts.last?.answer, "Stop")
        XCTAssertTrue(r.reports[0].notes.contains { $0.contains("nothing was written") })
    }

    func testTheCoreRefusesAWriteOpWithoutConsentEvenIfValidationWasSkipped() {
        let r = CRig()
        r.start([R.rest("ops", ops: [R.software])])        // no consent ask at all
        XCTAssertEqual(r.opBatches.count, 0)
        XCTAssertEqual(r.core.state, .finished)
        guard case .fail(let why)? = r.verdict(0) else { return XCTFail("\(String(describing: r.verdict(0)))") }
        XCTAssertTrue(why.contains("has not said yes"), why)
        XCTAssertEqual(r.restores, 0)
        // A read-only step needs no consent.
        let reads = CRig()
        reads.start([R.rest("ops", ops: [R.readMode])])
        XCTAssertEqual(reads.opBatches.count, 1)
        XCTAssertEqual(reads.core.state, .step(index: 0, phase: .controller))
    }

    func testSkipOnAStepWhoseOpsAreInFlightIsIgnoredAndAStepWithOpsKeepsThem() {
        let r = CRig()
        r.start([R.consent(), R.rest("ops", ops: [R.software]), R.ask("q", ["A"])])
        r.goOn()
        r.send(.skip)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller), "ops cannot be recalled")
        r.send(.pause)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller), "no pause while they run")
        r.answerOps(step: 1)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ready))
        // Skipping after the ops keeps what they said.
        r.send(.skip)
        XCTAssertEqual(r.core.state, .step(index: 2, phase: .ask))
        XCTAssertEqual(r.verdict(1), .skipped("by user"))
        XCTAssertEqual(r.attempt(1)?.controller?.map(\.op), ["softwareMode"])
    }

    func testRerunIsRefusedForATemplateWithOpsAndWithoutOpsBackStaysAsItWas() {
        let r = CRig()
        r.start([R.consent(), R.rest("ops", ops: [R.readMode]), R.ask("q", ["A", "B"])])
        XCTAssertFalse(r.core.canGoToPreviousStep, "the first step has nothing before it")
        XCTAssertTrue(r.core.usesController)
        r.send(.answer("Go on"))
        r.answerOps(step: 1)
        XCTAssertTrue(r.core.canGoToPreviousStep, "Back is offered for a template with ops")
        r.send(.skip)
        r.send(.answer("A"))
        XCTAssertEqual(r.core.state, .restoring)
        r.send(.restoreResult(CRig.restoredOK))
        XCTAssertEqual(r.core.state, .finished)
        let before = r.log.count
        let batches = r.opBatches.count
        r.send(.rerun(1))
        r.send(.rerunFailed())
        XCTAssertEqual(r.core.state, .finished, "no re-run after the restore: it would start without consent and software mode")
        XCTAssertEqual(r.opBatches.count, batches)
        XCTAssertEqual(r.log.count, before, "nothing came out of a re-run")
        // Without ops the same steps keep Back.
        let plain = CRig()
        plain.start([R.rest("a"), R.rest("b")])
        plain.send(.skip)
        XCTAssertTrue(plain.core.canGoToPreviousStep)
    }

    // MARK: Back during a run with ops

    func testBackFromAnAskWithOpsGoesToThePreviousStepAndItsOpsRunAgain() {
        let lights = DevControllerOpSpec(op: "lights", led: 0, color: "#ffffff")
        let r = CRig()
        r.start([R.consent(), R.ask("one", ["A", "B"], ops: [R.software, lights]), R.ask("two", ["A"], ops: [R.readMode])])
        r.goOn()
        r.answerOps(step: 1)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ask))
        r.send(.answer("B"))
        r.answerOps(step: 2)
        XCTAssertEqual(r.core.state, .step(index: 2, phase: .ask))
        XCTAssertEqual(r.opBatches.map(\.step), [1, 2])
        XCTAssertTrue(r.core.canGoToPreviousStep)

        r.send(.back)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller), "the previous step is entered again, its ops first")
        XCTAssertEqual(r.opBatches.map(\.step), [1, 2, 1], "its ops are done again")
        XCTAssertEqual(r.opBatches.last?.ops, [DevControllerOpSpec(op: "restore"), R.software, lights],
                       "the controller was changed: Back puts it back first, then makes step one's changes again")
        XCTAssertEqual(r.restores, 0, "the run's own restore (the end of the run) has not happened")
        XCTAssertTrue(r.core.consentGiven, "consent already given stays given")
        r.send(.back)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller), "Back is ignored while the ops are in flight")
        XCTAssertEqual(r.opBatches.count, 3)
        r.answerOps(step: 1)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ask))
        // The answer given the first time is kept, superseded, and the step is answered again.
        let first = r.core.results[0][1]?.attempts.first
        XCTAssertEqual(first?.answer, "B")
        XCTAssertEqual(first?.superseded, true)
        r.send(.answer("A"))
        XCTAssertEqual(r.core.results[0][1]?.attempts.last?.answer, "A")
        XCTAssertEqual(r.core.results[0][1]?.attempts.last?.superseded, false)
        XCTAssertEqual(r.core.state, .step(index: 2, phase: .controller), "the step after it runs its ops as ever")
        XCTAssertEqual(r.opBatches.map(\.step), [1, 2, 1, 2])
    }

    func testBackWhileTheOpsAreInFlightIsIgnoredUntilTheyAnswer() {
        let r = CRig()
        r.start([R.consent(), R.ask("one", ["A"], ops: [R.software]), R.ask("two", ["A"], ops: [R.readMode])])
        r.goOn()
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller))
        r.send(.back)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller), "ignored: ops cannot be recalled and nothing is left waiting")
        XCTAssertEqual(r.opBatches.count, 1, "and they are not sent twice")
        XCTAssertTrue(r.core.consentGiven)
        r.answerOps(step: 1)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ask))
        r.send(.back)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .controller), "after they answered Back works (the controller is put back first)")
        r.send(.back)
        XCTAssertEqual(r.opBatches.count, 2, "and the rewound entry's own ops are not recalled or sent twice")
        r.answerOps(step: 0)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ask))
    }

    func testBackToTheConsentAskAsksAgainAndConsentStaysGiven() {
        let r = CRig()
        r.start([R.consent(), R.ask("one", ["A"], ops: [R.software])])
        r.goOn()
        r.answerOps(step: 1)
        r.send(.back)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .controller), "the controller is put back before the question comes again")
        XCTAssertEqual(r.opBatches.last?.ops, [DevControllerOpSpec(op: "restore")])
        r.answerOps(step: 0)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ask))
        XCTAssertEqual(r.core.currentAsk, DevRunCore.AskInfo(step: 0, choices: ["Go on", "Stop"], isConsent: true, seconds: nil))
        XCTAssertTrue(r.core.consentGiven, "the writes already happened: consent stays given")
        XCTAssertFalse(r.core.canGoToPreviousStep)
        XCTAssertEqual(r.restores, 0)
        XCTAssertEqual(r.opBatches.count, 2, "no ops while the question is on screen")
        // Go on again: the next step's ops are done again.
        r.goOn()
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller))
        XCTAssertEqual(r.opBatches.map(\.step), [1, 0, 1])
        XCTAssertEqual(r.opBatches.last?.ops, [R.software], "going forward again, a step has only its own ops")
        XCTAssertEqual(r.core.results[0][0]?.attempts.first?.superseded, true)
        XCTAssertEqual(r.core.results[0][0]?.attempts.last?.answer, "Go on")
    }

    func testStopAtTheConsentAskAfterGoingBackRestoresTheController() {
        let r = CRig()
        r.start([R.consent(), R.ask("one", ["A"], ops: [R.software])])
        r.goOn()
        r.answerOps(step: 1)
        r.send(.back)
        r.answerOps(step: 0)
        r.send(.answer("Stop"))
        XCTAssertEqual(r.core.state, .restoring, "the usual restore: something was written")
        XCTAssertEqual(r.restores, 1)
        r.send(.restoreResult(CRig.restoredOK))
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertEqual(r.reports.count, 1)
        XCTAssertFalse(r.reports[0].complete)
        XCTAssertEqual(r.reports[0].header.restore, CRig.restoredOK)
        XCTAssertEqual(r.reports[0].header.controllerChanged, false)
        XCTAssertTrue(r.reports[0].notes.contains { $0.contains("after going back to it; the controller is given back") }, "\(r.reports[0].notes)")
        XCTAssertFalse(r.reports[0].notes.contains { $0.contains("nothing was written") })
        // Skip and Esc on that ask end the run the same way.
        let skip = CRig()
        skip.start([R.consent(), R.ask("one", ["A"], ops: [R.software])])
        skip.goOn(); skip.answerOps(step: 1); skip.send(.back); skip.answerOps(step: 0); skip.send(.skip)
        XCTAssertEqual(skip.core.state, .restoring)
        XCTAssertEqual(skip.restores, 1)
    }

    func testBackFromThePowerStepEndsItsSuspensionAndRedoesTheStepBeforeIt() {
        let r = CRig()
        var power = R.power()
        power.controller = [R.readMode]
        r.start([R.consent(), R.ask("one", ["A"], ops: [R.software]), power])
        r.goOn()
        r.answerOps(step: 1)
        r.send(.answer("A"))
        r.answerOps(step: 2)
        XCTAssertEqual(r.core.state, .step(index: 2, phase: .power))
        XCTAssertEqual(r.suspends, [true])
        r.send(.back)
        XCTAssertEqual(r.suspends, [true, false], "the guard may restore on a power cycle again")
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller))
        r.answerOps(step: 1)
        r.send(.answer("A"))
        r.answerOps(step: 2)
        XCTAssertEqual(r.suspends, [true, false, true], "the power step starts afresh")
        XCTAssertEqual(r.opBatches.map(\.step), [1, 2, 1, 2])
    }

    func testBackOnARestartedStepDoesItsOpsAgainAndIsNotedInTheReport() {
        let r = CRig()
        r.start([R.consent(), R.rest("one", ops: [R.software])])
        r.goOn()
        r.answerOps(step: 1)
        // Late in the step's window Back redoes the step.
        var guardCount = 0
        while r.core.state != .step(index: 1, phase: .window), guardCount < 200 { r.advance(50); guardCount += 1 }
        r.advance(1200)
        r.send(.back)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller))
        XCTAssertEqual(r.opBatches.map(\.step), [1, 1], "the ops of a restarted step are done again")
        r.answerOps(step: 1)
        // Back to the consent ask after the controller was changed says so in the report.
        r.send(.back)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .controller))
        r.answerOps(step: 0)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ask))
        r.send(.answer("Stop"))
        r.send(.restoreResult(CRig.restoredOK))
        XCTAssertTrue(r.reports[0].notes.contains { $0.contains("went back to step consent after the controller had been changed") },
                      "\(r.reports[0].notes)")
    }

    func testBackNeverGoesBeforeAStepWhoseRestoreRan() {
        let restore = DevControllerOpSpec(op: "restore")
        let r = CRig()
        r.start([R.consent(), R.ask("one", ["A"], ops: [R.software]), R.ask("last", ["A", "B"], ops: [restore])])
        r.goOn()
        r.answerOps(step: 1)
        r.send(.answer("A"))
        XCTAssertTrue(r.core.canGoToPreviousStep, "before the restore Back goes back")
        r.answerOps(step: 2)
        XCTAssertEqual(r.core.state, .step(index: 2, phase: .ask))
        XCTAssertFalse(r.core.canGoToPreviousStep, "the controller is back in its own mode: the steps before expect software mode")
        r.send(.back)
        XCTAssertEqual(r.core.state, .step(index: 2, phase: .controller), "Back redoes the step instead (its restore is idempotent)")
        XCTAssertEqual(r.opBatches.map(\.step), [1, 2, 2])
        r.answerOps(step: 2)
        r.send(.answer("B"))
        XCTAssertEqual(r.core.state, .restoring)
    }

    // MARK: Back puts the controller back as the landed step first had it (app profiles plan, P1)

    private static let restoreOp = DevControllerOpSpec(op: "restore")
    private static let readKeys = DevControllerOpSpec(op: "readKeyTable")
    private static let g2 = DevControllerOpSpec(op: "keysToController", controls: ["g2"])

    /// Row 17 in short: consent (no ops), own (read the key table), sw (software mode), changed (G2 to the controller). The run
    /// stands on `changed`, its ops answered.
    private func row17() -> CRig {
        let r = CRig()
        r.start([R.consent(), R.ask("own", ["A"], ops: [Self.readKeys]), R.ask("sw", ["A"], ops: [R.software]),
                 R.ask("changed", ["A"], ops: [Self.g2])])
        r.goOn()
        r.answerOps(step: 1); r.send(.answer("A"))
        r.answerOps(step: 2); r.send(.answer("A"))
        r.answerOps(step: 3)
        XCTAssertEqual(r.core.state, .step(index: 3, phase: .ask))
        return r
    }

    func testBackAfterAChangeRestoresFirstAndRedoesEveryOpUpToTheStepLandedOn() {
        let r = row17()
        r.send(.back)
        XCTAssertEqual(r.core.state, .step(index: 2, phase: .controller))
        XCTAssertEqual(r.opBatches.last?.step, 2)
        XCTAssertEqual(r.opBatches.last?.ops, [Self.restoreOp, Self.readKeys, R.software],
                       "restore, what step own did, then sw's own op")
        r.answerOps(step: 2)
        XCTAssertEqual(r.core.state, .step(index: 2, phase: .ask))
        // Back again, to own: the software mode of sw is not made again, the key table is read after the restore.
        r.send(.back)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller))
        XCTAssertEqual(r.opBatches.last?.step, 1)
        XCTAssertEqual(r.opBatches.last?.ops, [Self.restoreOp, Self.readKeys])
        r.answerOps(step: 1)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ask))
        XCTAssertEqual(r.restores, 0, "the run's own restore is for the end of the run")
        // Only reads were made after that restore: the controller is as it was at the start, so Back is as it was before.
        r.send(.back)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ask), "nothing was changed since the restore: no rewind")
        XCTAssertEqual(r.opBatches.count, 5)
        // Forward again: every step has only its own ops.
        r.goOn()
        XCTAssertEqual(r.opBatches.last?.ops, [Self.readKeys])
    }

    func testBackBeforeAnyChangeDoesOnlyTheStepsOwnOps() {
        let r = CRig()
        r.start([R.consent(), R.ask("a", ["A"], ops: [R.readMode]), R.ask("b", ["A"], ops: [Self.readKeys])])
        r.goOn()
        r.answerOps(step: 1); r.send(.answer("A"))
        r.answerOps(step: 2)
        r.send(.back)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller))
        XCTAssertEqual(r.opBatches.last?.ops, [R.readMode], "unchanged behaviour: no restore, no replay")
        r.answerOps(step: 1)
        r.send(.answer("A"))
        XCTAssertEqual(r.attempt(1)?.afterBackRestore, nil)
        XCTAssertEqual(r.core.results[0][1]?.attempts.first?.superseded, true)
        r.answerOps(step: 2)
        r.send(.stop)
        r.send(.restoreResult(CRig.restoredOK))
        XCTAssertFalse(r.reports[0].notes.contains { $0.contains("went back to step") }, "\(r.reports[0].notes)")
    }

    func testARestoreStepInTheMiddleIsNeverCrossedAndTheReplayStartsAtIt() {
        let r = CRig()
        r.start([R.consent(), R.ask("one", ["A"], ops: [R.software]),
                 R.ask("mid", ["A"], ops: [Self.restoreOp, R.readMode]),
                 R.ask("two", ["A"], ops: [R.software, Self.g2]),
                 R.ask("three", ["A"])])
        r.goOn()
        r.answerOps(step: 1); r.send(.answer("A"))
        r.answerOps(step: 2); r.send(.answer("A"))
        r.answerOps(step: 3); r.send(.answer("A"))
        XCTAssertEqual(r.core.state, .step(index: 4, phase: .ask))
        r.send(.back)
        XCTAssertEqual(r.opBatches.last?.step, 3)
        XCTAssertEqual(r.opBatches.last?.ops, [Self.restoreOp, R.readMode, R.software, Self.g2],
                       "one's software mode is before the restore point: not replayed; mid's other ops are, its restore is not")
        r.answerOps(step: 3)
        XCTAssertTrue(r.core.canGoToPreviousStep, "mid itself can still be gone back to")
        r.send(.back)
        XCTAssertEqual(r.opBatches.last?.step, 2)
        XCTAssertEqual(r.opBatches.last?.ops, [Self.restoreOp, R.readMode], "the restore step's own ops are all it needs: no second restore")
        r.answerOps(step: 2)
        XCTAssertEqual(r.attempt(2)?.afterBackRestore, nil, "not a rewind: the step restores anyway")
        XCTAssertFalse(r.core.canGoToPreviousStep, "never before the step whose restore ran")
        let batches = r.opBatches.count
        r.send(.back)
        XCTAssertEqual(r.core.state, .step(index: 2, phase: .controller), "it restarts the step instead")
        XCTAssertEqual(r.opBatches.count, batches + 1)
        XCTAssertEqual(r.opBatches.last?.ops, [Self.restoreOp, R.readMode])
    }

    func testTheAttemptAfterARewindingBackIsMarkedAndTheReportSaysSoOncePerBack() throws {
        let r = row17()
        r.send(.back)
        r.answerOps(step: 2)
        r.send(.answer("A"))
        let a = try XCTUnwrap(r.attempt(2))
        XCTAssertEqual(a.afterBackRestore, true)
        XCTAssertEqual(a.controller?.map(\.op), ["restore", "readKeyTable", "softwareMode"], "the records are the restore, the replay, the own ops")
        let first = try XCTUnwrap(r.core.results[0][2]?.attempts.first)
        XCTAssertEqual(first.afterBackRestore, nil, "the first run of the step was not after a Back")
        XCTAssertEqual(first.controller?.map(\.op), ["softwareMode"])
        XCTAssertEqual(first.superseded, true)
        // The step after it, entered going forward, has its own ops only and is not marked.
        XCTAssertEqual(r.opBatches.last?.step, 3)
        XCTAssertEqual(r.opBatches.last?.ops, [Self.g2])
        r.answerOps(step: 3)
        r.send(.back)
        r.answerOps(step: 2)
        r.send(.answer("A"))
        r.answerOps(step: 3)
        r.send(.answer("A"))
        r.send(.restoreResult(CRig.restoredOK))
        let report = try XCTUnwrap(r.reports.last)
        let words = "The owner went back to step sw after the controller had been changed; the controller was put back and the earlier steps' changes were made again before sw ran."
        XCTAssertEqual(report.notes.filter { $0.hasPrefix("The owner went back") }, [words, words], "one note per Back")
        // The file keeps the mark, writes it only when true, and an older report (no key) still reads.
        let data = try report.encoded()
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"afterBackRestore\""), "a marked attempt is written")
        let back = try XCTUnwrap(DevRunReport.decode(data))
        XCTAssertEqual(back, report)
        XCTAssertEqual(back.steps[2].attempts.last?.afterBackRestore, true)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(DevAttempt()), as: UTF8.self).contains("afterBackRestore"), "absent when not set")
        let old = try JSONDecoder().decode(DevAttempt.self, from: Data("{\"superseded\":false}".utf8))
        XCTAssertNil(old.afterBackRestore)
    }

    func testARefusedRestoreOrReplayedOpOfARewindFailsTheStepLikeAnyOtherRefusedOp() throws {
        let r = row17()
        r.send(.back)
        r.answerOps(step: 2, statuses: [9])
        XCTAssertEqual(r.verdict(2), .fail("the controller did not accept: restore (status 9)"))
        XCTAssertEqual(r.attempt(2)?.afterBackRestore, true, "the attempt that ran with the rewound list says so")
        XCTAssertEqual(r.attempt(2)?.controller?.map(\.status), [9])
        XCTAssertEqual(r.core.state, .restoring)
        XCTAssertEqual(r.restores, 1)
        r.send(.restoreResult(CRig.restoredOK))
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertFalse(try XCTUnwrap(r.reports.last).complete)
        // A replayed op that is refused ends the run the same way.
        let q = row17()
        q.send(.back)
        q.answerOps(step: 2, statuses: [0, 0, 5])
        XCTAssertEqual(q.verdict(2), .fail("the controller did not accept: softwareMode (status 5)"))
        XCTAssertEqual(q.core.state, .restoring)
        // And a rewind that gets no answer ends at the ops deadline.
        let t = row17()
        t.send(.back)
        t.advance(61_000, step: 500)
        XCTAssertEqual(t.core.state, .restoring)
        guard case .fail(let why)? = t.verdict(2) else { return XCTFail("\(String(describing: t.verdict(2)))") }
        XCTAssertTrue(why.contains("0 of 3 ops done"), why)
    }

    func testBackFromAPausedRunRewindsWhenTheStepIsResumed() {
        let r = CRig()
        r.start([R.consent(), R.rest("own", ops: [Self.readKeys]), R.rest("sw", ops: [R.software]), R.rest("changed", ops: [Self.g2])])
        r.goOn()
        for i in 1...3 {
            var guardCount = 0
            while r.core.state != .step(index: i, phase: .controller), guardCount < 400 { r.advance(50); guardCount += 1 }
            XCTAssertEqual(r.core.state, .step(index: i, phase: .controller))
            r.answerOps(step: i)
        }
        r.send(.controllerActive(false))
        guard case .paused(3, _) = r.core.state else { return XCTFail("\(r.core.state)") }
        r.send(.controllerActive(true))
        let batches = r.opBatches.count
        r.send(.back)
        guard case .paused(2, .step(2)) = r.core.state else { return XCTFail("\(r.core.state)") }
        XCTAssertEqual(r.opBatches.count, batches, "nothing is sent while the run is paused")
        r.send(.resume)
        XCTAssertEqual(r.core.state, .step(index: 2, phase: .controller))
        XCTAssertEqual(r.opBatches.last?.ops, [Self.restoreOp, Self.readKeys, R.software])
        r.answerOps(step: 2)
        XCTAssertEqual(r.core.state, .step(index: 2, phase: .ready))
        r.send(.stop)
        r.send(.restoreResult(CRig.restoredOK))
        XCTAssertEqual(r.reports[0].notes.filter { $0.contains("went back to step sw") }.count, 1)
        XCTAssertEqual(r.core.results[0][2]?.attempts.last?.afterBackRestore, true)
    }

    func testAPowerStepLandedOnByBackRunsItsRewoundOpsBeforeItSuspendsTheGuard() {
        let r = CRig()
        var power = R.power()
        power.controller = [R.readMode]
        r.start([R.consent(), R.ask("one", ["A"], ops: [R.software]), power, R.ask("after", ["A"])])
        r.goOn()
        r.answerOps(step: 1); r.send(.answer("A"))
        r.answerOps(step: 2)
        XCTAssertEqual(r.suspends, [true])
        r.advance(1000)
        r.send(.controllerActive(false))
        r.advance(1000)
        r.send(.controllerActive(true))
        XCTAssertEqual(r.core.state, .step(index: 3, phase: .ask))
        XCTAssertEqual(r.suspends, [true, false])
        r.send(.back)
        XCTAssertEqual(r.core.state, .step(index: 2, phase: .controller))
        XCTAssertEqual(r.opBatches.last?.ops, [Self.restoreOp, R.software, R.readMode])
        XCTAssertEqual(r.suspends, [true, false], "the guard is not suspended while the restore and the replay are out")
        r.answerOps(step: 2)
        XCTAssertEqual(r.core.state, .step(index: 2, phase: .power))
        XCTAssertEqual(r.suspends, [true, false, true], "it waits for the off and on as before")
        // Back from the power step itself, after its ops: the suspension ends, the step before is rewound as well.
        r.send(.back)
        XCTAssertEqual(r.suspends, [true, false, true, false])
        XCTAssertEqual(r.opBatches.last?.step, 1)
        XCTAssertEqual(r.opBatches.last?.ops, [Self.restoreOp, R.software])
        r.answerOps(step: 1)
        XCTAssertEqual(r.suspends, [true, false, true, false])
    }

    func testStartIsBlockedByAnUnmetMappingRequirement() {
        var needy = R.ask("q", ["A"])
        var req = DevRequires(); req.mapping = ["g1": "y"]; needy.requires = req
        let t = DevTemplate(id: "ctl", title: "t", steps: [R.consent(), needy, R.rest("ops", ops: [R.readMode])])
        let layout = CRig.layout
        let block = DevRequirementCheck.controllerStartBlock(template: t, mapping: .default, layout: layout)
        XCTAssertEqual(block, "Needs G1 → Y: set it in Mapping first (leave Developer mode, press Mapping, pick, Done)")
        var met = ControlMapping.default
        met.setOutput(.pad(.y), for: "g1")
        XCTAssertNil(DevRequirementCheck.controllerStartBlock(template: t, mapping: met, layout: layout))
        // A template without ops keeps today's rule: only when every step would be skipped.
        let plain = DevTemplate(id: "p", title: "t", steps: [R.rest("a"), needy])
        XCTAssertNil(DevRequirementCheck.controllerStartBlock(template: plain, mapping: .default, layout: layout))
        // The core does not start such a run either.
        let rig = CRig()
        rig.send(.start(rig.setup([R.consent(), needy, R.rest("ops", ops: [R.readMode])])))
        XCTAssertEqual(rig.core.state, .idle)
        XCTAssertTrue(rig.log.isEmpty)
    }

    // MARK: Failure, refusal, stop

    func testAnOpThatIsRefusedEndsTheRunWithARestoreAndTheReportWaitsForIt() {
        let r = CRig()
        r.start([R.consent(), R.rest("ops", ops: [R.software, R.lightsAll]), R.ask("q", ["A"])])
        r.goOn()
        r.answerOps(step: 1, statuses: [0, 9])
        XCTAssertEqual(r.verdict(1), .fail("the controller did not accept: lights (status 9)"))
        XCTAssertEqual(r.attempt(1)?.controller?.map(\.status), [0, 9])
        XCTAssertEqual(r.core.state, .restoring)
        XCTAssertEqual(r.restores, 1)
        XCTAssertTrue(r.reports.isEmpty, "the report is written after the restore")
        XCTAssertEqual(r.dones, 0)
        XCTAssertEqual(r.core.currentStepIndex, nil)
        r.send(.restoreResult(CRig.restoredOK))
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertEqual(r.reports.count, 1)
        let report = r.reports[0]
        XCTAssertFalse(report.complete)
        XCTAssertEqual(report.header.restore, CRig.restoredOK)
        XCTAssertEqual(report.header.controllerChanged, false, "touched, and put back")
        XCTAssertEqual(report.steps.map(\.stepId), ["consent", "ops"], "the question after it was never asked")
        XCTAssertLessThan(try XCTUnwrap(r.index { $0 == .restoreController }), try XCTUnwrap(r.index { if case .writeReport = $0 { return true } else { return false } }))
        XCTAssertEqual(r.dones, 1)
        // Restore events outside a restore do nothing.
        let n = r.log.count
        r.send(.restoreResult(CRig.restoredOK))
        XCTAssertEqual(r.log.count, n)
    }

    func testNoAnswerAndAShortResultListAreFailuresToo() {
        let noAnswer = CRig()
        noAnswer.start([R.consent(), R.rest("ops", ops: [R.software])])
        noAnswer.goOn()
        noAnswer.answerOps(step: 1, statuses: [ControllerOpStatus.noReply])
        XCTAssertEqual(noAnswer.verdict(1), .fail("the controller did not accept: softwareMode (no answer)"))
        let short = CRig()
        short.start([R.consent(), R.rest("ops", ops: [R.software, R.lightsAll])])
        short.goOn()
        short.send(.controllerOpResult(step: 1, results: [DevControllerOpRecord(op: "softwareMode", status: 0)], tNs: short.now))
        XCTAssertEqual(short.verdict(1), .fail("the controller did not do all of this step's ops (1 of 2)"))
    }

    func testExpectRefusalRecordsTheStatusAndGoesOn() {
        var refusal = R.lightsAll
        refusal.expectRefusal = true
        let r = CRig()
        r.start([R.consent(), R.ask("q", ["Yes", "No"], ops: [refusal])])
        r.goOn()
        r.answerOps(step: 1, statuses: [9])
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ask), "the question is asked after the refused op")
        r.send(.answer("No"))
        XCTAssertEqual(r.attempt(1)?.controller?.first?.status, 9)
        XCTAssertEqual(r.attempt(1)?.answer, "No")
        // A read that is refused is not a failure either.
        let reads = CRig()
        reads.start([R.consent(), R.ask("q", ["Yes"], ops: [DevControllerOpSpec(op: "readKeyTable")])])
        reads.goOn()
        reads.answerOps(step: 1, statuses: [9])
        XCTAssertEqual(reads.core.state, .step(index: 1, phase: .ask))
    }

    func testStopDuringAnOpWaitsForItsResultThenRestoresThenWritesTheReport() {
        let r = CRig()
        r.start([R.consent(), R.rest("ops", ops: [R.software, R.lightsAll])])
        r.goOn()
        r.send(.stop)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller), "the op is not recalled")
        XCTAssertEqual(r.restores, 0)
        r.advance(2000)
        XCTAssertEqual(r.restores, 0, "still waiting for the op's answer")
        r.answerOps(step: 1)
        XCTAssertEqual(r.core.state, .restoring)
        XCTAssertEqual(r.restores, 1)
        XCTAssertTrue(r.reports.isEmpty)
        r.send(.restoreResult(CRig.restoredOK))
        XCTAssertEqual(r.reports.count, 1)
        let step = r.reports[0].steps.first { $0.stepId == "ops" }
        XCTAssertEqual(step?.attempts.last?.controller?.count, 2, "what the ops did is in the report")
        XCTAssertEqual(step?.attempts.last?.verdict, .invalid("stopped"))
        XCTAssertFalse(r.reports[0].complete)
    }

    func testOpsThatNeverAnswerEndTheStepAfterTheDeadline() {
        let r = CRig()
        r.start([R.consent(), R.rest("ops", ops: [R.software])])
        r.goOn()
        r.advance(61_000, step: 500)
        guard case .fail(let why)? = r.verdict(1) else { return XCTFail("\(String(describing: r.verdict(1)))") }
        XCTAssertTrue(why.hasPrefix("the controller did not answer"), why)
        XCTAssertEqual(r.core.state, .restoring)
    }

    func testAStopAtAQuestionAfterTheOpsRestoresFirst() {
        let r = CRig()
        r.start([R.consent(), R.ask("q", ["A"], ops: [R.software])])
        r.goOn()
        r.answerOps(step: 1)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ask))
        r.send(.stop)
        XCTAssertEqual(r.core.state, .restoring)
        XCTAssertEqual(r.restores, 1)
        // Stop again, Skip, Pause while restoring: nothing.
        for e in [DevRunCore.Event.stop, .skip, .pause, .back, .answer("A")] { r.send(e) }
        XCTAssertEqual(r.core.state, .restoring)
        XCTAssertEqual(r.restores, 1)
        r.send(.restoreResult(DevControllerRestoreRecord(ok: false, readBack: "mode: no answer", note: "the controller was off")))
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertEqual(r.reports[0].header.controllerChanged, true, "touched and not confirmed back")
        XCTAssertEqual(r.reports[0].header.restore?.ok, false)
        XCTAssertTrue(r.reports[0].notes.contains { $0.contains("could not be confirmed back") })
    }

    func testTheReportWaitsForTheRestoreButNotForever() {
        let r = CRig()
        r.start([R.consent(), R.ask("q", ["A"], ops: [R.software])])
        r.goOn()
        r.answerOps(step: 1)
        r.send(.stop)
        r.advance(9_000, step: 500)
        XCTAssertEqual(r.core.state, .restoring)
        XCTAssertTrue(r.reports.isEmpty)
        r.advance(1_500, step: 500)
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertEqual(r.reports.count, 1)
        XCTAssertEqual(r.reports[0].header.restore?.ok, false)
        XCTAssertEqual(r.reports[0].header.restore?.readBack, "not read back")
        XCTAssertEqual(r.reports[0].header.controllerChanged, true)
        // A result that comes after the deadline is ignored.
        let n = r.log.count
        r.send(.restoreResult(CRig.restoredOK))
        XCTAssertEqual(r.log.count, n)
    }

    func testARunThatOnlyReadStillConfirmsTheControllerButIsNotChanged() {
        let r = CRig()
        r.start([R.rest("ops", ops: [R.readMode])])
        r.answerOps(step: 0)
        r.send(.stop)
        XCTAssertEqual(r.restores, 1, "the read-back is worth having")
        r.send(.restoreResult(CRig.restoredOK))
        XCTAssertEqual(r.reports[0].header.controllerChanged, false)
        XCTAssertFalse(r.core.controllerTouched)
    }

    func testTheReportOfAnOpRunComesBeforeTheInputPathIsPutBack() {
        // The path comes after the restore and the report, for a run on the engine path.
        let r = CRig()
        var s = r.setup([R.consent(), R.ask("q", ["A"], ops: [R.software])])
        s.target = .engine
        r.send(.enginePid(100))
        var st = TapStatusReport()
        st.pid = 100; st.path = "engine"; st.armed = "inert"; st.connected = true; st.capTap = true; st.capXlate = true
        r.send(.status(st))
        r.send(.controllerActive(true)); r.send(.readerMatched(1)); r.advance(400)
        r.send(.start(s))
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ask))
        r.goOn(); r.answerOps(step: 1)
        r.send(.stop)
        r.send(.restoreResult(CRig.restoredOK))
        let restoreAt = try! XCTUnwrap(r.index { $0 == .restoreController })
        let reportAt = try! XCTUnwrap(r.index { if case .writeReport = $0 { return true } else { return false } })
        let pathAt = try! XCTUnwrap(r.index { $0 == .restorePath })
        XCTAssertLessThan(restoreAt, reportAt)
        XCTAssertLessThan(reportAt, pathAt)
        XCTAssertLessThan(pathAt, try! XCTUnwrap(r.index { $0 == .done }))
    }

    func testATemplateWithoutOpsKeepsTodaysOrderAndHeader() {
        let r = CRig()
        r.start([R.rest("a"), R.rest("b")])
        r.advance(2500)
        r.send(.stop)
        XCTAssertEqual(r.core.state, .finished, "no restore, no waiting")
        XCTAssertEqual(r.restores, 0)
        XCTAssertFalse(r.core.usesController)
        let complete = CRig()
        complete.start([R.ask("q", ["A"])])
        complete.send(.answer("A"))
        XCTAssertEqual(complete.reports.count, 1)
        XCTAssertNil(complete.reports[0].header.restore)
        XCTAssertNil(complete.reports[0].header.controllerChanged)
        XCTAssertTrue(complete.reports[0].complete)
        XCTAssertEqual(complete.restores, 0)
    }

    // MARK: Restored early

    func testRestoredEarlyEndsTheRunAndIsNeverResumed() {
        let early = DevControllerRestoreRecord(ok: true, readBack: "mode: the controller's own", note: "")
        // In the ready phase of a step.
        let r = CRig()
        r.start([R.consent(), R.rest("ops", ops: [R.software]), R.ask("q", ["A"])])
        r.goOn(); r.answerOps(step: 1)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ready))
        r.send(.restoredEarly(reason: "the controller was switched off and on", early))
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertEqual(r.restores, 0, "it was given back already")
        XCTAssertEqual(r.reports.count, 1)
        XCTAssertFalse(r.reports[0].complete)
        XCTAssertEqual(r.reports[0].header.restore, early)
        XCTAssertEqual(r.reports[0].header.controllerChanged, false)
        XCTAssertTrue(r.reports[0].notes.contains { $0.contains("the controller was switched off and on") && $0.contains("not resumed") })
        XCTAssertEqual(r.reports[0].steps.first { $0.stepId == "ops" }?.attempts.last?.controller?.count, 1)
        let n = r.log.count
        for e in [DevRunCore.Event.resume, .answer("A"), .controllerOpResult(step: 1, results: [], tNs: r.now), .restoredEarly(reason: "x", early)] { r.send(e) }
        XCTAssertEqual(r.log.count, n, "a run is never resumed after it")

        // While paused (the controller went off in the ready phase), and the restore was not confirmed.
        let p = CRig()
        p.start([R.consent(), R.rest("ops", ops: [R.software])])
        p.goOn(); p.answerOps(step: 1)
        p.send(.controllerActive(false))
        guard case .paused = p.core.state else { return XCTFail("\(p.core.state)") }
        p.send(.restoredEarly(reason: "the controller was switched off and on", DevControllerRestoreRecord(ok: false, readBack: "not read back", note: "no answer")))
        XCTAssertEqual(p.core.state, .finished)
        XCTAssertEqual(p.reports[0].header.controllerChanged, true)

        // While ops are in flight.
        let f = CRig()
        f.start([R.consent(), R.rest("ops", ops: [R.software])])
        f.goOn()
        f.send(.restoredEarly(reason: "the Mac went to sleep", early))
        XCTAssertEqual(f.core.state, .finished)
        f.answerOps(step: 1)
        XCTAssertEqual(f.reports.count, 1, "the late result changes nothing")
    }

    func testRestoredEarlyDuringTheFinalRestoreJustCompletesIt() {
        let r = CRig()
        r.start([R.consent(), R.ask("q", ["A"], ops: [R.software])])
        r.goOn(); r.answerOps(step: 1)
        r.send(.stop)
        XCTAssertEqual(r.core.state, .restoring)
        r.send(.restoredEarly(reason: "the Mac woke up", CRig.restoredOK))
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertEqual(r.reports.count, 1)
    }

    func testCmdQWritesTheReportAtOnceWithWhatIsKnown() {
        // Touched, no restore result: the report says so and nothing waits.
        let r = CRig()
        r.start([R.consent(), R.ask("q", ["A"], ops: [R.software])])
        r.goOn(); r.answerOps(step: 1)
        r.send(.terminate)
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertEqual(r.restores, 0)
        XCTAssertEqual(r.reports.count, 1)
        XCTAssertEqual(r.reports[0].header.restore?.ok, false)
        XCTAssertEqual(r.reports[0].header.controllerChanged, true)
        XCTAssertTrue(r.reports[0].notes.contains("the app was quit during the run"))
        // Quit while the restore is in flight.
        let w = CRig()
        w.start([R.consent(), R.ask("q", ["A"], ops: [R.software])])
        w.goOn(); w.answerOps(step: 1)
        w.send(.stop)
        w.send(.terminate)
        XCTAssertEqual(w.core.state, .finished)
        XCTAssertEqual(w.reports.count, 1)
        XCTAssertEqual(w.reports[0].header.restore?.ok, false)
        // Quit before anything was written.
        let n = CRig()
        n.start([R.consent(), R.ask("q", ["A"], ops: [R.software])])
        n.send(.answer("Stop"))
        XCTAssertEqual(n.reports[0].header.controllerChanged, false)
    }

    func testOpsAreNotDoneTwiceWhenAPausedStepIsResumed() {
        let r = CRig()
        r.start([R.consent(), R.rest("ops", ops: [R.readMode]), R.ask("q", ["A"])])
        r.goOn(); r.answerOps(step: 1)
        r.send(.controllerActive(false))
        guard case .paused = r.core.state else { return XCTFail("\(r.core.state)") }
        r.send(.controllerActive(true))
        r.send(.resume)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ready))
        XCTAssertEqual(r.opBatches.count, 1)
        r.send(.skip)
        XCTAssertEqual(r.attempt(1)?.controller?.map(\.op), ["readMode"], "what the ops said is still on the step")
    }

    // MARK: Questions

    func testAnAnswerIsRecordedWithItsTime() {
        let r = CRig()
        r.start([R.ask("q", ["Profile light (G3)", "Light bar", "Nothing lit"]), R.ask("q2", ["Yes"])])
        r.send(.controllerActive(false))
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ask), "a question needs no controller, and no ready gate")
        r.send(.pause)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ask))
        XCTAssertTrue(r.core.isDialogueStep)
        r.advance(1500)
        r.send(.answer("Light bar"))
        XCTAssertEqual(r.attempt(0)?.answer, "Light bar")
        XCTAssertEqual(try XCTUnwrap(r.attempt(0)?.answeredMs), 1500, accuracy: 60)
        XCTAssertEqual(r.attempt(0)?.timedOut, nil)
        XCTAssertEqual(r.attempt(0)?.verdict, .recorded("Answered: Light bar."))
        XCTAssertTrue(r.attempt(0)?.metrics.detail.contains("Light bar") == true, "the table shows the answer")
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ask))
        // Skip leaves a question unanswered and goes on.
        r.send(.skip)
        XCTAssertEqual(r.verdict(1), .skipped("by user"))
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertTrue(r.reports[0].complete)
    }

    func testAnAskHasNoCaptureWindowAndTheInstructionIsItsTitle() {
        let r = CRig()
        var q = R.ask("q", ["A"])
        q.detail = "Look at the controller."
        r.start([q])
        var instruction: (String, String, UInt64?)?
        for a in r.log { if case .setInstruction(let t, let d, let total, _) = a { instruction = (t, d, total) } }
        XCTAssertEqual(instruction?.0, "Which one is lit?")
        XCTAssertEqual(instruction?.1, "Look at the controller.")
        XCTAssertNil(instruction?.2, "an untimed question has no ring")
        XCTAssertNil(r.core.currentAsk?.seconds)
    }

    func testATimedQuestionRecordsTheClickOrTheTimeout() {
        let clicked = CRig()
        clicked.start([R.ask("q", ["Now"], seconds: 600)])
        XCTAssertEqual(clicked.core.currentAsk?.seconds, 600)
        clicked.advance(12_000, step: 500)
        clicked.send(.answer("Now"))
        XCTAssertEqual(try XCTUnwrap(clicked.attempt(0)?.answeredMs), 12_000, accuracy: 600)
        XCTAssertNil(clicked.attempt(0)?.timedOut)

        let ran = CRig()
        ran.start([R.ask("q", ["Now"], seconds: 5), R.rest("after")])
        var ring: UInt64?
        for a in ran.log { if case .setInstruction(_, _, let total, _) = a { ring = total } }
        XCTAssertEqual(ring, 5_000_000_000, "the ring counts the question down")
        ran.advance(4_500, step: 500)
        XCTAssertEqual(ran.core.state, .step(index: 0, phase: .ask))
        ran.advance(1_000, step: 500)
        XCTAssertEqual(ran.core.state, .step(index: 1, phase: .ready))
        XCTAssertEqual(ran.attempt(0)?.timedOut, true)
        XCTAssertNil(ran.attempt(0)?.answer)
        XCTAssertEqual(ran.verdict(0), .recorded("No change in 5 s."))
        XCTAssertEqual(ran.attempt(0)?.metrics.detail, "no change in 5 s")
        // An answer after the time is up is ignored (the question is gone).
        ran.send(.answer("Now"))
        XCTAssertEqual(ran.core.state, .step(index: 1, phase: .ready))
    }

    func testPlaceholdersInAnAskAreFilledFromTheStartSlot() {
        var q = R.ask("q", ["Yes", "No"])
        q.title = "Is the light back to {profileStart}?"
        let r = CRig()
        r.start([q], profileNames: ["Blue", "Red", "Green"], profileStart: 2)
        var title = ""
        for a in r.log { if case .setInstruction(let t, _, _, _) = a { title = t } }
        XCTAssertEqual(title, "Is the light back to Green?")
        let none = CRig()
        none.start([q], profileNames: ["Blue", "Red", "Green"], profileStart: nil)
        for a in none.log { if case .setInstruction(let t, _, _, _) = a { title = t } }
        XCTAssertEqual(title, "Is the light back to the colour it had when the run began?")
    }

    // MARK: Power step

    func testThePowerStepEndsWhenTheControllerWentOffAndCameBack() {
        let r = CRig()
        r.start([R.consent(), R.power(), R.ask("q", ["A"])])
        r.goOn()
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .power))
        XCTAssertEqual(r.suspends, [true], "the guard is told at the start of the step")
        XCTAssertTrue(r.core.isDialogueStep)
        // Coming on again without having been off is not it.
        r.send(.controllerActive(true))
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .power))
        r.advance(1000)
        r.send(.controllerActive(false))
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .power), "exempt from the controller-off pause")
        r.advance(4000)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .power), "a power step has no ready gate and waits")
        XCTAssertEqual(r.suspends, [true])
        r.send(.controllerActive(true))
        XCTAssertEqual(r.core.state, .step(index: 2, phase: .ask))
        XCTAssertEqual(r.suspends, [true, false])
        guard case .recorded(let text)? = r.verdict(1) else { return XCTFail("\(String(describing: r.verdict(1)))") }
        XCTAssertTrue(text.contains("went off and came back after 4.0 s"), text)
    }

    /// Row 21: a run under the hold has no lease. The power step is the owner's own, nothing is restored, the run goes on, and every
    /// step's attempt carries the hold's status at its start and its end.
    func testARunUnderTheHoldSurvivesThePowerCycleAndRecordsTheHoldAtEveryStepsStartAndEnd() {
        func status(_ state: String, lapses: Int = 0, total: Int = 0, setUps: Int) -> DevHoldStatus {
            var s = DevHoldStatus(); s.state = state; s.lapses = lapses; s.lapsesTotal = total; s.setUps = setUps; return s
        }
        let r = CRig()
        r.start([R.ask("q", ["Yes"]), R.power(), R.ask("after", ["Yes"])], underHold: true, holdAtStart: status("held", setUps: 1))
        XCTAssertEqual(r.core.currentAsk?.choices, ["Yes"])
        r.advance(500)
        r.send(.hold(status("held", lapses: 1, total: 1, setUps: 1)))
        r.send(.answer("Yes"))
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .power))
        r.advance(500)
        r.send(.controllerActive(false))
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .power), "the power cycle does not pause or end the run")
        r.send(.hold(status("off", total: 1, setUps: 1)))
        r.advance(3000)
        r.send(.hold(status("settingUp", total: 1, setUps: 2)))
        r.send(.controllerActive(true))
        XCTAssertEqual(r.core.state, .step(index: 2, phase: .ask), "the controller coming back ends the step, as always")
        r.advance(500)
        r.send(.hold(status("held", total: 1, setUps: 2)))
        r.send(.answer("Yes"))
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertEqual(r.restores, 0, "no lease, so nothing is given back")
        XCTAssertEqual(r.consents, 0)
        XCTAssertTrue(r.opBatches.isEmpty, "nothing was asked of the controller")
        let q = r.attempt(0)?.hold, power = r.attempt(1)?.hold, after = r.attempt(2)?.hold
        XCTAssertEqual(q?.atStart, status("held", setUps: 1))
        XCTAssertEqual(q?.atEnd, status("held", lapses: 1, total: 1, setUps: 1))
        XCTAssertEqual(power?.atStart, status("held", lapses: 1, total: 1, setUps: 1))
        XCTAssertEqual(power?.atEnd, status("settingUp", total: 1, setUps: 2))
        XCTAssertEqual(after?.atStart, status("settingUp", total: 1, setUps: 2))
        XCTAssertEqual(after?.atEnd, status("held", total: 1, setUps: 2))
    }

    func testARunThatIsNotUnderTheHoldKeepsNoHoldRecord() {
        let r = CRig()
        r.start([R.ask("q", ["Yes"])], holdAtStart: DevHoldStatus())
        r.send(.hold(DevHoldStatus()))
        r.send(.answer("Yes"))
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertNil(r.attempt(0)?.hold, "other reports keep their bytes")
    }

    func testThePowerStepGivesUpAfter120SecondsAsInconclusive() {
        let r = CRig()
        r.start([R.consent(), R.power(), R.ask("q", ["A"])])
        r.goOn()
        r.advance(119_000, step: 1000)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .power))
        r.advance(2_000, step: 1000)
        XCTAssertEqual(r.core.state, .step(index: 2, phase: .ask))
        XCTAssertEqual(r.verdict(1), .inconclusive("the controller was not switched off and on"))
        XCTAssertEqual(r.suspends, [true, false])
        // A shorter limit in the template is honoured.
        let short = CRig()
        short.start([R.power(seconds: 3)])
        short.advance(3_500, step: 500)
        XCTAssertEqual(short.core.state, .finished)
        XCTAssertEqual(short.verdict(0), .inconclusive("the controller was not switched off and on"))
    }

    func testTheGuardIsToldWhenAPowerStepEndsInAnyWay() {
        // Skip.
        let skip = CRig()
        skip.start([R.power(), R.ask("q", ["A"])])
        skip.send(.skip)
        XCTAssertEqual(skip.suspends, [true, false])
        // Stop (the report is written, and the suspension is over before it).
        let stop = CRig()
        stop.start([R.power()])
        stop.send(.stop)
        XCTAssertEqual(stop.suspends, [true, false])
        // Restored early.
        let early = CRig()
        early.start([R.consent(), R.power()])
        early.goOn()
        early.send(.restoredEarly(reason: "the Mac went to sleep", CRig.restoredOK))
        XCTAssertEqual(early.suspends, [true, false])
        // Already off when the step begins: coming back is enough.
        let off = CRig()
        off.start([R.power()], profileNames: [])
        XCTAssertEqual(off.core.state, .step(index: 0, phase: .power))
    }

    // MARK: Recordings

    func testSoftwareEventsAndConsumerReportsAreKeptOnStepsThatRecordTheReceiver() {
        let r = CRig()
        r.start([R.consent(), R.ask("q", ["A"])], recordReceiver: true)
        r.goOn()
        r.advance(100)
        let base = r.now
        r.send(.softwareEvent(hex: "03 01 02", tNs: base + 5_000_000))
        r.send(.consumerReport(DevConsumerReport(tNs: base + 7_000_000, bytes: [0x11, 0x04])))
        r.send(.softwareEvent(hex: "03 00", tNs: base + 9_000_000))
        r.send(.answer("A"))
        let a = r.attempt(1)
        XCTAssertEqual(a?.softwareEvents?.map(\.hex), ["03 01 02", "03 00"])
        XCTAssertEqual(a?.consumer?.map(\.hex), ["11 04"])
        // Milliseconds from the step's start (an ask has no window), like the receiver frames.
        let startNs = a?.startedNs ?? 0
        XCTAssertEqual(try XCTUnwrap(a?.softwareEvents?.first).t, Double(base + 5_000_000 - startNs) / 1e6, accuracy: 0.001)
        XCTAssertNotNil(a?.receiver, "alongside today's receiver key")
        XCTAssertNil(a?.softwareEventsDropped)
        // The first step recorded none: the keys are absent, not empty.
        XCTAssertNil(r.attempt(0)?.softwareEvents)
        XCTAssertNil(r.attempt(0)?.consumer)
    }

    func testAStepThatDoesNotRecordKeepsNothing() {
        let r = CRig()
        r.start([R.ask("q", ["A"])])
        r.send(.softwareEvent(hex: "03 01", tNs: r.now))
        r.send(.consumerReport(DevConsumerReport(tNs: r.now, bytes: [0x11, 0x01])))
        r.send(.answer("A"))
        XCTAssertNil(r.attempt(0)?.softwareEvents)
        XCTAssertNil(r.attempt(0)?.consumer)
        XCTAssertNil(r.attempt(0)?.receiver)
    }

    func testTheRecordingsAreCappedLikeTheReceiversWithADroppedCount() {
        let r = CRig()
        r.start([R.ask("q", ["A"])], recordReceiver: true)
        for i in 0..<(DevRecorder.maxFramesPerStep + 7) {
            r.send(.softwareEvent(hex: "03 \(String(format: "%02x", i % 256))", tNs: r.now))
        }
        for _ in 0..<(DevRecorder.maxFramesPerStep + 2) { r.send(.consumerReport(DevConsumerReport(tNs: r.now, bytes: [0x11, 0x01]))) }
        r.send(.answer("A"))
        XCTAssertEqual(r.attempt(0)?.softwareEvents?.count, DevRecorder.maxFramesPerStep)
        XCTAssertEqual(r.attempt(0)?.softwareEventsDropped, 7)
        XCTAssertEqual(r.attempt(0)?.consumer?.count, DevRecorder.maxFramesPerStep)
        XCTAssertEqual(r.attempt(0)?.consumerDropped, 2)
    }

    func testTheWholeReportRoundTripsThroughTheFile() throws {
        var refusal = CRig.lightsAll
        refusal.expectRefusal = true
        let r = CRig()
        r.start([R.consent(), R.ask("q", ["Yes"], ops: [refusal])], recordReceiver: true)
        r.goOn()
        r.answerOps(step: 1, statuses: [9])
        r.send(.softwareEvent(hex: "03 01", tNs: r.now))
        r.send(.answer("Yes"))
        XCTAssertEqual(r.core.state, .restoring)
        r.send(.restoreResult(CRig.restoredOK))
        let report = try XCTUnwrap(r.reports.last)
        XCTAssertTrue(report.complete)
        let back = try XCTUnwrap(DevRunReport.decode(try report.encoded()))
        XCTAssertEqual(back, report)
        XCTAssertEqual(back.steps[1].attempts.last?.controller?.first?.status, 9)
        XCTAssertEqual(back.steps[1].attempts.last?.answer, "Yes")
    }

    // MARK: A press that shows only as a software event (H4 version 2)

    func testASoftwareEventRiseStartsARecordWindow() {
        let r = CRig()
        r.start([R.press()], recordReceiver: true, keyTable: R.keyTable)
        r.untilGo()
        // Profile handed to the app: the receiver stays quiet, the press is a software event only.
        r.idle(300)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ready), "no press yet")
        r.event(R.profileDown)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .window))
        r.idle(150)
        r.event(R.up)
        r.idle(600)
        XCTAssertEqual(r.core.state, .finished, "one press and its release end the step early (rises 1)")
        let a = r.attempt(0)
        guard case .recorded? = a?.verdict else { return XCTFail("\(String(describing: a?.verdict))") }
        XCTAssertEqual(a?.pressSource, "softwareEvent")
        XCTAssertEqual(a?.softwareEvents?.map(\.hex), [R.profileDown, R.up])
        XCTAssertNil(a?.timedOut)
    }

    func testAReceiverFrameStillOpensTheWindowAndSaysNothingOfASoftwareSource() {
        let r = CRig()
        r.start([R.press()], recordReceiver: true, keyTable: R.keyTable)
        r.untilGo()
        r.holdProfile(100)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .window))
        r.idle(800)
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertNil(r.attempt(0)?.pressSource)
    }

    /// With rises 2 the step ends early only on two presses: one press that shows in both places must not count twice.
    private func pairedPress(_ r: CRig, eventFirst: Bool, gapMs: Double = 40) {
        if eventFirst {
            r.event(R.profileDown)
            r.now += UInt64(gapMs * 1e6)
            r.holdProfile(100)
        } else {
            r.now += 10_000_000
            r.frame(profile: true)
            r.event(R.profileDown, after: gapMs)
            r.holdProfile(100)
        }
        r.event(R.up)
        r.idle(500)
    }

    func testAFrameRisePlusTheSoftwareEvent40msLaterIsOnePress() {
        let r = CRig()
        r.start([R.press(rises: 2)], recordReceiver: true, keyTable: R.keyTable)
        r.untilGo()
        pairedPress(r, eventFirst: false)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .window), "one press so far: the step asks for two")
        pairedPress(r, eventFirst: false)
        r.idle(600)
        XCTAssertEqual(r.core.state, .finished)
    }

    func testTheSoftwareEventFirstAndTheFrame40msLaterIsOnePressToo() {
        let r = CRig()
        r.start([R.press(rises: 2)], recordReceiver: true, keyTable: R.keyTable)
        r.untilGo()
        pairedPress(r, eventFirst: true)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .window), "one press so far: the step asks for two")
        pairedPress(r, eventFirst: true)
        r.idle(600)
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertEqual(r.attempt(0)?.pressSource, "softwareEvent", "the event came first and opened the window")
    }

    func testTwoPressesFartherApartThanThePairingWindowAreTwo() {
        let r = CRig()
        r.start([R.press(rises: 2)], recordReceiver: true, keyTable: R.keyTable)
        r.untilGo()
        // Frame press, then a software press 400 ms later: not the same press.
        r.holdProfile(100)
        r.idle(100)
        r.event(R.profileDown, after: 300)
        r.event(R.up, after: 100)
        r.idle(600)
        XCTAssertEqual(r.core.state, .finished, "two presses")
    }

    func testABitOfAControlThatIsNotInTheStepDoesNothing() {
        let r = CRig()
        r.start([R.press()], recordReceiver: true, keyTable: R.keyTable)
        r.untilGo()
        r.event(R.event(1 << 5))            // A's bit, the step records Profile
        r.idle(200)
        r.event(R.event(0))
        r.idle(1500)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ready), "still waiting for Profile")
        // Profile's own bit while A is already down is a rise of Profile only.
        r.event(R.event((1 << 5) | (1 << 31)))
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .window))
    }

    func testAHeldKeyAcrossTheStepBoundaryIsNotARiseOfTheNextStep() {
        let r = CRig()
        var other = R.press("first")
        other.controls = ["a"]
        r.start([other, R.press("second")], recordReceiver: true, keyTable: R.keyTable)
        r.untilGo()
        r.event(R.event(1 << 31))           // Profile goes down during the first step (which records A): not its control
        r.event(R.event(1 << 5 | 1 << 31))  // A goes down: the first step opens and records the press of A
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .window))
        r.event(R.event(1 << 31))           // A up, Profile still down
        r.idle(900)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ready))
        r.untilGo()
        r.event(R.event(1 << 31))           // the same mask again: Profile did not rise
        r.idle(500)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ready), "Profile was already down; no rise")
        r.event(R.up)
        r.event(R.profileDown, after: 300)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .window))
    }

    func testWithoutAKeyTableASoftwareEventOpensNothing() {
        let r = CRig()
        r.start([R.press()], recordReceiver: true)
        r.untilGo()
        r.event(R.profileDown)
        r.idle(300)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ready))
    }

    func testSoftwareEventsThatAreNotAMaskAreOnlyRecorded() {
        let r = CRig()
        r.start([R.press()], recordReceiver: true, keyTable: R.keyTable)
        r.untilGo()
        r.event("03 01 02")
        r.event("03 00 02 00 00 00 80")      // another source
        r.event("11 04")
        r.idle(200)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ready))
    }

    // MARK: A press that may show nowhere (`expect.noPressSeconds`)

    func testNoPressIn10SecondsEndsTheStepAsARecordedResultAndTheRunGoesOn() {
        let r = CRig()
        r.start([R.press(noPress: 10), R.ask("q", ["A"])], recordReceiver: true, keyTable: R.keyTable)
        r.untilGo()
        let go = r.now
        r.idle(9_000)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ready), "still waiting at 9 s")
        r.idle(1_200)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ask), "moved on by itself")
        let a = r.attempt(0)
        XCTAssertEqual(a?.verdict, .recorded("No press reached the app in 10 s."))
        XCTAssertEqual(a?.metrics.detail, "No press reached the app in 10 s.")
        XCTAssertEqual(a?.timedOut, true)
        XCTAssertGreaterThanOrEqual(r.now - go, 10_000_000_000)
        XCTAssertNotNil(a?.receiver, "what the receiver showed meanwhile is kept")
        XCTAssertNil(a?.pressSource)
        r.send(.answer("A"))
        XCTAssertEqual(r.core.state, .finished)
    }

    func testAPressInTimeCancelsTheNoPressEnding() {
        let r = CRig()
        r.start([R.press(noPress: 10)], recordReceiver: true, keyTable: R.keyTable)
        r.untilGo()
        r.idle(9_500)
        r.event(R.profileDown)
        r.idle(3_000)
        r.event(R.up)
        r.idle(600)
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertNil(r.attempt(0)?.timedOut)
        XCTAssertEqual(r.attempt(0)?.pressSource, "softwareEvent")
    }

    // MARK: The owner's row 20 run of 2026-11-30 (LT pulled before Go, the unseen 10 s, nothing green)

    func testAPressBeforeGoOnAPressStepCountsOnceTheControlWasSeenAtRest() {
        let r = CRig()
        r.start([R.press(noPress: 10)], recordReceiver: true, keyTable: R.keyTable)
        r.idle(100)                                    // the step is on screen, Profile up: seen at rest
        XCTAssertFalse(r.core.isGo, "before Go")
        r.holdProfile(200)                             // the owner presses at once, as the title says
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .window), "the press counts: Go is the press")
        r.frame(profile: false)
        r.idle(1_000)
        XCTAssertEqual(r.core.state, .finished, "ended early: back at rest")
        let a = r.attempt(0)
        XCTAssertEqual(a?.earlyPress, true)
        XCTAssertNil(a?.timedOut)
        XCTAssertTrue(a?.metrics.detail.hasSuffix(DevRecorder.earlyPressText) ?? false, a?.metrics.detail ?? "")
        XCTAssertFalse(DevRunCore.noPressRecorded(r.core.results[0][0], kind: .record), "a press: green")
    }

    /// Row 20 again (17:48): LT and RT pulled before Go ran their whole 20 s, because the step's rest was the frame just before
    /// the pull crossed the press threshold (LT part way down), which the trigger never showed again.
    func testATriggerPulledBeforeGoEndsSoonAfterItIsLetGo() {
        let r = CRig()
        var lt = DevStep(id: "lt", kind: .record, controls: ["lt"], title: "Pull LT fully once", readySeconds: 1)
        var e = DevExpect(); e.rises = 1; e.noPressSeconds = 10; lt.expect = e
        r.start([lt], recordReceiver: true, keyTable: R.keyTable)
        func trigger(_ v: UInt16, _ ms: Double) {
            var f = GamepadFrame.idle
            f.lt = v
            r.now += UInt64(ms * 1e6)
            r.send(.frame(f, tNs: r.now))
            r.send(.tick(r.now))
        }
        r.idle(100)                                          // at rest in the step
        for v: UInt16 in [20, 60, 90] { trigger(v, 10) }      // the pull begins, under the press threshold
        trigger(1023, 10)                                    // fully pulled: counted before Go
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .window))
        let pulled = r.now
        for _ in 0..<20 { trigger(1023, 10) }
        for v: UInt16 in [500, 80, 30, 7, 0] { trigger(v, 10) }
        r.idle(1_000)
        XCTAssertEqual(r.core.state, .finished, "ended once LT was back, not after 20 s")
        XCTAssertLessThan(r.now - pulled, 2_000_000_000)
        XCTAssertEqual(r.attempt(0)?.earlyPress, true)
        XCTAssertEqual(DevRunCore.withoutTriggers([0xFF, 0xFF, 0x8F, 1, 2, 3, 4]), [0, 0, 0x80, 1, 2, 3, 4], "the hat stays")
    }

    func testAPressCarriedIntoTheStepDoesNotCountBeforeGo() {
        let r = CRig()
        r.start([R.press(noPress: 10)], recordReceiver: true, keyTable: R.keyTable)
        r.holdProfile(600)                             // down from the step's first frame: not seen at rest in the step
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ready))
        XCTAssertFalse(r.core.isGo)
        r.frame(profile: false)
        r.untilGo()
        r.holdProfile(200)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .window))
        r.frame(profile: false)
        r.idle(1_000)
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertNil(r.attempt(0)?.earlyPress, "pressed after Go as before")
    }

    func testAfterGoTheNoPressTimeIsTheRingAndTheWordsSaySo() throws {
        let r = CRig()
        r.start([R.press(noPress: 10)], recordReceiver: true, keyTable: R.keyTable)
        r.untilGo()
        r.idle(50)
        let last = try XCTUnwrap(r.log.compactMap { action -> (String, UInt64?)? in
            if case .setInstruction(_, let detail, let total, _) = action { return (detail, total) } else { return nil }
        }.last)
        XCTAssertTrue(last.0.hasPrefix("Your turn: do it now. If nothing is pressed, this step moves on by itself when the ring runs out (10 s)."), last.0)
        XCTAssertEqual(last.1, 10_000_000_000, "the ring counts the 10 s")
        XCTAssertFalse(last.0.contains("Take your time"))
    }

    func testAPressStepThatRanOutIsAmberAndATimedQuestionIsNot() {
        let r = CRig()
        r.start([R.press(noPress: 10), R.ask("q", ["Nothing changed", "Not sure"], seconds: 5)], recordReceiver: true, keyTable: R.keyTable)
        r.untilGo()
        r.idle(10_500)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ask))
        XCTAssertTrue(DevRunCore.noPressRecorded(r.core.results[0][0], kind: .record), "no press: amber")
        r.idle(6_000)
        XCTAssertEqual(r.attempt(1)?.timedOut, true)
        XCTAssertFalse(DevRunCore.noPressRecorded(r.core.results[0][1], kind: .ask), "a question that ran out is a nothing-changed answer: green")
        XCTAssertEqual(DevPalette.recorded, DevPalette.pass, "a done step is green")
    }

    // MARK: Typed answers (owner, 2026-11-30: "just allow me to type it answer")

    func testATypedAnswerIsKeptInTheOwnersWordsWithTheTimeTypingBegan() {
        let r = CRig()
        r.start([R.ask("q", ["Nothing happened", "Something else", "Not sure"]), R.ask("next", ["A"])])
        r.idle(4_000)
        r.send(.typingStarted)                         // the owner saw it at 4 s and began typing
        r.idle(9_000)                                  // typing takes a while
        r.send(.typedAnswer("  Something else: the bar went off and on  "))
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ask))
        let a = r.attempt(0)
        XCTAssertEqual(a?.answer, "Something else: the bar went off and on")
        XCTAssertEqual(a?.typed, true)
        XCTAssertEqual(a?.verdict, .recorded("Typed: Something else: the bar went off and on."))
        XCTAssertEqual(try XCTUnwrap(a?.answeredMs), 4_000, accuracy: 60, "when typing began, not when Return was pressed")
        XCTAssertNil(r.attempt(1))
    }

    func testTypingStopsATimedQuestionRunningOut() {
        let r = CRig()
        r.start([R.ask("q", ["Nothing changed", "Something else", "Not sure"], seconds: 5), R.ask("next", ["A"])])
        r.idle(3_000)
        r.send(.typingStarted)
        r.idle(10_000)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ask), "still open while the owner types")
        r.send(.typedAnswer("it blinked twice."))
        XCTAssertEqual(r.attempt(0)?.verdict, .recorded("Typed: it blinked twice."), "the owner's full stop is not doubled")
        XCTAssertNil(r.attempt(0)?.timedOut)
        XCTAssertEqual(r.attempt(0)?.answer, "it blinked twice.")
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ask))
    }

    func testTheConsentAskTakesNoTypedAnswerAndEmptyWordsAreIgnored() {
        let r = CRig()
        r.start([R.consent(), R.ask("q", ["A"])])
        r.idle(200)
        r.send(.typingStarted)
        r.send(.typedAnswer("go"))
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ask), "Go on and Stop only")
        XCTAssertEqual(r.consents, 0)
        r.send(.answer(DevChoices.goOn))
        r.idle(200)
        r.send(.typedAnswer("   "))
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ask), "nothing typed: still asking")
        XCTAssertTrue(DevInstructionBox.opensTextBox("Something else"))
        XCTAssertTrue(DevInstructionBox.opensTextBox("Somewhere else"))
        XCTAssertFalse(DevInstructionBox.opensTextBox("Not sure"))
    }

    // MARK: Continue after a stop (owner, 2026-11-30: "I pressed ESC accidentally. Why can't I resume?")

    func testAStoppedRunContinuesFromTheStepItStoppedInAndKeepsWhatItHad() {
        let r = CRig()
        r.start([R.ask("one", ["A", "Not sure"]), R.ask("two", ["B", "Not sure"]), R.ask("three", ["C", "Not sure"])])
        r.idle(200)
        r.send(.answer("A"))
        r.idle(200)
        r.send(.stop)                                   // stopped in step two
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertEqual(r.core.unfinishedSteps(), [1, 2], "the step it stopped in and the one after")
        r.send(.continueRun())
        r.idle(500)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ask))
        r.send(.answer("B"))
        r.idle(200)
        r.send(.answer("C"))
        r.idle(200)
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertEqual(r.attempt(0)?.answer, "A", "the result from before the stop stays")
        XCTAssertEqual(r.attempt(1)?.answer, "B")
        XCTAssertEqual(r.attempt(2)?.answer, "C")
        XCTAssertEqual(r.core.unfinishedSteps(), [], "nothing left to continue")
        XCTAssertTrue(r.core.notes.contains { $0.hasPrefix("Continued from step 2 (two) after the run was stopped") }, "\(r.core.notes)")
    }

    func testARunThatChangesTheControllerHasNoContinue() {
        let r = CRig()
        r.start([R.consent(), R.ask("q", ["A"], ops: [R.software]), R.ask("later", ["A"])])
        r.goOn()
        r.answerOps(step: 1)
        r.send(.stop)
        r.send(.restoreResult(CRig.restoredOK))
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertEqual(r.core.unfinishedSteps(), [], "no re-run where the controller is changed: consent and software mode would be skipped")
    }

    func testNoPressWithoutTheFieldWaitsForever() {
        let r = CRig()
        r.start([R.press()], recordReceiver: true, keyTable: R.keyTable)
        r.untilGo()
        r.idle(30_000)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ready))
    }

    // MARK: The profile left behind

    private let slots = ["Blue", "Red", "Green"]

    func testAStoppedRunOnAnotherProfileSaysHowToGetBack() throws {
        let r = CRig()
        r.start([R.consent(), R.ask("q", ["A"])], profileNames: slots, profileStart: 2)
        r.goOn()
        r.send(.profileSlot(0, tNs: r.now))
        r.send(.stop)
        r.send(.restoreResult(CRig.restoredOK))
        XCTAssertEqual(r.core.state, .finished)
        let expected = "The controller is on Blue now; it began on Green. Press Profile until it is Green again."
        XCTAssertEqual(r.core.leftoverProfileNote, expected)
        XCTAssertEqual(try XCTUnwrap(r.reports.last).notes.filter { $0.hasPrefix("The controller is on") }, [expected])
    }

    func testTheNoteComesOnAFailedAndOnAQuitRunToo() throws {
        let failed = CRig()
        failed.start([R.consent(), R.ask("q", ["A"])], profileNames: slots, profileStart: 1)
        failed.goOn()
        failed.send(.profileSlot(2, tNs: failed.now))
        failed.send(.abort("the mode flipped"))
        failed.send(.restoreResult(CRig.restoredOK))
        XCTAssertEqual(try XCTUnwrap(failed.reports.last).notes.last,
                       "The controller is on Green now; it began on Red. Press Profile until it is Red again.")
        let quit = CRig()
        quit.start([R.consent(), R.ask("q", ["A"])], profileNames: slots, profileStart: 0)
        quit.goOn()
        quit.send(.profileSlot(1, tNs: quit.now))
        quit.send(.terminate)
        XCTAssertEqual(try XCTUnwrap(quit.reports.last).notes.last,
                       "The controller is on Red now; it began on Blue. Press Profile until it is Blue again.")
    }

    func testNoNoteWhenTheProfileIsBackOrTheStartIsUnknown() throws {
        let same = CRig()
        same.start([R.consent(), R.ask("q", ["A"])], profileNames: slots, profileStart: 2)
        same.goOn()
        same.send(.profileSlot(0, tNs: same.now))
        same.send(.profileSlot(2, tNs: same.now))
        same.send(.stop)
        same.send(.restoreResult(CRig.restoredOK))
        XCTAssertNil(same.core.leftoverProfileNote)
        XCTAssertFalse(try XCTUnwrap(same.reports.last).notes.contains { $0.hasPrefix("The controller is on") })
        // The run did not know where it began: nothing to say, whatever the readings.
        let unknown = CRig()
        unknown.start([R.consent(), R.ask("q", ["A"])], profileNames: slots, profileStart: nil)
        unknown.goOn()
        unknown.send(.profileSlot(0, tNs: unknown.now))
        unknown.send(.stop)
        unknown.send(.restoreResult(CRig.restoredOK))
        XCTAssertNil(unknown.core.leftoverProfileNote)
        XCTAssertFalse(try XCTUnwrap(unknown.reports.last).notes.contains { $0.hasPrefix("The controller is on") })
        // No reading at the end (cleared): not a reading that differs.
        let cleared = CRig()
        cleared.start([R.consent(), R.ask("q", ["A"])], profileNames: slots, profileStart: 2)
        cleared.goOn()
        cleared.send(.profileSlot(nil, tNs: cleared.now))
        cleared.send(.stop)
        cleared.send(.restoreResult(CRig.restoredOK))
        XCTAssertNil(cleared.core.leftoverProfileNote)
    }
}
