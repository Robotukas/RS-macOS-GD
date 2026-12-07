import XCTest
@testable import GDHub

/// The PS2 row of docs/plans/ps-pad-identity-plan.md ("The PS2 row"): the "Every controller" template "PlayStation pad: what each program shows",
/// generated in code, bundled as `dev-script-ps-pad-hosts.json`, and the run core's handling of its pad-trial ops (Back past the publish step puts the
/// earlier pad back; the report's `pathEvents`), and the registry recorder's source rules.
/// `GDHUB_WRITE_DEV_TEMPLATES=1 swift test --filter PSPadTemplateTests/testWriteBundledEveryControllerTemplates` rewrites the bundled file.
@MainActor
final class PSPadTemplateTests: XCTestCase {
    private let layout = ControlLayout.loadFromBundle()!
    private var row: DevTemplate { DevBuiltins.psPadHosts() }
    private var resources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GDHub/Resources", isDirectory: true)
    }
    private func emptyFolder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString)") }

    func testWriteBundledEveryControllerTemplates() throws {
        let writing = ProcessInfo.processInfo.environment["GDHUB_WRITE_DEV_TEMPLATES"] == "1"
        for t in DevBuiltins.generate(device: DevTemplate.anyDevice, layout: layout) {
            let url = resources.appendingPathComponent(DevBuiltins.fileName(for: t))
            let data = try t.encoded() + Data("\n".utf8)
            if writing { try data.write(to: url, options: .atomic) }
            else { XCTAssertEqual(try DevTemplate.decode(Data(contentsOf: url)), t, url.lastPathComponent) }
        }
    }

    func testTheBundledFileIsTheGeneratorsOutputAndTheRowIsFirstInEveryControllerAndValidatesClean() throws {
        XCTAssertEqual(DevBuiltins.everyControllerRowIDs, ["ps-pad-hosts"])
        XCTAssertEqual(DevTemplates.builtInOrder(for: DevTemplate.anyDevice), ["ps-pad-hosts"])
        let list = DevTemplates.load(folder: emptyFolder(), layout: layout)
        let entry = try XCTUnwrap(list.first { $0.id == "ps-pad-hosts" })
        XCTAssertEqual(entry.source, .builtIn)
        XCTAssertEqual(entry.url.lastPathComponent, "dev-script-ps-pad-hosts.json")
        XCTAssertEqual(entry.template, row, "the bundled file has drifted; regenerate with GDHUB_WRITE_DEV_TEMPLATES=1")
        XCTAssertEqual(entry.problems, [])
        XCTAssertTrue(entry.isRunnable)
        XCTAssertTrue(entry.template?.isForEveryController == true)
        // The Envision's own 24 rows come first and are unchanged; "Every controller" follows them, numbered on.
        XCTAssertEqual(list.prefix(24).map(\.id), DevTemplates.builtInOrder)
        let numbers = DeveloperBar.numbers(list)
        XCTAssertEqual(numbers["ps-pad-hosts"], 25)
        XCTAssertEqual(DeveloperBar.rowLabel(entry, number: 25), "25. PlayStation pad: what each program shows")
        // The Omega's list does not show it (it decodes nothing yet).
        let omega = DevTemplates.load(device: DevBuiltins.omegaID, folder: emptyFolder(), layout: layout)
        XCTAssertFalse(omega.contains { $0.id == "ps-pad-hosts" })
    }

    // MARK: The steps, as the plan lists them

    func testTheStepsAreThePlansEightInOrder() {
        XCTAssertEqual(row.steps.map(\.id), ["consent", "publish", "system-settings", "ps-button", "steam", "geforce-now", "shadow", "earlier-pad"])
        XCTAssertEqual(row.title, "PlayStation pad: what each program shows")
        XCTAssertEqual(row.device, "any")
        XCTAssertEqual(row.watchPad, true)
        XCTAssertNil(row.match); XCTAssertNil(row.paths); XCTAssertNil(row.underHold)
        XCTAssertTrue(row.steps[0].isConsentAsk)
        XCTAssertTrue(row.steps.allSatisfy { $0.devKind == .ask && $0.controls.isEmpty })
        XCTAssertTrue(row.hasEngineOps); XCTAssertFalse(row.hasControllerOps, "no lease, nothing sent to a controller")
    }

    func testEveryQuestionListsEveryAnswerOfThePlanThenSomethingElseAndNotSure() throws {
        let plan: [String: [String]] = [
            "publish": ["The PlayStation pad was published", "Another DualSense or OpenJoystickDriver is on", "I don't know why it was not published"],
            "system-settings": ["Listed as a DualSense with PlayStation symbols", "Listed with Xbox symbols", "Not listed", "Two controllers listed",
                                "It disconnects and reconnects"],
            "ps-button": ["Nothing happened", "Launchpad or the Games app opened", "Something on the screen changed"],
            "steam": ["PlayStation buttons", "Xbox buttons", "No controller", "Two controllers", "Steam opened Big Picture or its overlay",
                      "Steam not installed or not tried"],
            "geforce-now": ["PlayStation buttons in the game", "Xbox buttons in the game", "No controller", "The controller disconnects", "GeForce NOW not tried"],
            "shadow": ["Windows shows a DualShock 4", "Windows shows an Xbox pad", "No controller",
                       "Shadow took the receiver off the Mac and the controller stopped", "Shadow not tried"],
            "earlier-pad": ["Back as it was", "Still the PlayStation pad", "No pad at all"],
        ]
        for step in row.steps.dropFirst() {
            guard case .list(let answers)? = step.expect?.choices else { return XCTFail("\(step.id) has no answers") }
            XCTAssertEqual(answers, try XCTUnwrap(plan[step.id]) + ["Something else", "Not sure"], step.id)
            XCTAssertFalse(step.title.isEmpty); XCTAssertFalse(step.detail.isEmpty, step.id)
        }
    }

    func testTheOpsDriveTheEngineThroughPadTrialAndNothingElse() {
        func ops(_ id: String) -> [DevControllerOpSpec] { row.steps.first { $0.id == id }?.controller ?? [] }
        XCTAssertEqual(ops("consent"), [])
        XCTAssertEqual(ops("publish"), [DevControllerOpSpec(op: "padTrial", pad: "dualsense-usb", pattern: "off")])
        XCTAssertEqual(ops("system-settings"), [DevControllerOpSpec(op: "padTrial", pad: "dualsense-usb", pattern: "once")])
        XCTAssertEqual(ops("ps-button"), [DevControllerOpSpec(op: "padTrial", pad: "dualsense-usb", pattern: "guideOnce")])
        XCTAssertEqual(ops("steam"), [DevControllerOpSpec(op: "padTrial", pad: "dualsense-usb", pattern: "off")], "the pattern is stopped")
        XCTAssertEqual(ops("geforce-now"), []); XCTAssertEqual(ops("shadow"), [])
        XCTAssertEqual(ops("earlier-pad"), [DevControllerOpSpec(op: "padTrialEnd")])
        for op in row.steps.flatMap({ $0.controller ?? [] }) { XCTAssertTrue(op.isEngineOp); XCTAssertFalse(op.changesController) }
    }

    func testTheOpsValidateAndABadOneIsRefused() {
        XCTAssertEqual(row.validate(layout: layout), [])
        var bad = row
        bad.steps[1].controller = [DevControllerOpSpec(op: "padTrial", pad: "no-such-pad")]
        XCTAssertTrue(bad.validate(layout: layout).contains { $0.contains("padTrial needs pad") })
        bad.steps[1].controller = [DevControllerOpSpec(op: "padTrial", pad: "dualsense-usb", pattern: "forever")]
        XCTAssertTrue(bad.validate(layout: layout).contains { $0.contains("pattern must be one of") })
        bad.steps[1].controller = [DevControllerOpSpec(op: "padTrialEnd", pad: "dualsense-usb")]
        XCTAssertTrue(bad.validate(layout: layout).contains { $0.contains("pad only applies to padTrial") })
    }

    func testTheRowSendsNothingToAControllerAndSaysSo() {
        XCTAssertTrue(row.notes.contains("nothing is sent to any controller"))
        XCTAssertFalse(row.steps.contains { ($0.controller ?? []).contains { !$0.isEngineOp } })
        XCTAssertNil(row.requires)
    }

    func testTheRowNeedsTheEngineLink() {
        XCTAssertNotNil(DevRequirementCheck.engineBlock(template: row, mode: .inApp, linked: false))
        XCTAssertNil(DevRequirementCheck.engineBlock(template: row, mode: .engine, linked: true))
    }

    func testTheFileHasNoSerialNoAddressAndNoHomePath() throws {
        let text = try String(contentsOf: resources.appendingPathComponent("dev-script-ps-pad-hosts.json"), encoding: .utf8)
        XCTAssertFalse(text.localizedCaseInsensitiveContains("/Users/"))
        XCTAssertFalse(text.contains("@"))
        XCTAssertFalse(text.localizedCaseInsensitiveContains("serial"))
    }

    // MARK: The run core: Back past the publish step, pathEvents and the registry records

    private final class PRig {
        var core = DevRunCore()
        var now: UInt64 = 10_000_000_000
        var log: [DevRunCore.Action] = []
        let layout = ControlLayout.loadFromBundle()!

        @discardableResult
        func send(_ e: DevRunCore.Event) -> [DevRunCore.Action] {
            let a = core.handle(e, now: now)
            log += a
            return a
        }

        func advance(_ ms: Double) {
            var left = ms
            while left > 0 {
                now += 10_000_000
                send(.frame(.idle, tNs: now)); send(.tick(now))
                left -= 10
            }
        }

        func start(_ t: DevTemplate, reads: @escaping DevPadRegistry.Sampler = { DevPadRegistryRead() }) {
            send(.controllerActive(true)); send(.readerMatched(1)); advance(400)
            var header = DevRunHeader(); header.padIdentity = "xbox-bt16-02e0"
            var setup = DevRunSetup(target: .inApp, template: t, steps: DevResolvedStep.resolve(template: t, mapping: .default, layout: layout),
                                    mapping: .default, allControlIDs: [], header: header, startedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                    nowNs: now, padSeed: .neutral)
            setup.padRegistry = reads
            send(.start(setup))
        }

        var batches: [(step: Int, ops: [DevControllerOpSpec])] {
            log.compactMap { if case .controllerOps(let s, let o) = $0 { return (s, o) } else { return nil } }
        }

        /// The shell answers the last batch of `step`: every op accepted, with the engine's words as the note.
        func answerOps(step: Int) {
            guard let batch = batches.last(where: { $0.step == step }) else { return XCTFail("no ops for step \(step)") }
            let records = batch.ops.map { DevControllerOpRecord(op: $0.op, status: 0, note: $0.op == "padTrialEnd" ? "no pad published" : "published dualsense-usb") }
            send(.controllerOpResult(step: step, results: records, tNs: now))
        }
    }

    /// Plays the run up to the open question of step `index`: answers every question with its first answer.
    private func play(_ r: PRig, to index: Int) {
        XCTAssertEqual(r.core.currentAsk?.isConsent, true)
        r.send(.answer("Go on"))
        for i in 1...max(index, 1) where i <= index {
            if r.core.state == .step(index: i, phase: .controller) { r.answerOps(step: i) }
            XCTAssertEqual(r.core.state, .step(index: i, phase: .ask), "step \(i)")
            if i < index { r.send(.answer(r.core.currentAsk!.choices[0])) }
        }
    }

    func testTheRunHandsOutTheStepsOpsInOrderAndRecordsThemInPathEvents() {
        let r = PRig()
        r.start(row)
        play(r, to: 3)
        XCTAssertEqual(r.batches.map(\.step), [1, 2, 3])
        XCTAssertEqual(r.batches.map { $0.ops.map(\.op) }, [["padTrial"], ["padTrial"], ["padTrial"]])
        XCTAssertEqual(r.batches.map { $0.ops[0].pattern }, ["off", "once", "guideOnce"])
        let events = r.core.pathEvents.compactMap(\.padTrial)
        XCTAssertEqual(events, ["padTrial dualsense-usb pattern off: published dualsense-usb",
                                "padTrial dualsense-usb pattern once: published dualsense-usb",
                                "padTrial dualsense-usb pattern guideOnce: published dualsense-usb"])
    }

    func testBackPastThePublishStepPutsTheEarlierPadBackAndBackIntoItPublishesAgain() {
        let r = PRig()
        r.start(row)
        play(r, to: 2)                                              // the question of "system-settings"
        let batches = r.batches.count
        r.send(.back)                                               // to "publish": it publishes by itself, nothing is put back first
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller))
        XCTAssertEqual(r.batches.count, batches + 1)
        XCTAssertEqual(r.batches.last?.ops, [DevControllerOpSpec(op: "padTrial", pad: "dualsense-usb", pattern: "off")])
        r.answerOps(step: 1)
        r.send(.back)                                               // past the publish step, to the consent question
        XCTAssertEqual(r.core.state, .step(index: 0, phase: .controller), "the earlier pad is put back before the consent question shows")
        XCTAssertEqual(r.batches.last?.step, 0)
        XCTAssertEqual(r.batches.last?.ops, [DevControllerOpSpec(op: "padTrialEnd")])
        r.answerOps(step: 0)
        XCTAssertEqual(r.core.currentAsk?.isConsent, true)
        r.send(.answer("Go on"))                                    // and forward again: Back into the publish step publishes again
        XCTAssertEqual(r.core.state, .step(index: 1, phase: .controller))
        XCTAssertEqual(r.batches.last?.ops, [DevControllerOpSpec(op: "padTrial", pad: "dualsense-usb", pattern: "off")])
        let ends = r.core.pathEvents.compactMap(\.padTrial).filter { $0.hasPrefix("padTrialEnd") }
        XCTAssertEqual(ends, ["padTrialEnd: no pad published"])
    }

    func testBackFromTheLastStepPublishesTheTrialPadAgain() {
        let r = PRig()
        r.start(row)
        play(r, to: 7)
        r.answerOps(step: 7) // already answered by play; harmless
        r.send(.back)                                               // to "shadow": the earlier pad was put back at step 8, the trial pad returns
        XCTAssertEqual(r.core.state, .step(index: 6, phase: .controller))
        XCTAssertEqual(r.batches.last?.ops, [DevControllerOpSpec(op: "padTrial", pad: "dualsense-usb", pattern: "off")])
    }

    func testTheRegistryIsReadAtTheStartAndTheEndOfEveryStepAndKeptOnTheAttempt() {
        let r = PRig()
        let reads = Locked(0)
        r.start(row) {
            let n = reads.update { $0 += 1; return $0 }
            return DevPadRegistryRead(pad: nil, devices: [DevPadRegistryDevice(whose: "GDHub-1", product: "read \(n)")], syntheticCopies: n)
        }
        r.send(.answer("Go on"))
        r.answerOps(step: 1)
        r.send(.answer("The PlayStation pad was published"))
        let consent = r.core.results[0][0]?.attempts.last
        XCTAssertEqual(consent?.padRegistry?.map(\.at), ["start", "end"])
        let publish = r.core.results[0][1]?.attempts.last
        XCTAssertEqual(publish?.padRegistry?.map(\.at), ["start", "end"])
        XCTAssertEqual(publish?.padRegistry?.first?.read.devices.first?.product, "read 3", "the third read of the run: after step 1's two")
        XCTAssertEqual(publish?.padRegistry?.last?.read.syntheticCopies, 4)
        XCTAssertGreaterThanOrEqual(publish?.padRegistry?.last?.t ?? 0, publish?.padRegistry?.first?.t ?? 1)
    }

    func testARunWithoutWatchPadReadsNoRegistry() {
        var t = row; t.watchPad = nil
        let r = PRig()
        var called = 0
        r.start(t) { called += 1; return DevPadRegistryRead() }
        r.send(.answer("Go on"))
        XCTAssertEqual(called, 0)
        XCTAssertNil(r.core.results[0][0]?.attempts.last?.padRegistry)
    }

    func testTheReportCarriesTheRegistryRecordsAndTheTrialInItsPathEvents() throws {
        let r = PRig()
        r.start(row)
        play(r, to: 1)
        r.send(.stop)
        let report = try XCTUnwrap(r.log.compactMap { if case .writeReport(let rep, _) = $0 { return rep } else { return nil } }.last)
        XCTAssertFalse(report.pathEvents.compactMap(\.padTrial).isEmpty)
        let data = try JSONEncoder().encode(report)
        let back = try JSONDecoder().decode(DevRunReport.self, from: data)
        XCTAssertEqual(back.pathEvents.compactMap(\.padTrial), report.pathEvents.compactMap(\.padTrial))
    }

    // MARK: The recorder reads the registry only

    func testThePadRegistryRecorderReadsOnlyTheRegistryAndNamesNoSerial() throws {
        let text = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Developer/DevPadRegistry.swift"), encoding: .utf8)
        XCTAssertFalse(text.localizedCaseInsensitiveContains("serial"))
        XCTAssertEqual(DevPadRegistry.ownMark, PadIdentity.serial)
        for token in ["IOServiceOpen", "IOHIDDeviceOpen", "IOHIDManagerOpen", "SetReport", "GetReport", "IOConnectCall", "SetProperty", "IORegistryEntrySetCFProperty"] {
            XCTAssertFalse(text.contains(token), token)
        }
        let code = text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        for line in code.split(separator: "\n") where line.contains("IORegistryEntryCreateCFProperty") {
            XCTAssertTrue(line.contains("key as CFString"), "only a named key is read: \(line)")
        }
    }

    func testTheRegistryTextHelpersSayWhatIsThere() {
        XCTAssertEqual(DevPadRegistry.text(nil), "absent")
        XCTAssertEqual(DevPadRegistry.text(NSNumber(value: true)), "true")
        XCTAssertEqual(DevPadRegistry.text(NSNumber(value: 64)), "64")
        XCTAssertEqual(DevPadRegistry.text("USB"), "USB")
        XCTAssertEqual(DevPadRegistry.ids(0x54C, 0xCE6), "054C:0CE6")
    }
}
