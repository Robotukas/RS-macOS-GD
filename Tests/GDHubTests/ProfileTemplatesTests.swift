import XCTest
@testable import GDHub

/// Picker rows 22 to 24 of docs/plans/app-profiles-plan.md (`profiles-switch`, `profiles-front-app`, `keys-mouse-reach`):
/// their shape and flags, the owner's rule that every question lists every outcome in plain words, what the run core and the session do with the
/// engine's asks (`testSet`, `testSetEnd`, `postTestInput`), the Start blocks, and the status the app mirrors for row 24.
final class ProfileTemplatesTests: XCTestCase {
    private let layout = ControlLayout.loadFromBundle()!
    private let rows = ["profiles-switch", "profiles-front-app", "keys-mouse-reach"]

    private func template(_ id: String) throws -> DevTemplate {
        try XCTUnwrap(DevBuiltins.generate(layout: layout).first { $0.id == id }, id)
    }

    private func answers(_ s: DevStep) -> [String]? { s.expect?.choices?.answers(lights: .bundled) }

    private func step(_ t: DevTemplate, _ id: String) throws -> DevStep { try XCTUnwrap(t.steps.first { $0.id == id }, id) }

    // MARK: Place and flags

    func testTheRowsFollowRow21InThePickerAndValidate() throws {
        XCTAssertEqual(Array(DevTemplates.builtInOrder.suffix(4)), ["hold-check"] + rows)
        XCTAssertEqual(DevTemplates.builtInOrder.firstIndex(of: "profiles-switch"), 21, "row 22")
        XCTAssertEqual(DevTemplates.builtInOrder.firstIndex(of: "profiles-front-app"), 22, "row 23")
        XCTAssertEqual(DevTemplates.builtInOrder.firstIndex(of: "keys-mouse-reach"), 23, "row 24")
        XCTAssertEqual(DevBuiltins.generate(layout: layout).map(\.id), DevTemplates.builtInOrder)
        for id in rows {
            let t = try template(id)
            // Row 24 is version 3: version 1 asked for a GeForce NOW setting the Mac app does not have; version 3 runs through the driver's
            // keyboard and mouse and adds the square's size, the position keys, the wheel and a password box.
            XCTAssertEqual(t.version, id == "keys-mouse-reach" ? 3 : 1, id)
            XCTAssertEqual(t.validation(layout: layout).errors, [], id)
            XCTAssertEqual(t.validation(layout: layout).warnings, [], id)
            XCTAssertNil(t.paths, id)
            XCTAssertFalse(t.hasControllerOps, "\(id): it asks the controller for nothing: no lease, no restore, no consent question")
            XCTAssertTrue(t.hasEngineOps, id)
            XCTAssertFalse(t.steps.contains { $0.consent == true }, id)
            XCTAssertTrue(t.notes.contains("Plan: docs/plans/app-profiles-plan.md"), id)
        }
    }

    func testTitlesAreTheOnesTheOwnerPicks() throws {
        XCTAssertEqual(try template("profiles-switch").title, "Profiles: Profile and Profile + G1…G5 (P7)")
        XCTAssertEqual(try template("profiles-front-app").title, "Profiles: the app in front (P7)")
        XCTAssertEqual(try template("keys-mouse-reach").title, "Keyboard and mouse: where they reach (K)")
    }

    func testRows22And23RunUnderTheHoldAndRow24NeedsTheEnginesKeys() throws {
        for id in ["profiles-switch", "profiles-front-app"] {
            let t = try template(id)
            XCTAssertEqual(t.underHold, true, id)
            XCTAssertEqual(t.requires?.hold, true, id)
            XCTAssertNil(t.requires?.keys, id)
            XCTAssertEqual(t.recordReceiver, true, id)
        }
        let k = try template("keys-mouse-reach")
        XCTAssertEqual(k.requires?.keys, true)
        XCTAssertNil(k.requires?.hold, "typing and clicking need no hold")
        XCTAssertNil(k.underHold)
    }

