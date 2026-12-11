import XCTest
@testable import GDHub

/// O1e of docs/plans/omega-plan.md ("Templates", "Answer lists"): the Omega's nine listening rows, generated in code, bundled as
/// `dev-script-omega-*.json`, and the checks that hold for every built-in of every device.
/// `GDHUB_WRITE_DEV_TEMPLATES=1 swift test --filter OmegaTemplatesTests/testWriteBundledOmegaTemplates` rewrites the bundled files.
@MainActor
final class OmegaTemplatesTests: XCTestCase {
    private let layout = ControlLayout.loadFromBundle()!
    private var omega: [DevTemplate] { DevBuiltins.generate(device: DevBuiltins.omegaID, layout: layout) }
    private var resources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GDHub/Resources", isDirectory: true)
    }
    private func emptyFolder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString)") }

    private let titles = ["Is the controller linked? (rest, hands, PS)", "Every control, one by one (listen only)",
                          "Paddles, side buttons and G-keys in each of the controller's own profiles", "Off, on, sleep and wake",
                          "The PlayStation / PC switch", "Who else sees it or holds it (PC position: Mac, Steam, Shadow, GeForce NOW)",
                          "By USB-C cable", "G-keys and Profile: what each one does (listen only)", "The touchpad's touch",
                          "Keys 1–5 switched off for G1 (changes a Mac setting; not listen-only)",
                          "Driver probe: who gets the receiver's keys", "Keys only through GDHub"]

    func testWriteBundledOmegaTemplates() throws {
        let writing = ProcessInfo.processInfo.environment["GDHUB_WRITE_DEV_TEMPLATES"] == "1"
        for t in omega {
            let url = resources.appendingPathComponent(DevBuiltins.fileName(for: t))
            let data = try t.encoded() + Data("\n".utf8)
            if writing { try data.write(to: url, options: .atomic) }
            else { XCTAssertEqual(try DevTemplate.decode(Data(contentsOf: url)), t, url.lastPathComponent) }
        }
    }

    func testBundledOmegaFilesAreTheGeneratorsOutputAndValidateClean() throws {
        let entries = DevTemplates.load(device: DevBuiltins.omegaID, folder: emptyFolder(), layout: layout)
        XCTAssertEqual(entries.map(\.id), DevBuiltins.omegaRowIDs)
        XCTAssertEqual(entries.map(\.id), omega.map(\.id))
        for (entry, want) in zip(entries, omega) {
            XCTAssertEqual(entry.source, .builtIn)
            XCTAssertEqual(entry.url.lastPathComponent, DevBuiltins.fileName(for: want))
            XCTAssertEqual(entry.template, want, "\(entry.url.lastPathComponent) has drifted; regenerate with GDHUB_WRITE_DEV_TEMPLATES=1")
            XCTAssertEqual(entry.problems, [], want.id)
            XCTAssertTrue(entry.isRunnable)
        }
    }

    func testThePickerListsTheTwelveTitlesNumberedOneToTwelveAndTheEnvisionsListIsUnchanged() throws {
        let list = DevTemplates.load(device: DevBuiltins.omegaID, folder: emptyFolder(), layout: layout)
        let numbers = DeveloperBar.numbers(list)
        XCTAssertEqual(list.map { DeveloperBar.rowLabel($0, number: numbers[$0.id]) }, titles.enumerated().map { "\($0.offset + 1). \($0.element)" })
        let envision = DevTemplates.load(folder: emptyFolder(), layout: layout)
        XCTAssertEqual(envision.map(\.id), DevTemplates.builtInOrder + DevBuiltins.everyControllerRowIDs)
        XCTAssertEqual(envision.count, 25, "24 own rows and the Every controller row")
        XCTAssertFalse(envision.contains { $0.id.hasPrefix("omega-") }, "no Omega row in the Envision's list")
        let numbered = DeveloperBar.numbers(envision)
        XCTAssertEqual(envision.map { numbered[$0.id] }, Array(1...25).map { Optional($0) })
        // Rows 1-24 of the Envision are the same files as before: none of them names a device.
        for e in envision.prefix(24) { XCTAssertNil(e.template?.device); XCTAssertNil(e.template?.match) }
        XCTAssertEqual(envision.last?.template?.device, "any")
    }

    func testEveryOmegaRowIsAListeningTemplateOfAskAndListenStepsWithNoControls() {
        XCTAssertEqual(omega.count, 12)
        for t in omega where t.id != "omega-keymute" && t.id != "omega-keys-probe" && t.id != "omega-keys-only" {
            XCTAssertEqual(t.device, "omega", t.id)
            // Row 7 (the cable) also reads 3A27, the identity reported for PlayStation mode, probably by cable.
            let ids = t.id == "omega-cable" ? [0x3a29, 0x3a2a, 0x3a28, 0x3a27] : [0x3a29, 0x3a2a, 0x3a28]
            // Row 6 lists no USB interface: GDHub's own tap must not hold interface 5 while it records who else does.
            let usb = t.id == "omega-who-sees" ? nil : [DevUSBInterfaceMatch(interfaceClass: 255, subClass: 93, interfaceProtocol: 1)]
            XCTAssertEqual(t.match, DevMatch(vendorId: 0x1b1c, productIds: ids, usbInterfaces: usb), t.id)
            XCTAssertNil(t.match?.usagePages, "every HID interface")
            XCTAssertTrue(t.isListening)
            XCTAssertNil(t.paths); XCTAssertNil(t.underHold); XCTAssertNil(t.requires)
            XCTAssertTrue(t.notes.contains("only listens"), t.id)
            XCTAssertTrue(t.notes.contains("sends nothing to the controller"), t.id)
            XCTAssertFalse(t.steps.isEmpty)
            XCTAssertEqual(Set(t.steps.map(\.id)).count, t.steps.count, "\(t.id): a step id twice")
            for s in t.steps {
                XCTAssertTrue(s.kind == "ask" || s.kind == "listen", "\(t.id) \(s.id): \(s.kind)")
                XCTAssertTrue(s.controls.isEmpty, "\(t.id) \(s.id)")
                XCTAssertFalse(s.hasControllerOps || s.hasEngineOps); XCTAssertNil(s.requires); XCTAssertNil(s.actions)
                XCTAssertFalse(s.title.isEmpty, "\(t.id) \(s.id)")
            }
        }
    }

    /// V3.5, P2: the one Omega row that is not listen-only. It lists no USB interface (it reads nothing of the Xbox channel), asks first, shows a text box,
    /// and its only ops are the key silence's (`keyMute`, `keyMuteEnd`), which are asks of the engine, never of the controller.
    func testOmega10IsTheKeySilencesCheckAndTheOnlyRowThatChangesAMacSetting() throws {
        let t = try row("omega-keymute")
        XCTAssertEqual(DevBuiltins.omegaRowIDs[9], "omega-keymute")
        XCTAssertEqual(t.title, "Keys 1–5 switched off for G1 (changes a Mac setting; not listen-only)")
        XCTAssertEqual(t.device, "omega"); XCTAssertTrue(t.isListening)
        XCTAssertEqual(t.match, DevMatch(vendorId: 0x1b1c, productIds: [0x3a2a]))
        XCTAssertEqual(t.typingBox, true)
        XCTAssertTrue(t.steps[0].isConsentAsk)
        XCTAssertTrue(t.steps[0].detail.contains("changes a Mac setting"))
        XCTAssertTrue(t.notes.contains("not listen-only"))
        XCTAssertFalse(t.notes.contains("only listens"))
        XCTAssertTrue(t.steps.allSatisfy { $0.kind == "ask" || $0.kind == "listen" })
        XCTAssertFalse(t.steps.contains(where: \.hasControllerOps), "nothing is sent to the controller")
        XCTAssertTrue(t.hasEngineOps)
        for op in t.steps.flatMap({ $0.controller ?? [] }) {
            XCTAssertTrue(DevControllerOpSpec.keyMuteOps.contains(op.op), op.op)
            XCTAssertEqual(op.device, "omega")
            if op.op == "keyMute" { XCTAssertEqual(op.controls, ["g1"], "G1 only") }
        }
        XCTAssertEqual(t.validate(layout: layout), [])
        // The asks list every outcome of the plan, then "Something else" and "Not sure".
        let typed = ["Nothing was typed", "\"1\" was typed once", "\"1\" kept repeating until I pressed a key", "\"1\" kept repeating after that",
                     "The key list showed nothing", "Something else", "Not sure"]
        let asks = t.steps.filter { $0.kind == "ask" && !$0.isConsentAsk }
        XCTAssertEqual(asks.count, 5)
        for a in asks { XCTAssertEqual(try XCTUnwrap(a.expect?.choices?.answers(lights: .bundled)), typed, a.id) }
        // The steps in the order of the plan: before, set, set while held, clear while held, after.
        let ops = t.steps.compactMap { s in s.controller.map { (s.id, $0.map(\.op)) } }
        XCTAssertEqual(ops.map(\.0), ["set", "set-while-held", "clear-while-held"])
        XCTAssertEqual(ops.map(\.1), [["keyMute"], ["keyMute"], ["keyMuteEnd"]])
        // The picker numbers it 10.
        let list = DevTemplates.load(device: DevBuiltins.omegaID, folder: emptyFolder(), layout: layout)
        let numbers = DeveloperBar.numbers(list)
        XCTAssertEqual(DeveloperBar.rowLabel(list[9], number: numbers[list[9].id]), "10. " + t.title)
    }

    func testEveryPressStepWaitsForAPressAndEveryRowThatPressesLearnsTheNoiseFirst() {
        for t in omega {
            let firstPress = t.steps.firstIndex { $0.kind == "listen" && $0.expect?.noPressSeconds != nil }
            if let firstPress {
                let still = t.steps.firstIndex { $0.expect?.learnNoise == true }
                XCTAssertNotNil(still, "\(t.id) learns no noise")
                XCTAssertLessThan(still ?? Int.max, firstPress, "\(t.id): the hands-still step comes before the first press step")
            }
            for s in t.steps where s.expect?.learnNoise == true {
                XCTAssertEqual(s.seconds, 5); XCTAssertEqual(s.title, "Hold the controller still in your hands. Do not press anything.")
            }
        }
        let every = omega[1]
        XCTAssertEqual(every.steps.first { $0.id == "profile-back" }?.expect?.noPressSeconds, 30)
        XCTAssertEqual(omega[0].steps.first { $0.id == "ps-once" }?.expect?.noPressSeconds, 15)
        XCTAssertEqual(every.steps.first { $0.id == "cross" }?.expect?.noPressSeconds, 10)
    }

    /// The template no longer says "If nothing happens, wait: this step moves on by itself after N s." (the run core adds its own sentence to
    /// a listen step's detail, so the words were there twice). The real core is run on each waiting step and says it once, with that step's time.
    func testNoWaitingStepSaysItsOwnTimeoutAndTheRunCoreSaysItOnceWithTheStepsTime() throws {
        var seen = Set<Double>()
        for t in omega {
            for s in t.steps where s.kind == "listen" {
                XCTAssertFalse(s.detail.contains("moves on by itself"), "\(t.id) \(s.id): \(s.detail)")
                XCTAssertFalse(s.detail.contains("wait:"), "\(t.id) \(s.id): \(s.detail)")
                guard let wait = s.expect?.noPressSeconds, s.expect?.learnNoise != true else { continue }
                let rig = ListenRig()
                rig.start(ListenFixtures.template([s]))
                rig.advance(2600, every: 20)
                let detail = try XCTUnwrap(rig.instruction).detail
                let sentence = "If nothing is pressed, this step moves on by itself when the ring runs out (\(Int(wait)) s)."
                XCTAssertEqual(detail.components(separatedBy: sentence).count - 1, 1, "\(t.id) \(s.id): \(detail)")
                XCTAssertEqual(detail.components(separatedBy: "moves on by itself").count - 1, 1, "\(t.id) \(s.id): \(detail)")
                seen.insert(wait)
            }
        }
        XCTAssertEqual(seen, [10, 15, 30])
    }

    // MARK: shows (the drawing lights the control a step asks for)

    private func shows(_ t: DevTemplate) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: t.steps.compactMap { s in s.shows.map { (s.id, $0) } })
    }

    func testEveryPressStepOfEveryRowShowsItsControlExceptTheOtherButton() {
        for t in omega {
            for s in t.steps where s.kind == "listen" && s.expect?.noPressSeconds != nil && s.expect?.learnNoise != true {
                if s.id == "other-press" { XCTAssertNil(s.shows, "an unknown button has nothing to light"); continue }
                if s.id == "hold-l1-g1" { XCTAssertEqual(s.shows, ["lb", "g1"], "L1 and G1 are held together"); continue }
                XCTAssertEqual(s.shows?.count, 1, "\(t.id) \(s.id) shows one control")
            }
            for s in t.steps where s.kind == "ask" { XCTAssertNil(s.shows, "\(t.id) \(s.id): a question lights nothing") }
        }
    }

    func testOmega2ShowsTheRightControlOnEveryStepAndHasTwoTouchpadSteps() throws {
        let t = omega[1]
        XCTAssertEqual(t.steps.count, 54)
        XCTAssertNil(t.steps.first { $0.id == "touchpad-click" }, "the one click step is two now")
        let at = try XCTUnwrap(t.steps.firstIndex { $0.id == "touchpad-left" })
        XCTAssertEqual(t.steps[at].title, "Press the left side of the touchpad down once")
        XCTAssertEqual(t.steps[at + 1].id, "touchpad-right")
        XCTAssertEqual(t.steps[at + 1].title, "Press the right side of the touchpad down once")
        XCTAssertEqual(t.steps[at - 1].id, "ps")
        XCTAssertEqual(t.steps[at + 2].id, "touch-one", "the slides follow the clicks")
        let want: [String: [String]] = [
            "dpad-up": ["dpad_up"], "dpad-right": ["dpad_right"], "dpad-down": ["dpad_down"], "dpad-left": ["dpad_left"],
            "cross": ["a"], "circle": ["b"], "square": ["x"], "triangle": ["y"], "l1": ["lb"], "r1": ["rb"], "l2": ["lt"], "r2": ["rt"],
            "l2-stop": ["lt"], "r2-stop": ["rt"], "l3": ["l3"], "r3": ["r3"], "create": ["view"], "options": ["menu"], "ps": ["start"],
            "touchpad-left": ["touchpad_left"], "touchpad-right": ["touchpad_right"],
            "press-outer-left": ["paddle_outer_left"], "press-inner-left": ["paddle_inner_left"],
            "press-inner-right": ["paddle_inner_right"], "press-outer-right": ["paddle_outer_right"],
            "press-side-left": ["sax_left"], "press-side-right": ["sax_right"],
            "g1": ["g1"], "g2": ["g2"], "g3": ["g3"], "g4": ["g4"], "g5": ["g5"], "profile": ["profile"], "profile-back": ["profile"]]
        XCTAssertEqual(shows(t), want)
        XCTAssertNil(t.steps.first { $0.id == "touch-one" }?.shows)
    }

    func testOmega1And3And4And5ShowTheirControls() {
        XCTAssertEqual(shows(omega[0]), ["ps-once": ["start"], "left-circle": ["left_stick"], "right-circle": ["right_stick"],
                                         "l2-pull": ["lt"], "r2-pull": ["rt"]])
        let three = shows(omega[2])
        XCTAssertEqual(three["r1-outer-left"], ["paddle_outer_left"])
        XCTAssertEqual(three["r1-outer-left-held"], ["a", "paddle_outer_left"], "hold ✕ and press the paddle shows both")
        XCTAssertEqual(three["r3-side-right-held"], ["a", "sax_right"])
        XCTAssertEqual(three["r2-profile"], ["profile"])
        XCTAssertEqual(three["profile-back"], ["profile"])
        XCTAssertEqual(three.count, 3 * (12 + 5) + 2 + 1)
        XCTAssertEqual(shows(omega[3]), ["hold-l1-g1": ["lb", "g1"], "cable-presses": ["a", "g1"]])
        XCTAssertEqual(shows(omega[5]).count, 0)
        XCTAssertEqual(shows(omega[4]), ["cross": ["a"], "l2": ["lt"], "paddle": ["paddle_outer_left"], "g1": ["g1"]])
    }

    func testEveryShownControlIsInTheOmegasBundledLayoutAndTheRowsValidateClean() throws {
        let drawing = try XCTUnwrap(ControlLayout.loadBundled(forDevice: DevBuiltins.omegaID))
        for t in omega {
            for s in t.steps { for id in s.shows ?? [] { XCTAssertNotNil(drawing.control(id: id), "\(t.id) \(s.id): \(id)") } }
            XCTAssertEqual(t.validation(layout: nil, hardware: .empty, lights: .empty).errors, [], t.id)
        }
    }

    func testShowsIsValidatedAgainstTheDevicesBundledLayoutAndOnlyOnListeningRows() {
        func template(_ shows: [String]?, listening: Bool = true) -> DevTemplate {
            var step = DevStep(id: "s", kind: listening ? .listen : .digital, controls: listening ? [] : ["a"], title: "t", seconds: 3)
            step.shows = shows
            return DevTemplate(id: "x", title: "x", device: DevBuiltins.omegaID,
                               match: listening ? DevMatch(vendorId: 0x1b1c, productIds: [0x3a29]) : nil, steps: [step])
        }
        func errors(_ t: DevTemplate) -> [String] { t.validation(layout: listening(t) ? nil : layout, hardware: .empty, lights: .empty).errors }
        func listening(_ t: DevTemplate) -> Bool { t.isListening }
        XCTAssertEqual(errors(template(["touchpad_left"])), [])
        XCTAssertEqual(errors(template(nil)), [])
        XCTAssertTrue(errors(template(["nope"])).contains { $0.contains("unknown control nope") }, "\(errors(template(["nope"])))")
        XCTAssertTrue(errors(template(["a", "a"])).contains { $0.contains("twice") })
        XCTAssertTrue(errors(template([])).contains { $0.contains("empty") })
        // An ordinary template has no use for it.
        var plain = template(["a"], listening: false)
        plain.device = nil
        XCTAssertTrue(errors(plain).contains { $0.contains("shows belongs to a listening template") }, "\(errors(plain))")
    }

    func testAStepWithoutShowsKeepsItsBytesAndOneWithShowsRoundTrips() throws {
        let plain = DevStep(id: "a", kind: .listen, title: "t", seconds: 3)
        let text = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        XCTAssertFalse(text.contains("shows"), text)
        var with = plain
        with.shows = ["a", "b"]
        let back = try JSONDecoder().decode(DevStep.self, from: JSONEncoder().encode(with))
        XCTAssertEqual(back.shows, ["a", "b"])
        XCTAssertNil(try JSONDecoder().decode(DevStep.self, from: JSONEncoder().encode(plain)).shows)
        // No Envision row and no row of "Every controller" has one.
        for t in DevBuiltins.generate(layout: layout) { XCTAssertFalse(t.steps.contains { $0.shows != nil }, t.id) }
    }

    func testOmega1HasTheBriefsStepsInOrder() {
        let t = omega[0]
        XCTAssertEqual(t.steps.map(\.kind), Array(repeating: "ask", count: 6) + Array(repeating: "listen", count: 8))
        XCTAssertEqual(t.steps[1].detail, "These rows need the receiver. If the controller is on the cable or Bluetooth, press Stop.")
        XCTAssertEqual(t.steps[6].title, "Leave the controller lying still on the desk")
        XCTAssertEqual(t.steps[6].seconds, 10); XCTAssertNotEqual(t.steps[6].expect?.learnNoise, true)
        XCTAssertEqual(t.steps.suffix(8).map(\.seconds), [10, 5, 3, 10, 10, 10, 8, 8])
    }

    func testOmega4SleepQuestionWaitsTwelveMinutesAndTheRowStartsWithConsent() throws {
        let t = omega[3]
        XCTAssertTrue(t.steps[0].isConsentAsk)
        let sleep = try XCTUnwrap(t.steps.first { $0.id == "sleep" })
        XCTAssertEqual(sleep.seconds, 720)
        XCTAssertEqual(sleep.askSeconds, 720, "inside the raised limit")
        XCTAssertEqual(DevTemplate.askMaxSeconds, 900)
        for id in ["off", "on", "wake", "cable-in", "replug"] { XCTAssertNotNil(t.steps.first { $0.id == id }?.askSeconds, id) }
        XCTAssertEqual(t.steps.first { $0.id == "off" }?.askSeconds, 20)
        XCTAssertEqual(t.steps.first { $0.id == "mac-sleep" }?.askSeconds, 120)
    }

    func testRowsThatChangeSomethingOpenWithTheConsentAsk() {
        for i in [3, 4, 5, 6] {
            XCTAssertTrue(omega[i].steps[0].isConsentAsk, omega[i].id)
            XCTAssertTrue(omega[i].steps[0].detail.contains("GDHub only listens"), omega[i].id)
            XCTAssertTrue(omega[i].steps[0].detail.contains("Stop ends the row with nothing lost"), omega[i].id)
        }
        XCTAssertEqual(omega.filter { $0.steps.contains(where: \.isConsentAsk) }.count, 7, "the four rows that change the controller's state, the key silence's check, the keys probe's and Keys only through GDHub")
    }

    /// Every ask of every built-in of every device: "Something else" and "Not sure" last, no answer twice, and a timed ask has at least
    /// six answers (consent asks, "Go on" / "Stop", are left out).
    func testEveryAskOfEveryBuiltInHasTheClosingAnswersNoDuplicateAndTimedOnesHaveSix() throws {
        var rows = DevBuiltins.generate(layout: layout)
        for device in DeviceRegistry.all.map(\.id) where device != DeviceRegistry.envisionID {
            rows += DevBuiltins.generate(device: device, layout: layout)
        }
        XCTAssertEqual(rows.count, 24 + 12)
        var asks = 0
        for t in rows {
            for s in t.steps where s.kind == "ask" {
                if s.isConsentAsk { continue }
                asks += 1
                let a = try XCTUnwrap(s.expect?.choices?.answers(lights: .bundled), "\(t.id) \(s.id)")
                // The Envision's light questions end with "Somewhere else" (a light that is not in the list), then "Not sure".
                XCTAssertTrue(a.last == "Not sure" && (a.dropLast().last == "Something else" || a.dropLast().last == "Somewhere else"),
                              "\(t.id) \(s.id): \(a)")
                if t.device == DevBuiltins.omegaID { XCTAssertEqual(a.dropLast().last, "Something else", "\(t.id) \(s.id)") }
                XCTAssertEqual(Set(a).count, a.count, "\(t.id) \(s.id): an answer twice")
                if s.askSeconds != nil { XCTAssertGreaterThanOrEqual(a.count, 6, "\(t.id) \(s.id): \(a)") }
            }
        }
        XCTAssertGreaterThan(asks, 60)
    }

    /// Back is shown unless a run has handed the controller back (a restore point) or the step before is skipped. No Omega row can have
    /// either: it asks the controller for nothing, and no step has a requirement. The real core is driven through every row.
    func testNoOmegaRowHidesBackAndEveryRowRunsToItsEnd() throws {
        for t in omega {
            let rig = ListenRig()
            rig.perReport = { rig, n in rig.current = ListenFixtures.moving(n) }
            rig.start(t)
            var sawBack = false
            var guardCount = 0
            while rig.core.state != .finished, guardCount < 4000 {
                guardCount += 1
                if case .step(let i, .controller) = rig.core.state {
                    // The rows with asks of the engine or of the keys probe (Omega 10, Omega 11): the ops are answered as the shell would.
                    let ops = rig.log.compactMap { a -> [DevControllerOpSpec]? in if case .controllerOps(let s, let o) = a, s == i { return o } else { return nil } }.last ?? []
                    rig.send(.controllerOpResult(step: i, results: ops.map { DevControllerOpRecord(op: $0.op, status: 0, note: "ok") }, tNs: rig.now))
                } else if let ask = rig.core.currentAsk {
                    if rig.core.canGoToPreviousStep { sawBack = true }
                    rig.send(.answer(ask.isConsent ? DevChoices.goOn : try XCTUnwrap(ask.choices.first)))
                } else {
                    rig.advance(1000, every: 20)
                }
            }
            XCTAssertEqual(rig.core.state, .finished, t.id)
            XCTAssertTrue(sawBack, "\(t.id): Back is there")
        }
    }

    // MARK: V3.5 P3 to P6 (docs/plans/omega-plan.md)

    private func row(_ id: String) throws -> DevTemplate { try XCTUnwrap(omega.first { $0.id == id }, id) }

    /// P3: Omega 4 holds L1 and G1 at power-off, and presses ✕ and G1 with the cable in.
    func testP3Omega4HoldsL1AndG1AtPowerOffAndPressesCrossAndG1WithTheCableIn() throws {
        let t = try row("omega-power")
        XCTAssertEqual(t.version, 2)
        let hold = try XCTUnwrap(t.steps.first { $0.id == "hold-l1-g1" })
        XCTAssertEqual(hold.title, "Press and hold L1 and G1 together. Keep holding them.")
        XCTAssertEqual(hold.shows, ["lb", "g1"])
        XCTAssertNil(t.steps.first { $0.id == "hold-l1" })
        let off = try XCTUnwrap(t.steps.first { $0.id == "off" })
        XCTAssertEqual(off.title, "Keep holding L1 and G1 and switch the controller off now. Let go of both when it is off.")
        XCTAssertEqual(off.seconds, 20)
        let ids = t.steps.map(\.id)
        XCTAssertLessThan(try XCTUnwrap(ids.firstIndex(of: "hold-l1-g1")), try XCTUnwrap(ids.firstIndex(of: "off")))
        // After "cable-in" comes the press window, then "cable-out".
        let cableIn = try XCTUnwrap(ids.firstIndex(of: "cable-in"))
        XCTAssertEqual(ids[cableIn + 1], "cable-presses")
        XCTAssertEqual(ids[cableIn + 2], "cable-out")
        XCTAssertNil(t.steps.first { $0.id == "cable-still" })
        let presses = t.steps[cableIn + 1]
        XCTAssertEqual(presses.kind, "listen")
        XCTAssertEqual(presses.seconds, 10)
        XCTAssertEqual(presses.shows, ["a", "g1"])
        XCTAssertTrue(presses.title.contains("✕ and G1"))
        XCTAssertTrue(t.notes.contains("PC position"))
        for id in ["still-on", "sleep", "wake", "replug", "mac-sleep"] { XCTAssertTrue(ids.contains(id), id) }
    }

    /// P4: Omega 6 lists no USB interface (so GDHub's own tap holds none) and watches who holds the Xbox-protocol interface.
    func testP4Omega6ListsNoUSBInterfaceAndWatchesWhoHoldsTheXboxInterface() throws {
        let t = try row("omega-who-sees")
        XCTAssertEqual(t.version, 2)
        XCTAssertEqual(t.title, "Who else sees it or holds it (PC position: Mac, Steam, Shadow, GeForce NOW)")
        XCTAssertNil(t.match?.usbInterfaces)
        XCTAssertNil(t.match?.usagePages, "every HID interface")
        XCTAssertEqual(t.match?.vendorId, 0x1b1c)
        XCTAssertEqual(t.match?.productIds, [0x3a29, 0x3a2a, 0x3a28])
        XCTAssertEqual(t.watchUSBHolders, [DevUSBInterfaceMatch(interfaceClass: 255, subClass: 93, interfaceProtocol: 1)])
        XCTAssertTrue(t.steps[0].isConsentAsk)
        XCTAssertTrue(t.steps[0].title.contains("Steam") && t.steps[0].title.contains("Shadow") && t.steps[0].title.contains("GeForce NOW"))
        XCTAssertTrue(t.steps[0].detail.contains("GDHub only listens"))
        XCTAssertEqual(t.steps[1].id, "light-start")
        XCTAssertEqual(t.steps.last?.id, "light-end")
        let settings = try XCTUnwrap(t.steps.first { $0.id == "system-settings" })
        XCTAssertEqual(try XCTUnwrap(settings.expect?.choices?.answers(lights: .bundled)).dropLast(2).map { $0 },
                       ["Nothing listed", "SCUF Omega listed", "GDHub's pad listed", "Both SCUF Omega and GDHub's pad listed",
                        "Another controller listed"])
        let ids = t.steps.map(\.id)
        XCTAssertLessThan(try XCTUnwrap(ids.firstIndex(of: "system-settings")), try XCTUnwrap(ids.firstIndex(of: "start-steam")))
        var previous = -1
        for (id, name) in [("steam", "Steam"), ("shadow", "Shadow"), ("geforce-now", "GeForce NOW")] {
            let at = try XCTUnwrap(ids.firstIndex(of: "start-\(id)"))
            XCTAssertGreaterThan(at, previous)
            XCTAssertEqual(Array(ids[at...].prefix(4)), ["start-\(id)", "open-\(id)", "press-\(id)", "quit-\(id)"])
            previous = at
            func answers(_ step: String) throws -> [String] {
                Array(try XCTUnwrap(t.steps.first { $0.id == step }?.expect?.choices?.answers(lights: .bundled)).dropLast(2))
            }
            XCTAssertEqual(t.steps[at].title, "Start \(name) now and wait until it has opened")
            XCTAssertEqual(try answers("start-\(id)"), ["Started", "Not installed", "It would not start"])
            let open = t.steps[at + 1]
            XCTAssertEqual(open.kind, "listen"); XCTAssertEqual(open.seconds, 5)
            XCTAssertEqual(open.title, "Leave \(name) open and hold the controller still")
            XCTAssertEqual(t.steps[at + 2].title, "Press ✕ and G1 a few times while you look at \(name)")
            XCTAssertTrue(try answers("press-\(id)").contains("A digit 1 was typed in it"))
            for a in ["Nothing reacted", "Only GDHub's pad reacted", "Only the Omega reacted", "Both reacted (two controllers)"] {
                XCTAssertTrue(try answers("press-\(id)").contains(a), a)
            }
            XCTAssertEqual(t.steps[at + 3].title, "Quit \(name)")
            XCTAssertEqual(try answers("quit-\(id)"), ["Quit", "It would not quit", "I left it open"])
        }
        XCTAssertTrue(t.notes.contains("PC position"))
    }

    /// P5: Omega 3 presses G1 to G5 once each in each of the three rounds, after the paddles and side buttons.
    func testP5Omega3PressesG1ToG5InEachRoundAfterThePaddlesAndSideButtons() throws {
        let t = try row("omega-paddles-profiles")
        XCTAssertEqual(t.version, 2)
        XCTAssertEqual(t.title, "Paddles, side buttons and G-keys in each of the controller's own profiles")
        let ids = t.steps.map(\.id)
        for round in 1...3 {
            let lastSide = try XCTUnwrap(ids.firstIndex(of: "r\(round)-side-right-held"))
            for n in 1...5 {
                let s = try XCTUnwrap(t.steps.first { $0.id == "r\(round)-g\(n)" })
                XCTAssertEqual(s.shows, ["g\(n)"])
                XCTAssertEqual(s.title, "Round \(round) of 3: press G\(n) once")
                XCTAssertEqual(s.expect?.noPressSeconds, 10, "a press step")
                XCTAssertEqual(ids.firstIndex(of: "r\(round)-g\(n)"), lastSide + n)
            }
            if round < 3 { XCTAssertEqual(ids[lastSide + 6], "r\(round)-profile") }
        }
        XCTAssertEqual(t.steps.last?.id, "light-end")
        XCTAssertEqual(ids[ids.count - 2], "profile-back", "the light is put back at the end")
        XCTAssertTrue(t.notes.contains("G1 to G5"))
    }

    /// P6: the new last row, with the touchpad's windows and the pointer question.
    func testP6Omega9IsTheTouchpadRowAppendedLastAndNeedsNoConsent() throws {
        XCTAssertEqual(DevBuiltins.omegaRowIDs[8], "omega-touchpad")
        XCTAssertEqual(omega[8].id, "omega-touchpad")
        let t = try row("omega-touchpad")
        XCTAssertEqual(t.title, "The touchpad's touch")
        XCTAssertFalse(t.steps.contains(where: \.isConsentAsk))
        XCTAssertEqual(t.steps[0].expect?.learnNoise, true)
        let windows = t.steps.filter { $0.kind == "listen" && $0.expect == nil }
        XCTAssertEqual(windows.map(\.id), ["touch-left", "touch-right", "click-left", "click-right", "slide"])
        XCTAssertEqual(windows.map(\.seconds), [5, 5, 5, 5, 5])
        XCTAssertEqual(windows.map { $0.shows ?? [] }, [["touchpad_left"], ["touchpad_right"], ["touchpad_left"], ["touchpad_right"],
                                                         ["touchpad_left", "touchpad_right"]])
        XCTAssertEqual(windows[0].title, "Rest one finger on the left half of the touchpad without pressing, slide it a little, lift it")
        XCTAssertEqual(windows[2].title, "Press the left half of the touchpad down once")
        XCTAssertEqual(windows[4].title, "Slide one finger from left to right across the pad")
        let ask = try XCTUnwrap(t.steps.last)
        XCTAssertEqual(ask.kind, "ask")
        XCTAssertEqual(ask.title, "Did the Mac's pointer move while you touched the pad?")
        XCTAssertEqual(try XCTUnwrap(ask.expect?.choices?.answers(lights: .bundled)),
                       ["It did not move", "It moved with my finger", "It jumped", "It clicked something", "Something else", "Not sure"])
        XCTAssertTrue(t.notes.contains("digitizer report 0x02"))
        let list = DevTemplates.load(device: DevBuiltins.omegaID, folder: emptyFolder(), layout: layout)
        let numbers = DeveloperBar.numbers(list)
        XCTAssertEqual(DeveloperBar.rowLabel(list[8], number: numbers[list[8].id]), "9. The touchpad's touch")
    }

    /// The holder watch is on Omega 6 only; no other built-in row of any device has the field.
    func testOnlyOmega6WatchesWhoHoldsAnInterface() {
        for t in omega where t.id != "omega-who-sees" { XCTAssertNil(t.watchUSBHolders, t.id) }
        for t in DevBuiltins.generate(layout: layout) { XCTAssertNil(t.watchUSBHolders, t.id) }
    }

    func testTheWordsAreShortAndPlain() {
        for t in omega {
            let text = ([t.title, t.notes] + t.steps.flatMap { [$0.title, $0.detail] + ($0.expect?.choices?.answers(lights: .bundled) ?? []) })
            for w in text {
                // The plan's own title of Omega 10 has an en dash ("Keys 1–5", V3.5 P2): the one place a dash is the owner's wording.
                // Omega 12's keys-line answers are the approved mockup's texts for the Omega's page (K2d), dash and all.
                if t.id == "omega-keys-only", w.hasPrefix("Keys: ") { continue }
                if t.id != "omega-keymute" || w != t.title { XCTAssertFalse(w.contains("—") || w.contains("–"), "\(t.id): a dash in \(w)") }
                XCTAssertFalse(w.contains("/Users/") || w.contains("@"), "\(t.id): \(w)")
                XCTAssertFalse(w.lowercased().contains("serial"), "\(t.id): \(w)")
            }
            for s in t.steps { XCTAssertFalse(s.detail.hasSuffix(" "), "\(t.id) \(s.id)") }
        }
    }
}
