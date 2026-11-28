import XCTest
@testable import GDHub

/// Lights, phase L3: what each light shows (the pure colour model), which lights a view draws, and the texts of the strip
/// item and the Controller menu. Nothing here draws or touches a data folder.
final class LightColorsTests: XCTestCase {
    private let d = LightsDescription.bundled

    private func paints(active: Bool = true, slot: Int? = 2, battery: Double? = 42, muted: Bool? = false,
                        description: LightsDescription? = nil) -> [String: LightPaint] {
        LightColors.paints(description: description ?? d, isActive: active, profileSlot: slot, batteryPercent: battery, outputMuted: muted)
    }

    private func rgb(_ hex: String) -> LightRGB { LightRGB.parse(hex)! }

    // MARK: The bundled description is what the tests below assume

    func testBundledDescriptionHasTheThreeSlotsFourLevelsAndSixLights() {
        XCTAssertEqual(d.profile?.slots.map(\.name), ["Blue", "Red", "Green"])
        XCTAssertEqual(d.batteryLevels.map(\.atLeast), [60, 25, 10, 0])
        XCTAssertEqual(d.lights.count, 6)
    }

    // MARK: Colours

    func testHexParsing() {
        XCTAssertEqual(LightRGB.parse("#ff0000"), LightRGB(r: 1, g: 0, b: 0))
        XCTAssertEqual(LightRGB.parse("00FF00"), LightRGB(r: 0, g: 1, b: 0))
        XCTAssertEqual(LightRGB.parse("  #0000ff \n"), LightRGB(r: 0, g: 0, b: 1))
        XCTAssertEqual(LightRGB.parse("#f00"), LightRGB(r: 1, g: 0, b: 0))
        XCTAssertEqual(LightRGB.parse("#ff000080"), LightRGB(r: 1, g: 0, b: 0), "the alpha is ignored")
        XCTAssertEqual(LightRGB.parse("#808080")!.r, 128.0 / 255, accuracy: 1e-9)
    }

    func testBadHexIsNil() {
        for bad in ["", "#", "red", "#12", "#12345", "#1234567", "#gg0000", "#ff 000", "##ff0000", "#ff00000", "ｆｆ0000"] {
            XCTAssertNil(LightRGB.parse(bad), bad)
        }
    }

    // MARK: Profile lights

    func testProfileLightsTakeTheSlotsColourAndName() {
        for (slot, name, hex) in [(0, "blue", "#3d8bff"), (1, "red", "#ff4f4f"), (2, "green", "#34c759")] {
            let p = paints(slot: slot)
            for id in ["light.profile", "light.bar", "light.g2", "light.g4"] {
                XCTAssertEqual(p[id], LightPaint(color: rgb(hex), state: name, blink: .none), "\(id) slot \(slot)")
            }
        }
    }

    func testNoSlotOrASlotOutsideTheDescriptionDrawsNoProfileLight() {
        for slot in [nil, -1, 3, 99] as [Int?] {
            let p = paints(slot: slot)
            for id in ["light.profile", "light.bar", "light.g2", "light.g4"] { XCTAssertNil(p[id], "slot \(String(describing: slot))") }
            XCTAssertNotNil(p["light.battery"], "the battery light does not depend on the slot")
        }
    }

    func testADescriptionWithoutAProfileDrawsNoProfileLight() {
        var none = d
        none.profile = nil
        XCTAssertNil(paints(description: none)["light.profile"])
    }

    // MARK: Battery light

    private func battery(_ percent: Double?) -> LightPaint? { paints(battery: percent)["light.battery"] }