    // MARK: Row 22

    func testRow22TheStepsInOrder() throws {
        let t = try template("profiles-switch")
        XCTAssertEqual(t.steps.map(\.id), [
            "start", "b-red", "step-1", "bar-1", "b-blue", "step-2", "bar-2", "step-3", "bar-3",
            "jump-3", "bar-jump-3", "jump-2", "bar-jump-2", "jump-1", "bar-jump-1", "jump-4", "bar-jump-4", "end",
        ])
        XCTAssertEqual(try step(t, "start").controller, [DevControllerOpSpec(op: "testSet")], "the test set begins with the first question")
        XCTAssertEqual(try step(t, "end").controller, [DevControllerOpSpec(op: "testSetEnd")], "and is given back at the last")
        XCTAssertEqual(t.steps.compactMap(\.controller).flatMap { $0 }.map(\.op), ["testSet", "testSetEnd"])
        XCTAssertNil(try step(t, "start").controller?.first?.app, "no app: every app uses the three")
    }

    func testRow22PressesAreJudgedOnThePad() throws {
        let t = try template("profiles-switch")
        // B shows as B in Red and as A in Blue (Blue sends B as A).
        XCTAssertEqual(try step(t, "b-red").expect?.items, DevExpectedItems(buttons: ["B"]))
        XCTAssertEqual(try step(t, "b-blue").expect?.items, DevExpectedItems(buttons: ["A"]))
        XCTAssertEqual(try step(t, "b-red").controls, ["b"])
        // Profile and the G keys send the pad nothing.
        for id in ["step-1", "step-2", "step-3"] {
            let s = try step(t, id)
            XCTAssertEqual(s.kind, "digital", id)
            XCTAssertEqual(s.controls, ["profile"], id)
            XCTAssertEqual(s.expect?.items, DevExpectedItems(), id)
            XCTAssertEqual(s.title, "Press Profile once, a short press", id)
        }
        for (id, g) in [("jump-3", "g3"), ("jump-2", "g2"), ("jump-1", "g1"), ("jump-4", "g4")] {
            let s = try step(t, id)
            XCTAssertEqual(s.kind, "digital", id)
            XCTAssertEqual(s.controls, ["profile", g], id)
            XCTAssertEqual(s.expect?.background, ["profile"], "Profile is pressed first and let go last: \(id)")
            XCTAssertEqual(s.expect?.items, DevExpectedItems(), "the pad gets nothing from \(g): \(id)")
            XCTAssertEqual(s.title, "Hold Profile, press \(g.uppercased()), let go of both", id)
        }
    }

    func testRow22TheBarQuestionsListEveryColourAndEveryKindOfChange() throws {
        let t = try template("profiles-switch")
        let change = ["Nothing changed: it is the colour it was", "Changed to Red", "Changed to Blue", "Changed to White", "Changed to Green, my own colour",
                      "Went off", "A moving rainbow", "Changed to another colour", "Blinks or flickers", "Something else", "Not sure"]
        for id in ["bar-1", "bar-2", "bar-3", "bar-jump-3", "bar-jump-2", "bar-jump-1", "bar-jump-4"] {
            XCTAssertEqual(answers(try step(t, id)), change, id)
            XCTAssertEqual(try step(t, id).title, "What colour is the bar now?", id)
        }
        XCTAssertEqual(answers(try step(t, "start")), ["Green, my own colour: the test profiles did not start", "Red", "Blue", "White", "Off",
                                                       "A moving rainbow", "Another colour", "It blinks or flickers", "Something else", "Not sure"])
        XCTAssertEqual(answers(try step(t, "end")), ["Still a test colour (Red, Blue or White)", "My own colour is back", "Off", "A moving rainbow",
                                                     "Another colour", "It blinks or flickers", "Something else", "Not sure"])
    }

    // MARK: Row 23

