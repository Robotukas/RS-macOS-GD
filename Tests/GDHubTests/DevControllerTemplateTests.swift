import XCTest
@testable import GDHub

final class DevControllerTemplateTests: XCTestCase {
    private let layout = ControlLayout.loadFromBundle()!
    private let ids = ["hw-read", "hw-lights", "hw-software-mode", "hw-profile-to-app", "hw-gkeys-to-app", "hw-after-power-off",
                         "hw-light-rewrite", "hw-every-control"]

    func testPickerRowsAre13To25AndEarlierRowsKeepTheirPlaces() {
        XCTAssertEqual(Array(DevTemplates.builtInOrder.prefix(12)),
                       ["full", "sticks", "gkeys", "paddles-sax-echo", "remap-g1-as-y", "remap-swap-a-b", "gkeys-volume",
                        "t7-rt-hold-toggle", "t8-latency", "echo-survey", "remap-paddles", "remap-triggers"])
        XCTAssertEqual(Array(DevTemplates.builtInOrder.dropFirst(12)), ids + ["hold-check", "profiles-switch", "profiles-front-app", "profiles-combo-fast", "keys-mouse-reach"])
        XCTAssertEqual(DevBuiltins.generate(layout: layout).map(\.id), DevTemplates.builtInOrder)
    }

    func testEveryTemplateValidatesWithoutErrorsOrWarnings() throws {
        for id in ids {
            let t = try XCTUnwrap(DevBuiltins.generate(layout: layout).first { $0.id == id }, id)
            let v = t.validation(layout: layout)
            XCTAssertEqual(v.errors, [], id)
            XCTAssertEqual(v.warnings, [], id)
            // Versions after the owner's 2026-11-30 rule (every outcome has an answer).
            let versions = ["hw-read": 2, "hw-lights": 4, "hw-software-mode": 4, "hw-profile-to-app": 3, "hw-gkeys-to-app": 3,
                            "hw-after-power-off": 3, "hw-light-rewrite": 2, "hw-every-control": 2]
            XCTAssertEqual(t.version, versions[id], id)
            XCTAssertEqual(t.recordReceiver, true)
            XCTAssertNil(t.paths)
            XCTAssertFalse(t.notes.isEmpty)
        }
    }

    func testShapes() throws {
        func t(_ id: String) throws -> DevTemplate { try XCTUnwrap(DevBuiltins.generate(layout: layout).first { $0.id == id }) }
        XCTAssertEqual(try t("hw-read").steps.map(\.id), ["read"])
        XCTAssertEqual(try t("hw-lights").steps.map(\.id),
                       ["consent", "own-mode-led", "software-mode"] + (0..<9).map { "led-\($0)" } + ["all-magenta", "given-back", "profile-back"])
        XCTAssertEqual(try t("hw-software-mode").steps.map(\.id),
                       ["consent", "before-a", "before-paddle", "alone", "after-alone", "with-keepalive", "during-a", "during-paddle", "given-back", "profile-back"])
        XCTAssertEqual(try t("hw-software-mode").steps[3].seconds, 600)
        XCTAssertEqual(try t("hw-profile-to-app").steps.map(\.id),
                       ["consent", "own-mode-press", "own-mode-light", "software-press", "software-light", "handed-press", "handed-light", "profile"])
        XCTAssertEqual(try t("hw-profile-to-app").steps.last?.expect?.profileBack, true)
        XCTAssertEqual(try t("hw-profile-to-app").steps.last?.controller?.map(\.op), ["restore"])
        let g = try t("hw-gkeys-to-app")
        XCTAssertEqual(g.steps.map(\.id), ["consent", "own-mode-g4", "software-g4", "changed-g2", "changed-g3", "changed-g4", "sound", "works-again"])
        XCTAssertTrue(g.steps.allSatisfy { $0.requires?.mapping == ["g2": "built_in", "g3": "built_in", "g4": "built_in"] })
        XCTAssertEqual(g.steps.last?.expect?.volume, "changes")
        XCTAssertEqual(try t("hw-after-power-off").steps.map(\.id), ["consent", "power", "after-press", "colour", "profile-back"])
        XCTAssertTrue(try t("hw-lights").steps.filter { $0.id.hasPrefix("led-") }.allSatisfy { $0.expect?.choices?.answers(lights: .bundled)?.count == 10 })
    }