    func testBatteryLevelsAtEveryBoundary() {
        let green = rgb("#34c759"), amber = rgb("#ffb020"), red = rgb("#ff4f4f")
        XCTAssertEqual(battery(100), LightPaint(color: green, state: "high", blink: .none))
        XCTAssertEqual(battery(60), LightPaint(color: green, state: "high", blink: .none))
        XCTAssertEqual(battery(59.9), LightPaint(color: amber, state: "medium", blink: .none))
        XCTAssertEqual(battery(25), LightPaint(color: amber, state: "medium", blink: .none))
        XCTAssertEqual(battery(24.9), LightPaint(color: red, state: "low", blink: .none))
        XCTAssertEqual(battery(10), LightPaint(color: red, state: "low", blink: .none))
        XCTAssertEqual(battery(9.9), LightPaint(color: red, state: "critical", blink: .fast))
        XCTAssertEqual(battery(0), LightPaint(color: red, state: "critical", blink: .fast))
        XCTAssertEqual(battery(42)?.state, "medium")
    }

    func testOnlyTheCriticalLevelBlinks() {
        for p in stride(from: 10.0, through: 100.0, by: 0.5) { XCTAssertEqual(battery(p)?.blink, LightBlink.none, "\(p)") }
        for p in stride(from: 0.0, to: 10.0, by: 0.5) { XCTAssertEqual(battery(p)?.blink, .fast, "\(p)") }
    }

    func testNoBatteryReadingOrNonsenseGivesNoBatteryLight() {
        XCTAssertNil(battery(nil))
        XCTAssertNil(battery(-1), "below every level")
        XCTAssertNil(battery(.nan))
    }

    func testLevelsGivenInAnyOrderGiveTheSameAnswer() {
        var shuffled = d
        shuffled.batteryLevels = [d.batteryLevels[2], d.batteryLevels[0], d.batteryLevels[3], d.batteryLevels[1]]
        for p in [100.0, 60, 59.9, 25, 24.9, 10, 9.9, 0] {
            XCTAssertEqual(paints(battery: p, description: shuffled)["light.battery"], battery(p), "\(p)")
        }
    }

    func testUnknownBlinkWordDoesNotBlink() {
        var odd = d
        odd.batteryLevels = [.init(atLeast: 0, name: "x", color: "#ffffff", blink: "slow")]
        XCTAssertEqual(paints(battery: 5, description: odd)["light.battery"]?.blink, LightBlink.none)
        odd.batteryLevels = [.init(atLeast: 0, name: "x", color: "#ffffff", blink: "FAST")]
        XCTAssertEqual(paints(battery: 5, description: odd)["light.battery"]?.blink, .fast)
    }

    // MARK: Mute light

    func testMuteLightShowsItsOwnColourOnlyWhileMuted() {
        XCTAssertEqual(paints(muted: true)["light.mute"], LightPaint(color: rgb("#f4f4f8"), state: "muted", blink: .none))
        XCTAssertNil(paints(muted: false)["light.mute"])
        XCTAssertNil(paints(muted: nil)["light.mute"], "an output without a mute switch")
    }

    func testMuteLightWithoutAColourIsNotDrawn() {
        var odd = d
        odd.lights = odd.lights.map { var l = $0; if l.id == "light.mute" { l.color = nil }; return l }
        XCTAssertNil(paints(muted: true, description: odd)["light.mute"])
    }

    // MARK: Inactive controller

    func testInactiveControllerDrawsNoProfileOrBatteryLightButMuteFollowsTheMac() {
        let p = paints(active: false, slot: 1, battery: 80, muted: true)
        XCTAssertEqual(Set(p.keys), ["light.mute"])
        XCTAssertTrue(paints(active: false, slot: 1, battery: 80, muted: false).isEmpty)
    }

    // MARK: Unknown source, bad colours

    func testUnknownSourceIsNotDrawn() {
        var odd = d
        odd.lights.append(.init(id: "light.future", name: "Future", source: .init("charging"), view: .front, color: "#ffffff"))
        XCTAssertNil(paints(description: odd)["light.future"])
        XCTAssertEqual(paints(description: odd).count, paints().count)
    }