    func testRow23TheTestSetIsBoundToFinder() throws {
        let t = try template("profiles-front-app")
        XCTAssertEqual(t.steps.map(\.id), ["start", "b-red", "finder", "b-blue", "finder-step", "bar-finder-step", "other", "finder-again", "end"])
        XCTAssertEqual(try step(t, "start").controller, [DevControllerOpSpec(op: "testSet", app: "com.apple.finder")])
        XCTAssertEqual(try step(t, "end").controller, [DevControllerOpSpec(op: "testSetEnd")])
        XCTAssertEqual(try step(t, "b-red").expect?.items, DevExpectedItems(buttons: ["B"]))
        XCTAssertEqual(try step(t, "b-blue").expect?.items, DevExpectedItems(buttons: ["A"]))
        // The owner is told to click an app that is neither Finder nor GDHub, which the engine never counts.
        XCTAssertTrue(try step(t, "start").title.contains("not Finder and not GDHub"))
        XCTAssertTrue(try step(t, "other").title.contains("not Finder and not GDHub"))
        XCTAssertTrue(try step(t, "finder").title.hasPrefix("Click Finder (its icon in the Dock)"))
        XCTAssertTrue(try step(t, "finder-again").detail.contains("last used there"))
    }

    // MARK: Row 24

    func testRow24OneOpenStepAndOneResultStepForEachPlace() throws {
        let t = try template("keys-mouse-reach")
        XCTAssertEqual(t.version, 3)
        XCTAssertEqual(t.steps.map(\.id), ["open-mac", "reach-mac", "size-mac", "open-keys", "reach-keys", "open-wheel", "reach-wheel",
                                           "open-password", "reach-password", "open-gfn", "reach-gfn", "open-shadow", "reach-shadow"])
        XCTAssertEqual(t.steps.map(\.kind), Array(repeating: "ask", count: 13))
        let ops = ["mac": "postTestInput", "keys": "postTestKeys", "wheel": "postTestWheel", "password": "postTestInput",
                   "gfn": "postTestInput", "shadow": "postTestInput"]
        for (key, op) in ops {
            XCTAssertNil(try step(t, "open-\(key)").controller, "the owner opens the place first and answers Go")
            XCTAssertEqual(try step(t, "reach-\(key)").controller, [DevControllerOpSpec(op: op)], "then the run asks the engine: \(key)")
            XCTAssertEqual(answers(try step(t, "open-\(key)")), ["Go: it is open and I will click into it now", "I could not open it", "Something else", "Not sure"])
        }
        XCTAssertNil(try step(t, "size-mac").controller, "the size question asks the engine for nothing")
        XCTAssertEqual(try step(t, "open-mac").title, "Open TextEdit on the Mac")
        XCTAssertEqual(try step(t, "open-gfn").title, "Open a text box in a GeForce NOW game")
        XCTAssertFalse(t.notes.contains("Direct mouse") || t.steps.contains { $0.title.contains("Direct mouse") || $0.detail.contains("Direct mouse") },
                       "GeForce NOW for the Mac has no Direct mouse input setting")
        XCTAssertEqual(try step(t, "open-shadow").title, "Open Notepad in Shadow PC")
        XCTAssertEqual(try step(t, "reach-shadow").title, "What came through in Notepad in Shadow PC?")
        XCTAssertTrue(t.notes.contains("driver"), "version 3 says it runs through GDHub's own keyboard and mouse")
        XCTAssertTrue(t.notes.contains("About 6 minutes"))
        XCTAssertTrue(try step(t, "reach-password").detail.contains("do not"), "the square and the right-click do not matter in the password box")
        XCTAssertTrue(try step(t, "open-keys").detail.contains("same document"))
    }

