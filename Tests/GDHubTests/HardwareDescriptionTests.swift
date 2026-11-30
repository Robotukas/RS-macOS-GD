import XCTest
@testable import GDHub

/// Phase K1 of docs/plans/controller-tests-plan.md: the bundled hardware description, its checks, and the lights that are on
/// the device. Pure data, no controller.
final class HardwareDescriptionTests: XCTestCase {
    private func decode(_ json: String) -> HardwareDescription { HardwareDescription.decode(Data(json.utf8)) }

    func testBundledDescriptionHasTheNumbersOfThePlan() throws {
        let d = HardwareDescription.bundled
        XCTAssertTrue(d.problems.isEmpty, "\(d.problems)")
        XCTAssertEqual(d.targets, .init(controller: 9, receiver: 8))
        XCTAssertEqual(d.mode, .init(property: 3, hardware: 1, software: 2))
        XCTAssertEqual(d.heartbeat, .init(command: 18, targets: [8, 9], intervalSeconds: 10))
        XCTAssertEqual(d.lighting, .init(resource: 1, handle: 0, leds: 9, format: "planarRGB", minValue: 1))
        let kt = try XCTUnwrap(d.keyTable)
        XCTAssertEqual([kt.resource, kt.handle, kt.keep, kt.toApp], [2, 1, 1, 0])
        XCTAssertEqual(kt.length, 32)
        XCTAssertEqual(kt.keys["profile"], 31)
        XCTAssertEqual(kt.keys["g1"], 26)
        XCTAssertEqual(kt.keys["g4"], 29)
        XCTAssertEqual(kt.keys["dpad_up"], 1)
        // Row 20 (2026-11-30) named nine more from their software-event bits.
        XCTAssertEqual(kt.keys["view"], 16)
        XCTAssertEqual(kt.keys["menu"], 17)
        XCTAssertEqual(kt.keys["paddle_outer_right"], 18)
        XCTAssertEqual(kt.keys["paddle_outer_left"], 21)
        XCTAssertEqual(kt.keys["sax_right"], 23)
        XCTAssertEqual(kt.keys["start"], 24)
        XCTAssertEqual(kt.keys.count, 29)
        XCTAssertEqual(Set(kt.keys.values).count, 29, "one byte per key")
    }

    func testEveryKeyIsAControlOfTheLayout() throws {
        let layout = try XCTUnwrap(ControlLayout.loadFromBundle())
        for id in try XCTUnwrap(HardwareDescription.bundled.keyTable).keys.keys {
            XCTAssertNotNil(layout.control(id: id), "key \(id) is not a control of the layout")
        }
    }

    func testKeyBytesAreUniqueAndInsideTheTable() throws {
        let kt = try XCTUnwrap(HardwareDescription.bundled.keyTable)
        XCTAssertEqual(Set(kt.keys.values).count, kt.keys.count)
        XCTAssertTrue(kt.keys.values.allSatisfy { $0 >= 1 && $0 < kt.length })
    }

    // MARK: validation: a bad section is left out, the rest is kept

    func testTwoKeysOnOneByteLeaveTheKeyTableOut() {
        let d = decode("""
        { "targets": {"controller": 9, "receiver": 8},
          "keyTable": {"resource":2,"handle":1,"length":32,"keep":1,"toApp":0,"keys":{"a":5,"b":5}} }
        """)
        XCTAssertNil(d.keyTable)
        XCTAssertNotNil(d.targets, "the rest is kept")
        XCTAssertTrue(d.problems.contains { $0.contains("share byte 5") })
    }

    func testKeyByteOutsideTheTableLeavesTheKeyTableOut() {
        for byte in [32, 99, -1] {
            let d = decode("""
            { "keyTable": {"resource":2,"handle":1,"length":32,"keep":1,"toApp":0,"keys":{"a":\(byte)}} }
            """)
            XCTAssertNil(d.keyTable, "byte \(byte)")
        }
    }