    func testBadHexLeavesOnlyThatLightUndrawn() {
        var odd = d
        odd.profile?.slots[2].color = "green"
        let p = paints(slot: 2, description: odd)
        XCTAssertNil(p["light.profile"])
        XCTAssertNil(p["light.bar"])
        XCTAssertNotNil(p["light.battery"])
        XCTAssertNotNil(paints(slot: 1, description: odd)["light.profile"], "the other slots still draw")
        odd.lights = odd.lights.map { var l = $0; if l.id == "light.mute" { l.color = "#12" }; return l }
        XCTAssertNil(paints(muted: true, description: odd)["light.mute"])
    }

    func testAnEmptyDescriptionDrawsNothing() {
        XCTAssertTrue(paints(description: .empty).isEmpty)
    }

    // MARK: Blinking

    func testBlinkSwitchesEveryHalfSecond() {
        let t0 = Date(timeIntervalSinceReferenceDate: 1000)
        XCTAssertTrue(LightBlink.fast.isOn(at: t0))
        XCTAssertTrue(LightBlink.fast.isOn(at: t0.addingTimeInterval(0.49)))
        XCTAssertFalse(LightBlink.fast.isOn(at: t0.addingTimeInterval(0.5)))
        XCTAssertFalse(LightBlink.fast.isOn(at: t0.addingTimeInterval(0.99)))
        XCTAssertTrue(LightBlink.fast.isOn(at: t0.addingTimeInterval(1.0)))
        for s in stride(from: 0.0, to: 5.0, by: 0.1) { XCTAssertTrue(LightBlink.none.isOn(at: t0.addingTimeInterval(s))) }
    }

    // MARK: Which lights a view draws

    private func layoutWithPlaced(_ ids: [String: ControlLayout.Side]) throws -> ControlLayout {
        var l = try XCTUnwrap(ControlLayout.loadFromBundle())
        for (id, side) in ids {
            XCTAssertTrue(l.updateZoneItem(id) { $0.placed = true; $0.view = side })
        }
        return l
    }

    func testAViewDrawsPlacedLitLightsOfItsOwnSideOnly() throws {
        let l = try layoutWithPlaced(["light.profile": .front, "light.bar": .front, "light.g2": .back, "light.mute": .front])
        let p = paints(muted: false)
        XCTAssertEqual(LightColors.lit(layout: l, side: .front, paints: p).map(\.id).sorted(), ["light.bar", "light.profile"])
        XCTAssertEqual(LightColors.lit(layout: l, side: .back, paints: p).map(\.id), ["light.g2"])
        XCTAssertTrue(LightColors.lit(layout: l, side: .sideLeft, paints: p).isEmpty)
    }

    func testAnUnplacedOrUnlitLightIsNotDrawn() throws {
        let l = try layoutWithPlaced(["light.profile": .front, "light.mute": .front])
        // light.g4 waits in the list; the mute light is placed but the Mac is not muted.
        XCTAssertEqual(LightColors.lit(layout: l, side: .front, paints: paints(muted: false)).map(\.id), ["light.profile"])
        XCTAssertEqual(Set(LightColors.lit(layout: l, side: .front, paints: paints(muted: true)).map(\.id)), ["light.profile", "light.mute"])
        XCTAssertTrue(LightColors.lit(layout: l, side: .front, paints: paints(active: false, muted: false)).isEmpty)
    }

    func testAButtonIsNeverALitLight() throws {
        var l = try layoutWithPlaced(["light.profile": .front])
        l.controls[0].placed = true
        let ids = LightColors.lit(layout: l, side: l.controls[0].view, paints: paints()).map(\.id)
        XCTAssertFalse(ids.contains(l.controls[0].id))
    }