    func testRow24Version3Questions() throws {
        let t = try template("keys-mouse-reach")
        XCTAssertEqual(try step(t, "size-mac").title, "How big was the square the pointer drew?")
        XCTAssertEqual(answers(try step(t, "size-mac")), ["It did not move", "Tiny (smaller than a coin)", "About the size of a large coin or a matchbox",
                                                           "About a quarter of the screen or more", "It moved but not in a square", "Something else", "Not sure"])
        XCTAssertEqual(try step(t, "reach-keys").title, "What appeared?")
        XCTAssertEqual(answers(try step(t, "reach-keys")), ["Nothing", "§ space `", "` space §", "Two other characters (type them below)",
                                                             "Only one character", "Something else", "Not sure"])
        XCTAssertEqual(try step(t, "reach-wheel").title, "Which way did the page move?")
        XCTAssertEqual(answers(try step(t, "reach-wheel")), ["It did not move", "Towards the top (as a mouse wheel rolled up)", "Towards the bottom",
                                                              "Something else", "Not sure"])
        XCTAssertEqual(try step(t, "reach-password").title, "What appeared in the password box?")
        XCTAssertEqual(answers(try step(t, "reach-password")), ["Nothing", "Five dots", "Some dots, fewer or more than five", "Something else", "Not sure"])
        for key in ["mac", "gfn", "shadow", "password"] {
            XCTAssertEqual(try step(t, "reach-\(key)").controller, [DevControllerOpSpec(op: "postTestInput")], key)
        }
        for key in ["mac", "gfn", "shadow"] { XCTAssertEqual(answers(try step(t, "reach-\(key)")), DevBuiltins.reachAnswers, key) }
    }

    func testTheKeysTestOpsAreEngineOpsWhoseRefusalIsAnAnswer() {
        for op in ["postTestKeys", "postTestWheel"] {
            let spec = DevControllerOpSpec(op: op)
            XCTAssertTrue(spec.isEngineOp, op)
            XCTAssertFalse(spec.changesController, op)
            XCTAssertFalse(spec.mustBeAccepted, op)
            XCTAssertTrue(DevControllerOpSpec.knownOps.contains(op), op)
            var s = DevStep(id: "a", kind: .ask, title: "q")
            var e = DevExpect(); e.choices = .list(["Yes"]); s.expect = e
            s.controller = [spec]
            XCTAssertEqual(DevTemplate(id: "t", title: "t", underHold: true, steps: [s]).validation(layout: layout).errors, [], op)
        }
        XCTAssertNotNil(DevRunCore.engineWorking([DevControllerOpSpec(op: "postTestKeys")]))
        XCTAssertNotEqual(DevRunCore.engineWorking([DevControllerOpSpec(op: "postTestWheel")])?.title,
                          DevRunCore.engineWorking([DevControllerOpSpec(op: "postTestInput")])?.title)
    }

    func testRow25EveryOutcomeIsAnAnswerInPlainWords() throws {
        let t = try template("keys-mouse-reach")
        let want = ["Nothing happened",
                    "All of it: gdhub typed, the pointer moved in a square, a right-click menu",
                    "Typed only", "Pointer moved only", "Right-click only",
                    "Typed and pointer, no right-click",
                    "Typed and right-click, the pointer did not move",
                    "Pointer and right-click, nothing typed",
                    "Something came through but wrong letters",
                    "The place was not ready / I could not open it",
                    "Something else", "Not sure"]
        for key in ["mac", "gfn", "shadow"] {
            XCTAssertEqual(answers(try step(t, "reach-\(key)")), want, key)
        }
        XCTAssertEqual(DevBuiltins.reachAnswers, want)
        // "Nothing happened" first, then all of it, then each part alone and in pairs: the three parts make eight outcomes in all.
        XCTAssertEqual(want.first, "Nothing happened")
        XCTAssertEqual(Set(want.prefix(8)).count, 8)
    }

    // MARK: The owner's rules

