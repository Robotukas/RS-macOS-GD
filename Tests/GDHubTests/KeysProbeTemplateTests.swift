import XCTest
@testable import GDHub

/// K1b (docs/plans/omega-keys-driver-plan.md): the Developer row for the owner's hands-on part of the keys driver's checks, its ops, and the runner that carries them out.
@MainActor
final class KeysProbeTemplateTests: XCTestCase {
    private let layout = ControlLayout.loadFromBundle()!
    private var row: DevTemplate { DevBuiltins.omegaKeysProbe() }
    private func index(_ id: String) -> Int { row.steps.firstIndex { $0.id == id }! }
    private func emptyFolder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString)") }

    func testTheRowIsLastInTheOmegasListWithItsExactTitle() throws {
        XCTAssertEqual(DevBuiltins.omegaRowIDs[10], "omega-keys-probe")
        XCTAssertEqual(row.id, "omega-keys-probe")
        XCTAssertEqual(row.title, "Driver probe: who gets the receiver's keys")
        XCTAssertEqual(row.device, "omega"); XCTAssertTrue(row.isListening)
        XCTAssertEqual(row.match, DevMatch(vendorId: 0x1b1c, productIds: [0x3a2a]), "3A2A only, HID side only")
        let list = DevTemplates.load(device: DevBuiltins.omegaID, folder: emptyFolder(), layout: layout)
        let numbers = DeveloperBar.numbers(list)
        let entry = try XCTUnwrap(list.first { $0.id == "omega-keys-probe" })
        XCTAssertEqual(entry.id, "omega-keys-probe")
        XCTAssertEqual(DeveloperBar.rowLabel(entry, number: numbers[entry.id]), "11. Driver probe: who gets the receiver's keys",
                       "the picker numbers by position: the plans' \"Omega 15\" is row 11 until rows 11 to 14 exist")
        XCTAssertTrue(entry.isRunnable); XCTAssertEqual(entry.problems, [])
        XCTAssertEqual(row.validate(layout: layout), [])
    }

    func testTheStepsFollowTheBriefAndOnlyAskAndListen() {
        XCTAssertTrue(row.steps[0].isConsentAsk)
        XCTAssertTrue(row.steps.allSatisfy { $0.kind == "ask" || $0.kind == "listen" })
        XCTAssertTrue(row.steps.allSatisfy { $0.controls.isEmpty })
        XCTAssertEqual(Set(row.steps.map(\.id)).count, row.steps.count)
        let order = ["controller-on", "arm", "off-on", "side-buttons", "paddles", "g-keys", "touchpad", "stick", "press-a", "mapping-held", "volume",
                     "geforce-now", "sleep", "after-sleep", "off-on-apple", "apple-back", "mapping-back", "as-was"]
        for gone in ["lying-still", "disarm", "steelseries", "textedit", "typed-again"] { XCTAssertFalse(row.steps.contains { $0.id == gone }, gone) }
        XCTAssertFalse(row.steps.contains { $0.title.contains("TextEdit") || $0.title.contains("SteelSeries") || $0.detail.contains("TextEdit") || $0.detail.contains("SteelSeries") })
        XCTAssertFalse(row.notes.contains("TextEdit") || row.notes.contains("SteelSeries"))
        let ids = row.steps.map(\.id)
        var last = -1
        for id in order { let i = ids.firstIndex(of: id); XCTAssertNotNil(i, id); XCTAssertGreaterThan(i ?? -1, last, id); last = i ?? last }
        XCTAssertLessThan(index("arm"), index("off-on"), "armed before the controller is switched off and on, so the claim happens at the link")
        XCTAssertLessThan(index("arm"), index("side-buttons"))
        XCTAssertLessThan(index("off-on-apple"), index("apple-back"))
        XCTAssertEqual(row.steps.last?.id, "as-was", "disarm, off and on, then done")
    }

    /// The regression K1d fixes: while the armed driver holds the receiver the app's own listener gets no reports, so a listen step there never starts.
    func testNoListenStepBetweenTheFirstAndTheSecondOffOn() {
        let held = row.steps[(index("off-on") + 1)..<index("off-on-apple")]
        XCTAssertFalse(held.isEmpty)
        for s in held { XCTAssertEqual(s.kind, "ask", "\(s.id) waits for reports only the armed driver gets") }
        for id in ["side-buttons", "paddles", "g-keys", "touchpad", "stick", "press-a", "mapping-held", "after-sleep"] {
            XCTAssertEqual(row.steps[index(id)].controller?.first?.op, "keysProbeStatus", id)
        }
    }

    func testTheDisarmRidesOnTheSecondOffOnAndEveryPathAfterTheArmDisarms() {
        let carriers = row.steps.filter { ($0.controller ?? []).contains { $0.op == "keysProbeDisarm" } }
        XCTAssertEqual(carriers.map(\.id), ["off-on-apple"])
        XCTAssertLessThan(index("arm"), index("off-on-apple"))
        XCTAssertEqual(row.steps[index("off-on-apple")].controller?.map(\.op), ["keysProbeStatus", "keysProbeDisarm"], "read, then disarmed, on entry")
        XCTAssertTrue(row.steps[index("off-on-apple")].detail.contains("disarmed"))
    }

    func testEveryOpIsKnownThereIsNoCrashAndTheArmFollowsTheConsentAboutIt() throws {
        let ops = row.steps.flatMap { $0.controller ?? [] }
        XCTAssertTrue(ops.allSatisfy(\.isKeysProbeOp))
        XCTAssertTrue(ops.allSatisfy { DevControllerOpSpec.knownOps.contains($0.op) })
        XCTAssertFalse(DevControllerOpSpec.knownOps.contains("keysProbeCrash"), "the real driver has no crash selector")
        XCTAssertFalse(DevControllerOpSpec.keysProbeOps.contains("keysProbeCrash"))
        XCTAssertEqual(ops.filter { $0.op == "keysProbeArm" }.map(\.buffers), [2])
        XCTAssertEqual(ops.filter { $0.op == "keysProbeDisarm" }.count, 1)
        XCTAssertEqual(ops.filter { $0.op == "keysProbeTerminate" }.count, 0, "the row never ends the keys process")
        XCTAssertTrue(row.steps.allSatisfy { !$0.id.contains("crash") && !$0.title.localizedCaseInsensitiveContains("crash") })
        // one consent, first, and it says plainly what stops
        XCTAssertEqual(row.steps.filter(\.isConsentAsk).count, 1)
        let consent = row.steps[0]
        XCTAssertTrue(consent.isConsentAsk)
        XCTAssertTrue(consent.detail.contains("GDHub's own mapping and pad output stop too"), consent.detail)
        XCTAssertTrue(consent.detail.contains("interface 1's keys and interface 5's pad"), consent.detail)
        XCTAssertTrue(consent.detail.contains("switch the controller off and on"), consent.detail)
        XCTAssertTrue(consent.detail.contains("They then come back"), consent.detail)
        XCTAssertTrue(row.notes.contains("from GDHub's own mapping and pad output"), row.notes)
        XCTAssertFalse(row.notes.contains("probe") || row.steps.contains { $0.title.contains("probe") || $0.detail.contains("probe") }, "no throwaway probe is left to talk about")
        XCTAssertLessThan(index("arm"), index("off-on-apple"))
        let armStep = row.steps[index("arm")]
        XCTAssertEqual(armStep.controller?.map(\.op), ["keysProbeArm"])
        // a template whose arm has no consent before it does not validate
        var bad = row
        bad.steps = bad.steps.filter { !$0.isConsentAsk }
        XCTAssertTrue(bad.validate(layout: layout).contains { $0.contains("keysProbeArm takes the receiver's keys from every other program") })
        XCTAssertEqual(row.validate(layout: layout), [])
    }

    func testEveryHandsOnWindowIsReadByTheStatusOpOfTheStepAfterIt() {
        let windows = ["apple-back"]
        for id in windows {
            let next = row.steps[index(id) + 1]
            XCTAssertEqual(next.controller?.first?.op, "keysProbeStatus", "after \(id) comes \(next.id), which reads the probe first")
        }
        XCTAssertEqual(row.steps[index("controller-on")].controller?.map(\.op), ["keysProbeStatus"], "the probe is read before it is armed")
    }

    func testEveryQuestionListsEveryOutcomeAndTheTwoClosingAnswers() throws {
        for s in row.steps where s.kind == "ask" && !s.isConsentAsk {
            let a = try XCTUnwrap(s.expect?.choices?.answers(lights: .bundled), s.id)
            XCTAssertEqual(Array(a.suffix(2)), ["Something else", "Not sure"], s.id)
            XCTAssertEqual(Set(a).count, a.count, s.id)
            XCTAssertGreaterThanOrEqual(a.count, 5, s.id)
            if s.askSeconds != nil { XCTAssertGreaterThanOrEqual(a.count, 6, s.id) }
        }
        let typed = try XCTUnwrap(row.steps[index("mapping-held")].expect?.choices?.answers(lights: .bundled))
        XCTAssertTrue(typed.contains("Nothing happened"))
    }

    func testNoEngineIsNeededAndTheRowCannotBeRunAgainStepByStep() {
        XCTAssertFalse(row.hasControllerOps); XCTAssertFalse(row.hasEngineOps); XCTAssertTrue(row.hasKeysProbeOps)
        XCTAssertNil(DevRequirementCheck.engineBlock(template: row, mode: .inApp, linked: false), "the app asks the probe itself")
        XCTAssertTrue(row.steps.allSatisfy { !$0.hasControllerOps })
        for s in row.steps { for op in s.controller ?? [] { XCTAssertFalse(op.mustBeAccepted && op.op == "keysProbeStatus") } }
        XCTAssertFalse(DevControllerOpSpec(op: "keysProbeStatus").mustBeAccepted, "a status that cannot be read is a finding")
        XCTAssertTrue(DevControllerOpSpec(op: "keysProbeArm").mustBeAccepted)
        XCTAssertTrue(DevControllerOpSpec(op: "keysProbeDisarm").mustBeAccepted)
    }

    func testABadProbeOpIsRefused() {
        var t = row
        t.steps[index("arm")].controller = [DevControllerOpSpec(op: "keysProbeArm", buffers: 9)]
        XCTAssertTrue(t.validate(layout: layout).contains { $0.contains("buffers only applies to keysProbeArm and must be 1...4") })
        t.steps[index("arm")].controller = [DevControllerOpSpec(op: "keysProbeStatus", buffers: 2)]
        XCTAssertFalse(t.validate(layout: layout).isEmpty)
        t.steps[index("arm")].controller = [DevControllerOpSpec(op: "keysProbeStatus", device: "omega")]
        XCTAssertFalse(t.validate(layout: layout).isEmpty, "device belongs to the key silence only")
        t.steps[index("arm")].controller = [DevControllerOpSpec(op: "padTrialEnd")]
        XCTAssertFalse(t.validate(layout: layout).isEmpty, "the probe's exception does not open the row to other asks")
    }

    func testTheBundledFileIsTheGeneratorsOutputAndCarriesNoPersonalData() throws {
        let url = ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Resources/dev-script-omega-keys-probe.json")
        let data = try Data(contentsOf: url)
        XCTAssertEqual(try DevTemplate.decode(data), row)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("/Users/")); XCTAssertFalse(text.contains("@")); XCTAssertFalse(text.localizedCaseInsensitiveContains("serial"))
        XCTAssertFalse(text.contains("\"usbInterfaces\""))
    }

    // MARK: The core hands the ops out and keeps what the probe said

    private final class Rig {
        let rig = ListenRig()
        var core: DevRunCore { rig.core }
        var batches: [(step: Int, ops: [DevControllerOpSpec])] {
            rig.log.compactMap { if case .controllerOps(let s, let o) = $0 { return (s, o) } else { return nil } }
        }
        @discardableResult func send(_ e: DevRunCore.Event) -> [DevRunCore.Action] { rig.send(e) }
        func answerOps(step: Int, note: String) {
            guard let b = batches.last(where: { $0.step == step }) else { return XCTFail("no ops for step \(step)") }
            send(.controllerOpResult(step: step, results: b.ops.map { DevControllerOpRecord(op: $0.op, status: 0, note: note) }, tNs: rig.now))
        }
        func play(untilOpsOf index: Int) {
            for _ in 0..<4000 {
                if case .step(let i, .controller) = core.state {
                    if i == index { return }
                    answerOps(step: i, note: "ok")
                } else if let ask = core.currentAsk {
                    send(.answer(ask.isConsent ? "Go on" : ask.choices[0]))
                } else {
                    rig.advance(250)
                }
            }
            XCTFail("never reached the ops of step \(index): \(core.state)")
        }
    }

    func testTheCoreHandsOutTheProbeOpsInOrderAndNothingGoesToAController() {
        let r = Rig()
        r.rig.start(row)
        for id in ["controller-on", "arm", "side-buttons", "paddles"] {
            r.play(untilOpsOf: index(id))
            r.answerOps(step: index(id), note: "answered \(id)")
        }
        XCTAssertEqual(r.batches.map(\.step), ["controller-on", "arm", "side-buttons", "paddles"].map(index))
        XCTAssertEqual(r.batches.map { $0.ops.map(\.op) }, [["keysProbeStatus"], ["keysProbeArm"], ["keysProbeStatus"], ["keysProbeStatus"]])
        XCTAssertEqual(r.batches[1].ops.first?.buffers, 2)
        XCTAssertFalse(r.rig.log.contains { if case .grantConsent = $0 { return true } else { return false } }, "a listening run holds no lease")
    }

    // MARK: The runner

    func testTheRunnerArmsDisarmsAndReadsTheStatusWithTheGrowthSinceTheLastOne() async throws {
        let probe = KeysProbeProtocolTests.FakeProbe()
        probe.bytes = KeysProbeProtocolTests.status(uptimeNs: 10_000_000_000) { b, at in KeysProbeProtocolTests.fillInterface1(&b, at, packets: 400) }
        let runner = DevKeysProbeRunner(probe: probe)
        let arm = await runner.perform(DevControllerOpSpec(op: "keysProbeArm", buffers: 3), tMs: 5)
        XCTAssertEqual(arm.status, 0); XCTAssertTrue(probe.armed); XCTAssertEqual(probe.armBuffers, 3)
        XCTAssertTrue(arm.note?.contains("armed with 3 reads in flight") == true, arm.note ?? "")
        let first = await runner.perform(DevControllerOpSpec(op: "keysProbeStatus"), tMs: 9)
        XCTAssertEqual(first.status, 0)
        XCTAssertTrue(first.note?.contains("400 packets") == true && first.note?.contains("(+") == false, first.note ?? "")
        XCTAssertTrue(first.note?.contains("keys process pid 4242") == true, first.note ?? "")
        XCTAssertEqual(first.raw?.first, "if1 byte0 1:600 2:390 3:10; pushes 40, skipped 390, seq 43, cut 0")
        XCTAssertEqual(probe.armCalls.last?.interfaces, 3, "the measuring row arms interfaces 1 and 5")
        XCTAssertEqual(probe.armCalls.last?.bcd, 0, "firmware not checked"); XCTAssertEqual(probe.armCalls.last?.leaseMs, 10_000)
        probe.bytes = KeysProbeProtocolTests.status(uptimeNs: 11_000_000_000) { b, at in KeysProbeProtocolTests.fillInterface1(&b, at, packets: 1000) }
        let second = await runner.perform(DevControllerOpSpec(op: "keysProbeStatus"), tMs: 20)
        XCTAssertTrue(second.note?.contains("1000 packets (+600)") == true, second.note ?? "")
        let off = await runner.perform(DevControllerOpSpec(op: "keysProbeDisarm"), tMs: 30)
        XCTAssertEqual(off.status, 0); XCTAssertFalse(probe.armed)
        // a terminate forgets the baseline: the next status is a new process
        let ended = await runner.perform(DevControllerOpSpec(op: "keysProbeTerminate"), tMs: 40)
        XCTAssertEqual(ended.status, 0); XCTAssertEqual(probe.terminated, 1)
        let third = await runner.perform(DevControllerOpSpec(op: "keysProbeStatus"), tMs: 50)
        XCTAssertFalse(third.note?.contains("(+") == true, "no growth against a process that is gone")
        let crash = await runner.perform(DevControllerOpSpec(op: "keysProbeCrash"), tMs: 60)
        XCTAssertEqual(crash.status, DevEngineRunner.refused, "there is no crash op any more")
    }

    func testADriverThatIsNotThereIsARefusalWithItsReasonAndOnlyTheStatusIsAFinding() async {
        let probe = KeysProbeProtocolTests.FakeProbe(); probe.reachable = false
        let runner = DevKeysProbeRunner(probe: probe)
        let status = await runner.perform(DevControllerOpSpec(op: "keysProbeStatus"), tMs: 1)
        let arm = await runner.perform(DevControllerOpSpec(op: "keysProbeArm"), tMs: 2)
        XCTAssertEqual(status.status, DevEngineRunner.refused); XCTAssertEqual(arm.status, DevEngineRunner.refused)
        XCTAssertTrue(arm.note?.contains("not running") == true)
        XCTAssertFalse(DevControllerOpSpec(op: "keysProbeStatus").failed(status), "a status that cannot be read does not fail the step")
        XCTAssertTrue(DevControllerOpSpec(op: "keysProbeArm").failed(arm), "an arm that did not happen ends the run: the rest would be about nothing")
        let other = await runner.perform(DevControllerOpSpec(op: "keyMute"), tMs: 3)
        XCTAssertEqual(other.status, DevEngineRunner.refused, "the runner does only the probe's ops")
    }

    func testTheSessionDisarmsOnEveryWayOut() throws {
        let text = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Developer/DevSession.swift"), encoding: .utf8)
        func body(of name: String) throws -> String {
            let at = try XCTUnwrap(text.range(of: name))
            return String(text[at.lowerBound...].prefix(800))
        }
        XCTAssertTrue(try body(of: "func shutDown()").contains("endKeysProbeIfArmed()"))
        XCTAssertTrue(try body(of: "private func runEnded()").contains("endKeysProbeIfArmed()"))
        XCTAssertTrue(try body(of: "func finishForTermination()").contains("endKeysProbeIfArmed(wait: true)"))
        XCTAssertTrue(try body(of: "private func endKeysProbeIfArmed(").contains("keysProbeRunner.disarm(wait: wait)"))
        XCTAssertTrue(text.contains("if spec.isKeysProbeOp, let runner = self?.keysProbeRunner {"), "the app asks the probe itself, before the engine branch")
    }
}
