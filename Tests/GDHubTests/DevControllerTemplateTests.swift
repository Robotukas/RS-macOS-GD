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
            XCTAssertEqual(t.version, 1)
            XCTAssertEqual(t.recordReceiver, true)
            XCTAssertNil(t.paths)
            XCTAssertFalse(t.notes.isEmpty)
        }
    }

    func testShapes() throws {
        func t(_ id: String) throws -> DevTemplate { try XCTUnwrap(DevBuiltins.generate(layout: layout).first { $0.id == id }) }
        XCTAssertEqual(try t("hw-read").steps.map(\.id), ["read"])
        XCTAssertEqual(try t("hw-lights").steps.map(\.id),
                       ["consent", "own-mode-led", "software-mode"] + (0..<9).map { "led-\($0)" } + ["all-magenta", "given-back"])
        XCTAssertEqual(try t("hw-software-mode").steps.map(\.id),
                       ["consent", "before-a", "before-paddle", "alone", "after-alone", "with-keepalive", "during-a", "during-paddle", "given-back"])
        XCTAssertEqual(try t("hw-software-mode").steps[3].seconds, 600)
        XCTAssertEqual(try t("hw-profile-to-app").steps.map(\.id),
                       ["consent", "own-mode-press", "software-press", "handed-press", "colour", "profile"])
        XCTAssertEqual(try t("hw-profile-to-app").steps.last?.expect?.profileBack, true)
        XCTAssertEqual(try t("hw-profile-to-app").steps.last?.controller?.map(\.op), ["restore"])
        let g = try t("hw-gkeys-to-app")
        XCTAssertEqual(g.steps.map(\.id), ["consent", "own-mode-g4", "software-g4", "handed-g2", "handed-g3", "handed-g4", "sound", "works-again"])
        XCTAssertTrue(g.steps.allSatisfy { $0.requires?.mapping == ["g2": "built_in", "g3": "built_in", "g4": "built_in"] })
        XCTAssertEqual(g.steps.last?.expect?.volume, "changes")
        XCTAssertEqual(try t("hw-after-power-off").steps.map(\.id), ["consent", "power", "after-press", "colour", "profile-back"])
        XCTAssertTrue(try t("hw-lights").steps.filter { $0.id.hasPrefix("led-") }.allSatisfy { $0.expect?.choices?.answers(lights: .bundled)?.count == 12 })
    }
}