    /// Every ask lists "Something else" and "Not sure" last, a "nothing happened" kind of answer near the top, no bare "Now", no answer twice,
    /// and a timed ask has at least six answers (none is timed here).
    func testEveryQuestionHasAnAnswerForEveryOutcome() throws {
        for id in rows {
            let t = try template(id)
            for s in t.steps where s.kind == "ask" {
                let a = try XCTUnwrap(answers(s), "\(id) \(s.id)")
                XCTAssertEqual(Array(a.suffix(2)), ["Something else", "Not sure"], "\(id) \(s.id)")
                XCTAssertFalse(a.contains("Now"), "\(id) \(s.id)")
                XCTAssertEqual(Set(a).count, a.count, "\(id) \(s.id)")
                XCTAssertGreaterThanOrEqual(a.count, 4, "\(id) \(s.id)")
                if s.askSeconds != nil { XCTAssertGreaterThanOrEqual(a.count, 6, "\(id) \(s.id)") }
            }
        }
        // A question about what changed starts with "nothing changed" or "nothing happened" (the owner's rule of 2026-11-30).
        for id in ["profiles-switch", "profiles-front-app"] {
            let t = try template(id)
            for s in t.steps where s.kind == "ask" && s.id.hasPrefix("bar") {
                XCTAssertTrue(answers(s)?.first?.hasPrefix("Nothing changed") == true, "\(id) \(s.id)")
            }
        }
        for s in try template("keys-mouse-reach").steps where s.id.hasPrefix("reach-") || s.id.hasPrefix("size-") {
            let first = answers(s)?.first
            XCTAssertTrue(first == "Nothing happened" || first == "Nothing" || first == "It did not move", "\(s.id): \(first ?? "-")")
        }
    }

    /// Nothing is named by an internal id in what the owner reads: no step id, control id, op name or file name in a title, detail or answer.
    func testNothingIsNamedByAnInternalId() throws {
        let idWords = ["gdhub-test", "profiles-switch", "profiles-front-app", "keys-mouse-reach", "testSet", "postTestInput", "postTestKeys", "postTestWheel",
                        "hold-check", "g2_", "paddle_", "dpad_", "underHold", "requires", "keysAllowed", "bundleID", "com.apple.finder"]
        for id in rows {
            let t = try template(id)
            for s in t.steps {
                let texts = [s.title, s.detail] + (answers(s) ?? [])
                for text in texts {
                    for word in idWords { XCTAssertFalse(text.contains(word), "\(id) \(s.id): \"\(text)\" names \(word)") }
                }
                // A control is called by its label (G2, Profile, B), as the picture does.
                for control in s.controls { XCTAssertNotNil(layout.control(id: control), "\(id) \(s.id): \(control)") }
            }
            for word in ["gdhub-test", "testSet", "postTestInput", "requires", "keysAllowed", "underHold"] {
                XCTAssertFalse(t.title.contains(word), id)
            }
        }
    }

    func testTheStepsOfRows22And23TakeNoTimeLimitOfTheirOwnBeyondTheJudgedWindows() throws {
        for id in ["profiles-switch", "profiles-front-app"] {
            for s in try template(id).steps where s.kind == "ask" { XCTAssertNil(s.seconds, "\(id) \(s.id): the owner takes as long as the question takes") }
        }
    }

    func testTheBundledFilesAreTheGeneratorsOutput() throws {
        let entries = DevTemplates.load(folder: FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString)"), layout: layout)
        for id in rows {
            let entry = try XCTUnwrap(entries.first { $0.id == id }, "\(id) is bundled")
            XCTAssertEqual(entry.source, .builtIn)
            XCTAssertEqual(entry.template, try template(id), id)
            XCTAssertEqual(entry.problems, [], id)
            XCTAssertTrue(entry.isRunnable, id)
        }
    }

    func testTheStepsResolveWithTheOwnersDefaultMappingAndSkipOnlyOnAnUnmetRequirement() throws {
        for id in rows {
            let t = try template(id)
            let resolved = DevResolvedStep.resolve(template: t, mapping: .default, layout: layout)
            XCTAssertEqual(resolved.count, t.steps.count, id)
            XCTAssertTrue(resolved.allSatisfy { $0.skipReason == nil }, "\(id): nothing is skipped on the default mapping")
        }
    }

    // MARK: The model

