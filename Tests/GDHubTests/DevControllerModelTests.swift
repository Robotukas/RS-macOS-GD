import XCTest
@testable import GDHub

/// K2, the model: the `controller` step field, the ask and power kinds, their validation against the device's descriptions,
/// and the report keys that only a run with controller ops carries.
final class DevControllerModelTests: XCTestCase {
    private let layout = ControlLayout.loadFromBundle()!
    private let hardware = HardwareDescription.bundled
    private let lights = LightsDescription.bundled

    // MARK: Helpers

    private func ask(_ id: String = "q", choices: DevChoices? = .list(["Yes", "No"]), ops: [DevControllerOpSpec]? = nil,
                     seconds: Double? = nil) -> DevStep {
        var s = DevStep(id: id, kind: .ask, title: "Question?", seconds: seconds)
        if let choices { var e = DevExpect(); e.choices = choices; s.expect = e }
        s.controller = ops
        return s
    }

    private func consent(_ id: String = "consent") -> DevStep {
        var s = DevStep(id: id, kind: .ask, title: "Go on?")
        s.consent = true
        return s
    }

    private func rest(_ id: String = "r", ops: [DevControllerOpSpec]) -> DevStep {
        var s = DevStep(id: id, kind: .rest, title: "Hands off")
        s.controller = ops
        return s
    }

    private func errors(_ steps: [DevStep], paths: [String]? = nil, hardware: HardwareDescription? = nil) -> [String] {
        DevTemplate(id: "t", title: "t", paths: paths, steps: steps)
            .validation(layout: layout, hardware: hardware ?? self.hardware, lights: lights).errors
    }

    private func op(_ name: String) -> DevControllerOpSpec { DevControllerOpSpec(op: name) }

    // MARK: Encoding