    func testRowsAfterTheOwnersFirstRuns() throws {
        func t(_ id: String) throws -> DevTemplate { try XCTUnwrap(DevBuiltins.generate(layout: layout).first { $0.id == id }) }
        func choices(_ t: DevTemplate, _ step: String) throws -> [String]? {
            try XCTUnwrap(t.steps.first { $0.id == step }, step).expect?.choices?.answers(lights: .bundled)
        }
        // H2: an answer for "nothing happened", worded as the owner sees it; the bar is one light.
        let lights = try t("hw-lights")
        XCTAssertEqual(try choices(lights, "own-mode-led"), ["Nothing changed", "A light turned white", "A light changed to another colour",
                                                             "A light went off", "The lights went dark", "Something else", "Not sure"])
        XCTAssertEqual(try choices(lights, "software-mode"), ["No change", "They went dark", "They changed colour", "A moving rainbow", "They blink",
                                                              "Something else", "Not sure"])
        for i in 0..<9 {
            XCTAssertEqual(try choices(lights, "led-\(i)"), ["All lights off", "Light bar", "G2 label", "G3 label", "G4 label", "Battery bolt",
                                                            "Profile button", "More than one", "Somewhere else", "Not sure"])
        }
        XCTAssertEqual(try choices(lights, "all-magenta"), ["Yes, all of them", "Some of them", "No, the lights are off", "No, another colour",
                                                            "No, a moving rainbow", "Something else", "Not sure"])
        XCTAssertEqual(try choices(lights, "given-back"), ["Yes", "No, a moving rainbow", "No, still magenta", "No, another colour", "It is dark",
                                                           "Something else", "Not sure"])
        XCTAssertEqual(lights.steps.last?.id, "profile-back")
        XCTAssertNil(lights.steps.last?.controller)
        // H3.
        let software = try t("hw-software-mode")
        XCTAssertEqual(try choices(software, "after-alone"), ["Yes, magenta", "No, back to its own colour", "No, the lights are off",
                                                              "No, a moving rainbow", "No, another colour", "Something else", "Not sure"])
        XCTAssertEqual(try choices(software, "given-back"), ["Yes", "No, a moving rainbow", "No, still magenta", "No, the lights are off", "No, another colour",
                                                             "Something else", "Not sure"])
        // The two waits: one answer per thing magenta lights can do, pressed when it happens; nothing pressed means they stayed.
        let watch = ["They stayed magenta the whole time", "They went back to \(DevProfileText.startPlaceholder), my colour, just now",
                     "A moving rainbow started just now", "They went off just now", "They changed to another colour just now",
                     "They blinked and came back just now", "They were not magenta when this step began", "Something else", "Not sure"]
        for (id, wait) in [("alone", "10 minutes"), ("with-keepalive", "3 minutes")] {
            XCTAssertEqual(try choices(software, id), watch, id)
            let s = try XCTUnwrap(software.steps.first { $0.id == id })
            XCTAssertTrue(s.detail.hasSuffix("the step moves on by itself after \(wait)."), s.detail)
        }
        XCTAssertEqual(try XCTUnwrap(software.steps.first { $0.id == "alone" }).title, "Watch the magenta lights for up to 10 minutes")
        XCTAssertEqual(try choices(t("hw-read"), "read"), ["OK, nothing changed on the controller", "The controller's light changed",
                                                           "The controller switched off or disconnected", "Something else", "Not sure"])
        // H5: the other way round, on the keys that are already 0 here.
        let g = try t("hw-gkeys-to-app")
        XCTAssertEqual(g.title, "Controller keys: G2, G3, G4 set the other way (H5)")
        XCTAssertEqual(g.version, 3)
        XCTAssertEqual(try choices(g, "sound"), ["No, the sound did not change", "Yes, on all three", "Only on some of them",
                                                 "It changed, but not as I expected", "Something else", "Not sure"])
        XCTAssertTrue(g.notes.hasPrefix("On this controller G2, G3 and G4 are 0 in the key table and still send volume and mute. This test sets them to 1 "
                                        + "and checks whether the controller's volume and mute keys change (U5)."), g.notes)
        XCTAssertEqual(g.steps[0].detail, "Set the Mac's sound to about half and not muted first. It reads the key table, puts the controller in software mode "
                       + "and changes three entries (G2, G3, G4). Everything is put back at the end. Go on?")
        let changed = try XCTUnwrap(g.steps.first { $0.id == "changed-g2" })
        XCTAssertEqual(changed.controller, [DevControllerOpSpec(op: "keysToController", controls: ["g2", "g3", "g4"])])
        XCTAssertEqual(changed.detail, "G2, G3 and G4 are set the other way now.")
        XCTAssertEqual(try XCTUnwrap(g.steps.first { $0.id == "changed-g3" }).detail, "Set the other way.")
        XCTAssertEqual(try XCTUnwrap(g.steps.first { $0.id == "changed-g4" }).detail, "Set the other way.")
        XCTAssertFalse(g.steps.contains { ($0.controller ?? []).contains { $0.op == "keysToApp" } }, "H5 no longer hands anything to the app")
    }