    func testTheNewOpsAreKnownEngineOpsAndAreNotControllerOps() {
        for op in ["testSet", "testSetEnd", "postTestInput"] {
            let spec = DevControllerOpSpec(op: op)
            XCTAssertTrue(spec.isEngineOp, op)
            XCTAssertFalse(spec.changesController, op)
            XCTAssertTrue(DevControllerOpSpec.knownOps.contains(op), op)
        }
        XCTAssertFalse(DevControllerOpSpec(op: "softwareMode").isEngineOp)
        XCTAssertTrue(DevControllerOpSpec(op: "testSet").mustBeAccepted, "a test set that did not begin makes the rest meaningless")
        XCTAssertTrue(DevControllerOpSpec(op: "testSetEnd").mustBeAccepted)
        XCTAssertFalse(DevControllerOpSpec(op: "postTestInput").mustBeAccepted, "a refusal of the keys test is an answer, not a failure")
        var step = DevStep(id: "x", kind: .ask, title: "x")
        step.controller = [DevControllerOpSpec(op: "testSet")]
        XCTAssertFalse(step.hasControllerOps)
        XCTAssertTrue(step.hasEngineOps)
        step.controller = [DevControllerOpSpec(op: "testSet"), DevControllerOpSpec(op: "readMode")]
        XCTAssertTrue(step.hasControllerOps, "one real controller op among them")
    }

