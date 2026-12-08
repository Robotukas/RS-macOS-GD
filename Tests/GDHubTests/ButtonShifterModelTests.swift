import XCTest
@testable import GDHub

/// O7e of docs/plans/omega-plan.md (mockup F v2, `docs/mockups/omega-shifters.html`): the model of Button Shifters 1 to 8. A control's pick may be
/// Button Shifter n (`shifter:n`, buttons only, one control for each n in a profile); a profile has layers 1 to 8 (control id -> pick, sticks included),
/// stored only when there is one and only for a controller whose description has Button Shifters, so the Envision's file keeps its bytes.
final class ButtonShifterModelTests: XCTestCase {
    private let omegaID = "omega"
    private let q = KeyChord.key(20)!, e = KeyChord.key(8)!

    private func encode(_ p: Profile) throws -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return String(decoding: try enc.encode(p), as: UTF8.self)
    }

    private func decode(_ json: String) throws -> Profile { try JSONDecoder().decode(Profile.self, from: Data(json.utf8)) }

    // MARK: The output

    func testTheOutputHasItsOnDiskForm() {
        for n in 1...8 {
            XCTAssertEqual(ControlOutput.shifter(n).string, "shifter:\(n)")
            XCTAssertEqual(ControlOutput(string: "shifter:\(n)"), .shifter(n))
        }
        for bad in ["shifter:0", "shifter:9", "shifter:", "shifter:x", "shifter:03", "shifter:-1", "shifter:1.5", "shifter"] {
            XCTAssertNil(ControlOutput(string: bad), bad)
        }
        XCTAssertEqual(ControlOutput.maxShifters, 8)
    }

    func testAShifterIsIdentityNeutralAndSendsNoKeyboardOrMouse() {
        let o = ControlOutput.shifter(3)
        XCTAssertFalse(o.isKeyboardOrMouse)
        XCTAssertFalse(o.isStickOnly)
        XCTAssertNil(o.inputName)
        XCTAssertEqual(o.shifterNumber, 3)
        XCTAssertNil(ControlOutput.nothing.shifterNumber)
        XCTAssertNil(PostedOutput(o), "the poster sends nothing for it")
        XCTAssertNil(RemapGlyph(output: .nothing))
        XCTAssertEqual(RemapGlyph(output: o), .text("⇧3"))
    }

    func testOnlyAButtonMayBeAShifter() {
        for id in ["a", "y", "lb", "lt", "rt", "l3", "view", "menu", "start", "dpad_up", "g1", "g5", "paddle_outer_left", "sax_left"] {
            XCTAssertTrue(ControlMapping.accepts(.shifter(1), for: id), id)
        }
        // The touchpad's halves are extra controls: `ControlSet`'s rules, below.
        for id in ["left_stick", "right_stick", "guide", "touchpad_left", "nonsense"] { XCTAssertFalse(ControlMapping.accepts(.shifter(1), for: id), id) }
        XCTAssertFalse(ControlSet.acceptsOnOwnDefaultControl(.shifter(1)), "the touchpad's halves")
        XCTAssertFalse(ControlSet.acceptsOnExtraControl(.shifter(1)))
        XCTAssertTrue(ControlSet.acceptsOnOwnFunctionControl(.shifter(1)), "a G-key or a learned control")
        var m = ControlMapping.default
        m.setOutput(.shifter(2), for: "left_stick")
        XCTAssertNil(m.outputs["left_stick"])
        m.setOutput(.shifter(2), for: "y")
        XCTAssertEqual(m.outputs["y"], .shifter(2))
        XCTAssertEqual(m.shifterControl(2), "y")
        XCTAssertEqual(m.shifterNumber(of: "y"), 2)
        XCTAssertTrue(m.hasShifters)
    }

    func testAProfileKeepsAShifterOnAButtonOfTheOmegaOnly() {
        let omega = Profile(id: "p", name: "WoW", outputs: ["y": .shifter(1), "g5": .shifter(2), "lt": .shifter(3), "left_stick": .shifter(4),
                                                              "touchpad_left": .shifter(5), "nonsense": .shifter(6)], device: omegaID)
        XCTAssertEqual(omega.outputs, ["y": .shifter(1), "g5": .shifter(2), "lt": .shifter(3)],
                       "a button, a G-key, a trigger; not a stick, not a half of the touchpad, not an unknown control")
        let envision = Profile(id: "p", name: "Default", outputs: ["y": .shifter(1)])
        XCTAssertTrue(envision.outputs.isEmpty, "the Envision has no Button Shifters")
    }

    func testOneControlForEachNumberAndAssigningItElsewhereMovesIt() {
        // A hand-made file with two: the smaller id keeps it, whatever the dictionary's order.
        let p = Profile(id: "p", name: "n", outputs: ["y": .shifter(1), "a": .shifter(1)], device: omegaID)
        XCTAssertEqual(p.outputs, ["a": .shifter(1)])
        // Assigning it elsewhere moves it (a pick of its own is replaced; the old holder is plain again).
        var file = ProfilesFile(profiles: [Profile(id: "p", name: "n", outputs: ["y": .shifter(1), "b": .pad(.x)], device: omegaID,
                                                   layers: [1: ["a": .key(q)], 2: ["z_unknown": .key(q), "b": .key(e)]])], otherApps: ["p"])
        XCTAssertTrue(file.assignShifter(1, to: "b", in: "p"))
        let after = file.profile(id: "p")!
        XCTAssertEqual(after.outputs, ["b": .shifter(1)], "Y lost it; B's own pick is gone")
        XCTAssertEqual(after.layers, [1: ["a": .key(q)]], "B has no pick in any layer now: it sends nothing in every layer")
        XCTAssertEqual(Profile.outputs(assigningShifter: 2, to: "x", in: ["y": .shifter(2), "a": .pad(.b)]), ["x": .shifter(2), "a": .pad(.b)])
    }

    func testAnAssignmentThatCannotBeKeptChangesNothing() {
        var file = ProfilesFile(profiles: [Profile(id: "p", name: "n", outputs: ["y": .shifter(1)], device: omegaID)], otherApps: ["p"])
        let before = file
        XCTAssertFalse(file.assignShifter(1, to: "left_stick", in: "p"), "a stick cannot be one, and Y keeps its shifter")
        XCTAssertFalse(file.assignShifter(9, to: "a", in: "p"))
        XCTAssertFalse(file.assignShifter(0, to: "a", in: "p"))
        XCTAssertFalse(file.assignShifter(1, to: "a", in: "nobody"))
        XCTAssertEqual(file, before)
        var envision = ProfilesFile(profiles: [Profile(id: "e", name: "Default")], otherApps: ["e"])
        XCTAssertFalse(envision.assignShifter(1, to: "a", in: "e"), "the Envision's profile has no Button Shifters")
    }

    func testTheDescriptionSaysHowManyShiftersAController_hasAndTheEnvisionHasNone() {
        XCTAssertEqual(DeviceRegistry.envision.buttonShifters, 0)
        XCTAssertEqual(DeviceRegistry.all.first { $0.id == omegaID }?.buttonShifters, 8)
        var d = DeviceRegistry.envision
        d.capabilities = DeviceCapabilities(controlChannel: true, buttonShifters: 99)
        XCTAssertEqual(d.buttonShifters, ControlOutput.maxShifters, "never more than eight")
        XCTAssertTrue(DeviceRegistry.envision.hasControlChannel, "the Envision's control channel is untouched")
        XCTAssertFalse(DeviceRegistry.all.first { $0.id == omegaID }!.hasControlChannel, "and the Omega's capability is no control channel")
    }

    // MARK: Layers

    func testLayersAreWrittenOnlyWhenThereIsOneAndOnlyForTheOmega() throws {
        let plain = Profile(id: "p", name: "WoW", colour: "#FF0000", outputs: ["a": .pad(.b)], device: omegaID)
        XCTAssertFalse(try encode(plain).contains("layers"), "no layer pick: no field")
        let withLayers = Profile(id: "p", name: "WoW", colour: "#FF0000", outputs: ["g5": .shifter(1), "a": .pad(.b)], device: omegaID,
                                 layers: [1: ["y": .key(q), "left_stick": .pointer(.slow)], 3: ["a": .pad(.x)]])
        let json = try encode(withLayers)
        XCTAssertEqual(json, "{\"colour\":\"#FF0000\",\"device\":\"omega\",\"id\":\"p\",\"layers\":{\"1\":{\"left_stick\":\"pointer:slow\",\"y\":\"key:7:20\"},"
                       + "\"3\":{\"a\":\"x\"}},\"name\":\"WoW\",\"outputs\":{\"a\":\"b\",\"g5\":\"shifter:1\"}}")
        XCTAssertEqual(try decode(json), withLayers)
    }

    func testTheEnvisionsProfileKeepsItsBytes() throws {
        let before = "{\"colour\":\"#00FF00\",\"id\":\"p\",\"name\":\"Default\",\"outputs\":{\"a\":\"b\"}}"
        let p = Profile(id: "p", name: "Default", outputs: ["a": .pad(.b)], layers: [1: ["y": .key(q)]])
        XCTAssertTrue(p.layers.isEmpty, "an Envision profile holds no layer")
        XCTAssertEqual(try encode(p), before)
        XCTAssertEqual(try encode(try decode(before)), before)
        // A file that says otherwise (hand-made, or written by a later build) is read as the Envision's own: no layer, no shifter.
        let odd = try decode("{\"colour\":\"#00FF00\",\"id\":\"p\",\"name\":\"Default\",\"outputs\":{\"a\":\"shifter:1\"},\"layers\":{\"1\":{\"y\":\"key:7:20\"}}}")
        XCTAssertEqual(try encode(odd), "{\"colour\":\"#00FF00\",\"id\":\"p\",\"name\":\"Default\",\"outputs\":{}}")
        // And a whole library of Envision profiles is unchanged byte for byte by the new field.
        let file = ProfilesFile(profiles: [Profile(id: "p", name: "Default", outputs: ["a": .pad(.b)]), Profile(id: "q", name: "Racing")], otherApps: ["p", "q"])
        let a = try JSONEncoder().encode(file), b = try JSONEncoder().encode(try JSONDecoder().decode(ProfilesFile.self, from: a))
        XCTAssertEqual(a, b)
        XCTAssertFalse(String(decoding: a, as: UTF8.self).contains("layers"))
    }

    func testALayerHoldsOnlyWhatTheControllerAllows() throws {
        let json = "{\"id\":\"p\",\"name\":\"n\",\"colour\":\"#00FF00\",\"device\":\"omega\",\"outputs\":{\"g5\":\"shifter:1\"},\"layers\":{"
            + "\"0\":{\"a\":\"b\"},\"9\":{\"a\":\"b\"},\"x\":{\"a\":\"b\"},"
            + "\"1\":{\"a\":\"shifter:2\",\"b\":\"built_in\",\"x\":\"nothing\",\"y\":\"key:7:20\",\"left_stick\":\"keys:wasd\",\"right_stick\":\"y\","
            + "\"lt\":\"mouse:left\",\"g1\":\"nothing\",\"touchpad_left\":\"key:7:8\",\"nonsense\":\"key:7:8\",\"dpad_up\":\"not a value\"}}}"
        let p = try decode(json)
        XCTAssertEqual(p.layers, [1: ["x": .nothing, "y": .key(q), "left_stick": .stickKeys(.wasd), "lt": .mouse(.left), "g1": .nothing,
                                      "touchpad_left": .key(e)]],
                       "layers 1 to 8 only; no shifter and no built-in in a layer; a stick takes its choices; the halves take a button's; unknown controls and values go")
    }

    func testALayersPickEqualToTheDefaultIsStillAPick() {
        // Base may have taken the control elsewhere; "as the controller sends it" in a layer is an explicit pick, not the absence of one.
        let p = Profile(id: "p", name: "n", outputs: ["g5": .shifter(1), "a": .key(q)], device: omegaID, layers: [1: ["a": .pad(.a), "left_stick": .nothing]])
        XCTAssertEqual(p.layers[1]?["a"], .pad(.a))
        XCTAssertEqual(p.layers[1]?["left_stick"], .nothing, "the pad's own stick, where Base gave it to the pointer")
    }

    func testALayerKeepsItsPicksWhenItsShifterIsTakenAwayAndDoesNothingMeanwhile() {
        var m = ControlMapping.default
        m.setOutput(.shifter(1), for: "g5")
        m.layers = [1: ["y": .key(q)], 2: ["y": .key(e)]]
        XCTAssertEqual(m.activeLayers, [1])
        XCTAssertEqual(m.layerPicks(1)["y"], .key(q))
        XCTAssertTrue(m.layerPicks(2).isEmpty, "layer 2 has no shifter: it cannot be on")
        XCTAssertTrue(m.isBound("y"))
        m.layers = [2: ["a": .key(e)]]
        XCTAssertFalse(m.isBound("a"), "a pick in a layer nobody can turn on binds nothing")
        // The profile keeps layer 2's picks while no button is its shifter.
        var file = ProfilesFile(profiles: [Profile(id: "p", name: "n", outputs: ["g5": .shifter(2)], device: omegaID, layers: [2: ["y": .key(e)]])], otherApps: ["p"])
        file.setOutputs([:], for: "p")
        XCTAssertEqual(file.profile(id: "p")?.layers, [2: ["y": .key(e)]])
        XCTAssertTrue(file.assignShifter(2, to: "lb", in: "p"))
        XCTAssertEqual(file.profile(id: "p")?.layers, [2: ["y": .key(e)]], "and they are back when a button is Button Shifter 2 again")
    }

    func testACopyOfAProfileCarriesItsLayersAndItsTouch() {
        var touch = TouchSettings.standard
        touch.mode = .off
        var file = ProfilesFile(profiles: [Profile(id: "p", name: "WoW", outputs: ["g5": .shifter(1)], device: omegaID, touch: touch, layers: [1: ["y": .key(q)]])],
                                otherApps: ["p"])
        let copy = file.addProfile(copyOf: "p", name: "WoW 2", folder: nil, id: "c")!
        XCTAssertEqual(copy.layers, [1: ["y": .key(q)]])
        XCTAssertEqual(copy.touch, touch)
        XCTAssertEqual(copy.outputs, ["g5": .shifter(1)])
    }

    func testTheComposerGivesTheMappingTheActiveProfilesLayers() {
        let p = Profile(id: "p", name: "WoW", outputs: ["g5": .shifter(1)], device: omegaID, layers: [1: ["y": .key(q)]])
        let file = ProfilesFile(profiles: [p], otherApps: ["p"])
        let c = ProfileComposer(shared: .default, profiles: file, activeID: "p")
        XCTAssertEqual(c.composed().layers, [1: ["y": .key(q)]])
        XCTAssertEqual(c.composed().shifterControls, [1: "g5"])
        let envision = ProfileComposer(shared: .default, profiles: ProfilesFile(profiles: [Profile(id: "e", name: "Default", outputs: ["a": .pad(.b)])], otherApps: ["e"]),
                                       activeID: "e")
        XCTAssertTrue(envision.composed().layers.isEmpty)
        XCTAssertFalse(envision.composed().hasShifters)
    }

    func testAnOlderBuildReadsTheSameFileWithoutTheNewFields() throws {
        // What an older build's Profile reads: id, name, colour, outputs, folder, device, touch. The new field is one more key; every key the older
        // build reads is written as before, and `shifter:n` is a value it does not know (it drops that pick: the button sends what the controller sends).
        struct OlderProfile: Decodable { var id: String; var name: String; var colour: String; var outputs: [String: String]; var device: String? }
        let p = Profile(id: "p", name: "WoW", outputs: ["g5": .shifter(1), "a": .pad(.b)], device: omegaID, layers: [1: ["y": .key(q)]])
        let old = try JSONDecoder().decode(OlderProfile.self, from: try JSONEncoder().encode(p))
        XCTAssertEqual(old.outputs, ["g5": "shifter:1", "a": "b"])
        XCTAssertEqual(old.device, "omega")
    }

    func testTheDriverCannotDoLayers() {
        var m = ControlMapping.default
        m.setOutput(.shifter(2), for: "g5")
        XCTAssertEqual(MapBlobEncoder.remapLimit(m), "g5 is Button Shifter 2: layers are done by GDHub, not the driver")
        XCTAssertEqual(MapBlobEncoder.remapLimitInWords(m), "G5 is Button Shifter 2: layers are done by GDHub, not the driver")
        XCTAssertNil(MapBlobEncoder.remapLimit(.default))
    }

    func testAKeyOrMouseInALayerNeedsMacOSsOKToo() {
        var m = ControlMapping.default
        m.setOutput(.shifter(1), for: "g5")
        XCTAssertFalse(m.sendsKeyboardOrMouse)
        m.layers = [1: ["y": .key(q)]]
        XCTAssertTrue(m.sendsKeyboardOrMouse)
        m.layers = [4: ["y": .key(q)]]
        XCTAssertFalse(m.sendsKeyboardOrMouse, "layer 4 has no shifter")
    }

    func testKeyMuteSwitchesOffTheKeysOfControlsBoundInAnyLayer() {
        let sources = [GKeySource(page: 7, usage: 0x1e, gKey: 1), GKeySource(page: 7, usage: 0x1f, gKey: 2), GKeySource(page: 7, usage: 0x20, gKey: 3),
                       GKeySource(page: 12, usage: 0xea, gKey: 2)]
        var m = ControlMapping.default
        XCTAssertTrue(KeyMute.usages(for: m, sources: sources).isEmpty)
        m.setOutput(.shifter(1), for: "g1")
        m.layers = [1: ["g2": .key(q)]]
        let off = KeyMute.usages(for: m, sources: sources)
        XCTAssertEqual(off, [KeyMute.usage(of: sources[0]), KeyMute.usage(of: sources[1]), KeyMute.usage(of: sources[3])],
                       "G1 (a shifter, sends nothing) and G2 (a pick in Shift 1; its factory volume key too) are off; G3 keeps typing 3")
        XCTAssertEqual(KeyMute.usages(for: m, sources: sources, learned: [(control: "paddle_outer_left", usage: 0x68)]), off)
        m.layers = [1: ["paddle_outer_left": .key(q)]]
        XCTAssertEqual(KeyMute.usages(for: m, sources: sources, learned: [(control: "paddle_outer_left", usage: 0x68)]),
                       [KeyMute.usage(of: sources[0]), KeyMute.learnedUsage(0x68)], "a learned control's key is switched off by a layer pick too")
    }

    func testTheOwnKeysTheEngineTypes() {
        let sources = [GKeySource(page: 7, usage: 0x1e, gKey: 1), GKeySource(page: 12, usage: 0xea, gKey: 2), GKeySource(page: 7, usage: 0x1f, gKey: 2)]
        let keys = OwnKeys.make(sources: sources, learned: [(control: "paddle_outer_left", usage: 0x68), (control: "sax_left", usage: 0xE1)])
        XCTAssertEqual(keys["g1"], KeyChord.key(0x1e))
        XCTAssertEqual(keys["g2"], KeyChord.key(0x1f), "the keyboard source, not the factory volume key")
        XCTAssertEqual(keys["paddle_outer_left"], KeyChord.key(0x68))
        XCTAssertNil(keys["sax_left"], "a modifier is no key to type")
    }
}
