import XCTest
@testable import GDHub

final class DevControllerTemplateTests: XCTestCase {
    private let layout = ControlLayout.loadFromBundle()!
    private let ids = ["hw-read", "hw-lights", "hw-software-mode", "hw-profile-to-app", "hw-gkeys-to-app", "hw-after-power-off"]

    func testPickerRowsAre13To18AndEarlierRowsKeepTheirPlaces() {
        XCTAssertEqual(Array(DevTemplates.builtInOrder.prefix(12)),
                       ["full", "sticks", "gkeys", "paddles-sax-echo", "remap-g1-as-y", "remap-swap-a-b", "gkeys-volume",
                        "t7-rt-hold-toggle", "t8-latency", "echo-survey", "remap-paddles", "remap-triggers"])
        XCTAssertEqual(Array(DevTemplates.builtInOrder.dropFirst(12)), ids)
        XCTAssertEqual(DevBuiltins.generate(layout: layout).map(\.id), DevTemplates.builtInOrder)
    }

    func testEveryTemplateValidatesWithoutErrorsOrWarnings() throws {
        for id in ids {
            let t = try XCTUnwrap(DevBuiltins.generate(layout: layout).first { $0.id == id }, id)
            let v = t.validation(layout: layout)
            XCTAssertEqual(v.errors, [], id)
            XCTAssertEqual(v.warnings, [], id)
            XCTAssertEqual(t.version, ["hw-lights", "hw-software-mode"].contains(id) ? 3 : (id == "hw-gkeys-to-app" ? 2 : 1), id)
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
                       ["consent", "own-mode-press", "software-press", "handed-press", "colour", "profile"])
        XCTAssertEqual(try t("hw-profile-to-app").steps.last?.expect?.profileBack, true)
        XCTAssertEqual(try t("hw-profile-to-app").steps.last?.controller?.map(\.op), ["restore"])
        let g = try t("hw-gkeys-to-app")
        XCTAssertEqual(g.steps.map(\.id), ["consent", "own-mode-g4", "software-g4", "changed-g2", "changed-g3", "changed-g4", "sound", "works-again"])
        XCTAssertTrue(g.steps.allSatisfy { $0.requires?.mapping == ["g2": "built_in", "g3": "built_in", "g4": "built_in"] })
        XCTAssertEqual(g.steps.last?.expect?.volume, "changes")
        XCTAssertEqual(try t("hw-after-power-off").steps.map(\.id), ["consent", "power", "after-press", "colour", "profile-back"])
        XCTAssertTrue(try t("hw-lights").steps.filter { $0.id.hasPrefix("led-") }.allSatisfy { $0.expect?.choices?.answers(lights: .bundled)?.count == 9 })
    }

    func testRowsAfterTheOwnersFirstRuns() throws {
        func t(_ id: String) throws -> DevTemplate { try XCTUnwrap(DevBuiltins.generate(layout: layout).first { $0.id == id }) }
        func choices(_ t: DevTemplate, _ step: String) throws -> [String]? {
            try XCTUnwrap(t.steps.first { $0.id == step }, step).expect?.choices?.answers(lights: .bundled)
        }
        // H2: an answer for "nothing happened", worded as the owner sees it; the bar is one light.
        let lights = try t("hw-lights")
        XCTAssertEqual(try choices(lights, "own-mode-led"), ["A light changed", "Nothing changed"])
        for i in 0..<9 {
            XCTAssertEqual(try choices(lights, "led-\(i)"), ["All lights off", "Light bar", "G2 label", "G3 label", "G4 label", "Battery bolt",
                                                            "Profile button", "More than one", "Somewhere else"])
        }
        XCTAssertEqual(try choices(lights, "all-magenta"), ["Yes, all of them", "Some of them", "No, the lights are off", "No, another colour"])
        XCTAssertEqual(try choices(lights, "given-back"), ["Yes", "No, a moving rainbow", "No, still magenta", "No, another colour", "It is dark"])
        XCTAssertEqual(lights.steps.last?.id, "profile-back")
        XCTAssertNil(lights.steps.last?.controller)
        // H3.
        let software = try t("hw-software-mode")
        XCTAssertEqual(try choices(software, "after-alone"), ["Yes, magenta", "No, back to its own colour", "No, the lights are off"])
        XCTAssertEqual(try choices(software, "given-back"), ["Yes", "No, a moving rainbow", "No, still magenta", "No, the lights are off", "No, another colour"])
        // H5: the other way round, on the keys that are already 0 here.
        let g = try t("hw-gkeys-to-app")
        XCTAssertEqual(g.title, "Controller keys: G2, G3, G4 set the other way (H5)")
        XCTAssertEqual(g.version, 2)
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
}
