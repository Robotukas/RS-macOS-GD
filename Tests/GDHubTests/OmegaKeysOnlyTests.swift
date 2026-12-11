import XCTest
@testable import GDHub

/// K2d (docs/plans/omega-keys-driver-plan.md): the Developer-only keys status (the page's line, the Driver menu's lines, the switch), the template
/// "Keys only through GDHub" with its two ops, and the lease the measuring row renews.
@MainActor
final class OmegaKeysOnlyTests: XCTestCase {
    private let layout = ControlLayout.loadFromBundle()!
    private var row: DevTemplate { DevBuiltins.omegaKeysOnly() }
    private func index(_ id: String) -> Int { row.steps.firstIndex { $0.id == id }! }
    private func emptyFolder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString)") }
    private func suite() -> UserDefaults {
        let name = "k2d-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    // MARK: The status texts are the mockup's

    private struct MockupRow { var key: String; var page: String?; var tip: String; var menu: String; var warn: Bool }

    /// The `S` array of the approved mockup's script, parsed as it stands (docs/mockups/k2-keys-status.html).
    private func mockupRows() throws -> [MockupRow] {
        let html = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("docs/mockups/k2-keys-status.html"), encoding: .utf8)
        let start = try XCTUnwrap(html.range(of: "var S = ["))
        let end = try XCTUnwrap(html.range(of: "];", range: start.upperBound..<html.endIndex))
        let body = String(html[start.upperBound..<end.lowerBound])
        func string(_ field: String, in row: String) -> String?? {
            let pattern = "\\b\(field):(null|\"((?:[^\"\\\\]|\\\\.)*)\")"
            guard let re = try? NSRegularExpression(pattern: pattern), let m = re.firstMatch(in: row, range: NSRange(row.startIndex..., in: row)) else { return nil }
            if let r = Range(m.range(at: 2), in: row) { return .some(String(row[r]).replacingOccurrences(of: "\\\"", with: "\"")) }
            return .some(nil)
        }
        var rows: [MockupRow] = []
        for chunk in body.components(separatedBy: "\n    {k:").dropFirst() {
            let line = "k:" + chunk
            let key = try XCTUnwrap(line.range(of: "\"[a-z]+\"", options: .regularExpression).map { String(line[$0]).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) })
            let page = try XCTUnwrap(string("page", in: line)), tip = try XCTUnwrap(string("tip", in: line)), menu = try XCTUnwrap(string("menu", in: line))
            rows.append(MockupRow(key: key, page: page, tip: tip ?? "", menu: try XCTUnwrap(menu), warn: line.contains("warn:true")))
        }
        return rows
    }

    private let situations: [OmegaKeysSituation] = [.driver, .shared, .nextConnect, .driverTooOld(installed: 27, needed: 28), .checkingReceiver, .newFirmware,
                                                    .stalled, .engineAway, .controllerOff]

    func testEverySituationsTextsEqualTheMockups() throws {
        let rows = try mockupRows()
        XCTAssertEqual(rows.map(\.key), ["held", "shared", "next", "old", "check", "fw", "stall", "noengine", "off"])
        XCTAssertEqual(rows.count, situations.count)
        for (mock, s) in zip(rows, situations) {
            let t = s.texts
            XCTAssertEqual(t.page, mock.page, "row \(s.row) page line")
            XCTAssertEqual(t.tip, mock.tip, "row \(s.row) tooltip")
            XCTAssertEqual(t.menu, mock.menu, "row \(s.row) menu line")
            XCTAssertEqual(t.warn, mock.warn, "row \(s.row) amber")
        }
        XCTAssertEqual(situations.filter(\.texts.warn).map(\.row), [3, 7, 8], "amber on rows 3, 7 and 8 only")
        XCTAssertNil(OmegaKeysSituation.controllerOff.texts.page, "no keys line when the controller is off")
    }

    func testRowFourTakesTheRealBuildNumbers() {
        let t = OmegaKeysSituation.driverTooOld(installed: 31, needed: 35).texts
        XCTAssertEqual(t.page, "Keys: shared — driver build 31 cannot pass keys to GDHub (needs build 35)")
        XCTAssertEqual(t.menu, "Omega keys: shared — driver build 31 is too old")
        XCTAssertEqual(t.tip, "Install the new driver (Driver menu) to use this. Until then macOS reads the keys as before.")
        // from the engine's word (the keys root's hello) first, else the main driver's own status
        let fromEngine = OmegaKeysSituation.decide(controllerOn: true, keysSource: EngineKeysSource(.driverTooOld, driverBuild: 31), driver: nil, installedBuild: 99, bundledBuild: 35)
        XCTAssertEqual(fromEngine, .driverTooOld(installed: 31, needed: 35))
        let fromMain = OmegaKeysSituation.decide(controllerOn: true, keysSource: EngineKeysSource(.driverTooOld), driver: nil, installedBuild: 30, bundledBuild: 35)
        XCTAssertEqual(fromMain, .driverTooOld(installed: 30, needed: 35))
    }

    func testTheDecisionFollowsTheEnginesKeysSourceAndRowsEightAndNineAreTheApps() {
        func decide(on: Bool = true, _ k: EngineKeysSource?, _ f: OmegaKeysSituation.DriverFacts? = nil) -> OmegaKeysSituation {
            OmegaKeysSituation.decide(controllerOn: on, keysSource: k, driver: f, installedBuild: nil, bundledBuild: nil)
        }
        XCTAssertEqual(decide(EngineKeysSource(.driver)), .driver)
        XCTAssertEqual(decide(EngineKeysSource(.shared)), .shared)
        XCTAssertEqual(decide(EngineKeysSource(.nextConnect)), .nextConnect)
        XCTAssertEqual(decide(EngineKeysSource(.checkingReceiver)), .checkingReceiver)
        XCTAssertEqual(decide(EngineKeysSource(.newFirmware)), .newFirmware)
        XCTAssertEqual(decide(EngineKeysSource(.stalled)), .stalled)
        XCTAssertEqual(decide(nil), .shared, "an engine that says nothing leaves the keys to macOS")
        // row 8: slot 0 present with no feed, whatever the engine's status says
        let away = OmegaKeysSituation.DriverFacts(slotPresent: true, feedRegistered: false)
        XCTAssertEqual(decide(EngineKeysSource(.driver), away), .engineAway)
        XCTAssertEqual(decide(EngineKeysSource(.shared), away), .engineAway)
        XCTAssertEqual(decide(nil, away), .engineAway)
        XCTAssertEqual(decide(EngineKeysSource(.driver), .init(slotPresent: true, feedRegistered: true)), .driver)
        XCTAssertEqual(decide(EngineKeysSource(.shared), .init(slotPresent: false, feedRegistered: false)), .shared)
        // row 9: the controller is off, whatever else
        XCTAssertEqual(decide(on: false, EngineKeysSource(.driver), away), .controllerOff)
    }

    func testNothingShowsWithDeveloperOffAndTheModelFollowsTheEngineAndTheKeysDriver() async {
        var developer = false
        let probe = KeysProbeProtocolTests.FakeProbe()
        probe.bytes = KeysProbeProtocolTests.status(feed: false) { b, at in KeysProbeProtocolTests.fillInterface1(&b, at) }       // slot 0 present, no feed
        let model = KeysStatusModel(defaults: suite(), developerOn: { developer }, probe: probe, installedBuild: { 27 }, bundledBuild: { 28 })
        model.setController(on: true)
        model.receive(keysSource: EngineKeysSource(.driver))
        await model.poll()
        XCTAssertNil(model.situation, "Developer off: no keys line, no menu line")
        XCTAssertEqual(model.probeCount, 0, "the keys driver is not even asked while Developer is off")
        developer = true
        await model.poll()
        XCTAssertEqual(model.probeCount, 1)
        XCTAssertEqual(model.situation, .engineAway, "row 8 from a keys status with slot 0 present and no feed")
        probe.bytes = KeysProbeProtocolTests.status(feed: true) { b, at in KeysProbeProtocolTests.fillInterface1(&b, at) }
        await model.poll()
        XCTAssertEqual(model.situation, .driver)
        model.receive(keysSource: EngineKeysSource(.driverTooOld, driverBuild: 27))
        probe.reachable = false
        await model.poll()
        XCTAssertEqual(model.situation, .driverTooOld(installed: 27, needed: 28), "row 4 with the real builds")
        model.setController(on: false)
        XCTAssertEqual(model.situation, .controllerOff)
        XCTAssertNil(model.situation?.texts.page)
        developer = false
        model.recompute()
        XCTAssertNil(model.situation)
    }

    func testTheMenusChoiceWritesTheKeyTheEnginePollsAndShowsTheCheckmark() {
        let d = suite()
        let model = KeysStatusModel(defaults: d, developerOn: { true }, probe: KeysProbeProtocolTests.FakeProbe())
        XCTAssertEqual(model.choice, .shared, "shared by default")
        XCTAssertNil(d.object(forKey: OmegaKeysPath.defaultsKey))
        model.choose(.driver)
        XCTAssertEqual(d.string(forKey: "omegaKeysPath"), "driver"); XCTAssertEqual(model.choice, .driver)
        model.choose(.shared)
        XCTAssertEqual(d.string(forKey: "omegaKeysPath"), "shared"); XCTAssertEqual(model.choice, .shared)
        XCTAssertEqual(KeysStatusMenu.sharedTitle, "Shared, as before"); XCTAssertEqual(KeysStatusMenu.driverTitle, "GDHub's driver")
        XCTAssertEqual(KeysStatusMenu.note, "A change takes effect the next time the controller links: switch it off and on.")
    }

    // MARK: The row

    func testTheRowIsTwelfthWithItsExactTitleAndValidatesClean() throws {
        XCTAssertEqual(DevBuiltins.omegaRowIDs.count, 12)
        XCTAssertEqual(DevBuiltins.omegaRowIDs.last, "omega-keys-only")
        XCTAssertEqual(DevBuiltins.omegaTemplates().map(\.id), DevBuiltins.omegaRowIDs)
        XCTAssertEqual(row.title, "Keys only through GDHub"); XCTAssertEqual(row.device, "omega"); XCTAssertTrue(row.isListening)
        let list = DevTemplates.load(device: DevBuiltins.omegaID, folder: emptyFolder(), layout: layout)
        let numbers = DeveloperBar.numbers(list)
        let entry = try XCTUnwrap(list.last)
        XCTAssertEqual(DeveloperBar.rowLabel(entry, number: numbers[entry.id]), "12. Keys only through GDHub")
        XCTAssertTrue(entry.isRunnable); XCTAssertEqual(entry.problems, [])
        XCTAssertEqual(row.validate(layout: layout), [])
        XCTAssertTrue(row.steps[0].isConsentAsk)
        XCTAssertFalse(row.steps.contains { $0.title.contains("TextEdit") || $0.title.contains("SteelSeries") || $0.detail.contains("TextEdit") || $0.detail.contains("SteelSeries") })
        XCTAssertNil(row.typingBox)
    }

    func testNoListenStepBetweenTheFirstAndTheSecondOffOnAndEachCarriesTheStatus() {
        XCTAssertTrue(row.steps.allSatisfy { $0.kind == "ask" }, "the driver holds the keys: the app's listener gets nothing, so there is no listen step at all")
        let between = row.steps[(index("off-on-driver") + 1)..<index("off-on-shared")]
        XCTAssertFalse(between.isEmpty)
        for s in between {
            XCTAssertEqual(s.kind, "ask", s.id)
            XCTAssertEqual(s.controller?.map(\.op), ["keysPathStatus"], "\(s.id) writes down the engine's word on the keys")
        }
        XCTAssertEqual(row.steps.map(\.id), ["consent", "controller-on", "off-on-driver", "keys-line", "buttons", "volume", "shifters", "touchpad", "hold-paddle",
                                              "geforce-now", "sleep", "after-sleep", "off-on-shared", "mapping-back", "as-was"])
        XCTAssertEqual(row.steps[index("off-on-driver")].controller, [DevControllerOpSpec(op: "keysPath", path: "driver")])
        XCTAssertEqual(row.steps[index("off-on-shared")].controller?.map(\.op), ["keysPathStatus", "keysPath"])
        XCTAssertEqual(row.steps[index("off-on-shared")].controller?.last?.path, "shared")
        let switches = row.steps.flatMap { $0.controller ?? [] }.filter { $0.op == "keysPath" }.map(\.path)
        XCTAssertEqual(switches, ["driver", "shared"], "the row ends on shared")
    }

    func testEveryAskEndsWithSomethingElseAndNotSureAndTheKeysLineAnswersAreTheMockupsTexts() throws {
        for s in row.steps where !s.isConsentAsk {
            guard case .list(let answers)? = s.expect?.choices else { XCTFail("\(s.id) has no answers"); continue }
            XCTAssertEqual(Array(answers.suffix(2)), ["Something else", "Not sure"], s.id)
            XCTAssertFalse(answers.contains("Now"), "no bare \"Now\": \(s.id)")
        }
        guard case .list(let line)? = row.steps[index("keys-line")].expect?.choices else { return XCTFail("no answers") }
        let mock = try mockupRows()
        let wanted = ["held", "next", "old", "check", "fw", "stall"].compactMap { k in mock.first { $0.key == k }?.page }
        XCTAssertEqual(line.count, wanted.count + 3)
        for (got, want) in zip(line, wanted) {
            if want.contains("27") { XCTAssertEqual(got, "Keys: shared — driver build … cannot pass keys to GDHub (needs build …)") } else { XCTAssertEqual(got, want) }
        }
        XCTAssertEqual(line[wanted.count], "No keys line")
        guard case .list(let sleep)? = row.steps[index("sleep")].expect?.choices else { return XCTFail("no answers") }
        XCTAssertTrue(sleep.contains("Skipped"), "the optional sleep step may be skipped")
    }

    func testKeysPathDriverIsRefusedWithoutAnEarlierConsent() {
        var t = row
        t.steps.remove(at: 0)
        XCTAssertTrue(t.validate(layout: layout).contains { $0.contains("keysPath driver takes the Omega's keys from every other program") })
        var bad = row
        bad.steps[index("off-on-driver")].controller = [DevControllerOpSpec(op: "keysPath", path: "elsewhere")]
        XCTAssertTrue(bad.validate(layout: layout).contains { $0.contains("keysPath needs path, driver or shared") })
        bad.steps[index("off-on-driver")].controller = [DevControllerOpSpec(op: "keysPath")]
        XCTAssertFalse(bad.validate(layout: layout).isEmpty)
        bad.steps[index("off-on-driver")].controller = [DevControllerOpSpec(op: "keysPathStatus", path: "driver")]
        XCTAssertTrue(bad.validate(layout: layout).contains { $0.contains("path only applies to keysPath") })
        // shared needs no consent: it is the way back
        var shared = row
        shared.steps.remove(at: 0)
        shared.steps[index("off-on-driver") - 1].controller = [DevControllerOpSpec(op: "keysPath", path: "shared")]
        XCTAssertFalse(shared.validate(layout: layout).contains { $0.contains("keysPath driver") })
        XCTAssertTrue(DevControllerOpSpec(op: "keysPath", path: "driver").mustBeAccepted)
        XCTAssertFalse(DevControllerOpSpec(op: "keysPathStatus").mustBeAccepted, "a status that cannot be read is a finding")
    }

    func testTheBundledFileIsTheGeneratorsOutputAndCarriesNoPersonalData() throws {
        let url = ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Resources/dev-script-omega-keys-only.json")
        let data = try Data(contentsOf: url)
        XCTAssertEqual(try DevTemplate.decode(data), row)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("/Users/")); XCTAssertFalse(text.contains("@")); XCTAssertFalse(text.localizedCaseInsensitiveContains("serial"))
    }

    // MARK: Back to shared, and the renewal, through the core and the runner

    private final class Rig {
        let rig = ListenRig()
        var core: DevRunCore { rig.core }
        var batches: [(step: Int, ops: [DevControllerOpSpec])] {
            rig.log.compactMap { if case .controllerOps(let s, let o) = $0 { return (s, o) } else { return nil } }
        }
        @discardableResult func send(_ e: DevRunCore.Event) -> [DevRunCore.Action] { rig.send(e) }
        func answerOps(step: Int) {
            guard let b = batches.last(where: { $0.step == step }) else { return XCTFail("no ops for step \(step)") }
            send(.controllerOpResult(step: step, results: b.ops.map { DevControllerOpRecord(op: $0.op, status: 0, note: "ok") }, tNs: rig.now))
        }
        /// Plays until the ops of step `index` are asked for (answering what comes before it).
        func play(untilOpsOf index: Int, template: DevTemplate) {
            for _ in 0..<4000 {
                if case .step(let i, .controller) = core.state {
                    if i == index { return }
                    answerOps(step: i)
                } else if let ask = core.currentAsk {
                    send(.answer(ask.isConsent ? "Go on" : ask.choices[0]))
                } else {
                    rig.advance(250)
                }
            }
            XCTFail("never reached the ops of step \(index): \(core.state)")
        }
        /// Plays until the open ask is the one of step `index`.
        func play(untilAskOf index: Int) {
            for _ in 0..<4000 {
                if case .step(let i, .controller) = core.state { answerOps(step: i) }
                else if let ask = core.currentAsk {
                    if case .step(let i, _) = core.state, i == index { return }
                    send(.answer(ask.isConsent ? "Go on" : ask.choices[0]))
                } else { rig.advance(250) }
            }
            XCTFail("never reached the ask of step \(index): \(core.state)")
        }
    }

    func testBackPastTheSwitchStepPutsTheSwitchBackToSharedBeforeTheStepsOwnOps() {
        let r = Rig()
        r.rig.start(row)
        r.play(untilAskOf: index("keys-line"))
        XCTAssertEqual(r.batches.last { $0.ops.contains { $0.op == "keysPath" } }?.ops.first?.path, "driver")
        // Back to the switch step itself: its own op sets the driver again, so no prefix is needed
        r.send(.back)
        r.play(untilAskOf: index("off-on-driver"))
        XCTAssertEqual(r.batches.last?.ops.map(\.op), ["keysPath"])
        XCTAssertEqual(r.batches.last?.ops.first?.path, "driver")
        // Back past it: the switch goes back to shared first
        r.send(.back)
        if case .step(let i, .controller) = r.core.state { XCTAssertEqual(i, index("controller-on")) }
        let last = r.batches.last
        XCTAssertEqual(last?.step, index("controller-on"))
        XCTAssertEqual(last?.ops.map(\.op), ["keysPath", "keysPathStatus"], "the switch back to shared comes before the step's own ops")
        XCTAssertEqual(last?.ops.first?.path, "shared")
    }

    func testTheSessionPutsTheSwitchBackOnEveryWayOut() throws {
        let text = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Developer/DevSession.swift"), encoding: .utf8)
        func body(of name: String) throws -> String {
            let at = try XCTUnwrap(text.range(of: name))
            return String(text[at.lowerBound...].prefix(900))
        }
        XCTAssertTrue(try body(of: "func shutDown()").contains("endKeysPathIfDriver()"), "the mode closed")
        XCTAssertTrue(try body(of: "private func runEnded()").contains("endKeysPathIfDriver()"), "the run's end")
        XCTAssertTrue(try body(of: "func finishForTermination()").contains("endKeysPathIfDriver()"), "the app closing")
        let stop = try body(of: "    func stop() {")
        XCTAssertTrue(stop.contains("endKeysPathIfDriver()") && stop.contains("keysProbeRunner.stopRenewing()"), "Stop")
        XCTAssertTrue(try body(of: "private func endKeysPathIfDriver()").contains("keysProbeRunner.putKeysPathBack()"))
    }

    func testTheRunnerSwitchesAndPutsTheSwitchBackAndWritesTheEnginesWord() async throws {
        let d = suite()
        let probe = KeysProbeProtocolTests.FakeProbe()
        probe.bytes = KeysProbeProtocolTests.status(feed: true) { b, at in KeysProbeProtocolTests.fillInterface1(&b, at) }
        let runner = DevKeysProbeRunner(probe: probe, defaults: d)
        runner.setEngineKeysIfUnset { EngineKeysSource(.nextConnect, reason: "armed; the driver takes the keys at the next controller off/on", driverBuild: 28) }
        let on = await runner.perform(DevControllerOpSpec(op: "keysPath", path: "driver"), tMs: 1)
        XCTAssertEqual(on.status, 0); XCTAssertEqual(d.string(forKey: "omegaKeysPath"), "driver"); XCTAssertTrue(runner.keysPathIsDriver)
        let status = await runner.perform(DevControllerOpSpec(op: "keysPathStatus"), tMs: 2)
        XCTAssertEqual(status.status, 0)
        let note = try XCTUnwrap(status.note)
        XCTAssertTrue(note.contains("switch: driver") && note.contains("keys source nextConnect") && note.contains("armed; the driver takes the keys") && note.contains("driver build 28"), note)
        XCTAssertTrue(note.contains("40 reports pushed to the engine"), note)
        runner.putKeysPathBack()
        XCTAssertEqual(d.string(forKey: "omegaKeysPath"), "shared"); XCTAssertFalse(runner.keysPathIsDriver)
        // a second put-back writes nothing: the owner's own choice after the row is not overwritten
        d.set("driver", forKey: "omegaKeysPath")
        runner.putKeysPathBack()
        XCTAssertEqual(d.string(forKey: "omegaKeysPath"), "driver")
        let bad = await runner.perform(DevControllerOpSpec(op: "keysPath", path: "both"), tMs: 3)
        XCTAssertEqual(bad.status, DevEngineRunner.refused)
        let back = await runner.perform(DevControllerOpSpec(op: "keysPath", path: "shared"), tMs: 4)
        XCTAssertEqual(back.status, 0); XCTAssertEqual(d.string(forKey: "omegaKeysPath"), "shared")
        // an engine with no word, and a keys driver that is not there, are findings, not failures
        let quiet = DevKeysProbeRunner(probe: { let p = KeysProbeProtocolTests.FakeProbe(); p.reachable = false; return p }(), defaults: d)
        let none = await quiet.perform(DevControllerOpSpec(op: "keysPathStatus"), tMs: 5)
        XCTAssertEqual(none.status, 0)
        XCTAssertTrue(none.note?.contains("no keys source") == true && none.note?.contains("could not be read") == true, none.note ?? "")
    }

    // MARK: The measuring row's lease

    func testTheArmIsRenewedEveryTwoSecondsAfterItsStepAndStopsAtTheDisarm() async throws {
        let probe = KeysProbeProtocolTests.FakeProbe()
        let runner = DevKeysProbeRunner(probe: probe, defaults: suite())
        XCTAssertEqual(runner.renewEvery, 2, "the real interval")
        let fast = DevKeysProbeRunner(probe: probe, defaults: suite(), renewEvery: 0.05)
        let arm = await fast.perform(DevControllerOpSpec(op: "keysProbeArm", buffers: 3), tMs: 1)
        XCTAssertEqual(arm.status, 0); XCTAssertTrue(fast.isRenewing)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertGreaterThanOrEqual(fast.renewals, 3, "renewed while the row goes on")
        _ = await fast.perform(DevControllerOpSpec(op: "keysProbeDisarm"), tMs: 2)
        XCTAssertFalse(fast.isRenewing)
        try await Task.sleep(for: .milliseconds(100))
        let after = fast.renewals
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(fast.renewals, after, "no renewal after the disarm")
        let calls = probe.armCalls
        XCTAssertTrue(calls.count >= 4 && calls.allSatisfy { $0.interfaces == 3 && $0.buffers == 3 && $0.leaseMs == 10_000 && $0.bcd == 0 && $0.desc == 0 }, "the same arguments each time")
    }

    func testTheRenewalStopsOnStopAndAtTheAppsEnd() async throws {
        let probe = KeysProbeProtocolTests.FakeProbe()
        let runner = DevKeysProbeRunner(probe: probe, defaults: suite(), renewEvery: 0.05)
        _ = await runner.perform(DevControllerOpSpec(op: "keysProbeArm"), tMs: 1)
        XCTAssertTrue(runner.isRenewing)
        runner.stopRenewing()                                        // what Stop does at once
        XCTAssertFalse(runner.isRenewing)
        _ = await runner.perform(DevControllerOpSpec(op: "keysProbeArm"), tMs: 2)
        XCTAssertTrue(runner.isRenewing)
        runner.disarm(wait: true)                                    // the run's end and the app closing
        XCTAssertFalse(runner.isRenewing); XCTAssertFalse(probe.armed)
        _ = await runner.perform(DevControllerOpSpec(op: "keysProbeArm"), tMs: 3)
        runner.reset()                                               // a new run
        XCTAssertFalse(runner.isRenewing)
        let text = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Developer/DevSession.swift"), encoding: .utf8)
        XCTAssertTrue(text.contains("keysProbeRunner.stopRenewing()"), "Stop stops the renewal")
    }

    func testBackPastTheArmDisarmsAndSoStopsTheRenewal() {
        let probeRow = DevBuiltins.omegaKeysProbe()
        func idx(_ id: String) -> Int { probeRow.steps.firstIndex { $0.id == id }! }
        let r = Rig()
        r.rig.start(probeRow)
        r.play(untilAskOf: idx("off-on"))
        XCTAssertEqual(r.batches.last { $0.ops.contains { $0.op == "keysProbeArm" } }?.step, idx("arm"))
        r.send(.back)                                                // back to the arm step, which arms again by its own op: no prefix
        guard case .step(let armStep, .controller) = r.core.state else { return XCTFail("not in the arm step's ops: \(r.core.state)") }
        XCTAssertEqual(armStep, idx("arm"))
        XCTAssertEqual(r.batches.last?.ops.map(\.op), ["keysProbeArm"])
        r.answerOps(step: armStep)
        r.send(.back)                                                // and past it, to the step before the arm
        guard case .step(let before, .controller) = r.core.state else { return XCTFail("not in the ops of the step before the arm: \(r.core.state)") }
        XCTAssertEqual(before, idx("controller-on"))
        XCTAssertEqual(r.batches.last?.ops.map(\.op), ["keysProbeDisarm", "keysProbeStatus"], "Back past the arm disarms first, which ends the renewal")
    }
}
