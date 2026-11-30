import XCTest
@testable import GDHub

/// The Start block for a template whose steps would all be skipped for the mapping (remap R4): the words come from the
/// same comparison the runner skips steps with.
final class DevRequirementCheckTests: XCTestCase {
    private let layout = ControlLayout.loadFromBundle()!

    private func builtIn(_ id: String) throws -> DevTemplate {
        try XCTUnwrap(DevBuiltins.generate(layout: layout).first { $0.id == id }, id)
    }

    private func mapping(_ picks: [(String, PadOutput)]) -> ControlMapping {
        var m = ControlMapping.default
        for (cid, out) in picks { m.setOutput(.pad(out), for: cid) }
        return m
    }

    func testAllMetGivesNothingAndNoBlock() throws {
        let t = try builtIn("remap-g1-as-y")
        let m = mapping([("g1", .y)])
        XCTAssertEqual(DevRequirementCheck.unmet(template: t, mapping: m, layout: layout), [])
        XCTAssertNil(DevRequirementCheck.startBlock(template: t, mapping: m, layout: layout))
        let swap = try builtIn("remap-swap-a-b")
        let both = mapping([("a", .b), ("b", .a)])
        XCTAssertEqual(DevRequirementCheck.unmet(template: swap, mapping: both, layout: layout), [])
        XCTAssertNil(DevRequirementCheck.startBlock(template: swap, mapping: both, layout: layout))
    }

    func testG1AtItsDefaultIsOneOwnerReadableItemAndBlocksStart() throws {
        let t = try builtIn("remap-g1-as-y")
        XCTAssertEqual(DevRequirementCheck.unmet(template: t, mapping: .default, layout: layout), ["G1 → Y"], "listed once, not once per step")
        XCTAssertTrue(DevRequirementCheck.everyStepUnmet(template: t, mapping: .default))
        XCTAssertEqual(DevRequirementCheck.startBlock(template: t, mapping: .default, layout: layout),
                       "Needs G1 → Y: set it in Mapping first (leave Developer mode, press Mapping, pick, Done)")
        // G1 sent somewhere else is just as unmet
        XCTAssertEqual(DevRequirementCheck.unmet(template: t, mapping: mapping([("g1", .x)]), layout: layout), ["G1 → Y"])
    }

    func testASwapHalfSetNamesTheMissingHalf() throws {
        let t = try builtIn("remap-swap-a-b")
        XCTAssertEqual(DevRequirementCheck.unmet(template: t, mapping: mapping([("a", .b)]), layout: layout), ["B → A"])
        XCTAssertEqual(DevRequirementCheck.unmet(template: t, mapping: mapping([("b", .a)]), layout: layout), ["A → B"])
        XCTAssertEqual(DevRequirementCheck.unmet(template: t, mapping: .default, layout: layout), ["A → B", "B → A"])
        XCTAssertEqual(DevRequirementCheck.startBlock(template: t, mapping: mapping([("a", .b)]), layout: layout),
                       "Needs B → A: set it in Mapping first (leave Developer mode, press Mapping, pick, Done)")
        XCTAssertEqual(DevRequirementCheck.startBlock(template: t, mapping: .default, layout: layout),
                       "Needs A → B; B → A: set it in Mapping first (leave Developer mode, press Mapping, pick, Done)")
    }

    func testOnlySomeStepsUnmetDoesNotBlock() {
        var needs = DevStep(id: "needs", kind: .digital, controls: ["g1"], title: "t")
        var r = DevRequires(); r.mapping = ["g1": "y"]
        needs.requires = r
        let free = DevStep(id: "free", kind: .digital, controls: ["a"], title: "t")
        let t = DevTemplate(id: "mixed", title: "t", steps: [needs, free])
        XCTAssertEqual(DevRequirementCheck.unmet(template: t, mapping: .default, layout: layout), ["G1 → Y"], "the item is still listed")
        XCTAssertFalse(DevRequirementCheck.everyStepUnmet(template: t, mapping: .default))
        XCTAssertNil(DevRequirementCheck.startBlock(template: t, mapping: .default, layout: layout), "the other step still runs")
    }

    func testTemplatesWithoutRequirementsAreNeverBlocked() {
        for t in DevBuiltins.generate(layout: layout) where !t.id.hasPrefix("remap-") && t.id != "gkeys-volume" {
            XCTAssertEqual(DevRequirementCheck.unmet(template: t, mapping: .default, layout: layout), [], t.id)
            XCTAssertNil(DevRequirementCheck.startBlock(template: t, mapping: .default, layout: layout), t.id)
        }
        XCTAssertFalse(DevRequirementCheck.everyStepUnmet(template: DevTemplate(id: "empty", title: "t", steps: []), mapping: .default))
    }

    func testNothingAndBuiltInRequirementsReadInPlainWords() {
        var g2 = DevStep(id: "g2", kind: .digital, controls: ["g2"], title: "t")
        var g4 = DevStep(id: "g4", kind: .digital, controls: ["g4"], title: "t")
        var r2 = DevRequires(); r2.mapping = ["g2": "nothing"]
        var r4 = DevRequires(); r4.mapping = ["g4": "built_in"]
        g2.requires = r2; g4.requires = r4
        let t = DevTemplate(id: "volume", title: "t", steps: [g2, g4])
        var m = ControlMapping.default
        m.setOutput(.nothing, for: "g4")
        XCTAssertEqual(DevRequirementCheck.unmet(template: t, mapping: m, layout: layout), ["G2 → Nothing", "G4 at its built-in function"])
        XCTAssertEqual(DevRequirementCheck.startBlock(template: t, mapping: m, layout: layout),
                       "Needs G2 → Nothing; G4 at its built-in function: set it in Mapping first (leave Developer mode, press Mapping, pick, Done)")
    }