    func testRow16Version2PressThenSlotThenTheOwnersAnswer() throws {
        func t(_ id: String) throws -> DevTemplate { try XCTUnwrap(DevBuiltins.generate(layout: layout).first { $0.id == id }) }
        let h4 = try t("hw-profile-to-app")
        XCTAssertEqual(h4.version, 3)
        func step(_ id: String) throws -> DevStep { try XCTUnwrap(h4.steps.first { $0.id == id }, id) }
        let six = ["Nothing happened", "Changed colour", "Went off", "Blinked, then stayed the same", "A moving rainbow", "Something else", "Not sure"]
        for id in ["own-mode-light", "software-light", "handed-light"] {
            let s = try step(id)
            XCTAssertEqual(s.kind, "ask", id)
            XCTAssertEqual(s.title, "What did the light do on that press?", id)
            XCTAssertEqual(s.controller, [DevControllerOpSpec(op: "readProfile")], id)
            XCTAssertEqual(s.expect?.choices?.answers(lights: .bundled), six, id)
        }
        XCTAssertEqual(try step("own-mode-press").controller, [DevControllerOpSpec(op: "readKeyTable")])
        XCTAssertEqual(try step("software-press").controller, [DevControllerOpSpec(op: "softwareMode")])
        XCTAssertEqual(try step("software-press").detail, "Software mode; nothing is handed to the app yet.")
        let handed = try step("handed-press")
        XCTAssertEqual(handed.controller, [DevControllerOpSpec(op: "keysToApp", controls: ["profile"])])
        XCTAssertEqual(handed.controls, ["profile"])
        XCTAssertEqual(handed.expect?.rises, 1)
        XCTAssertEqual(handed.expect?.noPressSeconds, 10)
        XCTAssertEqual(handed.title, "Press Profile once")
        XCTAssertTrue(handed.detail.hasPrefix("Profile is handed to the app now; the press reaches the app as its own key event."), handed.detail)
        XCTAssertTrue(handed.detail.hasSuffix("If nothing happens, wait: this step moves on by itself after 10 s."), handed.detail)
        // The other presses wait for the owner as before.
        XCTAssertNil(try step("own-mode-press").expect?.noPressSeconds)
        XCTAssertNil(try step("software-press").expect?.noPressSeconds)
        XCTAssertEqual(h4.steps.last?.controller?.map(\.op), ["restore"], "profileBack carries the restore")
    }

