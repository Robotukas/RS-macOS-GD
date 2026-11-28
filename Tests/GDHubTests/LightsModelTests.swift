import XCTest
import Combine
@testable import GDHub

/// Lights, phase L1: the description, light placements in the layout file, the merge on load, and the zone machinery over
/// buttons and lights. Every file lands in the unit tests' throw-away support folder (`MappingStore.testSupportDirectory`),
/// never in the owner's real one; the tests skip themselves when that is not the folder in use.
@MainActor
final class LightsModelTests: XCTestCase {
    typealias Control = ControlLayout.Control

    override func setUpWithError() throws {
        try XCTSkipUnless(Self.folderIsThrowAway, "the layout folder is not the unit tests' throw-away folder")
        Self.wipeLayoutFiles()
    }

    override func tearDown() { if Self.folderIsThrowAway { Self.wipeLayoutFiles() } }

    private static var folderIsThrowAway: Bool {
        ControlLayout.userLayoutURL.standardizedFileURL.path.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path)
    }

    private static func wipeLayoutFiles() {
        let fm = FileManager.default
        for u in [ControlLayout.userLayoutURL, ControlLayout.preEditSnapshotURL, ControlLayout.backupsDirectory] {
            try? fm.removeItem(at: u)
        }
    }

    // MARK: Helpers

    private let W = 670.0, H = 480.0
    private var natural: ViewGeometry { ViewGeometry(originX: 0, imgW: 670, imgH: 480) }
    private static let fixtureNames = ["owner-layout-2026-11-27.json", "owner-layout-empty-lines-2026-11-27.json",
                                       "owner-layout-follows-2026-11-28.json", "owner-layout-zones-2026-11-27.json"]
    private let lightIDs = ["light.profile", "light.bar", "light.g2", "light.g4", "light.battery", "light.mute"]

    private func encoder() -> JSONEncoder {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e
    }

    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/layouts/\(name)"))
    }

    private func bundled() throws -> ControlLayout { try XCTUnwrap(ControlLayout.loadFromBundle()) }

    /// A button on the front view with a circle zone (or none).
    private func button(_ id: String, x: Double = 0.5, y: Double = 0.5, zone: Zone? = nil, order: Int = 1) -> Control {
        var c = Control(id: id, label: id.uppercased(), kind: .button, order: order, view: .front, x: x, y: y)
        c.zone = zone
        return c
    }

    /// The bundled layout (with its merged, unplaced lights) holding only these buttons.
    private func layout(_ controls: [Control] = []) throws -> ControlLayout {
        var l = try bundled()
        l.controls = controls
        return l
    }

    private func device(_ l: ControlLayout) -> EnvisionProDevice {
        EnvisionProDevice(layout: l, store: MappingStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("lights-model-\(UUID().uuidString).json")))
    }

    /// A device that is editing with Zones showing.
    private func zonesDevice(_ controls: [Control] = []) throws -> EnvisionProDevice {
        let d = device(try layout(controls))
        d.beginEditingLayout()
        XCTAssertTrue(d.editor.isEditing)
        d.editor.switchTarget(.zones)
        return d
    }

    /// Drops a light of the list at a pixel of the front picture and returns whether it was placed.
    @discardableResult
    private func drop(_ d: EnvisionProDevice, _ id: String, at p: CGPoint) -> Bool {
        d.dropZone(payload: ZoneListModel.payload(for: id), side: .front, at: p, view: natural)
    }

    private func zone(_ d: EnvisionProDevice, _ id: String) throws -> Zone {
        let l = try XCTUnwrap(d.layout)
        return l.zone(for: try XCTUnwrap(l.zoneItem(id: id)))
    }

    private func object(_ l: ControlLayout) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: encoder().encode(l)) as? [String: Any])
    }

    private func decode(_ obj: [String: Any]) throws -> ControlLayout {
        try JSONDecoder().decode(ControlLayout.self, from: JSONSerialization.data(withJSONObject: obj))
    }

    private func write(_ data: Data) throws {
        try FileManager.default.createDirectory(at: ControlLayout.userLayoutURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: ControlLayout.userLayoutURL)
    }

    private func mtime(_ url: URL) throws -> Date {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
    }

    private func assertEqual(_ a: Double, _ b: Double, _ m: String = "", line: UInt = #line) {
        XCTAssertEqual(a, b, accuracy: 1e-9, m, line: line)
    }

    // MARK: The description

    func testTheBundledDescriptionNamesTheSixLightsTheProfileReadAndTheColours() throws {
        let d = LightsDescription.bundled
        XCTAssertEqual(d.lights.map(\.id), lightIDs)
        XCTAssertEqual(d.lights.map(\.name), ["Profile light (G3)", "Light bar", "G2 light", "G4 light", "Battery light", "Mute light"])
        XCTAssertEqual(d.lights.map(\.source), [.profile, .profile, .profile, .profile, .battery, .hostMute])
        XCTAssertTrue(d.lights.allSatisfy { $0.view == .front })
        XCTAssertEqual(d.light(id: "light.mute")?.color, "#f4f4f8")
        XCTAssertEqual(d.profile?.readTarget, 9)
        XCTAssertEqual(d.profile?.readProperty, 110)
        XCTAssertEqual(d.profile?.button, "profile")
        XCTAssertEqual(d.profile?.slots.map(\.name), ["Blue", "Red", "Green"])
        XCTAssertEqual(d.profile?.slots.map(\.color), ["#3d8bff", "#ff4f4f", "#34c759"])
        XCTAssertEqual(d.batteryLevels.map(\.atLeast), [60, 25, 10, 0])
        XCTAssertEqual(d.batteryLevels.last?.blink, "fast")
        // Light ids start with `light.` and never equal a control id; the profile button is a control of the layout.
        let l = try bundled()
        XCTAssertTrue(d.lights.allSatisfy { $0.id.hasPrefix(LightsDescription.idPrefix) })
        XCTAssertTrue(Set(d.lights.map(\.id)).isDisjoint(with: Set(l.controls.map(\.id))))
        XCTAssertNotNil(l.control(id: try XCTUnwrap(d.profile?.button)))
    }

    func testTheDescriptionIsAResourceOfTheAppAndIsReadOnce() throws {
        // Next to the other bundled files, so SwiftPM and the Xcode target (which copies Sources/GDHub/Resources) both carry it.
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GDHub/Resources")
        XCTAssertTrue(FileManager.default.fileExists(atPath: resources.appendingPathComponent("envision-pro-lights.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: resources.appendingPathComponent("envision-pro-layout.json").path))
        XCTAssertFalse(LightsDescription.bundled.lights.isEmpty, "the app's resource bundle holds it")
        XCTAssertEqual(LightsDescription.bundled, LightsDescription.bundled)
    }

    func testADescriptionThatCannotBeReadLeavesWhatCanBeRead() {
        func decode(_ json: String) -> LightsDescription { LightsDescription.decode(Data(json.utf8)) }
        XCTAssertEqual(decode("[1, 2]"), .empty)
        XCTAssertEqual(decode("not json"), .empty)
        let d = decode("""
        {"lights": [
          {"id": "light.a", "name": "A", "source": "profile", "view": "front"},
          {"id": "light.a", "name": "A again", "source": "profile", "view": "front"},
          {"id": "g1", "name": "no prefix", "source": "profile", "view": "front"},
          {"id": "light.b", "name": "B", "source": "profile", "view": "nowhere"},
          {"name": "no id", "view": "front"},
          "not an object",
          {"id": "light.c", "name": "C", "source": "sparkle", "view": "back"},
          {"id": "light.d", "view": "front"}],
         "profile": {"slots": [{"name": "One", "color": "#ffffff"}, "bad", {"color": "#000000"}]},
         "battery": {"levels": [{"atLeast": 50, "color": "#00ff00"}, {"name": "no level"}]}}
        """)
        XCTAssertEqual(d.lights.map(\.id), ["light.a", "light.c", "light.d"], "duplicate, unprefixed, off-view and idless lights are left out")
        XCTAssertEqual(d.light(id: "light.a")?.name, "A")
        XCTAssertEqual(d.light(id: "light.c")?.source, .unknown("sparkle"))
        XCTAssertEqual(d.light(id: "light.d")?.name, "light.d", "a light without a name is named by its id")
        XCTAssertEqual(d.profile?.slots.count, 2)
        XCTAssertEqual(d.profile?.slots.map(\.name), ["One", "Slot 2"])
        XCTAssertEqual(d.batteryLevels.map(\.atLeast), [50])
    }

    // MARK: Fixtures, merge and writing back

    func testTheOwnersFourLayoutsDecodeAndReEncodeByteForByteAndGainNoLights() throws {
        for name in Self.fixtureNames {
            let data = try fixture(name)
            let l = try JSONDecoder().decode(ControlLayout.self, from: data)
            XCTAssertNil(l.lights, name)
            XCTAssertEqual(try encoder().encode(l), data, name)
        }
    }

    func testTheOwnersLayoutsLoadMergeAndWriteBackUnchangedOnEveryLoader() throws {
        for name in Self.fixtureNames {
            Self.wipeLayoutFiles()
            let data = try fixture(name)
            try write(data)
            let old = Date(timeIntervalSinceNow: -3600)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: ControlLayout.userLayoutURL.path)

            let loaded = try XCTUnwrap(ControlLayout.load(), name)
            XCTAssertEqual(loaded.lights?.map(\.id), lightIDs, name)
            XCTAssertTrue(loaded.lights?.allSatisfy { !$0.isPlaced && $0.validZone == nil && $0.follow == nil } ?? false, name)
            XCTAssertEqual(loaded.controls.count, 31, name)
            let from = try XCTUnwrap(ControlLayout.load(from: ControlLayout.userLayoutURL), name)
            XCTAssertEqual(from, loaded, name)
            XCTAssertEqual(loaded.writeUserLayout(), .unchanged, name)
            XCTAssertEqual(from.writeUserLayout(), .unchanged, name)
            XCTAssertEqual(try Data(contentsOf: ControlLayout.userLayoutURL), data, name)
            XCTAssertEqual(try mtime(ControlLayout.userLayoutURL), old, "loading and writing back changed the file's time: \(name)")
            XCTAssertTrue(ControlLayout.backups().isEmpty, name)
        }
    }

    func testEditLayoutThenCancelOrDoneWithoutAnEditLeavesTheFileAlone() throws {
        for name in Self.fixtureNames {
            for how in ["cancel", "done"] {
                Self.wipeLayoutFiles()
                let data = try fixture(name)
                try write(data)
                let old = Date(timeIntervalSinceNow: -3600)
                try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: ControlLayout.userLayoutURL.path)

                let d = device(try XCTUnwrap(ControlLayout.load()))
                d.beginEditingLayout()
                XCTAssertTrue(d.editor.isEditing)
                if how == "cancel" { d.cancelEditingLayout() } else { d.lockLayout() }
                XCTAssertFalse(d.editor.isEditing)

                XCTAssertEqual(try Data(contentsOf: ControlLayout.userLayoutURL), data, "\(name) \(how)")
                XCTAssertEqual(try mtime(ControlLayout.userLayoutURL), old, "\(name) \(how)")
                XCTAssertTrue(ControlLayout.backups().isEmpty, "\(name) \(how) added a backup")
                XCTAssertFalse(FileManager.default.fileExists(atPath: ControlLayout.preEditSnapshotURL.path), "\(name) \(how)")
            }
        }
    }

    func testRestoreAndResetKeepTheDescribedLightsInTheListAndTheFileUntouched() throws {
        let data = try fixture("owner-layout-follows-2026-11-28.json")
        try write(data)
        let d = device(try layout())
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("lights-restore-\(UUID().uuidString).json")
        try data.write(to: copy)
        d.restoreLayout(from: copy)
        XCTAssertEqual(d.unplacedLights.map(\.id), lightIDs, "after a restore the list of lights is full again")
        XCTAssertEqual(d.layout?.controls.count, 31)
        XCTAssertEqual(try Data(contentsOf: ControlLayout.userLayoutURL), data)
        d.resetLayout()
        XCTAssertEqual(d.unplacedLights.map(\.id), lightIDs, "after a reset too")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ControlLayout.userLayoutURL.path))
    }

    func testDecodingAloneNeverMergesAndMergingIsPureAndRepeatable() throws {
        var l = try bundled()
        l.lights = nil
        let plain = try JSONDecoder().decode(ControlLayout.self, from: try encoder().encode(l))
        XCTAssertNil(plain.lights, "init(from:) does not merge")
        let merged = plain.mergingDescribedLights(.bundled)
        XCTAssertNil(plain.lights)
        XCTAssertEqual(merged.lights?.count, 6)
        XCTAssertEqual(merged.mergingDescribedLights(.bundled), merged)
        for (i, id) in lightIDs.enumerated() {
            let light = try XCTUnwrap(merged.zoneItem(id: id))
            XCTAssertEqual(light.kind, .light)
            XCTAssertFalse(light.isPlaced)
            XCTAssertEqual(light.order, 1000 + i)
            XCTAssertEqual(light.label, LightsDescription.bundled.light(id: id)?.name)
            XCTAssertEqual(light.view, .front)
        }
        XCTAssertNil(plain.mergingDescribedLights(LightsDescription.empty).lights, "a device without lights has none")
    }

    func testMergeKeepsWhatWasPlacedTakesNamesFromTheDescriptionAndKeepsUnknownLightsOut() throws {
        var obj = try object(try bundled())
        obj["lights"] = [
            ["id": "light.bar", "view": "front", "x": 0.4, "y": 0.6, "label": "Old name", "order": 7,
             "zone": ["shape": "pill", "cx": 0.4, "cy": 0.6, "w": 0.2, "h": 0.01, "rot": 0.0]],
            ["id": "light.future", "view": "back", "x": 0.2, "y": 0.2],
        ]
        let file = try decode(obj)
        XCTAssertEqual(file.lights?.count, 2)
        let l = file.mergingDescribedLights(.bundled)
        XCTAssertEqual(l.lights?.map(\.id), lightIDs + ["light.future"], "the description's order, then what it does not know")
        let bar = try XCTUnwrap(l.zoneItem(id: "light.bar"))
        XCTAssertTrue(bar.isPlaced)
        XCTAssertEqual(bar.validZone?.shape, .pill)
        XCTAssertEqual(bar.label, "Light bar", "the name is the description's, never the file's")
        XCTAssertEqual(bar.order, 1001)
        XCTAssertEqual(l.lights?.filter { $0.isPlaced }.map(\.id), ["light.bar", "light.future"])
        // The unknown one is kept but is not a zone item: not drawn, listed, picked or selected.
        XCTAssertNil(l.zoneItem(id: "light.future"))
        XCTAssertFalse(l.zoneItems.contains { $0.id == "light.future" })
        XCTAssertFalse(l.describedLights.contains { $0.id == "light.future" })
        XCTAssertEqual(ZoneListModel.unplacedLights(l).map(\.id), lightIDs.filter { $0 != "light.bar" })
        XCTAssertFalse(ZoneDrawing.zoneDrawOrder(layout: l, side: .back, cache: [:]).contains { $0.id == "light.future" })
        XCTAssertNil(ZoneListModel.dropped("light.future", onto: .front, atFraction: (0.5, 0.5), in: l))
        // It is written back (it is placed), and what is not placed or zoned is not.
        let back = try object(l)
        let written = try XCTUnwrap(back["lights"] as? [[String: Any]])
        XCTAssertEqual(written.compactMap { $0["id"] as? String }, ["light.bar", "light.future"])
        XCTAssertTrue(written.allSatisfy { $0["label"] == nil && $0["name"] == nil && $0["order"] == nil && $0["kind"] == nil })
        XCTAssertEqual(try decode(back).mergingDescribedLights(.bundled), l)
    }

    func testBadLightEntriesAreDroppedAndTheLayoutIsKept() throws {
        var obj = try object(try bundled())
        let controls = try XCTUnwrap(obj["controls"] as? [[String: Any]])
        let controlID = try XCTUnwrap(controls.first?["id"] as? String)
        obj["lights"] = [
            ["id": "light.g2", "view": "front", "x": 0.3, "y": 0.3, "zone": ["shape": "circle", "cx": 0.3, "cy": 0.3, "r": 0.0]],
            ["id": "light.g2", "view": "front", "x": 0.9, "y": 0.9],                    // a repeated id: the first stays
            ["id": controlID, "view": "front", "x": 0.5, "y": 0.5],                      // a control's id
            ["view": "front", "x": 0.5, "y": 0.5],                                       // no id
            ["id": "light.g4", "view": "sideways", "x": 0.5, "y": 0.5],                  // a view that does not exist
            "not an object",
            ["id": "light.mute", "view": "front", "x": 0.7, "y": 0.2, "placed": true, "follow": ["of": "", "position": "none"]],
        ] as [Any]
        let l = try decode(obj).mergingDescribedLights(.bundled)
        XCTAssertEqual(l.controls.count, 31, "the layout is kept")
        XCTAssertEqual(l.lights?.map(\.id), lightIDs)
        let g2 = try XCTUnwrap(l.zoneItem(id: "light.g2"))
        XCTAssertEqual(g2.x, 0.3, "the first of two entries with one id")
        XCTAssertNil(g2.validZone, "a zone of no size is not kept")
        XCTAssertNotEqual(l.control(id: controlID)?.kind, .light)
        XCTAssertFalse(l.zoneItem(id: "light.g4")?.isPlaced ?? true, "the entry that could not be read is the merged default")
        XCTAssertNil(l.zoneItem(id: "light.mute")?.follow, "a link with no leader is not kept")
        XCTAssertTrue(l.zoneItem(id: "light.mute")?.isPlaced ?? false)
    }

    func testAControlsEntryOfKindLightMovesToTheLights() throws {
        var obj = try object(try bundled())
        var controls = try XCTUnwrap(obj["controls"] as? [[String: Any]])
        controls.append(["id": "light.profile", "label": "Stray", "kind": "light", "order": 3, "view": "front", "x": 0.4, "y": 0.4, "placed": true])
        obj["controls"] = controls
        let l = try decode(obj)
        XCTAssertEqual(l.controls.count, 31)
        XCTAssertFalse(l.controls.contains { $0.kind == .light })
        XCTAssertEqual(l.lights?.map(\.id), ["light.profile"])
        XCTAssertTrue(try XCTUnwrap(l.lights?.first).isPlaced)
        let enc = try object(l.mergingDescribedLights(.bundled))
        XCTAssertFalse((try XCTUnwrap(enc["controls"] as? [[String: Any]])).contains { $0["kind"] as? String == "light" })
    }

    // MARK: Round trip

    /// Lights as an owner could have left them: a placed pill, a placed circle that follows a button, a placed polygon that
    /// follows a light, one sent back to the list (it keeps its zone), and the rest untouched.
    private func richLayout() throws -> ControlLayout {
        var l = try layout([button("a", x: 0.3, y: 0.3, zone: .circle(cx: 0.3, cy: 0.3, r: 0.03)),
                            button("b", x: 0.5, y: 0.5, zone: .pill(cx: 0.5, cy: 0.5, w: 0.1, h: 0.03, rot: 0.2), order: 2)])
        l.updateZoneItem("light.profile") { $0.placed = nil; $0.x = 0.4; $0.y = 0.7; $0.zone = .pill(cx: 0.4, cy: 0.7, w: 0.06, h: 0.012) }
        l.updateZoneItem("light.g2") { $0.placed = nil; $0.zone = .circle(cx: 0.3, cy: 0.3, r: 0.03)
            $0.follow = ZoneFollow(of: "a", position: .both, anchor: [0.3, 0.3]) }
        l.updateZoneItem("light.g4") { $0.placed = nil; $0.zone = .polygon([[0.6, 0.6], [0.7, 0.6], [0.7, 0.7], [0.6, 0.65]])
            $0.follow = ZoneFollow(of: "light.profile", position: .off) }
        l.updateZoneItem("light.bar") { $0.placed = false; $0.zone = .pill(cx: 0.2, cy: 0.2, w: 0.2, h: 0.01) }
        return l
    }

    func testALayoutWithLightsRoundTripsAndTheControlsNeverHoldOne() throws {
        let l = try richLayout()
        let bytes = try encoder().encode(l)
        let back = try JSONDecoder().decode(ControlLayout.self, from: bytes)
        XCTAssertEqual(back.mergingDescribedLights(.bundled), l)
        XCTAssertEqual(try encoder().encode(back), bytes, "written again it is the same file")
        // Four lights are written; the untouched two (battery, mute) are the merged default and stay out.
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let written = try XCTUnwrap(obj["lights"] as? [[String: Any]])
        XCTAssertEqual(written.compactMap { $0["id"] as? String }, ["light.profile", "light.bar", "light.g2", "light.g4"])
        let controls = try XCTUnwrap(obj["controls"] as? [[String: Any]])
        XCTAssertFalse(controls.contains { $0["kind"] as? String == "light" })
        XCTAssertFalse(controls.contains { ($0["id"] as? String)?.hasPrefix("light.") == true })
        XCTAssertEqual(back.zoneItem(id: "light.g2")?.follow?.of, "a")
        XCTAssertEqual(back.zoneItem(id: "light.g4")?.follow?.of, "light.profile")
        XCTAssertEqual(back.zoneItem(id: "light.g4")?.validZone?.shape, .polygon)
        XCTAssertEqual(back.zoneItem(id: "light.bar")?.isPlaced, false)
        XCTAssertNotNil(back.zoneItem(id: "light.bar")?.validZone, "a light sent back to the list keeps its zone")
        // Through the file and the loader.
        try write(bytes)
        XCTAssertEqual(ControlLayout.load(), l)
        XCTAssertEqual(l.writeUserLayout(), .unchanged)
    }

    func testAnOlderBuildReadsAFileWithLightsAndLosesOnlyThePlacements() throws {
        // What the build before lights decodes: a strict Kind with three cases and the keys it knew.
        enum OldKind: String, Decodable { case button, stick, trigger }
        struct OldControl: Decodable { var id: String; var label: String; var kind: OldKind; var order: Int; var view: String; var x: Double; var y: Double }
        struct OldLayout: Decodable {
            var device: String
            var usb: ControlLayout.USB
            var images: ControlLayout.Images
            var defaultHotspotRadius: Double
            var controls: [OldControl]
        }
        let l = try richLayout()
        let bytes = try encoder().encode(l)
        XCTAssertTrue(String(decoding: bytes, as: UTF8.self).contains("\"lights\""))
        let old = try JSONDecoder().decode(OldLayout.self, from: bytes)
        XCTAssertEqual(old.controls.map(\.id), l.controls.map(\.id))
        XCTAssertEqual(old.controls.map(\.order), l.controls.map(\.order))
        XCTAssertEqual(old.device, l.device)
    }

    // MARK: Button consumers see no light

    func testButtonConsumersSeeNoLight() throws {
        let l = try bundled()
        XCTAssertEqual(l.controls.count, 31)
        XCTAssertEqual(l.lights?.count, 6)
        XCTAssertFalse(l.controls.contains { $0.kind == .light })
        XCTAssertFalse(l.controlsByOrder.contains { $0.isLight })
        XCTAssertNil(l.control(id: "light.profile"))
        let full = try XCTUnwrap(DevBuiltins.generate(layout: l).first { $0.id == "full" })
        XCTAssertEqual(full.steps.count, 32, "Full check: the hands-off step and one per control")
        XCTAssertFalse(full.steps.contains { $0.controls.contains { $0.hasPrefix("light.") } })

        let d = device(l)
        d.startGuidedLearn()
        XCTAssertEqual(d.learn?.progress.total, 31, "Learn all lists no light")
        d.cancelLearn()
        XCTAssertTrue(d.unplacedControls.isEmpty)
        XCTAssertEqual(d.unplacedLights.count, 6, "lights wait in their own list")
        XCTAssertFalse(ZoneListModel.unplaced(l).contains { $0.isLight })
    }

    func testPlacedLightsAreNeverTooCloseNeverHotspotsAndNeverInTheLiveDrawOrder() throws {
        var l = try layout([button("a", x: 0.5, y: 0.5, zone: .circle(cx: 0.5, cy: 0.5, r: 0.05))])
        // A light across the edge of the button's circle, and two lights across each other.
        l.updateZoneItem("light.profile") { $0.placed = nil; $0.zone = .pill(cx: 0.55, cy: 0.5, w: 0.1, h: 0.02) }
        l.updateZoneItem("light.bar") { $0.placed = nil; $0.zone = .pill(cx: 0.57, cy: 0.5, w: 0.1, h: 0.02) }
        let geo = ZoneGeometry.cache(for: l)
        XCTAssertNotNil(geo["light.profile"], "the geometry cache holds the lights")
        XCTAssertTrue(geo["light.profile"]!.overlaps(geo["a"]!))
        XCTAssertTrue(ZoneOverlap.tooClose(l, geometry: geo).isEmpty)
        XCTAssertEqual(ZoneDrawing.drawOrder(layout: l, side: .front, cache: geo).map(\.id), ["a"])
        let order = ZoneDrawing.zoneDrawOrder(layout: l, side: .front, cache: geo).map(\.id)
        XCTAssertEqual(Set(order), ["a", "light.profile", "light.bar"])
        XCTAssertEqual(order.first, "a", "the largest zone first, so a light is on top and wins a click")
        XCTAssertEqual(ZoneEditModel.pick(at: CGPoint(x: 0.51 * W, y: 0.5 * H), side: .front, layout: l, cache: geo), "light.profile")
    }

    // MARK: Zone machinery on lights (the device's API)

    func testDroppingALightFromTheListPlacesItAsAThinPillAndIsOneUndoStep() throws {
        let d = try zonesDevice([button("a", zone: .circle(cx: 0.1, cy: 0.1, r: 0.03))])
        XCTAssertEqual(d.unplacedLights.count, 6)
        let before = d.layout
        XCTAssertTrue(drop(d, "light.profile", at: CGPoint(x: 201, y: 240)))
        XCTAssertEqual(d.editor.zoneSelection, ["light.profile"])
        XCTAssertEqual(d.editor.undoStack.count, 1)
        let light = try XCTUnwrap(d.layout?.zoneItem(id: "light.profile"))
        XCTAssertTrue(light.isPlaced)
        XCTAssertEqual(light.view, .front)
        assertEqual(light.x, 0.3); assertEqual(light.y, 0.5)
        let z = try XCTUnwrap(light.zone)
        XCTAssertEqual(z.shape, .pill)
        assertEqual(z.w, 0.06); assertEqual(z.h, 0.012); assertEqual(z.cx, 0.3); assertEqual(z.cy, 0.5); assertEqual(z.rot, 0)
        XCTAssertNil(light.labelX); XCTAssertNil(light.labelY); XCTAssertNil(light.labelAnchor); XCTAssertNil(light.leader)
        XCTAssertEqual(d.unplacedLights.count, 5)
        XCTAssertEqual(d.selectedZoneControl?.id, "light.profile")
        XCTAssertEqual(d.zoneGeometry["light.profile"]?.zone, z, "the geometry cache has it")
        // Placed already, a stray id and an id of a button are not dropped again.
        XCTAssertFalse(drop(d, "light.profile", at: CGPoint(x: 100, y: 100)))
        XCTAssertFalse(drop(d, "light.nothing", at: CGPoint(x: 100, y: 100)))
        XCTAssertFalse(drop(d, "a", at: CGPoint(x: 100, y: 100)))
        d.undoEdit()
        XCTAssertEqual(d.layout, before)
        XCTAssertEqual(d.unplacedLights.count, 6)
    }

    func testAPlacedLightIsPickedMovedAndResizedLikeAnyZone() throws {
        let d = try zonesDevice()
        drop(d, "light.profile", at: CGPoint(x: 201, y: 240))
        d.selectZone(nil)
        d.editor.closeUndoBurst()
        let steps = d.editor.undoStack.count

        // Move: a press on it picks it, a drag moves it, one step on release.
        d.zonePress(at: CGPoint(x: 201, y: 240), side: .front, view: natural)
        XCTAssertEqual(d.editor.zoneSelection, ["light.profile"])
        d.zoneDragged(to: CGPoint(x: 301, y: 290), side: .front, view: natural)
        XCTAssertEqual(d.editor.liveZone?.id, "light.profile")
        d.zoneReleased(at: CGPoint(x: 301, y: 290), side: .front, view: natural)
        XCTAssertEqual(d.editor.undoStack.count, steps + 1)
        var z = try zone(d, "light.profile")
        assertEqual(z.cx, 0.3 + 100 / W); assertEqual(z.cy, 0.5 + 50 / H); assertEqual(z.w, 0.06)

        // Resize: the length handle at the end of the long axis, dragged 20 pixels out, makes it 20 px longer each way.
        let g = try XCTUnwrap(d.selectedZoneGeometry)
        let length = try XCTUnwrap(ZoneEditModel.handlePositions(of: g, turnGap: Double(ZoneEditModel.Metrics.turnGap))[.length])
        d.zonePress(at: length, side: .front, view: natural)
        d.zoneDragged(to: CGPoint(x: length.x + 20, y: length.y), side: .front, view: natural)
        d.zoneReleased(at: CGPoint(x: length.x + 20, y: length.y), side: .front, view: natural)
        XCTAssertEqual(d.editor.undoStack.count, steps + 2)
        z = try zone(d, "light.profile")
        XCTAssertEqual(z.w, 0.06 + 40 / W, accuracy: 1e-9)

        // Turn: the handle above it, dragged to the right of the centre, turns it a quarter.
        let g2 = try XCTUnwrap(d.selectedZoneGeometry)
        let turn = try XCTUnwrap(ZoneEditModel.handlePositions(of: g2, turnGap: Double(ZoneEditModel.Metrics.turnGap))[.turn])
        let c = g2.centre
        d.zonePress(at: turn, side: .front, view: natural)
        d.zoneDragged(to: CGPoint(x: c.x + 60, y: c.y), side: .front, view: natural)
        d.zoneReleased(at: CGPoint(x: c.x + 60, y: c.y), side: .front, view: natural)
        XCTAssertEqual(try zone(d, "light.profile").rot, .pi / 2, accuracy: 1e-6)

        d.undoEdit(); d.undoEdit(); d.undoEdit()
        z = try zone(d, "light.profile")
        assertEqual(z.cx, 0.3); assertEqual(z.cy, 0.5); assertEqual(z.w, 0.06); assertEqual(z.rot, 0)
    }

    func testAMarqueeSelectsLightsWithButtonsAndAShapeChangeWorks() throws {
        let d = try zonesDevice([button("a", x: 0.5, y: 0.5, zone: .circle(cx: 0.5, cy: 0.5, r: 0.03))])
        drop(d, "light.g2", at: CGPoint(x: 0.5 * W + 60, y: 0.5 * H))
        d.selectZone(nil)
        let touching = d.zonesTouching(CGRect(x: 0, y: 0, width: W, height: H), side: .front, view: natural)
        XCTAssertEqual(Set(touching), ["a", "light.g2"])
        d.zonePress(at: CGPoint(x: 5, y: 5), side: .front, view: natural)
        d.zoneDragged(to: CGPoint(x: 660, y: 470), side: .front, view: natural)
        d.zoneReleased(at: CGPoint(x: 660, y: 470), side: .front, view: natural)
        XCTAssertEqual(Set(d.selectedZoneIDs), ["a", "light.g2"])
        XCTAssertEqual(d.selectedZoneControls.map(\.id).sorted(), ["a", "light.g2"])

        d.selectZone("light.g2")
        d.setZoneShape(.rect)
        XCTAssertEqual(try zone(d, "light.g2").shape, .rect)
        d.setZoneShape(.circle)
        XCTAssertEqual(try zone(d, "light.g2").shape, .circle)
        d.undoEdit(); d.undoEdit()
        XCTAssertEqual(try zone(d, "light.g2").shape, .pill)
    }

    func testPolygonPointsAddAndRemoveOnALight() throws {
        let d = try zonesDevice()
        drop(d, "light.bar", at: CGPoint(x: 300, y: 300))
        d.setZoneShape(.polygon)
        XCTAssertEqual(try zone(d, "light.bar").pts.count, 5)
        XCTAssertTrue(d.insertPoint(after: 0))
        XCTAssertEqual(try zone(d, "light.bar").pts.count, 6)
        d.selectPoint(2)
        XCTAssertTrue(d.canRemoveSelectedPoint)
        XCTAssertTrue(d.removeSelectedPoint())
        XCTAssertEqual(try zone(d, "light.bar").pts.count, 5)
        // Redraw outline: click the corners, close on the first.
        d.beginRedraw()
        for p in [CGPoint(x: 100, y: 100), CGPoint(x: 160, y: 100), CGPoint(x: 160, y: 130)] { d.redrawClick(atPixel: p, scale: 1) }
        d.redrawClick(atPixel: CGPoint(x: 101, y: 101), scale: 1)
        XCTAssertNil(d.editor.redraw)
        XCTAssertEqual(try zone(d, "light.bar").pts.count, 3)
        d.undoEdit()
        XCTAssertEqual(try zone(d, "light.bar").pts.count, 5)
    }

    func testResetZoneReturnsALightToItsDefaultPillAndSendingItBackKeepsItsZone() throws {
        let d = try zonesDevice()
        drop(d, "light.profile", at: CGPoint(x: 201, y: 240))
        XCTAssertFalse(ZoneListModel.canReset(try XCTUnwrap(d.selectedZoneControl)), "already the default pill")
        d.resetSelectedZone()
        XCTAssertEqual(d.editor.undoStack.count, 1, "nothing to reset: no step")
        d.setZoneShape(.circle)
        d.commitZone(.rect(cx: 0.6, cy: 0.6, w: 0.2, h: 0.1), for: "light.profile")
        XCTAssertTrue(ZoneListModel.canReset(try XCTUnwrap(d.selectedZoneControl)))
        d.resetSelectedZone()
        let z = try zone(d, "light.profile")
        XCTAssertEqual(z, .pill(cx: 201 / W, cy: 0.5, w: 0.06, h: 0.012), "the default pill at the light's own place")
        d.undoEdit()
        XCTAssertEqual(try zone(d, "light.profile").shape, .rect)

        // Back to the list: off the view, zone kept, in the lights' list and not in the buttons'.
        d.selectZone("light.profile")
        d.sendSelectedZoneBackToList()
        let light = try XCTUnwrap(d.layout?.zoneItem(id: "light.profile"))
        XCTAssertFalse(light.isPlaced)
        XCTAssertNotNil(light.zone)
        XCTAssertTrue(d.unplacedLights.contains { $0.id == "light.profile" })
        XCTAssertFalse(d.unplacedControls.contains { $0.id == "light.profile" })
        XCTAssertTrue(d.selectedZoneIDs.isEmpty)
        d.undoEdit()
        XCTAssertTrue(try XCTUnwrap(d.layout?.zoneItem(id: "light.profile")).isPlaced)
    }

    func testALightFollowsALightAndAButtonAndAButtonLeaderMovesItsLightFollower() throws {
        let d = try zonesDevice([button("a", x: 0.3, y: 0.3, zone: .circle(cx: 0.3, cy: 0.3, r: 0.03))])
        drop(d, "light.profile", at: CGPoint(x: 0.2 * W, y: 0.7 * H))
        drop(d, "light.g2", at: CGPoint(x: 0.7 * W, y: 0.7 * H))
        drop(d, "light.g4", at: CGPoint(x: 0.5 * W, y: 0.9 * H))

        // Light -> light, mirrored across the picture's middle line: the follower takes the leader's shape and the mirror place.
        XCTAssertTrue(d.follow("light.g2", leader: "light.profile", mirrorV: "front.middle", position: .horizontal))
        XCTAssertEqual(d.layout?.zoneItem(id: "light.g2")?.follow?.of, "light.profile")
        assertEqual(try zone(d, "light.g2").cx, 0.8)
        d.commitZone(.pill(cx: 0.25, cy: 0.7, w: 0.08, h: 0.02, rot: 0.3), for: "light.profile")
        assertEqual(try zone(d, "light.g2").cx, 0.75)
        assertEqual(try zone(d, "light.g2").w, 0.08)
        assertEqual(try zone(d, "light.g2").rot, -0.3, "mirrored left to right: the turn is negated")

        // Light -> button, keeping its distance: a button leader's move and resize reach the light.
        XCTAssertTrue(d.follow("light.g4", leader: "a", position: .both))
        XCTAssertEqual(try zone(d, "light.g4").shape, .circle)
        assertEqual(try zone(d, "light.g4").cx, 0.5)
        d.commitZone(.circle(cx: 0.35, cy: 0.32, r: 0.05), for: "a")
        let g4 = try zone(d, "light.g4")
        assertEqual(g4.cx, 0.55); assertEqual(g4.cy, 0.9 + 0.02); assertEqual(g4.r, 0.05)
        XCTAssertEqual(d.layout?.followers(of: "a").map(\.id), ["light.g4"])
        XCTAssertEqual(d.followedByText(for: "a"), "Followed by G4 light")
        XCTAssertEqual(d.followSummary(for: "light.g2"), "Follows Profile light (G3), mirrored \u{2194} across Middle, position horizontal")

        // The live drag of the button shows its light follower too.
        d.setLive("a", .circle(cx: 0.4, cy: 0.3, r: 0.05))
        XCTAssertEqual(Set(d.editor.liveZones.keys), ["a", "light.g4"])
        d.clearLive()

        // Unlink keeps the zone and frees it; one step; Undo links again.
        d.unlink("light.g4")
        XCTAssertNil(d.layout?.zoneItem(id: "light.g4")?.follow)
        assertEqual(try zone(d, "light.g4").r, 0.05)
        d.undoEdit()
        XCTAssertNotNil(d.layout?.zoneItem(id: "light.g4")?.follow)
    }

    func testAButtonNeverFollowsALight() throws {
        let d = try zonesDevice([button("a", x: 0.3, y: 0.3, zone: .circle(cx: 0.3, cy: 0.3, r: 0.03)),
                                 button("b", x: 0.6, y: 0.3, zone: .circle(cx: 0.6, cy: 0.3, r: 0.03), order: 2)])
        drop(d, "light.profile", at: CGPoint(x: 0.2 * W, y: 0.7 * H))
        drop(d, "light.bar", at: CGPoint(x: 0.5 * W, y: 0.7 * H))
        let l = try XCTUnwrap(d.layout)
        XCTAssertFalse(l.canFollow("a", leader: "light.profile"))
        XCTAssertTrue(l.canFollow("light.profile", leader: "a"))
        XCTAssertTrue(l.canFollow("light.bar", leader: "light.profile"))
        XCTAssertEqual(l.followCandidates(for: "a").map(\.id), ["b"], "a button is offered buttons only")
        XCTAssertEqual(Set(l.followCandidates(for: "light.bar").map(\.id)), ["a", "b", "light.profile"])
        XCTAssertFalse(d.follow("a", leader: "light.profile"))
        XCTAssertNil(d.layout?.control(id: "a")?.follow)
        var m = l
        XCTAssertFalse(m.setFollow("a", leader: "light.profile"))
        // Follow the first selected: the button is refused, the light is linked.
        d.setZoneSelection(["light.profile", "a", "light.bar"])
        let refused = d.followFirstSelected()
        XCTAssertEqual(refused, ["a"])
        XCTAssertEqual(d.layout?.zoneItem(id: "light.bar")?.follow?.of, "light.profile")
        XCTAssertEqual(d.followLeaderChoices(for: "a").map(\.id), ["b"])
        // Loops between lights are refused as for buttons.
        XCTAssertFalse(d.follow("light.profile", leader: "light.bar"))
    }

    func testALinkFromAButtonToALightOrInALoopIsDroppedOnReading() throws {
        var l = try richLayout()
        l.updateZoneItem("light.bar") { $0.placed = nil; $0.zone = .circle(cx: 0.5, cy: 0.5, r: 0.02) }
        var obj = try object(l)
        var controls = try XCTUnwrap(obj["controls"] as? [[String: Any]])
        controls[0]["follow"] = ["of": "light.profile", "position": "none"]          // a button following a light
        obj["controls"] = controls
        var lights = try XCTUnwrap(obj["lights"] as? [[String: Any]])
        for i in lights.indices {
            if lights[i]["id"] as? String == "light.profile" { lights[i]["follow"] = ["of": "light.g4", "position": "none"] }   // g4 follows profile: a loop
        }
        obj["lights"] = lights
        let read = try decode(obj)
        XCTAssertNil(read.controls[0].follow, "a button never follows a light")
        XCTAssertNil(read.zoneItem(id: "light.profile")?.follow)
        XCTAssertNil(read.zoneItem(id: "light.g4")?.follow, "both ends of a loop between lights are let go")
        XCTAssertEqual(read.zoneItem(id: "light.g2")?.follow?.of, "a", "a light following a button is kept")
    }

    func testAlignWorksOnALightAndAButtonTogether() throws {
        let d = try zonesDevice([button("a", x: 0.3, y: 0.3, zone: .circle(cx: 0.3, cy: 0.3, r: 0.03))])
        drop(d, "light.profile", at: CGPoint(x: 0.6 * W, y: 0.7 * H))
        d.setZoneSelection(["a", "light.profile"])
        XCTAssertTrue(d.canAlignZones(.centresRow))
        let steps = d.editor.undoStack.count
        _ = d.alignSelectedZones(.centresRow)
        assertEqual(try zone(d, "light.profile").cy, 0.3)
        assertEqual(try zone(d, "light.profile").cx, 0.6, "only the row moved")
        XCTAssertEqual(d.editor.undoStack.count, steps + 1)
        _ = d.alignZones(["light.profile", "a"], .leftEdges)
        XCTAssertEqual(d.zoneGeometry["a"]?.box.minX ?? -1, d.zoneGeometry["light.profile"]?.box.minX ?? -2, accuracy: 1e-6)
        _ = d.alignZones(["a", "light.profile"], .sameSize)
        XCTAssertEqual(try zone(d, "light.profile").shape, .circle)
        assertEqual(try zone(d, "light.profile").r, 0.03)
        d.undoEdit(); d.undoEdit(); d.undoEdit()
        let back = try zone(d, "light.profile")
        XCTAssertEqual(back.shape, .pill)
        assertEqual(back.cx, 0.6); assertEqual(back.cy, 0.7); assertEqual(back.w, 0.06)
    }

    func testANonFiniteZoneNeverReachesALight() throws {
        let d = try zonesDevice()
        drop(d, "light.profile", at: CGPoint(x: 201, y: 240))
        let before = try zone(d, "light.profile")
        XCTAssertTrue(d.setZone(.circle(cx: .nan, cy: 0.5, r: 0.1), for: "light.profile"))
        XCTAssertEqual(try zone(d, "light.profile"), before)
        XCTAssertFalse(d.setZone(.circle(cx: 0.5, cy: 0.5, r: 0.1), for: "light.unknown"))
    }

    // MARK: A light written to the file by Done

    func testDoneAfterPlacingALightWritesOnlyThatLightAndLoadsBackPlaced() throws {
        let data = try fixture("owner-layout-follows-2026-11-28.json")
        try write(data)
        let d = device(try XCTUnwrap(ControlLayout.load()))
        d.beginEditingLayout()
        d.editor.switchTarget(.zones)
        XCTAssertTrue(drop(d, "light.g2", at: CGPoint(x: 300, y: 300)))
        d.lockLayout()
        let written = try Data(contentsOf: ControlLayout.userLayoutURL)
        XCTAssertNotEqual(written, data)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: written) as? [String: Any])
        let lights = try XCTUnwrap(obj["lights"] as? [[String: Any]])
        XCTAssertEqual(lights.count, 1)
        XCTAssertEqual(lights[0]["id"] as? String, "light.g2")
        XCTAssertNotNil(lights[0]["zone"])
        XCTAssertEqual(ControlLayout.backups().count, 1, "the file as it was before the edit")
        let back = try XCTUnwrap(ControlLayout.load())
        XCTAssertTrue(try XCTUnwrap(back.zoneItem(id: "light.g2")).isPlaced)
        XCTAssertEqual(ZoneListModel.unplacedLights(back).count, 5)
    }
}