    func testPaddleAndSAXKeysReadOnControllersProfileAndG2ToG4KeepTheirBuiltInWording() {
        var inner = DevStep(id: "p", kind: .digital, controls: ["paddle_inner_right"], title: "t")
        var r = DevRequires(); r.mapping = ["paddle_inner_right": "built_in", "g4": "built_in"]
        inner.requires = r
        let t = DevTemplate(id: "paddles", title: "t", steps: [inner])
        var m = ControlMapping.default
        m.setOutput(.pad(.y), for: "paddle_inner_right")
        m.setOutput(.nothing, for: "g4")
        XCTAssertEqual(DevRequirementCheck.unmet(template: t, mapping: m, layout: layout),
                       ["G4 at its built-in function", "Paddle inner right on Controller's profile"])
        XCTAssertEqual(DevRequirementCheck.startBlock(template: t, mapping: m, layout: layout),
                       "Needs G4 at its built-in function; Paddle inner right on Controller's profile: set it in Mapping first (leave Developer mode, press Mapping, pick, Done)")
        XCTAssertEqual(RemapMenuModel.builtInRequirement(for: "sax_left"), "on Controller's profile")
        XCTAssertEqual(RemapMenuModel.builtInRequirement(for: "g2"), "at its built-in function")
        // the skip text of the runner
        let skip = DevResolvedStep.resolve(template: t, mapping: m, layout: layout)[0].skipReason
        XCTAssertEqual(skip, "needs G4 left at its built-in function: Reset it in Mapping")
        var onlyPaddle = ControlMapping.default
        onlyPaddle.setOutput(.pad(.y), for: "paddle_inner_right")
        var p2 = inner; var r2 = DevRequires(); r2.mapping = ["paddle_inner_right": "built_in"]; p2.requires = r2
        XCTAssertEqual(DevResolvedStep.resolve(template: DevTemplate(id: "x", title: "t", steps: [p2]), mapping: onlyPaddle, layout: layout)[0].skipReason,
                       "needs Paddle inner right on Controller's profile: Reset it in Mapping")
    }

    func testRowElevenAndRowTwelveBlockStartUntilTheOwnersPicksAreInForce() throws {
        let paddles = try builtIn("remap-paddles")
        let block = try XCTUnwrap(DevRequirementCheck.startBlock(template: paddles, mapping: .default, layout: layout))
        XCTAssertTrue(block.hasPrefix("Needs Paddle inner left → Nothing; Paddle outer left → L3; Paddle outer right → R3;"), block)
        XCTAssertTrue(block.contains("Paddle inner right on Controller's profile") == false, "Paddle inner right is already on Controller's profile")
        XCTAssertNotNil(DevRequirementCheck.startBlock(template: try builtIn("remap-triggers"), mapping: .default, layout: layout))
    }

    // MARK: The hold requirement (row 21)

    private func held(_ state: HoldReadout.State, setting: Bool = true) -> HoldReadout {
        var r = HoldReadout()
        r.setting = setting
        r.state = state
        if state.isOnState { r.colour = "#39C16C"; r.colourName = "Green" }
        return r
    }

    func testATemplateWithoutTheRequirementIsNeverBlockedByTheHold() throws {
        let t = try builtIn("full")
        XCTAssertNil(t.requires)
        for state in [HoldReadout.State.off, .settingUp, .held, .paused, .stopped] {
            XCTAssertNil(DevRequirementCheck.holdBlock(template: t, hold: held(state), mode: .engine))
            XCTAssertNil(DevRequirementCheck.holdBlock(template: t, hold: held(state), mode: .inApp))
        }
    }

    func testRow21IsRefusedWithAPlainReasonUnlessTheHoldIsOnAndHeld() throws {
        let t = try builtIn("hold-check")
        XCTAssertEqual(t.requires?.hold, true)
        XCTAssertNil(DevRequirementCheck.holdBlock(template: t, hold: held(.held), mode: .engine))
        XCTAssertEqual(DevRequirementCheck.holdBlock(template: t, hold: held(.off, setting: false), mode: .engine),
                       "Turn on Controller → Let GDHub run the controller first: this test checks that GDHub holds the controller.")
        XCTAssertEqual(DevRequirementCheck.holdBlock(template: t, hold: held(.settingUp), mode: .engine),
                       "GDHub is still setting up its hold on the controller: wait a few seconds, then press Start again.")
        XCTAssertEqual(DevRequirementCheck.holdBlock(template: t, hold: held(.off), mode: .engine),
                       "GDHub is not holding the controller yet (it waits for the controller to be on and awake): wait until the bar is Green, then press Start.")
        var paused = held(.paused)
        paused.note = "it set up more than 5 times in 2 minutes"
        XCTAssertEqual(DevRequirementCheck.holdBlock(template: t, hold: paused, mode: .engine),
                       "GDHub paused holding the controller: it set up more than 5 times in 2 minutes. Turn Let GDHub run the controller off and on again, then press Start.")
        XCTAssertTrue(DevRequirementCheck.holdBlock(template: t, hold: held(.stopped), mode: .engine)?.hasPrefix("GDHub stopped holding the controller") == true)
    }

    func testWithoutTheEngineTheReasonSaysOnlyTheInstalledAppCanHoldTheController() throws {
        let t = try builtIn("hold-check")
        for mode in [GUIMode.inApp, .displayOnly] {
            XCTAssertEqual(DevRequirementCheck.holdBlock(template: t, hold: held(.held), mode: mode),
                           "This test needs GDHub to hold the controller, which only the installed app with its background engine does.")
        }
    }
}

private extension HoldReadout.State {
    var isOnState: Bool { self == .settingUp || self == .held }
}