    func testRow18Version2TheHandedPressMayShowNowhere() throws {
        let h6 = try XCTUnwrap(DevBuiltins.generate(layout: layout).first { $0.id == "hw-after-power-off" })
        XCTAssertEqual(h6.version, 3)
        let press = try XCTUnwrap(h6.steps.first { $0.id == "after-press" })
        XCTAssertEqual(press.expect?.noPressSeconds, 10)
        XCTAssertTrue(press.detail.hasSuffix("If nothing happens, wait: this step moves on by itself after 10 s."), press.detail)
        XCTAssertEqual(press.controller?.map(\.op), ["readMode", "readKeyTable"])
        let colour = try XCTUnwrap(h6.steps.first { $0.id == "colour" })
        XCTAssertEqual(colour.expect?.choices?.answers(lights: .bundled),
                       ["Nothing happened", "Changed colour", "Went off", "Blinked, then stayed the same", "A moving rainbow", "Something else", "Not sure"])
    }

    func testNoPressSecondsIsForRecordStepsAndWithinTheLimit() {
        var s = DevStep(id: "p", kind: .record, controls: ["profile"], title: "Press")
        var e = DevExpect(); e.noPressSeconds = 10; s.expect = e
        XCTAssertEqual(DevTemplate(id: "t", title: "t", steps: [s]).validate(layout: layout), [])
        e.noPressSeconds = 0; s.expect = e
        XCTAssertEqual(DevTemplate(id: "t", title: "t", steps: [s]).validate(layout: layout),
                       ["t.json step 1: expect noPressSeconds 0 must be between 1 and 120"])
        e.noPressSeconds = 10
        let d = DevStep(id: "d", kind: .digital, controls: ["a"], title: "A")
        var digital = d; digital.expect = e
        XCTAssertEqual(DevTemplate(id: "t", title: "t", steps: [digital]).validate(layout: layout),
                       ["t.json step 1: expect noPressSeconds only applies to record steps"])
    }

