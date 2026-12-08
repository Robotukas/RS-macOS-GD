import XCTest
@testable import GDHub

/// O7f of docs/plans/omega-plan.md (mockup E v2 sections 4-5, `docs/mockups/omega-trackpad.html`): the model of TrackPad Shifters. A button's pick may be
/// TrackPad Shifter (`shifter:pad`: buttons only, any number of them in a profile), and each one has zones of its own in the profile (`zones`, written only
/// when there is a set and only for a controller whose description has TrackPad Shifters), so the Envision's file keeps its bytes. The rules of the zones
/// (no overlap, a least size, at most twelve) and the grids the editor starts from are `TrackpadZoneRules`.
final class TrackpadShifterModelTests: XCTestCase {
    private let omegaID = "omega"
    private let q = KeyChord.key(20)!, e = KeyChord.key(8)!

    private func encode(_ p: Profile) throws -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return String(decoding: try enc.encode(p), as: UTF8.self)
    }

    private func decode(_ json: String) throws -> Profile { try JSONDecoder().decode(Profile.self, from: Data(json.utf8)) }

    private func z(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ pick: ControlOutput = .nothing) -> TrackpadZone {
        TrackpadZone(x: x, y: y, w: w, h: h, pick: pick)
    }

    // MARK: The output

    func testTheOutputHasItsOnDiskFormAndSendsNothing() {
        XCTAssertEqual(ControlOutput.trackpadShifter.string, "shifter:pad")
        XCTAssertEqual(ControlOutput(string: "shifter:pad"), .trackpadShifter)
        XCTAssertEqual(ControlOutput(string: "shifter:3"), .shifter(3), "the Button Shifters are untouched")
        for bad in ["shifter:Pad", "shifter:pad:1", "shifter:padx", "pad"] { XCTAssertNil(ControlOutput(string: bad), bad) }
        let o = ControlOutput.trackpadShifter
        XCTAssertFalse(o.isKeyboardOrMouse)
        XCTAssertFalse(o.isStickOnly)
        XCTAssertNil(o.shifterNumber, "it is not Button Shifter n")
        XCTAssertNil(o.inputName)
        XCTAssertNil(PostedOutput(o), "the poster sends nothing for it")
        XCTAssertEqual(RemapGlyph(output: o), .text("⇧▭"))
    }

    // MARK: Which controls

    func testOnlyAButtonMayBeATrackPadShifterAndAnyNumberOfThemMayBe() {
        let p = Profile(id: "p", name: "WoW", outputs: ["y": .trackpadShifter, "g5": .trackpadShifter, "lt": .trackpadShifter, "sax_left": .trackpadShifter,
                                                          "left_stick": .trackpadShifter, "touchpad_left": .trackpadShifter, "touchpad_right": .trackpadShifter,
                                                          "nonsense": .trackpadShifter], device: omegaID)
        XCTAssertEqual(Set(p.outputs.keys), ["y", "g5", "lt", "sax_left"], "buttons, a G-key, a trigger, a paddle; not a stick, not a half of the touchpad, not an unknown control")
        XCTAssertTrue(p.outputs.values.allSatisfy { $0 == .trackpadShifter }, "and more than one at once")
        let envision = Profile(id: "p", name: "Default", outputs: ["y": .trackpadShifter])
        XCTAssertTrue(envision.outputs.isEmpty, "the Envision has no TrackPad Shifters")
        // They live beside Button Shifters: a profile may have both, on different controls.
        let both = Profile(id: "p", name: "WoW", outputs: ["y": .trackpadShifter, "g5": .shifter(1)], device: omegaID)
        XCTAssertEqual(both.outputs, ["y": .trackpadShifter, "g5": .shifter(1)])
    }

    func testTheDescriptionSaysWhichControllerHasThemAndTheEnvisionHasNone() {
        XCTAssertFalse(DeviceRegistry.envision.hasTrackpadShifters)
        XCTAssertTrue(DeviceRegistry.all.first { $0.id == omegaID }!.hasTrackpadShifters)
        XCTAssertFalse(ControlSet.hasTrackpadShifters(of: nil))
        XCTAssertTrue(ControlSet.hasTrackpadShifters(of: omegaID))
        var d = DeviceRegistry.all.first { $0.id == omegaID }!
        d.capabilities = DeviceCapabilities(buttonShifters: 8)
        XCTAssertFalse(d.hasTrackpadShifters, "a description that does not say so has none")
        XCTAssertFalse(ControlSet.acceptsOnOwnDefaultControl(.trackpadShifter), "the touchpad's halves")
        XCTAssertFalse(ControlSet.acceptsOnExtraControl(.trackpadShifter))
        XCTAssertTrue(ControlSet.acceptsOnOwnFunctionControl(.trackpadShifter), "a G-key or a learned control")
        XCTAssertFalse(ControlSet.acceptsInLayer(.trackpadShifter, for: "y", owner: omegaID), "a TrackPad Shifter is one in Base only")
    }

    func testAssigningOneReplacesTheControlsPickAndItsLayerPicksAndKeepsItsZones() {
        let zones = [z(0, 0, 0.5, 1, .key(q)), z(0.5, 0, 0.5, 1, .key(e))]
        var file = ProfilesFile(profiles: [Profile(id: "p", name: "n", outputs: ["y": .pad(.x), "g5": .shifter(1)], device: omegaID,
                                                   layers: [1: ["y": .key(q), "a": .key(e)]], zones: ["y": TrackpadZoneSet(zones: zones)])], otherApps: ["p"])
        XCTAssertTrue(file.assignTrackpadShifter(to: "y", in: "p"))
        var after = file.profile(id: "p")!
        XCTAssertEqual(after.outputs, ["y": .trackpadShifter, "g5": .shifter(1)], "Y's own pick is replaced; Button Shifter 1 stays where it is")
        XCTAssertEqual(after.layers, [1: ["a": .key(e)]], "Y sends nothing in any layer")
        XCTAssertEqual(after.zones["y"]?.zones, zones)
        // Another button too, and Button Shifter n may replace it.
        XCTAssertTrue(file.assignTrackpadShifter(to: "x", in: "p"))
        after = file.profile(id: "p")!
        XCTAssertEqual(Set(after.outputs.keys), ["y", "x", "g5"])
        XCTAssertTrue(file.assignShifter(2, to: "x", in: "p"))
        XCTAssertEqual(file.profile(id: "p")!.outputs["x"], .shifter(2), "one pick for a control: a Button Shifter replaces the TrackPad Shifter")
    }

    func testAnAssignmentThatCannotBeKeptChangesNothing() {
        var file = ProfilesFile(profiles: [Profile(id: "p", name: "n", outputs: ["y": .trackpadShifter], device: omegaID)], otherApps: ["p"])
        let before = file
        XCTAssertFalse(file.assignTrackpadShifter(to: "left_stick", in: "p"))
        XCTAssertFalse(file.assignTrackpadShifter(to: "touchpad_left", in: "p"))
        XCTAssertFalse(file.assignTrackpadShifter(to: "nonsense", in: "p"))
        XCTAssertFalse(file.assignTrackpadShifter(to: "a", in: "nobody"))
        XCTAssertFalse(file.setZones(TrackpadZoneSet(zones: [z(0, 0, 1, 1)]), of: "left_stick", in: "p"))
        XCTAssertEqual(file, before)
        var envision = ProfilesFile(profiles: [Profile(id: "e", name: "Default")], otherApps: ["e"])
        XCTAssertFalse(envision.assignTrackpadShifter(to: "a", in: "e"), "the Envision's profile has no TrackPad Shifters")
        XCTAssertFalse(envision.setZones(TrackpadZoneSet(zones: [z(0, 0, 1, 1)]), of: "a", in: "e"))
    }

    // MARK: The zones' rules

    func testTheGridsAreContiguousAndCoverThePadWithNoOverlap() throws {
        for (count, columns, rows) in TrackpadZoneRules.presets {
            let grid = try XCTUnwrap(TrackpadZoneRules.preset(zones: count), "\(count)")
            XCTAssertEqual(grid.count, count)
            XCTAssertEqual(columns * rows, count)
            for (i, a) in grid.enumerated() {
                XCTAssertNil(TrackpadZoneRules.refusal(of: a, among: grid, ignoring: i), "zone \(i + 1) of \(count) is valid among the others")
                for (j, b) in grid.enumerated() where j > i { XCTAssertFalse(a.overlaps(b), "\(i + 1) and \(j + 1) of \(count)") }
            }
            let area = grid.reduce(0.0) { $0 + $1.w * $1.h }
            XCTAssertEqual(area, 1, accuracy: 0.01, "\(count) zones cover the pad")
            XCTAssertEqual(grid.map(\.pick), Array(repeating: .nothing, count: count), "a new zone sends Nothing")
        }
        XCTAssertEqual(TrackpadZoneRules.presets.map(\.zones), [2, 3, 4, 6, 8, 9], "the grids of the mockup")
        XCTAssertNil(TrackpadZoneRules.preset(zones: 5))
        let six = TrackpadZoneRules.preset(zones: 6)!
        XCTAssertEqual(six[0], z(0, 0, 0.333, 0.5))
        XCTAssertEqual(six[5].right, 1, accuracy: 1e-9)
        XCTAssertEqual(six[5].bottom, 1, accuracy: 1e-9)
    }

    func testAGridKeepsThePicksOfTheZonesThatWereThereByPlace() {
        let old = [z(0, 0, 0.5, 1, .key(q)), z(0.5, 0, 0.5, 1, .mouse(.left))]
        let four = TrackpadZoneRules.preset(zones: 4, keeping: old)!
        XCTAssertEqual(four.map(\.pick), [.key(q), .mouse(.left), .nothing, .nothing])
        let two = TrackpadZoneRules.preset(zones: 2, keeping: four)!
        XCTAssertEqual(two.map(\.pick), [.key(q), .mouse(.left)])
    }

    func testAZoneMayNotOverlapAnotherBeTooSmallBeOffThePadOrBeTheThirteenth() {
        let a = z(0, 0, 0.4, 0.5)
        XCTAssertNil(TrackpadZoneRules.refusal(of: z(0.4, 0, 0.3, 0.5), among: [a]), "sharing an edge is not overlapping")
        XCTAssertEqual(TrackpadZoneRules.refusal(of: z(0.3, 0.2, 0.3, 0.3), among: [a]), .overlaps)
        XCTAssertEqual(TrackpadZoneRules.refusal(of: z(0.5, 0.5, 0.05, 0.3), among: [a]), .tooSmall, "narrower than 6 % of the pad")
        XCTAssertEqual(TrackpadZoneRules.refusal(of: z(0.5, 0.5, 0.3, 0.07), among: [a]), .tooSmall, "lower than 8 %")
        XCTAssertNil(TrackpadZoneRules.refusal(of: z(0.5, 0.5, 0.06, 0.08), among: [a]), "exactly the least size")
        XCTAssertEqual(TrackpadZoneRules.refusal(of: z(0.8, 0.5, 0.3, 0.3), among: [a]), .outside)
        XCTAssertEqual(TrackpadZoneRules.refusal(of: z(-0.1, 0.5, 0.3, 0.3), among: [a]), .outside)
        XCTAssertEqual(TrackpadZoneRules.maxZones, 12)
        let twelve = TrackpadZoneRules.grid(columns: 4, rows: 3)
        XCTAssertEqual(twelve.count, 12)
        XCTAssertEqual(TrackpadZoneRules.refusal(of: z(0, 0, 0.06, 0.08), among: []), nil)
        if case .failure(let why) = TrackpadZoneRules.adding(z(0.1, 0.1, 0.1, 0.1), to: twelve) { XCTAssertEqual(why, .overlaps) } else { XCTFail("it overlaps") }
        for why in [TrackpadZoneRefusal.tooSmall, .overlaps, .outside, .tooMany] { XCTAssertFalse(why.words.isEmpty) }
        XCTAssertTrue(TrackpadZoneRefusal.overlaps.words.contains("may not overlap"))
        XCTAssertEqual(TrackpadZoneRules.grid(columns: 5, rows: 3), [], "a grid of fifteen is not made")
    }

    func testAddingAZoneSnapsItAndAddsItAtTheEnd() throws {
        let a = z(0, 0, 0.4, 0.5)
        guard case .success(let zones) = TrackpadZoneRules.adding(z(0.4004, 0.12345, 0.3, 0.3333, .key(q)), to: [a]) else { return XCTFail("fits") }
        XCTAssertEqual(zones.count, 2)
        XCTAssertEqual(zones[1], z(0.4, 0.123, 0.3, 0.333, .key(q)), "thousandths")
        let drawn = TrackpadZoneRules.rect(from: (0.7, 0.9), to: (0.2, 0.1))
        XCTAssertEqual(drawn.snapped, z(0.2, 0.1, 0.5, 0.8), "a drag in any direction")
        let clamped = TrackpadZoneRules.rect(from: (-1, 0.5), to: (2, 3))
        XCTAssertEqual(clamped, z(0, 0.5, 1, 0.5), "kept on the pad")
    }

    func testAnEdgeStopsAtTheNextZoneTheLeastSizeAndThePad() {
        let zones = [z(0, 0, 0.4, 1), z(0.5, 0, 0.5, 0.5), z(0.5, 0.5, 0.5, 0.5)]
        // The right edge of zone 1 dragged into zone 2: it stops at zone 2's left edge.
        var r = TrackpadZoneRules.resizing(zones, index: 0, edge: .right, to: 0.8)
        XCTAssertEqual(r.zones[0].right, 0.5, accuracy: 1e-9)
        XCTAssertEqual(r.stoppedBy, .overlaps)
        // Into free space: it goes where it is dragged.
        r = TrackpadZoneRules.resizing(zones, index: 0, edge: .right, to: 0.45)
        XCTAssertEqual(r.zones[0].w, 0.45, accuracy: 1e-9)
        XCTAssertNil(r.stoppedBy)
        // The least size.
        r = TrackpadZoneRules.resizing(zones, index: 0, edge: .right, to: 0.02)
        XCTAssertEqual(r.zones[0].w, TrackpadZoneRules.minWidth, accuracy: 1e-9)
        XCTAssertEqual(r.stoppedBy, .tooSmall)
        // The pad's edge, from either side.
        r = TrackpadZoneRules.resizing(zones, index: 2, edge: .bottom, to: 1.4)
        XCTAssertEqual(r.zones[2].bottom, 1, accuracy: 1e-9)
        XCTAssertEqual(r.stoppedBy, .outside)
        r = TrackpadZoneRules.resizing(zones, index: 0, edge: .left, to: -0.3)
        XCTAssertEqual(r.zones[0].x, 0, accuracy: 1e-9)
        // The top edge of zone 3 dragged up into zone 2 stops at its bottom.
        r = TrackpadZoneRules.resizing(zones, index: 2, edge: .top, to: 0.2)
        XCTAssertEqual(r.zones[2].y, 0.5, accuracy: 1e-9)
        XCTAssertEqual(r.stoppedBy, .overlaps)
        // Whatever is dragged, the result is a valid set.
        for edge in [TrackpadZoneRules.Edge.left, .right, .top, .bottom] {
            for p in stride(from: -0.5, through: 1.5, by: 0.1) {
                for i in zones.indices {
                    let out = TrackpadZoneRules.resizing(zones, index: i, edge: edge, to: p).zones
                    for (k, zone) in out.enumerated() { XCTAssertNil(TrackpadZoneRules.refusal(of: zone, among: out, ignoring: k), "\(edge) \(p) zone \(i)") }
                }
            }
        }
        XCTAssertEqual(TrackpadZoneRules.resizing(zones, index: 9, edge: .left, to: 0.1).zones, zones, "no such zone")
    }

    func testTheZoneUnderAPointAndWhichOfTwoThatShareAnEdgeHoldsIt() {
        let set = TrackpadZoneSet(zones: TrackpadZoneRules.preset(zones: 4)!)
        XCTAssertEqual(set.zone(atX: 0.1, y: 0.1), 0)
        XCTAssertEqual(set.zone(atX: 0.9, y: 0.1), 1)
        XCTAssertEqual(set.zone(atX: 0.1, y: 0.9), 2)
        XCTAssertEqual(set.zone(atX: 0.5, y: 0.5), 3, "a point on a shared edge belongs to the zone that starts there, never to both")
        XCTAssertEqual(set.zone(atX: 1, y: 1), 3, "the pad's own edge belongs to the zone that ends there")
        XCTAssertEqual(set.zone(atX: 0, y: 0), 0)
        let gap = TrackpadZoneSet(zones: [z(0, 0, 0.3, 1), z(0.6, 0, 0.4, 1)])
        XCTAssertNil(gap.zone(atX: 0.45, y: 0.5), "between the zones there is none")
    }

    func testASetIsStoredWithWhatTheRulesKeep() {
        let messy = TrackpadZoneSet(zones: [z(0, 0, 0.5, 0.5, .key(q)), z(0.25, 0.25, 0.5, 0.5), z(0.6, 0.6, 0.01, 0.3), z(0.5, 0, 0.5, 0.5, .pointer(.slow)),
                                            z(0.5, 0.5, 0.5, 0.5, .shifter(2)), z(0, 0.5, 0.5, 0.5, .trackpadShifter)])
        let kept = TrackpadZoneRules.normalised(messy)
        XCTAssertEqual(kept.zones, [z(0, 0, 0.5, 0.5, .key(q)), z(0.5, 0, 0.5, 0.5, .nothing), z(0.5, 0.5, 0.5, 0.5, .nothing), z(0, 0.5, 0.5, 0.5, .nothing)],
                       "the overlapping and the tiny one are dropped, and a pick a zone cannot have is Nothing")
        XCTAssertTrue(ControlSet.acceptsOnZone(.pad(.a)))
        XCTAssertTrue(ControlSet.acceptsOnZone(.key(KeyChord(page: KeyChord.consumerPage, usage: 0xE9)!)), "a media key")
        XCTAssertTrue(ControlSet.acceptsOnZone(.mouse(.left)))
        XCTAssertTrue(ControlSet.acceptsOnZone(.wheel(.up)))
        XCTAssertTrue(ControlSet.acceptsOnZone(.nothing))
        for no in [ControlOutput.builtIn, .pointer(.slow), .stickKeys(.wasd), .shifter(1), .trackpadShifter] { XCTAssertFalse(ControlSet.acceptsOnZone(no), no.string) }
        let many = TrackpadZoneSet(zones: (0..<20).map { z(Double($0 % 5) * 0.2, Double($0 / 5) * 0.25, 0.2, 0.25) })
        XCTAssertEqual(TrackpadZoneRules.normalised(many).zones.count, 12, "at most twelve")
    }

    // MARK: The file

    func testZonesAreWrittenOnlyWhenThereAreSomeAndOnlyForTheOmega() throws {
        let plain = Profile(id: "p", name: "WoW", colour: "#FF0000", outputs: ["a": .pad(.b)], device: omegaID)
        XCTAssertFalse(try encode(plain).contains("zones"), "no zones: no field")
        let one = Profile(id: "p", name: "WoW", colour: "#FF0000", outputs: ["y": .trackpadShifter], device: omegaID,
                          zones: ["y": TrackpadZoneSet(zones: [z(0, 0, 0.5, 1, .key(q)), z(0.5, 0, 0.5, 1, .pad(.a))])])
        let json = try encode(one)
        XCTAssertEqual(json, "{\"colour\":\"#FF0000\",\"device\":\"omega\",\"id\":\"p\",\"name\":\"WoW\",\"outputs\":{\"y\":\"shifter:pad\"},"
                       + "\"zones\":{\"y\":{\"zones\":[{\"h\":1,\"out\":\"key:7:20\",\"w\":0.5,\"x\":0,\"y\":0},{\"h\":1,\"out\":\"a\",\"w\":0.5,\"x\":0.5,\"y\":0}]}}}")
        XCTAssertEqual(try decode(json), one)
        // The strip switched off is written, and only then.
        var off = one
        off.zones["y"]?.showOnScreen = false
        let offJSON = try encode(off)
        XCTAssertTrue(offJSON.contains("\"show\":false"))
        XCTAssertFalse(json.contains("show"))
        XCTAssertEqual(try decode(offJSON).zones["y"]?.showOnScreen, false)
        // A shifter with no zone and the strip switched off is a set worth keeping; with the default setting and no zone it is none.
        let empty = Profile(id: "p", name: "n", outputs: ["y": .trackpadShifter], device: omegaID, zones: ["y": TrackpadZoneSet()])
        XCTAssertTrue(empty.zones.isEmpty)
        XCTAssertFalse(try encode(empty).contains("zones"))
    }

    func testTheEnvisionsProfileKeepsItsBytes() throws {
        let before = "{\"colour\":\"#00FF00\",\"id\":\"p\",\"name\":\"Default\",\"outputs\":{\"a\":\"b\"}}"
        let p = Profile(id: "p", name: "Default", outputs: ["a": .pad(.b)], zones: ["a": TrackpadZoneSet(zones: [z(0, 0, 1, 1)])])
        XCTAssertTrue(p.zones.isEmpty, "an Envision profile holds no zones")
        XCTAssertEqual(try encode(p), before)
        XCTAssertEqual(try encode(try decode(before)), before)
        let odd = try decode("{\"colour\":\"#00FF00\",\"id\":\"p\",\"name\":\"Default\",\"outputs\":{\"a\":\"shifter:pad\"},"
                             + "\"zones\":{\"a\":{\"zones\":[{\"x\":0,\"y\":0,\"w\":1,\"h\":1,\"out\":\"key:7:20\"}]}}}")
        XCTAssertEqual(try encode(odd), "{\"colour\":\"#00FF00\",\"id\":\"p\",\"name\":\"Default\",\"outputs\":{}}", "read as the Envision's own: no zone, no shifter")
        let file = ProfilesFile(profiles: [Profile(id: "p", name: "Default", outputs: ["a": .pad(.b)]), Profile(id: "q", name: "Racing")], otherApps: ["p", "q"])
        let sorted = JSONEncoder()
        sorted.outputFormatting = [.sortedKeys]
        let a = try sorted.encode(file), b = try sorted.encode(try JSONDecoder().decode(ProfilesFile.self, from: a))
        XCTAssertEqual(a, b)
        XCTAssertFalse(String(decoding: a, as: UTF8.self).contains("zones"))
        XCTAssertEqual(GamepadFrame.parse([6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])?.zonePad, 0, "and the Envision's frames carry no zone output")
    }

    func testAFileWithBadZonesLosesOnlyThem() throws {
        let json = "{\"colour\":\"#00FF00\",\"id\":\"p\",\"name\":\"n\",\"device\":\"omega\",\"outputs\":{\"y\":\"shifter:pad\",\"a\":\"shifter:pad\"},"
            + "\"zones\":{\"y\":{\"zones\":[{\"x\":0,\"y\":0,\"w\":0.5,\"h\":0.5,\"out\":\"key:7:20\"},{\"x\":0.25,\"y\":0,\"w\":0.5,\"h\":0.5,\"out\":\"b\"},"
            + "{\"x\":0.5,\"y\":0,\"w\":0.5,\"h\":0.5,\"out\":\"what:ever\"},{\"x\":0,\"y\":0.5,\"w\":2,\"h\":0.5,\"out\":\"a\"}]},"
            + "\"left_stick\":{\"zones\":[{\"x\":0,\"y\":0,\"w\":1,\"h\":1,\"out\":\"a\"}]},\"zz\":{\"zones\":[]}}}"
        let p = try decode(json)
        XCTAssertEqual(p.zones.keys.sorted(), ["y"], "a stick and an unknown control have no zones")
        XCTAssertEqual(p.zones["y"]?.zones, [z(0, 0, 0.5, 0.5, .key(q))], "the overlapping, unreadable and off-pad zones are dropped")
        XCTAssertEqual(Set(p.outputs.keys), ["y", "a"])
        let garbage = try decode("{\"colour\":\"#00FF00\",\"id\":\"p\",\"name\":\"n\",\"device\":\"omega\",\"zones\":\"nope\"}")
        XCTAssertTrue(garbage.zones.isEmpty)
    }

    func testAnOlderBuildReadsTheSameFileWithoutTheNewFields() throws {
        // What an older build's Profile reads: id, name, colour, outputs, folder, device, touch, layers. `zones` is one more key it does not read, and
        // `shifter:pad` a value it does not know (it drops that pick: the button sends what the controller sends). Every key it reads is written as before.
        struct OlderProfile: Decodable { var id: String; var name: String; var colour: String; var outputs: [String: String]; var device: String? }
        let p = Profile(id: "p", name: "WoW", outputs: ["y": .trackpadShifter, "a": .pad(.b)], device: omegaID, zones: ["y": TrackpadZoneSet(zones: [z(0, 0, 1, 1, .key(q))])])
        let old = try JSONDecoder().decode(OlderProfile.self, from: try JSONEncoder().encode(p))
        XCTAssertEqual(old.outputs, ["y": "shifter:pad", "a": "b"])
        XCTAssertEqual(old.device, "omega")
    }

    func testACopyOfAProfileCarriesItsZones() {
        let set = TrackpadZoneSet(zones: [z(0, 0, 1, 1, .key(q))], showOnScreen: false)
        var file = ProfilesFile(profiles: [Profile(id: "p", name: "WoW", outputs: ["y": .trackpadShifter], device: omegaID, zones: ["y": set])], otherApps: ["p"])
        let copy = file.addProfile(copyOf: "p", name: "WoW 2", folder: nil, id: "c")!
        XCTAssertEqual(copy.zones, ["y": set])
    }

    func testSetZonesKeepsTheSetWhenTheControlStopsBeingAShifterAndItComesBack() {
        let set = TrackpadZoneSet(zones: [z(0, 0, 1, 1, .key(q))])
        var file = ProfilesFile(profiles: [Profile(id: "p", name: "n", outputs: ["y": .trackpadShifter], device: omegaID)], otherApps: ["p"])
        XCTAssertTrue(file.setZones(set, of: "y", in: "p"))
        XCTAssertEqual(file.profile(id: "p")?.zones["y"], set)
        var outputs = file.profile(id: "p")!.outputs
        outputs["y"] = nil
        XCTAssertTrue(file.setOutputs(outputs, for: "p"))
        XCTAssertEqual(file.profile(id: "p")?.zones["y"], set, "kept while the button is plain")
        let composed = ProfileComposer(shared: .default, profiles: file, activeID: "p").composed()
        XCTAssertNil(composed.zoneSet(of: "y"), "and it does nothing meanwhile")
        XCTAssertTrue(composed.trackpadShifterZones.isEmpty)
        XCTAssertTrue(file.assignTrackpadShifter(to: "y", in: "p"))
        XCTAssertEqual(file.profile(id: "p")?.zones["y"], set, "it is back when a button is made a TrackPad Shifter again")
    }

    // MARK: The mapping

    func testTheComposerGivesTheMappingTheActiveProfilesZones() {
        let set = TrackpadZoneSet(zones: [z(0, 0, 0.5, 1, .key(q))])
        let p = Profile(id: "p", name: "WoW", outputs: ["y": .trackpadShifter, "x": .trackpadShifter, "g5": .shifter(1)], device: omegaID, zones: ["y": set])
        let c = ProfileComposer(shared: .default, profiles: ProfilesFile(profiles: [p], otherApps: ["p"]), activeID: "p").composed()
        XCTAssertEqual(c.trackpadShifters, ["x", "y"], "sorted, whatever the dictionary's order")
        XCTAssertEqual(c.zoneSet(of: "y"), set)
        XCTAssertEqual(c.zoneSet(of: "x"), TrackpadZoneSet(), "a shifter with no zone yet has an empty set")
        XCTAssertNil(c.zoneSet(of: "a"))
        XCTAssertTrue(c.isTrackpadShifter("y"))
        XCTAssertEqual(c.shifterControls, [1: "g5"], "the Button Shifters are the others")
        XCTAssertTrue(c.sendsKeyboardOrMouse, "a key in a zone needs macOS's OK too")
        var pad = c
        pad.zones["y"] = TrackpadZoneSet(zones: [z(0, 0, 1, 1, .pad(.a))])
        XCTAssertFalse(pad.sendsKeyboardOrMouse, "a pad output does not")
        let envision = ProfileComposer(shared: .default, profiles: ProfilesFile(profiles: [Profile(id: "e", name: "Default")], otherApps: ["e"]), activeID: "e").composed()
        XCTAssertTrue(envision.zones.isEmpty)
        XCTAssertTrue(envision.trackpadShifters.isEmpty)
    }

    func testATrackPadShifterHasNoPickInAnyLayerAndSendsNothingToThePad() {
        var m = ControlMapping.default
        m.outputs = ["y": .trackpadShifter, "g5": .shifter(1)]
        m.layers = [1: ["y": .key(q), "a": .key(e)]]
        XCTAssertEqual(m.layerPicks(1), ["a": .key(e)])
        XCTAssertEqual(m.resolved(layer: 1).outputs["y"], .trackpadShifter, "it stays one in every layer")
        XCTAssertTrue(m.sourcesByOutput().values.allSatisfy { !$0.contains("y") }, "Y feeds the pad's Y no more: it sends nothing")
        XCTAssertTrue(m.isBound("y"))
        XCTAssertEqual(MapBlobEncoder.remapLimit(m), "g5 is Button Shifter 1: layers are done by GDHub, not the driver")
    }

    func testTheLabelsSayTrackPadShifter() {
        var m = ControlMapping.default
        m.outputs = ["y": .trackpadShifter]
        let label = RemapLabel(label: "Y", id: "y", mapping: m, mode: .live)
        XCTAssertEqual(label.suffix?.glyph, .text("⇧▭"))
        XCTAssertTrue(label.tooltip.contains("TrackPad Shifter"))
        XCTAssertTrue(label.tooltip.contains("sends nothing by itself"))
    }
}
