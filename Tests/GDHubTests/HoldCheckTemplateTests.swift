import XCTest
@testable import GDHub

/// Row 21 `hold-check` of docs/plans/app-profiles-plan.md (P3): the template's shape, its flags and its answers, and what the model
/// does with the template-level `requires.hold`.
final class HoldCheckTemplateTests: XCTestCase {
    private let layout = ControlLayout.loadFromBundle()!

    private func row21() throws -> DevTemplate {
        try XCTUnwrap(DevBuiltins.generate(layout: layout).first { $0.id == "hold-check" })
    }

    private func answers(_ s: DevStep) -> [String]? { s.expect?.choices?.answers(lights: .bundled) }

    func testRow21IsLastInThePickerAndValidates() throws {
        let t = try row21()
        XCTAssertEqual(DevTemplates.builtInOrder.firstIndex(of: "hold-check"), 20, "row 21")
        XCTAssertEqual(DevTemplates.builtInOrder.last, "hold-check")
        XCTAssertEqual(t.title, "GDHub holds the controller (P3)")
        XCTAssertEqual(t.version, 2)
        XCTAssertEqual(t.underHold, true)
        XCTAssertEqual(t.requires?.hold, true)
        XCTAssertNil(t.paths)
        XCTAssertFalse(t.hasControllerOps, "no lease, no controller ops: P2's validation would refuse them under the hold")
        XCTAssertEqual(t.validation(layout: layout).errors, [])
        XCTAssertEqual(t.validation(layout: layout).warnings, [])
        XCTAssertTrue(t.notes.hasSuffix("Plan: docs/plans/app-profiles-plan.md (P3, row 21)."), t.notes)
        XCTAssertFalse(t.steps.contains { $0.consent == true }, "it asks the controller for nothing, so there is no consent question")
        XCTAssertTrue(t.steps.allSatisfy { $0.controller == nil })
    }

    func testTheStepsInTheOrderOfTheCheck() throws {
        let t = try row21()
        XCTAssertEqual(t.steps.map(\.id), [
            "bar-lit",
            "echo-paddle_outer_left", "echo-paddle_inner_left", "echo-paddle_inner_right", "echo-paddle_outer_right", "echo-sax_left", "echo-sax_right",
            "volume-g2", "volume-g3", "volume-g4",
            "power", "power-green",
            "sleep", "sleep-green",
            "fullscreen", "fullscreen-green",
            "setting-off", "setting-off-bar", "own-colour-back",
        ])
        XCTAssertEqual(t.steps.map(\.kind), ["ask"] + Array(repeating: "digital", count: 9) + ["power", "ask", "ask", "ask", "ask", "ask", "ask", "ask", "ask"])
    }

    func testTheTimedQuestionsAndTheirAnswers() throws {
        let t = try row21()
        func step(_ id: String) throws -> DevStep { try XCTUnwrap(t.steps.first { $0.id == id }, id) }
        let bar = try step("bar-lit")
        XCTAssertEqual(bar.title, "Press Now if the bar stops being Green in the next 2 minutes")
        XCTAssertEqual(bar.seconds, 120)
        XCTAssertEqual(answers(bar), ["Now", "It is not Green now"])
        let full = try step("fullscreen")
        XCTAssertEqual(full.seconds, 600)
        XCTAssertEqual(full.title, "Open a game or any app in full screen for 10 minutes")
        XCTAssertTrue(full.detail.contains("press Now if the bar went off or changed while you were away, or wait"), full.detail)
        XCTAssertEqual(answers(full), ["Now", "It went off", "It changed colour"])
        XCTAssertLessThanOrEqual(try XCTUnwrap(full.seconds), DevTemplate.askMaxSeconds)
        let still = try step("fullscreen-green")
        XCTAssertEqual(still.title, "Is the bar still Green?")
        XCTAssertEqual(answers(still), ["Yes", "No, it is off", "No, a moving rainbow", "No, another colour", "Not sure"])
    }