    func testAnUndescribedLightIsNotDrawn() throws {
        var l = try layoutWithPlaced(["light.profile": .front])
        var stray = ControlLayout.Control(id: "light.old", label: "Old", kind: .light, order: 1100, view: .front, x: 0.5, y: 0.5)
        stray.placed = true
        l.lights = (l.lights ?? []) + [stray]
        l.undescribedLightIDs = ["light.old"]
        var p = paints()
        p["light.old"] = LightPaint(color: rgb("#ffffff"), state: "x", blink: .none)
        XCTAssertEqual(LightColors.lit(layout: l, side: .front, paints: p).map(\.id), ["light.profile"])
    }

    func testLitLightTexts() throws {
        let l = try layoutWithPlaced(["light.profile": .front])
        let lit = try XCTUnwrap(LightColors.lit(layout: l, side: .front, paints: paints(slot: 2)).first)
        XCTAssertEqual(lit.help, "Profile light (G3): green")
        XCTAssertEqual(lit.accessibilityText, "Profile light (G3), green")
        XCTAssertEqual(lit.accessibilityID, "lights.light.profile")
    }

    // MARK: Strip and menu texts

    func testProfileDisplayTexts() {
        let g = LightColors.profileDisplay(description: d, slot: 2)
        XCTAssertEqual(g?.stripText, "Green profile")
        XCTAssertEqual(g?.menuText, "Profile: Green")
        XCTAssertEqual(g?.color, rgb("#34c759"))
        XCTAssertEqual(LightColors.profileDisplay(description: d, slot: 0)?.stripText, "Blue profile")
        XCTAssertEqual(LightColors.profileDisplay(description: d, slot: 1)?.menuText, "Profile: Red")
    }

    func testProfileDisplayIsNilWhenUnknown() {
        for slot in [nil, -1, 3] as [Int?] { XCTAssertNil(LightColors.profileDisplay(description: d, slot: slot)) }
        XCTAssertNil(LightColors.profileDisplay(description: .empty, slot: 0))
    }

    func testProfileDisplayWithABadColourKeepsTheTextWithoutADot() {
        var odd = d
        odd.profile?.slots[0].color = "nope"
        let p = LightColors.profileDisplay(description: odd, slot: 0)
        XCTAssertEqual(p?.stripText, "Blue profile")
        XCTAssertNil(p?.color)
    }

    func testHelpSentenceComesFromTheDescription() throws {
        let label = try XCTUnwrap(ControlLayout.loadFromBundle()?.control(id: try XCTUnwrap(d.profile?.button))?.label)
        XCTAssertEqual(LightColors.profileHelp(description: d, buttonLabel: label),
                       "The controller's onboard profile: the colour of its Profile light. Press Profile on the controller to step through blue, red and green.")
    }

    func testHelpSentenceFollowsTheSlotsAndTheButton() {
        var odd = d
        odd.profile?.slots = [.init(name: "Amber", color: "#ffb020"), .init(name: "Teal", color: "#00aaaa")]
        XCTAssertEqual(LightColors.profileHelp(description: odd, buttonLabel: "Mode"),
                       "The controller's onboard profile: the colour of its Profile light. Press Mode on the controller to step through amber and teal.")
        odd.profile?.slots = [.init(name: "Amber", color: "#ffb020")]
        XCTAssertTrue(LightColors.profileHelp(description: odd, buttonLabel: nil).hasSuffix("Press the profile button on the controller to step through amber."))
        XCTAssertTrue(LightColors.profileHelp(description: odd, buttonLabel: "").contains("Press the profile button"))
        odd.profile?.slots = []
        XCTAssertEqual(LightColors.profileHelp(description: odd, buttonLabel: "Profile"),
                       "The controller's onboard profile: the colour of its Profile light.")
    }

    func testListJoin() {
        XCTAssertEqual(LightColors.list([]), "")
        XCTAssertEqual(LightColors.list(["a"]), "a")
        XCTAssertEqual(LightColors.list(["a", "b"]), "a and b")
        XCTAssertEqual(LightColors.list(["a", "b", "c", "d"]), "a, b, c and d")
    }
}
