import XCTest
@testable import GDHub

/// O7d of docs/plans/omega-plan.md: the touch settings of a profile (mockup E v2, section 3) and how they are stored: written only when they differ
/// from the standard ones and only for another controller's profile (so the Envision's file keeps its bytes), read leniently, and an older build's view.
final class TouchSettingsTests: XCTestCase {
    private func encode<T: Encodable>(_ v: T) throws -> String {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        return String(decoding: try e.encode(v), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T { try JSONDecoder().decode(type, from: Data(json.utf8)) }

    // MARK: The settings

    func testTheDefaultsAreTrackpadMediumTapAndScrollOnAndTheMacsOwnDirection() {
        let t = TouchSettings.standard
        XCTAssertEqual(t.mode, .trackpad); XCTAssertEqual(t.speed, .medium)
        XCTAssertTrue(t.tapToClick); XCTAssertTrue(t.twoFingerScroll)
        XCTAssertNil(t.naturalScrolling); XCTAssertEqual(t.natural, .mac)
        XCTAssertTrue(t.isStandard)
        XCTAssertTrue(t.isNatural(macNatural: true)); XCTAssertFalse(t.isNatural(macNatural: false), "as the Mac's")
        var on = t; on.natural = .on
        XCTAssertTrue(on.isNatural(macNatural: false)); XCTAssertEqual(on.naturalScrolling, true)
        var off = t; off.natural = .off
        XCTAssertFalse(off.isNatural(macNatural: true)); XCTAssertEqual(off.naturalScrolling, false)
        off.natural = .mac
        XCTAssertNil(off.naturalScrolling)
    }

    func testTheSymbolsAndWordsOfTheModes() {
        XCTAssertEqual(TouchSettings.Mode.allCases.map(\.symbol), ["⌖", "▭", "⊘"])
        XCTAssertEqual(TouchSettings.Mode.allCases.map(\.name), ["Trackpad", "PlayStation touchpad", "Off"])
        XCTAssertEqual(TouchSettings.Mode.allCases.map(\.title),
                       ["Trackpad (moves the Mac's pointer)", "PlayStation touchpad (for games that read it)", "Off"])
        XCTAssertEqual(TouchSettings.Speed.allCases.map(\.title), ["Slow", "Medium", "Fast", "Faster"])
        XCTAssertEqual(TouchSettings.NaturalChoice.allCases.map(\.title), ["As my Mac's", "On", "Off"])
    }

    func testEveryChoiceSetsItsOwnFieldAndNothingElse() {
        var t = TouchSettings.standard
        t = TouchChoice.mode(.off).applied(to: t); XCTAssertEqual(t, TouchSettings(mode: .off))
        t = TouchChoice.mode(.trackpad).applied(to: t); XCTAssertEqual(t, .standard)
        t = TouchChoice.speed(.faster).applied(to: t); XCTAssertEqual(t, TouchSettings(speed: .faster))
        t = TouchChoice.tapToClick(false).applied(to: t); XCTAssertEqual(t, TouchSettings(speed: .faster, tapToClick: false))
        t = TouchChoice.twoFingerScroll(false).applied(to: t); XCTAssertFalse(t.twoFingerScroll)
        t = TouchChoice.natural(.off).applied(to: t); XCTAssertEqual(t.naturalScrolling, false)
        t = TouchChoice.natural(.mac).applied(to: t); XCTAssertNil(t.naturalScrolling)
        XCTAssertEqual(t.speed, .faster); XCTAssertFalse(t.tapToClick)
    }

    // MARK: Stored form

    func testOnlyWhatDiffersFromTheDefaultIsWritten() throws {
        XCTAssertEqual(try encode(TouchSettings.standard), "{}")
        XCTAssertEqual(try encode(TouchSettings(mode: .playstation)), #"{"mode":"playstation"}"#)
        XCTAssertEqual(try encode(TouchSettings(speed: .fast, tapToClick: false)), #"{"speed":"fast","tap":false}"#)
        XCTAssertEqual(try encode(TouchSettings(twoFingerScroll: false, naturalScrolling: false)), #"{"natural":"off","scroll":false}"#)
        XCTAssertEqual(try encode(TouchSettings(naturalScrolling: true)), #"{"natural":"on"}"#)
    }

    func testEverySettingRoundTrips() throws {
        for mode in TouchSettings.Mode.allCases {
            for speed in TouchSettings.Speed.allCases {
                for natural in [nil, true, false] as [Bool?] {
                    let t = TouchSettings(mode: mode, speed: speed, tapToClick: natural != true, twoFingerScroll: natural != false, naturalScrolling: natural)
                    XCTAssertEqual(try decode(TouchSettings.self, try encode(t)), t)
                }
            }
        }
    }

    func testAMissingOrUnknownFieldTakesTheDefaultAndNeverMakesItUnreadable() throws {
        XCTAssertEqual(try decode(TouchSettings.self, "{}"), .standard)
        XCTAssertEqual(try decode(TouchSettings.self, #"{"mode":"hologram","speed":"warp","tap":"yes","scroll":3,"natural":"sideways","future":1}"#), .standard)
        XCTAssertEqual(try decode(TouchSettings.self, #"{"mode":"off","future":{"a":1}}"#), TouchSettings(mode: .off))
    }

    // MARK: In a profile

    func testAProfileOfAnotherControllerStoresItsTouchSettingsOnlyWhenTheyDifferFromTheStandardOnes() throws {
        let plain = Profile(id: "P", name: "Plain", device: "omega")
        XCTAssertNil(plain.touch)
        XCTAssertEqual(plain.touchSettings, .standard)
        XCTAssertFalse(try encode(plain).contains("touch"))
        let standard = Profile(id: "P", name: "Plain", device: "omega", touch: .standard)
        XCTAssertNil(standard.touch, "the standard settings are no field")
        XCTAssertEqual(standard, plain)
        let ps = Profile(id: "P", name: "Game", device: "omega", touch: TouchSettings(mode: .playstation, speed: .fast))
        XCTAssertEqual(ps.touch, TouchSettings(mode: .playstation, speed: .fast))
        let text = try encode(ps)
        XCTAssertTrue(text.contains(#""touch":{"mode":"playstation","speed":"fast"}"#), text)
        XCTAssertEqual(try decode(Profile.self, text), ps)
    }

    func testTheEnvisionsProfilesNeverHoldTouchSettingsAndItsFileKeepsItsBytes() throws {
        // Made with settings, read with them: nothing is kept for the Envision.
        let made = Profile(id: "E", name: "Default", touch: TouchSettings(mode: .off))
        XCTAssertNil(made.touch)
        let read = try decode(Profile.self, ##"{"id":"E","name":"Default","colour":"#00FF00","outputs":{},"touch":{"mode":"off"}}"##)
        XCTAssertNil(read.touch)
        let bytes = """
        {"apps":[],"otherApps":["E"],"profiles":[{"colour":"#00FF00","id":"E","name":"Default","outputs":{"g1":"y"}}],"schema":1}
        """
        let file = try decode(ProfilesFile.self, bytes)
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        XCTAssertEqual(String(decoding: try e.encode(file), as: UTF8.self), bytes, "no touch, no device: not a byte more")
        XCTAssertFalse(try encode(Profile(id: "E", name: "Default")).contains("touch"))
    }

    func testTheStoreAcceptsTheSettingsOnlyForAProfileThatHasAnOwnerAndTheStandardOnesClearThem() {
        var file = ProfilesFile(profiles: [Profile(id: "E", name: "Default"), Profile(id: "O", name: "WoW", device: "omega")], otherApps: ["E", "O"])
        XCTAssertFalse(file.setTouch(TouchSettings(mode: .off), for: "E"), "the Envision's profile has no touchpad")
        XCTAssertNil(file.profile(id: "E")?.touch)
        XCTAssertFalse(file.setTouch(TouchSettings(mode: .off), for: "nope"))
        XCTAssertTrue(file.setTouch(TouchSettings(mode: .off), for: "O"))
        XCTAssertEqual(file.profile(id: "O")?.touch?.mode, .off)
        XCTAssertTrue(file.setTouch(.standard, for: "O"))
        XCTAssertNil(file.profile(id: "O")?.touch, "back to the standard settings: no field")
    }

    func testTheControllersViewOfALibraryAndAMergeKeepTheSettings() throws {
        let omega = Profile(id: "O", name: "WoW", device: "omega", touch: TouchSettings(speed: .slow))
        let library = ProfilesFile(profiles: [Profile(id: "E", name: "Default"), omega], otherApps: ["E", "O"])
        let mine = try XCTUnwrap(library.view(for: "omega"))
        XCTAssertEqual(mine.profile(id: "O")?.touch, TouchSettings(speed: .slow))
        var edited = mine
        XCTAssertTrue(edited.setTouch(TouchSettings(mode: .playstation), for: "O"))
        let merged = library.replacingView(of: "omega", with: edited)
        XCTAssertEqual(merged.profile(id: "O")?.touch, TouchSettings(mode: .playstation))
        XCTAssertNil(merged.profile(id: "E")?.touch)
    }

    /// What an older build does with a profile written by this one. Its decoder is this one's before O7d: its own keys only (`id name colour outputs
    /// folder device`). It reads the profile with no trouble, ignores `touch`, keeps nothing of it, and so drops it the next time it saves the library:
    /// the profile is then the standard one again for this build (Trackpad), and a PlayStation touchpad setting is lost.
    func testAnOlderBuildReadsTheProfileIgnoresTheFieldAndDropsItAtItsNextSave() throws {
        struct OlderProfile: Codable, Equatable {
            var id: String, name: String, colour: String, outputs: [String: String]
            var folder: String?, device: String?
            private enum CodingKeys: String, CodingKey { case id, name, colour, outputs, folder, device }
        }
        let now = Profile(id: "O", name: "WoW", outputs: ["g1": .pad(.y)], device: "omega", touch: TouchSettings(mode: .off, speed: .fast))
        let text = try encode(now)
        XCTAssertTrue(text.contains("touch"))
        let older = try decode(OlderProfile.self, text)
        XCTAssertEqual(older, OlderProfile(id: "O", name: "WoW", colour: "#00FF00", outputs: ["g1": "y"], folder: nil, device: "omega"))
        let resaved = try encode(older)
        XCTAssertFalse(resaved.contains("touch"), "an older build keeps nothing of what it does not know")
        let back = try decode(Profile.self, resaved)
        XCTAssertEqual(back.touchSettings, .standard, "after a save by an older build the profile is the standard one again")
        XCTAssertEqual(back.outputs, now.outputs, "everything else of the profile is as it was")
    }

    // MARK: The mapping

    func testTheComposedMappingCarriesTheActiveProfilesSettingsOnlyForAControllerWithATouchpad() {
        let omega = DeviceRegistry.all.first { $0.id == "omega" }!
        let off = Profile(id: "O", name: "Off", device: "omega", touch: TouchSettings(mode: .off))
        let file = ProfilesFile(profiles: [off, Profile(id: "O2", name: "Plain", device: "omega")], otherApps: ["O", "O2"])
        func composed(_ id: String, defaults: [String: ControlOutput]) -> ControlMapping {
            ProfileComposer(shared: .default, profiles: file, activeID: id, ownButtons: omega.ownButtons(plan: .none),
                            extraControls: omega.ownExtraControls, ownDefaults: defaults).composed()
        }
        XCTAssertEqual(composed("O", defaults: omega.ownDefaultOutputs).touch?.mode, .off)
        XCTAssertEqual(composed("O2", defaults: omega.ownDefaultOutputs).touch, .standard, "Trackpad is the default of every profile")
        XCTAssertNil(composed("O", defaults: [:]).touch, "no touchpad, no settings (the Envision)")
        XCTAssertNil(ControlMapping.default.touch)
    }

    func testAHalfIsATrackpadsClickOnlyInTrackpadModeAndOnlyWithoutAPickOfItsOwn() {
        let omega = DeviceRegistry.all.first { $0.id == "omega" }!
        var m = ControlMapping.default
        m.extraControlIDs = omega.ownExtraControls
        m.ownDefaults = omega.ownDefaultOutputs
        m.touch = .standard
        XCTAssertTrue(m.isTrackpadClick("touchpad_left"))
        XCTAssertFalse(m.isTrackpadClick("a"), "a control with no pad output of its own")
        m.outputs["touchpad_left"] = .mouse(.right)
        XCTAssertFalse(m.isTrackpadClick("touchpad_left"), "a pick of its own is done in any mode")
        XCTAssertTrue(m.isTrackpadClick("touchpad_right"))
        m.touch = TouchSettings(mode: .playstation)
        XCTAssertFalse(m.isTrackpadClick("touchpad_right"))
        m.touch = TouchSettings(mode: .off)
        XCTAssertFalse(m.isTrackpadClick("touchpad_right"))
        m.touch = nil
        XCTAssertFalse(m.isTrackpadClick("touchpad_right"))
    }
}