    func testThePowerCycleAndTheSleepSteps() throws {
        let t = try row21()
        func step(_ id: String) throws -> DevStep { try XCTUnwrap(t.steps.first { $0.id == id }, id) }
        let power = try step("power")
        XCTAssertEqual(power.kind, "power")
        XCTAssertEqual(power.title, "Switch the controller off, then on")
        XCTAssertNil(power.controller, "the run's own power step: nothing for a lease to suspend or restore")
        for id in ["power-green", "sleep-green"] {
            let q = try step(id)
            XCTAssertEqual(q.title, "Is the bar Green again?", id)
            XCTAssertEqual(answers(q), ["Yes", "No, it is off", "No, a moving rainbow", "No, another colour", "Not sure"], id)
        }
        let sleep = try step("sleep")
        XCTAssertEqual(sleep.title, "Put the Mac to sleep (Apple menu → Sleep), wake it, then press Done")
        XCTAssertEqual(answers(sleep), ["Done", "I could not"])
        XCTAssertNil(sleep.seconds, "no timer: the owner takes as long as the sleep takes")
    }

    func testTheSettingOffSteps() throws {
        let t = try row21()
        func step(_ id: String) throws -> DevStep { try XCTUnwrap(t.steps.first { $0.id == id }, id) }
        let off = try step("setting-off")
        XCTAssertEqual(off.title, "Turn off Controller → Let GDHub run the controller, then press Done")
        XCTAssertEqual(answers(off), ["Done", "I could not find it"])
        XCTAssertEqual(answers(try step("setting-off-bar")), ["Nothing, it is off", "A moving rainbow", "Green, my colour", "Something else", "Not sure"])
        let back = try XCTUnwrap(t.steps.last)
        XCTAssertEqual(back.id, "own-colour-back")
        XCTAssertEqual(back.kind, "ask")
        XCTAssertEqual(back.title, "Press Profile until the light shows your own colour, then press Done")
        XCTAssertEqual(back.detail, "GDHub gave the controller back its own settings; it may show a moving rainbow until Profile is pressed. If it already shows your colour, press nothing.")
        XCTAssertEqual(answers(back), ["Done", "It did not come back", "Not sure"])
        XCTAssertNil(back.controller)
        XCTAssertNil(back.expect?.profileBack)
        XCTAssertFalse(t.steps.contains { $0.id == "profile-back" })
    }

    func testEveryQuestionHasANothingHappenedAnswerNearTheTop() throws {
        let t = try row21()
        for s in t.steps where s.kind == "ask" {
            let a = try XCTUnwrap(answers(s), s.id)
            XCTAssertGreaterThanOrEqual(a.count, 2, s.id)
        }
        // The timed ones simply end by themselves; the ones about the bar end with "Not sure".
        XCTAssertEqual(answers(try XCTUnwrap(t.steps.first { $0.id == "power-green" }))?.last, "Not sure")
    }

    func testThePaddleAndSAXStepsAreJudgedOnThePadWithTheEchoRule() throws {
        let t = try row21()
        let keys = ["paddle_outer_left", "paddle_inner_left", "paddle_inner_right", "paddle_outer_right", "sax_left", "sax_right"]
        for id in keys {
            let s = try XCTUnwrap(t.steps.first { $0.id == "echo-\(id)" }, id)
            XCTAssertEqual(s.kind, "digital")
            XCTAssertEqual(s.controls, [id])
            XCTAssertEqual(s.expect?.builtInEcho, true, "one pad item per press, whichever the owner's profile gives the key")
            XCTAssertEqual(s.expect?.times, 1, "each key once")
            XCTAssertNil(s.expect?.noPressSeconds, "these presses must reach the pad")
            XCTAssertNil(s.expect?.items)
            XCTAssertEqual(s.title, "Press \(layout.control(id: id)?.label ?? id) once")
        }
        // The same rule the Paddles and SAX check takes without saying so: an untouched key resolves to the echo rule.
        let resolved = DevResolvedStep.resolve(template: t, mapping: .default, layout: layout)
        for id in keys {
            let r = try XCTUnwrap(resolved.first { $0.step.id == "echo-\(id)" }, id)
            XCTAssertTrue(r.builtInEcho, id)
            XCTAssertNil(r.skipReason, id)
        }
    }