    func testTheAppFieldRoundTripsAndIsLeftOutWhenAbsent() throws {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        let plain = String(decoding: try e.encode(DevControllerOpSpec(op: "testSet")), as: UTF8.self)
        XCTAssertEqual(plain, #"{"op":"testSet"}"#)
        let bound = DevControllerOpSpec(op: "testSet", app: "com.apple.finder")
        let back = try JSONDecoder().decode(DevControllerOpSpec.self, from: try e.encode(bound))
        XCTAssertEqual(back, bound)
        XCTAssertEqual(back.app, "com.apple.finder")
    }

    func testValidationOfTheEngineOps() {
        func errors(_ spec: DevControllerOpSpec) -> [String] {
            var s = DevStep(id: "a", kind: .ask, title: "q")
            var e = DevExpect(); e.choices = .list(["Yes"]); s.expect = e
            s.controller = [spec]
            return DevTemplate(id: "t", title: "t", underHold: true, steps: [s]).validation(layout: layout).errors
        }
        XCTAssertEqual(errors(DevControllerOpSpec(op: "testSet")), [])
        XCTAssertEqual(errors(DevControllerOpSpec(op: "testSet", app: "com.apple.finder")), [])
        XCTAssertEqual(errors(DevControllerOpSpec(op: "testSetEnd")), [])
        XCTAssertEqual(errors(DevControllerOpSpec(op: "postTestInput")), [])
        XCTAssertTrue(errors(DevControllerOpSpec(op: "testSet", app: "")).contains { $0.contains("bundle id") })
        XCTAssertTrue(errors(DevControllerOpSpec(op: "testSet", app: "the Finder")).contains { $0.contains("bundle id") })
        XCTAssertTrue(errors(DevControllerOpSpec(op: "postTestInput", app: "com.apple.finder")).contains { $0.contains("app only applies to testSet") })
        // A real controller op under the hold is still refused; an ask of the engine is not.
        XCTAssertTrue(errors(DevControllerOpSpec(op: "readMode")).contains { $0.contains("underHold") })
    }

    func testTheRequirementKeysIsLeftOutOfTheFileWhenAbsentAndReadBackWhenSet() throws {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        XCTAssertEqual(String(decoding: try e.encode(DevTemplateRequires(hold: true)), as: UTF8.self), #"{"hold":true}"#, "row 21 keeps its bytes")
        XCTAssertEqual(String(decoding: try e.encode(DevTemplateRequires(keys: true)), as: UTF8.self), #"{"keys":true}"#)
        let back = try JSONDecoder().decode(DevTemplateRequires.self, from: Data(#"{"hold":true,"keys":true,"somethingNew":1}"#.utf8))
        XCTAssertEqual(back, DevTemplateRequires(hold: true, keys: true))
    }

    // MARK: Start blocks

    func testTheKeysBlockSaysWhatToTurnOn() throws {
        let t = try template("keys-mouse-reach")
        XCTAssertNil(DevRequirementCheck.keysBlock(template: t, keysAllowed: true, mode: .engine))
        let denied = try XCTUnwrap(DevRequirementCheck.keysBlock(template: t, keysAllowed: false, mode: .engine))
        XCTAssertTrue(denied.contains(PostEventPermission.settingsPath), denied)
        XCTAssertTrue(denied.contains("GDHub"), denied)
        XCTAssertNotNil(DevRequirementCheck.keysBlock(template: t, keysAllowed: true, mode: .inApp), "only the installed app with its engine types and clicks")
        XCTAssertNotNil(DevRequirementCheck.keysBlock(template: t, keysAllowed: true, mode: .displayOnly))
        XCTAssertNil(DevRequirementCheck.keysBlock(template: try template("profiles-switch"), keysAllowed: false, mode: .engine), "the others do not ask")
    }

    func testTheEngineBlockNeedsTheInstalledAppWithItsLink() throws {
        let t = try template("profiles-switch")
        XCTAssertNil(DevRequirementCheck.engineBlock(template: t, mode: .engine, linked: true))
        XCTAssertNotNil(DevRequirementCheck.engineBlock(template: t, mode: .engine, linked: false))
        XCTAssertNotNil(DevRequirementCheck.engineBlock(template: t, mode: .inApp, linked: true))
        XCTAssertNil(DevRequirementCheck.engineBlock(template: try template("hold-check"), mode: .inApp, linked: false), "row 21 has no asks of the engine")
    }

    func testRows22And23AlsoNeedTheHold() throws {
        var hold = HoldReadout()
        hold.setting = false
        for id in ["profiles-switch", "profiles-front-app"] {
            let why = try XCTUnwrap(DevRequirementCheck.holdBlock(template: try template(id), hold: hold, mode: .engine), id)
            XCTAssertTrue(why.contains("Let GDHub run the controller"), why)
        }
        XCTAssertNil(DevRequirementCheck.holdBlock(template: try template("keys-mouse-reach"), hold: hold, mode: .engine))
    }

    // MARK: The status the app mirrors

    @MainActor
    func testTheModelFollowsTheEnginesKeysStatusThroughTheFeed() {
        let model = ControllerStatusModel(lights: .bundled, remote: nil)
        XCTAssertFalse(model.keysAllowed)
        let now = Locked(1000.0)
        let feed = EngineControllerFeed(model: model, now: { now.get() })
        var r = EngineControllerStatus()
        r.updatedAt = 999; r.instanceID = "a"; r.keysNeeded = true; r.keysAllowed = true
        feed.receive(r)
        XCTAssertTrue(model.keysNeeded)
        XCTAssertTrue(model.keysAllowed)
        r.updatedAt = 1000; r.keysAllowed = false
        feed.receive(r)
        XCTAssertTrue(model.keysNeeded)
        XCTAssertFalse(model.keysAllowed)
        r.updatedAt = 1001; r.keysAllowed = true
        feed.receive(r)
        XCTAssertTrue(model.keysAllowed)
        now.update { $0 = 1500 }                                    // the engine stopped writing
        feed.tick()
        XCTAssertFalse(model.keysAllowed, "unknown counts as not allowed")
        XCTAssertFalse(model.keysNeeded)
    }

    @MainActor
    func testTheDeviceKeepsTheMirrorForDeveloperMode() {
        let device = EnvisionProDevice(layout: layout, store: MappingStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("gdhub-keysmirror-\(UUID().uuidString).json")))
        XCTAssertFalse(device.keysAllowed)
        device.noteKeysAllowed(true)
        XCTAssertTrue(device.keysAllowed)
        device.noteKeysAllowed(false)
        XCTAssertFalse(device.keysAllowed)
    }
}