    func testStepsWithoutTheNewKeysKeepTheirBytes() throws {
        let plain = DevStep(id: "a", kind: .digital, controls: ["a"], title: "Press A")
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        let text = String(decoding: try e.encode(plain), as: UTF8.self)
        for key in ["controller", "consent", "choices"] { XCTAssertFalse(text.contains(key), key) }
        // And a whole bundled template re-encodes to the file it came from.
        for entry in DevTemplates.load(layout: layout) where entry.source == .builtIn {
            let t = try XCTUnwrap(entry.template)
            let data = try t.encoded()
            XCTAssertEqual(try DevTemplate.decode(data), t, entry.id)
            // rows 13-20 are the controller tests: they carry ops on purpose (rows 21-25 carry none of the controller's own, and are skipped with them: rows 22-25 carry asks of the engine)
            if !DevTemplates.builtInOrder.suffix(13).contains(entry.id), !DevBuiltins.everyControllerRowIDs.contains(entry.id) {
                XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("\"controller\""), entry.id)
            }
        }
    }

    func testControllerOpsRoundTripAndLeaveOutWhatIsNil() throws {
        var step = rest(ops: [
            DevControllerOpSpec(op: "softwareMode"),
            DevControllerOpSpec(op: "lights", led: 3, color: "#ffffff", others: "#000000", expectRefusal: true),
            DevControllerOpSpec(op: "lights", all: "#ff00ff"),
            DevControllerOpSpec(op: "keysToApp", controls: ["g2", "g3"]),
            DevControllerOpSpec(op: "keysToController", controls: ["g4"]),
            DevControllerOpSpec(op: "heartbeat", on: false),
        ])
        step.consent = nil
        let t = DevTemplate(id: "t", title: "t", steps: [step])
        let data = try t.encoded()
        XCTAssertEqual(try DevTemplate.decode(data), t)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"expectRefusal\" : true"))
        XCTAssertEqual(text.components(separatedBy: "\"expectRefusal\"").count, 2, "only the op that asked for it carries the key")
        XCTAssertFalse(text.contains("\"all\" : null"))
    }

    func testChoicesDecodeAsAListOrTheWordLights() throws {
        func choices(_ json: String) throws -> DevChoices? {
            let data = Data("{\"id\":\"q\",\"kind\":\"ask\",\"title\":\"?\",\"expect\":{\"choices\":\(json)}}".utf8)
            return try JSONDecoder().decode(DevStep.self, from: data).expect?.choices
        }
        XCTAssertEqual(try choices("[\"A\",\"B\"]"), .list(["A", "B"]))
        XCTAssertEqual(try choices("\"lights\""), .lights)
        XCTAssertEqual(try choices("\"colours\""), .word("colours"))
        var e = DevExpect()
        e.choices = .lights
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(e), as: UTF8.self).contains("\"choices\":\"lights\""))
    }

    func testTheLightsChoiceIsTheLightsOnTheDeviceThenThreeMore() {
        let names = lights.onDeviceLights.map(\.name)
        XCTAssertFalse(names.contains("Mute light"), "the Mute light is only drawn by the app")
        XCTAssertEqual(DevChoices.lights.answers(lights: lights), names + ["Nothing lit", "More than one", "Somewhere else"])
        XCTAssertEqual(DevChoices.list(["x"]).answers(lights: lights), ["x"])
        XCTAssertNil(DevChoices.word("nope").answers(lights: lights))
        let steps = DevResolvedStep.resolve(template: DevTemplate(id: "t", title: "t", steps: [ask(choices: .lights), consent()]),
                                            mapping: .default, layout: layout, lights: lights)
        XCTAssertEqual(steps[0].choices, DevChoices.lights.answers(lights: lights))
        XCTAssertEqual(steps[1].choices, ["Go on", "Stop"], "the consent ask always has these two")
    }

    // MARK: Validation

    func testAGoodControllerTemplateHasNoErrors() {
        let steps = [
            consent(),
            rest(ops: [op("readMode"), op("readKeyTable"), op("softwareMode"),
                       DevControllerOpSpec(op: "lights", led: 8, color: "#ffffff", others: "#000000"),
                       DevControllerOpSpec(op: "keysToApp", controls: ["profile", "g4"]),
                       DevControllerOpSpec(op: "keysToController", controls: ["g2", "g3", "g4"]),
                       DevControllerOpSpec(op: "quiet", on: true), DevControllerOpSpec(op: "heartbeat", on: false),
                       op("readProfile"), op("restore")]),
            ask(choices: .lights),
        ]
        XCTAssertEqual(errors(steps), [])
    }

    func testUnknownOp() {
        XCTAssertEqual(errors([consent(), rest(ops: [op("zap")])]), ["t.json step 2: controller op 1: unknown op \"zap\""])
    }

    func testAKeysToAppControlMustBeInTheKeyTable() {
        let e = errors([consent(), rest(ops: [op("softwareMode"), DevControllerOpSpec(op: "keysToApp", controls: ["g2", "left_stick", "a"])])])
        // A stick has no key-table byte (the paddles have had theirs since row 20).
        XCTAssertEqual(e, ["t.json step 2: controller op 2: keysToApp names left_stick, which is not in the controller's key table"])
        XCTAssertEqual(errors([consent(), rest(ops: [op("softwareMode"), DevControllerOpSpec(op: "keysToApp")])]),
                       ["t.json step 2: controller op 2: keysToApp needs controls"])
    }

    func testAKeysToControllerControlMustBeInTheKeyTableAndNeedsSoftwareModeAndConsent() {
        let e = errors([consent(), rest(ops: [op("softwareMode"), DevControllerOpSpec(op: "keysToController", controls: ["g2", "left_stick"])])])
        XCTAssertEqual(e, ["t.json step 2: controller op 2: keysToController names left_stick, which is not in the controller's key table"])
        XCTAssertEqual(errors([consent(), rest(ops: [op("softwareMode"), DevControllerOpSpec(op: "keysToController")])]),
                       ["t.json step 2: controller op 2: keysToController needs controls"])
        let keys = DevControllerOpSpec(op: "keysToController", controls: ["g2"])
        XCTAssertEqual(errors([consent(), rest(ops: [keys])]),
                       ["t.json step 2: controller op 1: keysToController comes before any softwareMode op (add expectRefusal if the refusal is the point)"])
        XCTAssertEqual(errors([rest(ops: [op("softwareMode"), keys])]).count, 2, "no consent ask earlier: both writes are refused")
        XCTAssertTrue(keys.changesController)
        XCTAssertTrue(keys.mustBeAccepted)
    }

    func testTheLedMustBeOnTheDeviceAndIsCheckedAgainstTheDescription() {
        func lit(_ led: Int) -> [String] {
            errors([consent(), rest(ops: [op("softwareMode"), DevControllerOpSpec(op: "lights", led: led, color: "#ffffff")])])
        }
        XCTAssertEqual(lit(0), [])
        XCTAssertEqual(lit(8), [])
        XCTAssertEqual(lit(9), ["t.json step 2: controller op 2: lights led 9 must be 0…8"])
        XCTAssertEqual(lit(-1), ["t.json step 2: controller op 2: lights led -1 must be 0…8"])
        let four = HardwareDescription(targets: hardware.targets, mode: hardware.mode, heartbeat: hardware.heartbeat,
                                       lighting: HardwareDescription.Lighting(resource: 1, handle: 0, leds: 4, format: "planarRGB", minValue: 1),
                                       keyTable: hardware.keyTable)
        XCTAssertEqual(errors([consent(), rest(ops: [op("softwareMode"), DevControllerOpSpec(op: "lights", led: 4, color: "#ffffff")])], hardware: four),
                       ["t.json step 2: controller op 2: lights led 4 must be 0…3"])
        XCTAssertEqual(errors([consent(), rest(ops: [op("softwareMode"), DevControllerOpSpec(op: "lights", led: 0, color: "#ffffff")])],
                              hardware: HardwareDescription.empty),
                       ["t.json step 2: controller op 2: this device has no lights channel in its hardware description"])
    }

    func testAColourMustBeRRGGBB() {
        for bad in ["red", "#fff", "ff00ff", "#gg0000", "#ff00ff00", ""] {
            let e = errors([consent(), rest(ops: [op("softwareMode"), DevControllerOpSpec(op: "lights", all: bad)])])
            XCTAssertEqual(e, ["t.json step 2: controller op 2: colour \"\(bad)\" is not #rrggbb"], bad)
        }
        let others = errors([consent(), rest(ops: [op("softwareMode"), DevControllerOpSpec(op: "lights", led: 1, color: "#ffffff", others: "dark")])])
        XCTAssertEqual(others, ["t.json step 2: controller op 2: colour \"dark\" is not #rrggbb"])
        XCTAssertEqual(errors([consent(), rest(ops: [op("softwareMode"), DevControllerOpSpec(op: "lights", led: 1)])]),
                       ["t.json step 2: controller op 2: lights needs either all, or led with color"])
        XCTAssertEqual(errors([consent(), rest(ops: [op("softwareMode"), DevControllerOpSpec(op: "lights", led: 1, all: "#ffffff")])]),
                       ["t.json step 2: controller op 2: lights takes either all, or led with color (and others)"])
    }

    func testLightsAndKeysNeedASoftwareModeBeforeThemUnlessTheRefusalIsTheEnquiry() {
        let lightsOp = DevControllerOpSpec(op: "lights", all: "#ff00ff")
        XCTAssertEqual(errors([consent(), rest(ops: [lightsOp])]),
                       ["t.json step 2: controller op 1: lights comes before any softwareMode op (add expectRefusal if the refusal is the point)"])
        let keys = DevControllerOpSpec(op: "keysToApp", controls: ["g2"])
        XCTAssertEqual(errors([consent(), rest(ops: [keys])]),
                       ["t.json step 2: controller op 1: keysToApp comes before any softwareMode op (add expectRefusal if the refusal is the point)"])
        var refusal = lightsOp
        refusal.expectRefusal = true
        XCTAssertEqual(errors([consent(), rest(ops: [refusal])]), [], "H2 asks for lights in hardware mode on purpose")
        // An earlier step counts, in step order.
        XCTAssertEqual(errors([consent(), rest("a", ops: [op("softwareMode")]), rest("b", ops: [lightsOp])]), [])
        XCTAssertEqual(errors([consent(), rest("a", ops: [lightsOp]), rest("b", ops: [op("softwareMode")])]).count, 1)
    }

    func testEveryWriteOpNeedsAnEarlierConsentAsk() {
        let want = "changes the controller, so an ask step with consent: true must come in an earlier step"
        for name in ["softwareMode", "lights", "keysToApp", "keysToController", "lightRewrite"] {
            var spec = op(name)
            if name == "lights" { spec.all = "#ffffff"; spec.expectRefusal = true }
            if name == "keysToApp" || name == "keysToController" { spec.controls = ["g2"]; spec.expectRefusal = true }
            let e = errors([rest(ops: [spec])])
            XCTAssertEqual(e, ["t.json step 1: controller op 1: \(name) \(want)"], name)
        }
        // Reads, quiet, heartbeat and restore are not writes.
        XCTAssertEqual(errors([rest(ops: [op("readMode"), op("readKeyTable"), op("readProfile"), op("restore"),
                                          DevControllerOpSpec(op: "quiet", on: true), DevControllerOpSpec(op: "heartbeat", on: true)])]), [])
        // The consent ask itself is not "earlier" than its own ops; a question that is not the consent ask does not count.
        var inConsent = consent()
        inConsent.controller = [op("softwareMode")]
        XCTAssertEqual(errors([inConsent]), ["t.json step 1: controller op 1: softwareMode \(want)"])
        XCTAssertEqual(errors([ask(), rest(ops: [op("softwareMode")])]), ["t.json step 2: controller op 1: softwareMode \(want)"])
        XCTAssertEqual(errors([rest(ops: [op("softwareMode")]), consent()]), ["t.json step 1: controller op 1: softwareMode \(want)"],
                       "a consent ask after the write is too late")
        // The same file as a local template is checked the same way: validation does not look at where the file came from.
        XCTAssertEqual(errors([consent(), rest(ops: [op("softwareMode")])]), [])
    }

    func testAskAndPowerStepsTakeNoControlsAndAskNeedsChoices() {
        var withControl = ask()
        withControl.controls = ["a"]
        var power = DevStep(id: "p", kind: .power, title: "Off and on")
        XCTAssertEqual(errors([power]), [])
        power.controls = ["a"]
        XCTAssertEqual(errors([withControl, power]), ["t.json step 1: an ask step takes no controls", "t.json step 2: a power step takes no controls"])
        XCTAssertEqual(errors([ask(choices: nil)]), ["t.json step 1: an ask step needs expect choices (a list of answers, or \"lights\")"])
        XCTAssertEqual(errors([ask(choices: .list([]))]), ["t.json step 1: expect choices needs at least one answer, none of them empty"])
        XCTAssertEqual(errors([ask(choices: .word("colours"))]), ["t.json step 1: expect choices \"colours\" must be a list of answers or \"lights\""])
        XCTAssertEqual(errors([ask(choices: .lights)]), [])
    }

    func testTheConsentAskHasItsOwnAnswers() {
        var withChoices = consent()
        var e = DevExpect(); e.choices = .list(["Yes"]); withChoices.expect = e
        XCTAssertEqual(errors([withChoices]), ["t.json step 1: the consent ask has its own answers (Go on, Stop); leave expect choices out"])
        XCTAssertEqual(errors([consent()]), [])
        var misplaced = DevStep(id: "r", kind: .rest, title: "t")
        misplaced.consent = true
        misplaced.expect = e
        XCTAssertEqual(errors([misplaced]), ["t.json step 1: consent only applies to ask steps", "t.json step 1: expect choices only applies to ask steps"])
    }

    func testHeartbeatAndQuietNeedOn() {
        XCTAssertEqual(errors([rest(ops: [op("heartbeat"), op("quiet")])]),
                       ["t.json step 1: controller op 1: heartbeat needs on (true or false)", "t.json step 1: controller op 2: quiet needs on (true or false)"])
    }

    func testATemplateWithControllerOpsHasNoPaths() {
        XCTAssertEqual(errors([rest(ops: [op("readMode")])], paths: ["engine"]),
                       ["t.json: a template with controller ops runs once, on the chosen target (leave paths out)"])
        XCTAssertEqual(errors([rest(ops: [])], paths: ["engine"]), [])
    }

    func testAnAskMayWaitUpTo900SecondsAndEveryOtherKindKeepsItsOwnLimit() {
        func warnings(_ steps: [DevStep]) -> [String] {
            DevTemplate(id: "t", title: "t", steps: steps).validation(layout: layout, hardware: hardware, lights: lights).warnings
        }
        XCTAssertEqual(DevTemplate.askMaxSeconds, 900, "the Omega's sleep question waits 12 minutes (720 s)")
        XCTAssertEqual(warnings([ask(seconds: 720)]), [])
        XCTAssertEqual(warnings([ask(seconds: 900)]), [])
        XCTAssertEqual(warnings([ask(seconds: 901)]), ["t.json step 1: seconds 901 is outside 1…900, using 900"])
        XCTAssertEqual(warnings([ask(seconds: 0.5)]), ["t.json step 1: seconds 0.5 is outside 1…900, using 1"])
        XCTAssertEqual(warnings([DevStep(id: "r", kind: .rest, title: "t", seconds: 121)]), ["t.json step 1: seconds 121 is outside 1…120, using 120"])
        XCTAssertEqual(warnings([DevStep(id: "p", kind: .power, title: "t", seconds: 121)]), ["t.json step 1: seconds 121 is outside 1…120, using 120"])
        XCTAssertEqual(ask(seconds: 600).askSeconds, 600)
        XCTAssertEqual(ask(seconds: 900).askSeconds, 900)
        XCTAssertEqual(ask(seconds: 1000).askSeconds, 900)
        XCTAssertNil(ask().askSeconds, "a question without seconds has no limit")
        XCTAssertNil(DevStep(id: "r", kind: .rest, title: "t", seconds: 5).askSeconds)
        XCTAssertEqual(DevStep(id: "p", kind: .power, title: "t").effectiveSeconds, 120)
    }

    func testABuildThatDoesNotKnowAKindRefusesTheTemplateVisibly() {
        var odd = DevStep(id: "x", kind: .ask, title: "t")
        odd.kind = "poll"
        XCTAssertEqual(errors([odd]), ["t.json step 1: unknown kind \"poll\""])
    }

    func testPlaceholdersAreFilledInAsksToo() {
        let names = ["Blue", "Red", "Green"]
        var q = ask()
        q.title = "Is the light back to {profileStart}?"
        q.detail = "It steps {profileCycle}."
        let known = DevProfileText.filledAsk(q, names: names, start: 2)
        XCTAssertEqual(known.title, "Is the light back to Green?")
        XCTAssertEqual(known.detail, "It steps blue, red, green.")
        let unknown = DevProfileText.filledAsk(q, names: names, start: nil)
        XCTAssertEqual(unknown.title, "Is the light back to the colour it had when the run began?")
        XCTAssertFalse(unknown.detail.contains("{"))
        // The answers are filled too ("{profileStart}, my colour" is a button of row 19).
        var withChoices = ask(choices: .list(["Nothing", "{profileStart}, my colour"]))
        withChoices.title = "Now?"
        XCTAssertEqual(DevProfileText.filledAsk(withChoices, names: names, start: 2).expect?.choices, .list(["Nothing", "Green, my colour"]))
        XCTAssertEqual(DevProfileText.filledAsk(withChoices, names: names, start: nil).expect?.choices,
                       .list(["Nothing", "the colour it had when the run began, my colour"]))
        XCTAssertEqual(DevProfileText.filledAsk(ask(choices: .lights), names: names, start: 2).expect?.choices, .lights)
        XCTAssertNil(DevProfileText.filledAsk(consent(), names: names, start: 2).expect)
    }

    // MARK: Report keys

    func testReportKeysAreOptionalAndOldReportsDecodeAsBefore() throws {
        let plain = DevRunReport()
        let text = String(decoding: try plain.encoded(), as: UTF8.self)
        XCTAssertFalse(text.contains("controllerChanged"))
        XCTAssertFalse(text.contains("\"restore\""))
        var r = DevRunReport()
        r.header.controllerChanged = false
        r.header.restore = DevControllerRestoreRecord(ok: true, readBack: "mode: the controller's own")
        var attempt = DevAttempt()
        attempt.controller = [DevControllerOpRecord(op: "readMode", hex: "09 01", status: 0, tMs: 4, value: 1)]
        attempt.answer = "Green"
        attempt.answeredMs = 1200
        attempt.softwareEvents = [DevTimedHex(t: 3, hex: "03 01")]
        attempt.consumer = [DevTimedHex(t: 4, hex: "11 04")]
        r.steps = [DevStepResult(index: 0, stepId: "q", kind: "ask", controls: [], expected: DevExpectedItems(), attempts: [attempt])]
        let back = try XCTUnwrap(DevRunReport.decode(try r.encoded()))
        XCTAssertEqual(back, r)
        // A key of the wrong type in one of the new places is dropped, not a broken file.
        let broken = Data("{\"schema\":1,\"header\":{\"restore\":5,\"controllerChanged\":\"yes\"},\"steps\":[]}".utf8)
        XCTAssertNotNil(DevRunReport.decode(broken))
    }

    func testOpResultsBecomeRecords() {
        var result = ControllerOpResult(op: "readKeyTable", sent: "09 0D 01 02", status: 0, tMs: 12)
        result.raw = ["01 00 00 00"]
        result.accepted = true
        result.value = 2
        let record = DevControllerOpRecord(result)
        XCTAssertEqual(record, DevControllerOpRecord(op: "readKeyTable", hex: "09 0D 01 02", status: 0, tMs: 12, value: 2,
                                                     raw: ["01 00 00 00"], accepted: true, note: nil))
        XCTAssertNil(DevControllerOpRecord(ControllerOpResult(op: "lights", sent: "", status: 9, tMs: 0)).raw)
        XCTAssertEqual(DevControllerOpRecord(op: "lights", status: 9).statusWords, "status 9")
        XCTAssertEqual(DevControllerOpRecord(op: "lights", status: ControllerOpStatus.noReply).statusWords, "no answer")
    }

    func testOpSpecsBecomeGuardOperationsFromTheDescription() {
        func make(_ spec: DevControllerOpSpec) -> ControllerOp? { DevControllerOps.operation(for: spec, hardware: hardware).op }
        XCTAssertEqual(make(op("softwareMode")), .softwareMode)
        XCTAssertEqual(make(DevControllerOpSpec(op: "heartbeat", on: false)), .heartbeat(on: false))
        XCTAssertEqual(make(DevControllerOpSpec(op: "keysToApp", controls: ["profile"])), .keysToApp(["profile"]))
        XCTAssertEqual(make(DevControllerOpSpec(op: "keysToController", controls: ["g2", "g3"])), .keysToController(["g2", "g3"]))
        XCTAssertNil(make(DevControllerOpSpec(op: "keysToController")), "needs controls")
        guard case .lights(let one)? = make(DevControllerOpSpec(op: "lights", led: 3, color: "#ffffff", others: "#000000")) else { return XCTFail() }
        XCTAssertEqual(one.count, 9)
        XCTAssertEqual(one[3], .white)
        XCTAssertEqual(one[0], .black)
        guard case .lights(let all)? = make(DevControllerOpSpec(op: "lights", all: "#ff00ff")) else { return XCTFail() }
        XCTAssertEqual(all, [LEDColor](repeating: LEDColor(r: 255, g: 0, b: 255), count: 9))
        guard case .lights(let dark)? = make(DevControllerOpSpec(op: "lights", led: 0, color: "#ffffff")) else { return XCTFail() }
        XCTAssertEqual(dark[1], .black, "others left out means dark")
        XCTAssertNil(make(DevControllerOpSpec(op: "lights", led: 9, color: "#ffffff")))
        XCTAssertNil(make(DevControllerOpSpec(op: "zap")))
        XCTAssertNil(DevControllerOps.operation(for: op("lights"), hardware: .empty).op)
    }

    func testTheTwoNewOpFields() throws {
        func make(_ spec: DevControllerOpSpec) -> ControllerOp? { DevControllerOps.operation(for: spec, hardware: hardware).op }
        XCTAssertEqual(make(DevControllerOpSpec(op: "lightRewrite", seconds: 12)), .lightRewrite(every: 12))
        XCTAssertEqual(make(DevControllerOpSpec(op: "lightRewrite")), .lightRewrite(every: nil), "no seconds is off")
        XCTAssertEqual(make(DevControllerOpSpec(op: "lightRewrite", seconds: 0)), .lightRewrite(every: nil))
        XCTAssertNil(make(DevControllerOpSpec(op: "lightRewrite", seconds: 61)))
        XCTAssertNil(make(DevControllerOpSpec(op: "lightRewrite", seconds: 0.5)))
        XCTAssertEqual(make(op("restore")), .restore, "every existing caller keeps the plain restore")
        XCTAssertEqual(make(DevControllerOpSpec(op: "restore", keepLights: false)), .restore)
        XCTAssertEqual(make(DevControllerOpSpec(op: "restore", keepLights: true)), .restoreKeepingLights)
        XCTAssertTrue(DevControllerOpSpec(op: "lightRewrite", seconds: 4).changesController)
        XCTAssertFalse(DevControllerOpSpec(op: "restore", keepLights: true).changesController)
        // The JSON: only the key the op uses.
        let t = DevTemplate(id: "t", title: "t", steps: [consent(), rest(ops: [op("softwareMode"), DevControllerOpSpec(op: "lightRewrite", seconds: 8),
                                                                              DevControllerOpSpec(op: "lightRewrite"),
                                                                              DevControllerOpSpec(op: "restore", keepLights: true)])])
        let data = try t.encoded()
        XCTAssertEqual(try DevTemplate.decode(data), t)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"seconds\" : 8"))
        XCTAssertTrue(text.contains("\"keepLights\" : true"))
        XCTAssertEqual(text.components(separatedBy: "\"seconds\"").count, 2)
        XCTAssertEqual(text.components(separatedBy: "\"keepLights\"").count, 2)
        XCTAssertEqual(errors(t.steps), [])
    }

    func testValidationOfTheTwoNewOpFields() {
        func bad(_ spec: DevControllerOpSpec) -> [String] { errors([consent(), rest(ops: [op("softwareMode"), spec])]) }
        XCTAssertEqual(bad(DevControllerOpSpec(op: "lightRewrite", seconds: 1)), [])
        XCTAssertEqual(bad(DevControllerOpSpec(op: "lightRewrite", seconds: 60)), [])
        XCTAssertEqual(bad(DevControllerOpSpec(op: "lightRewrite", seconds: 0)), [])
        XCTAssertEqual(bad(DevControllerOpSpec(op: "lightRewrite", seconds: 61)),
                       ["t.json step 2: controller op 2: lightRewrite seconds must be 0 (off) or 1…60"])
        XCTAssertEqual(bad(DevControllerOpSpec(op: "lightRewrite", seconds: -2)),
                       ["t.json step 2: controller op 2: lightRewrite seconds must be 0 (off) or 1…60"])
        XCTAssertEqual(bad(DevControllerOpSpec(op: "restore", seconds: 5)), ["t.json step 2: controller op 2: seconds only applies to lightRewrite"])
        XCTAssertEqual(bad(DevControllerOpSpec(op: "softwareMode", keepLights: true)),
                       ["t.json step 2: controller op 2: keepLights only applies to restore"])
        XCTAssertEqual(errors([rest(ops: [DevControllerOpSpec(op: "lightRewrite", seconds: 5)])]),
                       ["t.json step 1: controller op 1: lightRewrite changes the controller, so an ask step with consent: true must come in an earlier step"])
    }

    func testFailureIsAnOpThatHadToBeAcceptedAndWasNot() {
        let refused = DevControllerOpRecord(op: "lights", status: 9)
        XCTAssertTrue(DevControllerOpSpec(op: "lights", all: "#ffffff").failed(refused))
        XCTAssertFalse(DevControllerOpSpec(op: "lights", all: "#ffffff", expectRefusal: true).failed(refused))
        XCTAssertFalse(DevControllerOpSpec(op: "readKeyTable").failed(DevControllerOpRecord(op: "readKeyTable", status: 9)),
                       "a refused read is the answer, not a failure")
        XCTAssertFalse(DevControllerOpSpec(op: "lights", all: "#ffffff").failed(DevControllerOpRecord(op: "lights", status: 0)))
        XCTAssertTrue(DevControllerOpSpec(op: "softwareMode").failed(DevControllerOpRecord(op: "softwareMode", status: ControllerOpStatus.noReply)))
    }

    // MARK: Loading and the device's tap

    func testALocalTemplateIsHeldToTheSameConsentRuleAsABuiltInOne() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("devctl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("sneaky.json")
        try DevTemplate(id: "sneaky", title: "t", steps: [rest(ops: [op("softwareMode")])]).encoded().write(to: url)
        for source in [DevTemplateSource.local, .builtIn, .localOverride] {
            let entry = DevTemplates.entry(from: url, source: source, layout: layout, hardware: hardware, lights: lights)
            XCTAssertFalse(entry.isRunnable, "\(source)")
            XCTAssertEqual(entry.errors.count, 1, "\(source)")
            XCTAssertTrue(entry.errors[0].contains("ask step with consent: true"), entry.errors[0])
        }
        // A description without a key table refuses a template that hands keys over, whatever the file says.
        let good = dir.appendingPathComponent("keys.json")
        try DevTemplate(id: "keys", title: "t", steps: [consent(), rest(ops: [op("softwareMode"), DevControllerOpSpec(op: "keysToApp", controls: ["g2"])])])
            .encoded().write(to: good)
        XCTAssertTrue(DevTemplates.entry(from: good, source: .local, layout: layout, hardware: hardware, lights: lights).isRunnable)
        let bare = DevTemplates.entry(from: good, source: .local, layout: layout, hardware: .empty, lights: lights)
        XCTAssertEqual(bare.errors, ["keys.json step 2: controller op 2: this device has no key table in its hardware description"])
    }

    @MainActor
    func testTheDeviceHandsOnlyTheControlInterfacesReport3ToTheSoftwareEventTap() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("devctl-tap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let device = EnvisionProDevice(layout: nil, store: MappingStore(url: dir.appendingPathComponent("m.json")))
        var seen: [[UInt8]] = []
        device.softwareEventTap = { bytes, _ in seen.append(bytes) }
        device.handle(reportID: 3, bytes: [0x03, 0x01, 0x20], usagePage: EnvisionProDevice.consumerUsagePage)
        device.handle(reportID: 3, bytes: [0x03, 0x02], usagePage: EnvisionProDevice.controlUsagePage)
        device.handle(reportID: 3, bytes: [0x03, 0x03], usagePage: EnvisionProDevice.gamepadUsagePage)
        device.handle(reportID: 0x11, bytes: [0x11, 0x04], usagePage: EnvisionProDevice.consumerUsagePage)
        device.handle(reportID: 1, bytes: [0x01, 0x00], usagePage: EnvisionProDevice.controlUsagePage)
        XCTAssertEqual(seen, [[0x03, 0x01, 0x20], [0x03, 0x02]])
        XCTAssertTrue(device.eventLog.contains { $0.text.contains("id=0x03") }, "the line in the log stays as it was")
        device.softwareEventTap = nil
        device.handle(reportID: 3, bytes: [0x03, 0x09], usagePage: EnvisionProDevice.consumerUsagePage)
        XCTAssertEqual(seen.count, 2)
    }
}