    func testTheVolumeStepsAreJudgedLikeRow17sWorksAgain() throws {
        let t = try row21()
        let works = try XCTUnwrap(DevBuiltins.hwGKeysToApp().steps.first { $0.id == "works-again" })
        for (id, control, times) in [("volume-g2", "g2", 1), ("volume-g3", "g3", 1), ("volume-g4", "g4", 2)] {
            let s = try XCTUnwrap(t.steps.first { $0.id == id }, id)
            XCTAssertEqual(s.kind, "digital")
            XCTAssertEqual(s.controls, [control])
            XCTAssertEqual(s.expect?.volume, "changes", id)
            XCTAssertEqual(s.expect?.items, works.expect?.items, "the pad stays quiet: \(id)")
            XCTAssertEqual(s.expect?.times, times, id)
            XCTAssertEqual(s.seconds, works.seconds, id)
            XCTAssertEqual(s.releaseSeconds, works.releaseSeconds, id)
            XCTAssertEqual(s.requires?.mapping, ["g2": "built_in", "g3": "built_in", "g4": "built_in"], "a remapped G key skips with its reason: \(id)")
        }
        XCTAssertEqual(try XCTUnwrap(t.steps.first { $0.id == "volume-g4" }).title, "Press G4 twice")
        XCTAssertEqual(try XCTUnwrap(t.steps.first { $0.id == "volume-g2" }).title, "Press G2 once")
    }

    func testTheBundledFileIsTheGeneratorsOutput() throws {
        let entries = DevTemplates.load(folder: FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString)"), layout: layout)
        let entry = try XCTUnwrap(entries.first { $0.id == "hold-check" })
        XCTAssertEqual(entry.template, try row21())
        XCTAssertEqual(entry.problems, [])
    }

    // MARK: The model

    func testTheRequirementIsLeftOutOfTheFileWhenAbsentAndReadBackWhenSet() throws {
        var t = try XCTUnwrap(DevBuiltins.generate(layout: layout).first { $0.id == "full" })
        XCTAssertNil(t.requires)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(t), as: UTF8.self).contains("requires\":{\"hold"), "existing templates keep their bytes")
        t.requires = DevTemplateRequires(hold: true)
        let data = try JSONEncoder().encode(t)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"requires\":{\"hold\":true}"))
        XCTAssertEqual(try JSONDecoder().decode(DevTemplate.self, from: data).requires?.hold, true)
        // A template from a newer build with another key in `requires`, or a wrong one, still loads.
        let json = #"{"schema":1,"id":"x","steps":[],"requires":{"hold":true,"somethingNew":3}}"#
        XCTAssertEqual(try JSONDecoder().decode(DevTemplate.self, from: Data(json.utf8)).requires?.hold, true)
        let bad = #"{"schema":1,"id":"x","steps":[],"requires":"hold"}"#
        XCTAssertNil(try JSONDecoder().decode(DevTemplate.self, from: Data(bad.utf8)).requires)
    }

    func testATemplateThatNeedsTheHoldAsksTheControllerForNothing() throws {
        var ops = try XCTUnwrap(DevBuiltins.generate(layout: layout).first { $0.id == "hw-read" })
        ops.requires = DevTemplateRequires(hold: true)
        XCTAssertTrue(ops.validation(layout: layout).errors.contains { $0.contains("requires.hold") })
    }

    func testTheAttemptsHoldRecordIsLeftOutWhenAbsentAndReadBackWhenSet() throws {
        var a = DevAttempt()
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(a), as: UTF8.self).contains("\"hold\""))
        var r = HoldReadout(); r.state = .held; r.lapses = 1; r.lapsesTotal = 4; r.setUpsTotal = 7
        a.hold = DevAttemptHold(atStart: DevHoldStatus(r), atEnd: nil)
        let back = try JSONDecoder().decode(DevAttempt.self, from: try JSONEncoder().encode(a))
        XCTAssertEqual(back.hold?.atStart, DevHoldStatus(r))
        XCTAssertEqual(back.hold?.atStart?.state, "held")
        XCTAssertEqual(back.hold?.atStart?.lapses, 1)
        XCTAssertEqual(back.hold?.atStart?.lapsesTotal, 4)
        XCTAssertEqual(back.hold?.atStart?.setUps, 7)
        XCTAssertNil(back.hold?.atEnd)
    }
}
