import XCTest
@testable import GDHub

/// The run core and the runner with a step's asks of the engine (`testSet`, `testSetEnd`, `postTestInput`; docs/plans/app-profiles-plan.md, rows
/// 22-25): they are handed out like controller ops but take no lease, so nothing is put back at the end; a refused test set ends the run, a
/// refused keys test is an answer; Back does them again; no re-run after them. Scripted events, a fake clock, a fake engine.
private final class ERig {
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

    static func ask(_ id: String, ops: [DevControllerOpSpec]? = nil, title: String = "What colour is the bar?") -> DevStep {
        var s = DevStep(id: id, kind: .ask, title: title)
        var e = DevExpect(); e.choices = .list(["Red", "Blue", "Something else", "Not sure"]); s.expect = e
        s.controller = ops
        return s
    }

    func start(_ steps: [DevStep], underHold: Bool = true) {
        let t = DevTemplate(id: "eng", title: "Engine asks", underHold: underHold, steps: steps)
        send(.controllerActive(true))
        send(.readerMatched(1))
        advance(400)
        send(.start(DevRunSetup(target: .inApp, template: t, steps: DevResolvedStep.resolve(template: t, mapping: .default, layout: Self.layout),
                                mapping: .default, allControlIDs: Self.layout.controlsByOrder.map(\.id), header: DevRunHeader(),
                                startedAt: Date(timeIntervalSince1970: 1_700_000_000), nowNs: now, padSeed: .neutral)))
    }

    var batches: [(step: Int, ops: [DevControllerOpSpec])] {
        log.compactMap { if case .controllerOps(let s, let o) = $0 { return (s, o) } else { return nil } }
    }
    var reports: [DevRunReport] { log.compactMap { if case .writeReport(let r, _) = $0 { return r } else { return nil } } }
    var instructions: [String] { log.compactMap { if case .setInstruction(let t, _, _, _) = $0 { return t } else { return nil } } }

    func answerOps(step: Int, status: Int = 0, note: String? = nil) {
        guard let batch = batches.last(where: { $0.step == step }) else { return XCTFail("no ops for step \(step)") }
        send(.controllerOpResult(step: step, results: batch.ops.map { DevControllerOpRecord(op: $0.op, status: status, tMs: 5, note: note) }, tNs: now))
    }
}

final class DevEngineOpsTests: XCTestCase {
    private let testSet = DevControllerOpSpec(op: "testSet")
    private let testSetEnd = DevControllerOpSpec(op: "testSetEnd")
    private let keysTest = DevControllerOpSpec(op: "postTestInput")

    // MARK: The core