    func testNoByteIsFixedAndByteZeroIsTheControllersOwn() throws {
        // A "fixed" entry of an older file is ignored: a table is only the copy that was read with the named keys changed.
        let d = decode("""
        { "keyTable": {"resource":2,"handle":1,"length":32,"keep":1,"toApp":0,"fixed":{"0":1},"keys":{"a":5}} }
        """)
        XCTAssertEqual(try XCTUnwrap(d.keyTable).keys, ["a": 5])
        XCTAssertTrue(d.problems.isEmpty)
        XCTAssertNotNil(decode("""
        { "keyTable": {"resource":2,"handle":1,"length":32,"keep":1,"toApp":0,"keys":{"a":0}} }
        """).keyTable, "byte 0 is an ordinary byte now")
    }

    func testTableLongerThanOneFrameIsRefused() {
        let d = decode("""
        { "keyTable": {"resource":2,"handle":1,"length":57,"keep":1,"toApp":0,"keys":{"a":5}} }
        """)
        XCTAssertNil(d.keyTable)
    }

    func testLedsMustBePositiveAndFitOneFrame() {
        for leds in [0, -3, 19] {
            let d = decode("""
            { "lighting": {"resource":1,"handle":0,"leds":\(leds),"format":"planarRGB","minValue":1} }
            """)
            XCTAssertNil(d.lighting, "leds \(leds)")
        }
        XCTAssertNotNil(decode("""
        { "lighting": {"resource":1,"handle":0,"leds":18,"format":"planarRGB","minValue":1} }
        """).lighting)
    }

    func testUnknownLightingFormatAndBadModeAreLeftOut() {
        let d = decode("""
        { "lighting": {"resource":1,"handle":0,"leds":9,"format":"interleaved","minValue":1},
          "mode": {"property":3,"hardware":1,"software":1},
          "heartbeat": {"command":18,"targets":[8,9],"intervalSeconds":0} }
        """)
        XCTAssertNil(d.lighting)
        XCTAssertNil(d.mode)
        XCTAssertNil(d.heartbeat)
        XCTAssertEqual(d.problems.count, 3)
    }

    func testNotAnObjectGivesAnEmptyDescription() {
        for text in ["[1, 2]", "nonsense", "{}"] {
            let d = decode(text)
            XCTAssertNil(d.targets); XCTAssertNil(d.mode); XCTAssertNil(d.heartbeat)
            XCTAssertNil(d.lighting); XCTAssertNil(d.keyTable)
        }
        XCTAssertNil(HardwareDescription.empty.keyTable)
    }

    // MARK: colours

    func testLEDColorFromHex() {
        XCTAssertEqual(LEDColor(hex: "#ff00ff"), LEDColor(r: 255, g: 0, b: 255))
        XCTAssertEqual(LEDColor(hex: "3d8bff"), LEDColor(r: 0x3d, g: 0x8b, b: 0xff))
        XCTAssertNil(LEDColor(hex: "#fff"))
        XCTAssertNil(LEDColor(hex: "#gg0000"))
    }

    // MARK: the lights that are on the device

    func testOnlyTheMuteLightIsNotOnTheDevice() {
        let d = LightsDescription.bundled
        XCTAssertEqual(d.light(id: "light.mute")?.onDevice, false)
        XCTAssertEqual(d.lights.filter(\.onDevice).count, d.lights.count - 1)
        XCTAssertFalse(d.onDeviceLights.contains { $0.id == "light.mute" })
        XCTAssertTrue(d.onDeviceLights.contains { $0.id == "light.bar" })
    }

    func testOnDeviceDefaultsToTrueAndIsRead() {
        let d = LightsDescription.decode(Data("""
        { "lights": [ { "id": "light.a", "view": "front" },
                      { "id": "light.b", "view": "front", "onDevice": false },
                      { "id": "light.c", "view": "front", "onDevice": "nonsense" } ] }
        """.utf8))
        XCTAssertEqual(d.lights.map(\.onDevice), [true, false, true])
    }
}