    func testSoftwareEventMaskAndTheFieldsRoundTrip() throws {
        XCTAssertEqual(DevRecorder.softwareEventMask(hex: "03 01 02 00 00 00 80"), 0x8000_0000, "Profile, index 31")
        XCTAssertEqual(DevRecorder.softwareEventMask(hex: "03 01 02 20 00 00 00"), 0x20, "A, index 5")
        XCTAssertEqual(DevRecorder.softwareEventMask(hex: "03 01 02 00 00 00 00"), 0)
        XCTAssertNil(DevRecorder.softwareEventMask(hex: "03 01 02"))
        XCTAssertNil(DevRecorder.softwareEventMask(hex: "03 00 02 00 00 00 80"))
        XCTAssertNil(DevRecorder.softwareEventMask(hex: "11 01 02 00 00 00 80"))
        XCTAssertEqual(DevRecorder.noPressText(seconds: 10), "No press reached the app in 10 s.")
        var e = DevExpect(); e.noPressSeconds = 10
        var step = DevStep(id: "p", kind: .record, controls: ["profile"], title: "Press")
        step.expect = e
        let back = try JSONDecoder().decode(DevStep.self, from: JSONEncoder().encode(step))
        XCTAssertEqual(back.expect?.noPressSeconds, 10)
        var att = DevAttempt(); att.pressSource = "softwareEvent"; att.timedOut = true
        let a2 = try JSONDecoder().decode(DevAttempt.self, from: JSONEncoder().encode(att))
        XCTAssertEqual(a2.pressSource, "softwareEvent")
        // Absent when not set: a report from before keeps its keys.
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(DevAttempt()), as: UTF8.self).contains("pressSource"))
    }

    // MARK: Rows 19 and 20 (P1 of docs/plans/app-profiles-plan.md)

    private func template(_ id: String) throws -> DevTemplate { try XCTUnwrap(DevBuiltins.generate(layout: layout).first { $0.id == id }, id) }

    func testRow19IsTheLightRewriteTest() throws {
        let t = try template("hw-light-rewrite")
        XCTAssertEqual(DevTemplates.builtInOrder.firstIndex(of: "hw-light-rewrite"), 18, "row 19")
        XCTAssertEqual(t.title, "Controller lights: how long a colour stays (P1)")
        XCTAssertEqual(t.version, 2)
        XCTAssertEqual(t.steps.map(\.id), ["consent", "wait-dark", "one-write", "every-12", "every-8", "every-4", "given-back-open", "given-back", "profile-back"])
        XCTAssertTrue(t.steps[0].isConsentAsk, "the consent ask comes first")
        XCTAssertEqual(t.steps[0].title, "This test puts the controller in software mode for about 6 minutes and lights its bar in four colours")
        XCTAssertEqual(t.steps[0].detail, "Everything is put back at the end. Go on?")
        XCTAssertTrue(t.notes.hasSuffix("Plan: docs/plans/app-profiles-plan.md (P1, row 19)."), t.notes)
        func step(_ id: String) throws -> DevStep { try XCTUnwrap(t.steps.first { $0.id == id }, id) }
        func ops(_ id: String) throws -> [DevControllerOpSpec] { try step(id).controller ?? [] }
        func answers(_ id: String) throws -> [String]? { try step(id).expect?.choices?.answers(lights: .bundled) }

        let wait = try step("wait-dark")
        XCTAssertEqual(wait.seconds, 40)
        let pressWhen = " Press the answer the moment it happens. If nothing changes, you need not press anything: the step moves on by itself after "
        XCTAssertEqual(wait.title, "Watch the light")
        XCTAssertEqual(wait.detail, "Software mode with the keep-alive, no colour sent yet. Earlier tests saw the light go off about 16 s after this begins."
                       + pressWhen + "40 s.")
        XCTAssertEqual(try ops("wait-dark"), [DevControllerOpSpec(op: "softwareMode"), DevControllerOpSpec(op: "heartbeat", on: true)])
        XCTAssertEqual(try answers("wait-dark"), ["Nothing changed the whole time", "It went off just now", "It changed colour just now",
                                                  "It blinked and came back just now", "A moving rainbow started just now",
                                                  "It was already off when this step began", "Something else", "Not sure"])
        func colourAnswers(_ name: String, rewritten: Bool) -> [String] {
            ["\(name) stayed on the whole time", "\(name) went off just now", "\(name) blinked once and came back just now"]
                + (rewritten ? ["\(name) blinks again and again"] : [])
                + ["It changed to another colour just now", "A moving rainbow started just now", "\(name) never came on: the light stayed off",
                   "\(name) never came on: another colour or the rainbow shows", "Something else", "Not sure"]
        }

        let one = try step("one-write")
        XCTAssertEqual(one.seconds, 90)
        XCTAssertEqual(one.title, "Watch the cyan light")
        XCTAssertEqual(one.detail, "Cyan was sent once, then nothing for 90 s." + pressWhen + "90 s.")
        XCTAssertEqual(try ops("one-write"), [DevControllerOpSpec(op: "lights", all: "#00e5ff")])
        XCTAssertEqual(try answers("one-write"), colourAnswers("Cyan", rewritten: false))

        for (id, colour, word, every) in [("every-12", "#ffb000", "Amber", 12.0), ("every-8", "#0050ff", "Blue", 8.0), ("every-4", "#ffffff", "White", 4.0)] {
            let s = try step(id)
            XCTAssertEqual(s.seconds, 60, id)
            XCTAssertEqual(s.title, "Watch the \(word.lowercased()) light", id)
            XCTAssertEqual(s.detail, "\(word) was sent, and is sent again every \(Int(every)) s, for 60 s." + pressWhen + "60 s.", id)
            XCTAssertEqual(try ops(id), [DevControllerOpSpec(op: "lights", all: colour), DevControllerOpSpec(op: "lightRewrite", seconds: every)], id)
            XCTAssertEqual(try answers(id), colourAnswers(word, rewritten: true), id)
        }

        let six = ["Nothing, it is off", "A moving rainbow", "\(DevProfileText.startPlaceholder), my colour", "The last test colour", "Another colour",
                   "It blinks or flickers", "Something else", "Not sure"]
        let open = try step("given-back-open")
        XCTAssertEqual(open.title, "What does the light show now?")
        XCTAssertEqual(open.detail, "The app gave the controller back its own settings but left the lights open.")
        XCTAssertEqual(try ops("given-back-open"), [DevControllerOpSpec(op: "lightRewrite"), DevControllerOpSpec(op: "restore", keepLights: true)])
        XCTAssertEqual(try answers("given-back-open"), six)
        let closed = try step("given-back")
        XCTAssertEqual(closed.title, "And now?")
        XCTAssertEqual(closed.detail, "The lights were closed as well.")
        XCTAssertEqual(try ops("given-back"), [DevControllerOpSpec(op: "restore")])
        XCTAssertEqual(try answers("given-back"), six)

        // The ops, in order, with the one restore of the template per give-back; the Profile step has none (it is done).
        XCTAssertEqual(t.steps.flatMap { $0.controller ?? [] }.map(\.op),
                       ["softwareMode", "heartbeat", "lights", "lights", "lightRewrite", "lights", "lightRewrite", "lights", "lightRewrite",
                        "lightRewrite", "restore", "restore"])
        let last = try XCTUnwrap(t.steps.last)
        XCTAssertEqual(last.expect?.profileBack, true)
        XCTAssertNil(last.controller)
        XCTAssertTrue(last.detail.contains("If it is already \(DevProfileText.startPlaceholder), press nothing"), last.detail)
        // Every other ask has a timed answer or a plain list; the run's placeholders are in the answers too.
        XCTAssertTrue(t.steps.filter { $0.kind == "ask" && !$0.isConsentAsk }.allSatisfy { ($0.expect?.choices?.answers(lights: .bundled) ?? []).count >= 2 })
    }

    func testRow20IsTheEveryControlTest() throws {
        let t = try template("hw-every-control")
        XCTAssertEqual(DevTemplates.builtInOrder.firstIndex(of: "hw-every-control"), 19, "row 20")
        XCTAssertEqual(t.title, "Controller keys: every control in software mode (P1)")
        XCTAssertEqual(t.version, 2)
        XCTAssertTrue(t.steps[0].isConsentAsk, "the consent ask comes first")
        XCTAssertTrue(t.notes.hasSuffix("Plan: docs/plans/app-profiles-plan.md (P1, row 20)."), t.notes)
        XCTAssertTrue(t.notes.contains("An eco toggle on G5, if there is one, may outlast the restore"), t.notes)
        let order = ["dpad_up", "dpad_down", "dpad_left", "dpad_right", "a", "b", "x", "y", "lb", "rb", "lt", "rt", "l3", "r3", "view", "menu", "start",
                     "paddle_outer_left", "paddle_inner_left", "paddle_inner_right", "paddle_outer_right", "sax_left", "sax_right",
                     "g1", "g2", "g3", "g4", "g5"]
        var want = ["consent"]
        for id in order { want.append("own-\(id)"); if id == "g5" { want.append("own-g5-answer") } }
        for id in order { want.append("sw-\(id)"); if id == "g5" { want.append("sw-g5-answer") } }
        want += ["sw-profile", "profile-back"]
        XCTAssertEqual(t.steps.map(\.id), want)
        let presses = t.steps.filter { $0.kind == "record" }
        XCTAssertEqual(presses.count, 28 * 2 + 1)
        for s in presses {
            XCTAssertEqual(s.expect?.noPressSeconds, 10, s.id)
            let id = try XCTUnwrap(s.controls.first, s.id)
            XCTAssertEqual(s.controls, [id], s.id)
            XCTAssertEqual(s.expect?.rises, ["g4", "g5"].contains(id) ? 2 : 1, s.id)
            XCTAssertNotNil(layout.control(id: id), "\(s.id): the control is in the layout")
        }
        XCTAssertEqual(presses.last?.id, "sw-profile", "Profile only in software mode")
        XCTAssertFalse(t.steps.contains { $0.id == "own-profile" })
        func step(_ id: String) throws -> DevStep { try XCTUnwrap(t.steps.first { $0.id == id }, id) }
        // The ops: one readKeyTable at the first controller's-own step; software mode and the table at the first software step; the restore last.
        let withOps = t.steps.filter { !($0.controller ?? []).isEmpty }
        XCTAssertEqual(withOps.map(\.id), ["own-dpad_up", "sw-dpad_up", "profile-back"])
        XCTAssertEqual(try step("own-dpad_up").controller, [DevControllerOpSpec(op: "readKeyTable")])
        XCTAssertEqual(try step("sw-dpad_up").controller, [DevControllerOpSpec(op: "softwareMode"),
                                                          DevControllerOpSpec(op: "keysToController", controls: ["g1", "g2", "g3", "g4", "g5"])])
        XCTAssertEqual(try step("profile-back").controller, [DevControllerOpSpec(op: "restore")])
        XCTAssertEqual(t.steps.last?.expect?.profileBack, true)
        XCTAssertTrue(try step("profile-back").detail.contains("press nothing"), "already the start colour: press nothing")
        // Texts.
        XCTAssertEqual(try step("own-dpad_up").title, "Press D-pad up once")
        XCTAssertEqual(try step("own-lt").title, "Pull LT fully once")
        XCTAssertEqual(try step("sw-r3").title, "Press R3 in once")
        XCTAssertEqual(try step("own-g4").title, "Press G4 twice")
        XCTAssertTrue(try step("sw-start").detail.contains("A short press; do not hold it."))
        XCTAssertTrue(try step("own-g2").detail.contains("volume down"))
        XCTAssertTrue(try step("own-g3").detail.contains("volume up"))
        XCTAssertTrue(try step("own-g4").detail.contains("mutes"))
        XCTAssertTrue(try step("sw-paddle_outer_left").detail.hasSuffix("If nothing happens, wait: this step moves on by itself after 10 s."))
        // The two G5 questions.
        for id in ["own-g5-answer", "sw-g5-answer"] {
            let q = try step(id)
            XCTAssertEqual(q.kind, "ask", id)
            XCTAssertEqual(q.title, "Did the light or anything else change when you pressed G5?", id)
            XCTAssertEqual(q.expect?.choices?.answers(lights: .bundled), ["Nothing happened", "The light changed colour", "The light got dimmer or brighter", "The light went off",
                                                                   "The light blinked", "The Mac's sound changed", "Something else", "Not sure"], id)
        }
        let at = { (id: String) in want.firstIndex(of: id)! }
        XCTAssertEqual(at("own-g5-answer"), at("own-g5") + 1)
        XCTAssertEqual(at("sw-g5-answer"), at("sw-g5") + 1)
    }

    /// The owner's rule of 2026-11-30: every question lists every outcome the owner could see. Each ask other than the consent has
    /// "Not sure" and a "Something else" (or "Somewhere else") answer, no answer is a bare "Now" (it says when, not what), and a
    /// timed ask has at least six answers, one per thing that can happen.
    func testEveryQuestionHasAnAnswerForEveryOutcome() throws {
        for t in DevBuiltins.generate(layout: layout) where ids.contains(t.id) {
            for s in t.steps where s.kind == "ask" && !s.isConsentAsk {
                let a = try XCTUnwrap(s.expect?.choices?.answers(lights: .bundled), "\(t.id) \(s.id)")
                XCTAssertTrue(a.contains("Not sure"), "\(t.id) \(s.id): \(a)")
                XCTAssertTrue(a.contains("Something else") || a.contains("Somewhere else"), "\(t.id) \(s.id): \(a)")
                XCTAssertFalse(a.contains("Now"), "\(t.id) \(s.id): a bare Now")
                XCTAssertEqual(Set(a).count, a.count, "\(t.id) \(s.id): an answer twice")
                if s.askSeconds != nil { XCTAssertGreaterThanOrEqual(a.count, 6, "\(t.id) \(s.id): \(a)") }
            }
        }
    }

    func testRows19And20TakeTheRowsAfter18AndTheBundledFilesFollowThem() throws {
        XCTAssertEqual(DevTemplates.builtInOrder.count, 25)
        let entries = DevTemplates.load(folder: FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString)"), layout: layout)
        for id in ["hw-light-rewrite", "hw-every-control"] {
            let entry = try XCTUnwrap(entries.first { $0.id == id }, "\(id) is bundled")
            XCTAssertEqual(entry.template, try template(id))
            XCTAssertEqual(entry.problems, [])
        }
    }
}