    func testTheOpsAreHandedOutAndTheStepThenAsksItsQuestion() {
        let r = ERig()
        r.start([ERig.ask("a", ops: [testSet]), ERig.ask("b", ops: [testSetEnd])])
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .controller))
        XCTAssertEqual(r.batches.count, 1)
        XCTAssertEqual(r.batches[0].ops, [testSet])
        XCTAssertEqual(r.instructions.last, "Putting the test profiles in…", "the screen says what the engine is doing, not 'the controller'")
        r.answerOps(step: 0)
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ask))
        r.send(.answer("Red"))
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller))
        XCTAssertEqual(r.instructions.last, "Putting your profiles back…")
        r.answerOps(step: 1)
        r.send(.answer("Not sure"))
        XCTAssertEqual(r.core.state, .finished)
    }

    func testNothingIsPutBackAtTheEndBecauseNoLeaseWasTaken() {
        let r = ERig()
        r.start([ERig.ask("a", ops: [testSet]), ERig.ask("b", ops: [testSetEnd])])
        r.answerOps(step: 0); r.send(.answer("Red")); r.answerOps(step: 1); r.send(.answer("Blue"))
        XCTAssertEqual(r.core.state, .finished, "no restoring phase")
        XCTAssertEqual(r.log.filter { $0 == .restoreController }.count, 0)
        XCTAssertEqual(r.log.filter { $0 == .grantConsent }.count, 0)
        XCTAssertFalse(r.core.usesController)
        let report = r.reports.last
        XCTAssertEqual(report?.complete, true)
        XCTAssertEqual(report?.steps[0].attempts.last?.controller?.map(\.op), ["testSet"], "what the engine answered is in the report")
        XCTAssertEqual(report?.steps[0].attempts.last?.answer, "Red")
        XCTAssertNil(report?.header.restore, "the header says nothing of a restore: nothing was taken")
    }

    func testARefusedTestSetEndsTheRunInWordsAboutTheEngine() {
        let r = ERig()
        r.start([ERig.ask("a", ops: [testSet]), ERig.ask("b")])
        r.answerOps(step: 0, status: DevEngineRunner.refused, note: "this engine does not switch profiles")
        XCTAssertEqual(r.core.state, .finished)
        let report = r.reports.last
        XCTAssertEqual(report?.complete, false)
        XCTAssertTrue(report?.notes.contains { $0.contains("The engine did not accept: testSet (status 1: this engine does not switch profiles)") } == true,
                      "\(report?.notes ?? [])")
        XCTAssertEqual(r.log.filter { $0 == .restoreController }.count, 0)
    }

    func testARefusedKeysTestIsAnAnswerNotAFailure() {
        let r = ERig()
        r.start([ERig.ask("reach", ops: [keysTest], title: "What came through?"), ERig.ask("next")], underHold: false)
        XCTAssertEqual(r.instructions.last, "Go to the place now: GDHub types, moves the pointer and right-clicks in 5 seconds")
        r.answerOps(step: 0, status: DevEngineRunner.refused, note: "GDHub was in front after the 5 s, so nothing was sent")
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ask), "the question follows, with the answer for it")
        r.send(.answer("Nothing happened"))   // not a button of this fake question: ignored
        r.send(.answer("Not sure"))
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ask))
        let first = r.core.results[0][0]?.attempts.last
        XCTAssertEqual(first?.controller?.first?.note, "GDHub was in front after the 5 s, so nothing was sent")
        XCTAssertEqual(first?.controller?.first?.status, 1)
    }

    func testBackDoesTheKeysTestAgain() {
        let r = ERig()
        r.start([ERig.ask("open"), ERig.ask("reach", ops: [keysTest])], underHold: false)
        r.send(.answer("Red"))
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller))
        r.answerOps(step: 1)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ask))
        r.send(.back)                                      // the owner was not ready: back to the first question
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .ask))
        r.send(.answer("Red"))
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller))
        XCTAssertEqual(r.batches.filter { $0.step == 1 }.count, 2, "the ops of the step Back lands on are done again")
        r.answerOps(step: 1)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .ask))
        // And the first answer stays in the report as a superseded attempt.
        XCTAssertGreaterThanOrEqual(r.core.results[0][0]?.attempts.count ?? 0, 2)
    }

    func testBackIsIgnoredWhileTheKeysTestRuns() {
        let r = ERig()
        r.start([ERig.ask("open"), ERig.ask("reach", ops: [keysTest])], underHold: false)
        r.send(.answer("Red"))
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller))
        r.send(.back)
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller))
    }

    func testNoReRunAfterARunThatHeldTheTestSet() {
        let r = ERig()
        r.start([ERig.ask("a", ops: [testSet]), ERig.ask("b", ops: [testSetEnd])])
        r.answerOps(step: 0); r.send(.answer("Red")); r.answerOps(step: 1); r.send(.answer("Blue"))
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertTrue(r.core.rerunBlocked, "a step run again alone would run without the test set")
        XCTAssertFalse(r.core.usesController, "yet there is nothing to restore")
        XCTAssertEqual(r.core.unfinishedSteps(), [])
        let before = r.log.count
        r.send(.rerun(0))
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertEqual(r.batches.count, 2, "no further op was handed out (before: \(before))")
    }

    func testAnEngineAskLeftUnansweredEndsTheRunAfterTheDeadlineInWordsAboutTheEngine() {
        let r = ERig()
        r.start([ERig.ask("a", ops: [testSet]), ERig.ask("b")])
        r.advance(61_000, step: 500)
        XCTAssertEqual(r.core.state, .finished)
        XCTAssertTrue(r.reports.last?.notes.contains { $0.hasPrefix("The engine did not answer") } == true, "\(r.reports.last?.notes ?? [])")
    }

    func testARealControllerOpStillWantsTheLeaseAndTheConsent() {
        let r = ERig()
        r.start([ERig.ask("a", ops: [DevControllerOpSpec(op: "softwareMode")]), ERig.ask("b")], underHold: false)
        XCTAssertEqual(r.core.state, .finished, "a write op with no consent ends the run, as before")
        XCTAssertTrue(r.core.usesController)
    }

    // MARK: The runner

    private final class FakeEngine: DevEngineOps, @unchecked Sendable {
        var calls: [String] = []
        var apps: [String?] = []
        var testSetAnswer: (Bool, String?) = (true, nil)
        var inputAnswer: (Bool, String?) = (true, "typed gdhub, moved the pointer in a 200 px square, right-clicked")
        var silent = false
        var twice = false
        func setTestProfiles(on: Bool, app: String?, completion: @escaping @Sendable (Bool, String?) -> Void) {
            calls.append(on ? "on" : "off"); apps.append(app)
            guard !silent else { return }
            completion(testSetAnswer.0, testSetAnswer.1)
            if twice { completion(false, "late") }
        }
        func postTestKeys(completion: @escaping @Sendable (Bool, String?) -> Void) { calls.append("keys"); completion(true, "typed keys") }
        func postTestWheel(completion: @escaping @Sendable (Bool, String?) -> Void) { calls.append("wheel"); completion(true, "turned wheel") }
        func postTestInput(completion: @escaping @Sendable (Bool, String?) -> Void) {
            calls.append("input")
            guard !silent else { return }
            completion(inputAnswer.0, inputAnswer.1)
            if twice { completion(false, "late") }
        }
    }

    func testTheRunnerAsksTheEngineAndRecordsWhatItAnswered() async {
        let engine = FakeEngine()
        let on = await DevEngineRunner.perform(DevControllerOpSpec(op: "testSet", app: "com.apple.finder"), engine: engine, tMs: 40)
        XCTAssertEqual(on.op, "testSet"); XCTAssertEqual(on.status, 0); XCTAssertEqual(on.tMs, 40); XCTAssertNil(on.note)
        let off = await DevEngineRunner.perform(testSetEnd, engine: engine, tMs: 50)
        XCTAssertEqual(off.status, 0)
        let input = await DevEngineRunner.perform(keysTest, engine: engine, tMs: 60)
        XCTAssertEqual(input.status, 0)
        XCTAssertEqual(input.note, "typed gdhub, moved the pointer in a 200 px square, right-clicked")
        XCTAssertEqual(engine.calls, ["on", "off", "input"])
        XCTAssertEqual(engine.apps, ["com.apple.finder", nil])
        let keys = await DevEngineRunner.perform(DevControllerOpSpec(op: "postTestKeys"), engine: engine, tMs: 70)
        let wheel = await DevEngineRunner.perform(DevControllerOpSpec(op: "postTestWheel"), engine: engine, tMs: 80)
        XCTAssertEqual([keys.status, wheel.status], [0, 0])
        XCTAssertEqual([keys.note, wheel.note], ["typed keys", "turned wheel"])
        XCTAssertEqual(engine.calls.suffix(2), ["keys", "wheel"])
    }

    func testTheRunnerRecordsARefusalWithItsReason() async {
        let engine = FakeEngine()
        engine.testSetAnswer = (false, "this engine does not switch profiles")
        engine.inputAnswer = (false, "GDHub is not allowed to type and click yet: turn it on in \(PostEventPermission.settingsPath)")
        let a = await DevEngineRunner.perform(testSet, engine: engine, tMs: 0)
        XCTAssertEqual(a.status, DevEngineRunner.refused)
        XCTAssertEqual(a.note, "this engine does not switch profiles")
        let b = await DevEngineRunner.perform(keysTest, engine: engine, tMs: 0)
        XCTAssertEqual(b.status, DevEngineRunner.refused)
        XCTAssertTrue(b.note?.contains(PostEventPermission.listName) == true)
        XCTAssertTrue(a.statusWords.contains("this engine does not switch profiles"))
    }

    func testTheRunnerWithNoLinkSaysSo() async {
        let r = await DevEngineRunner.perform(testSet, engine: nil, tMs: 0)
        XCTAssertEqual(r.status, DevEngineRunner.refused)
        XCTAssertEqual(r.note, "this copy of GDHub has no link to the background engine")
    }

    func testTheRunnerGivesUpWhenTheEngineNeverAnswersAndCountsAnAnswerOnce() async {
        let engine = FakeEngine()
        engine.silent = true
        let r = await DevEngineRunner.perform(keysTest, engine: engine, tMs: 0, deadline: 0.2)
        XCTAssertEqual(r.status, DevEngineRunner.refused)
        XCTAssertEqual(r.note, "the engine did not answer in 0 s")
        let twice = FakeEngine()
        twice.twice = true                                  // a second completion must not resume the continuation again
        let ok = await DevEngineRunner.perform(testSet, engine: twice, tMs: 0)
        XCTAssertEqual(ok.status, 0)
    }

    func testTheRunnerRefusesAnOpThatIsNotAnEngineOp() async {
        let r = await DevEngineRunner.perform(DevControllerOpSpec(op: "softwareMode"), engine: FakeEngine(), tMs: 0)
        XCTAssertEqual(r.status, ControllerOpStatus.invalid)
    }
}
