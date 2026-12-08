import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// O7f of docs/plans/omega-plan.md (mockup E v2, "Making shifters and zones"): the zone editor. Start from 2 / 3 / 4 / 6 / 8 / 9, ＋ Add zone (drag on the
/// pad where no zone is), Delete zone, drag an edge to resize, click a zone for the pick menu (the shared presenter's, through the editor as its host),
/// zones may not overlap and the words say so; every change is saved at once into the active profile. The Shifter ▸ menu has TrackPad Shifter, and a
/// TrackPad Shifter's menu has Edit its zones… and Show zones on screen.
@MainActor
final class TrackpadZoneEditorTests: XCTestCase {
    private var dir: URL!
    private var suite: UserDefaults!
    private var windows: [NSWindow] = []
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let layout = ControlLayout.loadBundled(forDevice: "omega")!
    private let q = KeyChord.key(20)!, e = KeyChord.key(8)!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-zones-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        suite = UserDefaults(suiteName: "gdhub-zones-\(UUID().uuidString)")!
    }

    override func tearDown() {
        for w in windows { w.contentView = nil }
        windows = []
        try? FileManager.default.removeItem(at: dir)
    }

    private var files: DeviceFiles { DeviceFiles.device("omega").inFolder(dir) }
    private var library: ProfilesStore { ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")) }
    private func stores() -> ListedMappingStores {
        ListedMappingStores(files: files, mapping: MappingStore(files: files), profiles: library, state: .forDevice(files))
    }
    private func model() -> ListedMappingModel { ListedMappingModel(description: omega, layout: layout, stores: stores()) }
    private func control(_ id: String) -> ControlLayout.Control { layout.control(id: id)! }
    private func saved() -> Profile? { library.load()?.profiles.first { $0.device == "omega" } }

    // MARK: The menu

    private func menu(_ id: String, mapping: ControlMapping = .default, zoneCount: Int? = nil, showOnScreen: Bool = true, layer: Int = 0,
                      trackpadShifters: Bool = true) -> [RemapMenuItemSpec] {
        let roles = ListedControlRoles(description: omega, layout: layout)
        var m = ListedRemapMenuModel(control: control(id), role: roles.role(of: id)!, mapping: mapping, names: omega.padButtonNames,
                                     ownFunctionKey: roles.ownFunctionKeys[id])
        m.shifters = 8; m.trackpadShifters = trackpadShifters; m.zoneCount = zoneCount; m.showZonesOnScreen = showOnScreen; m.layer = layer
        return m.itemSpecs()
    }

    func testShifterHasTrackPadShifterAfterASeparatorAndOnlyWhereTheControllerHasThem() {
        let shifter = menu("a").first { $0.title == "Shifter" }!
        let titles = Array(shifter.children.map(\.title).prefix(8))
        let expected: [String] = (1...8).map { "Button Shifter \($0)" }
        XCTAssertEqual(titles, expected)
        XCTAssertEqual(shifter.children[8].kind, .separator)
        XCTAssertEqual(shifter.children.last?.title, "TrackPad Shifter")
        XCTAssertEqual(shifter.children.last?.pick, .output(.trackpadShifter))
        XCTAssertEqual(shifter.children.last?.isOn, false)
        XCTAssertNil(menu("a", trackpadShifters: false).first { $0.title == "Shifter" }!.children.first { $0.title == "TrackPad Shifter" })
        XCTAssertEqual(menu("a").filter { $0.title == "Edit its zones…" }.count, 0, "a button that is not a TrackPad Shifter has no zones to edit")
    }

    func testATrackPadShiftersMenuHasItsZonesAndTheStripSettingAndTheShifterRowIsTicked() {
        var m = ControlMapping.default
        m.outputs = ["y": .trackpadShifter]
        let specs = menu("y", mapping: m, zoneCount: 6)
        let shifter = specs.first { $0.title == "Shifter" }!
        XCTAssertTrue(shifter.isOn)
        XCTAssertEqual(shifter.detail, .text("⇧▭"), "the label's symbol is the row's grey detail")
        XCTAssertEqual(shifter.children.last?.isOn, true)
        let edit = specs.first { $0.title == "Edit its zones…" }!
        XCTAssertEqual(edit.pick, .editZones)
        XCTAssertEqual(edit.tags, ["6 zones"])
        let show = specs.first { $0.title == "Show zones on screen" }!
        XCTAssertEqual(show.isOn, true, "on by default")
        XCTAssertEqual(show.pick, .zoneStrip(false), "choosing it turns it off")
        XCTAssertEqual(menu("y", mapping: m, zoneCount: 1).first { $0.title == "Edit its zones…" }!.tags, ["1 zone"])
        XCTAssertEqual(menu("y", mapping: m, zoneCount: 0).first { $0.title == "Edit its zones…" }!.tags, ["no zones yet"])
        let off = menu("y", mapping: m, zoneCount: 2, showOnScreen: false).first { $0.title == "Show zones on screen" }!
        XCTAssertEqual(off.isOn, false)
        XCTAssertEqual(off.pick, .zoneStrip(true))
        XCTAssertEqual(specs.last?.pick, .reset, "As the controller sends it takes the role away")
    }

    func testInALayerATrackPadShifterOnlyGetsANoteAndNoOtherMenuHasTheRows() {
        var m = ControlMapping.default
        m.outputs = ["y": .trackpadShifter]
        let specs = menu("y", mapping: m, zoneCount: 2, layer: 1)
        XCTAssertEqual(specs.first?.kind, .header)
        XCTAssertTrue(specs.contains { $0.kind == .footer && $0.title.contains("TrackPad Shifter, in every layer") })
        XCTAssertFalse(specs.contains { $0.title == "Edit its zones…" })
        XCTAssertFalse(menu("a", layer: 1).contains { $0.title == "Shifter" }, "no Shifter ▸ in a layer")
        XCTAssertFalse(menu("left_stick").contains { $0.title == "Edit its zones…" })
        var withPad = ControlMapping.default
        withPad.ownDefaults = omega.ownDefaultOutputs
        XCTAssertFalse(menu("touchpad_left", mapping: withPad).contains { $0.title == "Shifter" || $0.title == "Edit its zones…" }, "never on the touchpad's halves")
    }

    func testAZonesMenuIsTheButtonsPicksWithNoShifterAndNoReset() {
        let specs = TrackpadZoneMenuModel(zone: 2, pick: .key(q), names: omega.padButtonNames).itemSpecs()
        XCTAssertEqual(specs.first?.title, "Zone 3 sends")
        XCTAssertEqual(specs.filter { $0.kind == .submenu }.map(\.title), ["Controller", "Keyboard", "Mouse", "Media"])
        XCTAssertEqual(specs.last?.title, "Nothing")
        XCTAssertEqual(specs.last?.isOn, false)
        XCTAssertFalse(specs.contains { $0.kind == .reset }, "a zone has no \"as the controller sends it\"")
        let keyboard = specs.first { $0.title == "Keyboard" }!
        XCTAssertTrue(keyboard.isOn)
        XCTAssertTrue(keyboard.children.contains { $0.pick == .chooseKey && $0.title == "Choose on the keyboard…" }, "the keyboard's own entry, as a button's")
        XCTAssertEqual(keyboard.children.first?.pick, .output(.key(q)), "the current key, ticked")
        let controller = specs.first { $0.title == "Controller" }!
        XCTAssertTrue(controller.children.contains { $0.pick == .output(.pad(.a)) })
        XCTAssertFalse(specs.contains { $0.kind == .warning })
        XCTAssertTrue(TrackpadZoneMenuModel(zone: 0, pick: .nothing, names: omega.padButtonNames, keysAllowed: false).itemSpecs().contains { $0.kind == .warning },
                      "the warning about macOS's OK is the button menu's")
        XCTAssertEqual(TrackpadZoneMenuModel(zone: 0, pick: .nothing, names: omega.padButtonNames).itemSpecs().last?.isOn, true)
    }

    func testTheLabelsOfAZonesPick() {
        let n = omega.padButtonNames
        XCTAssertEqual(TrackpadZoneLabels.text(.key(q), names: n), "Q")
        XCTAssertEqual(TrackpadZoneLabels.text(.key(KeyChord(page: KeyChord.consumerPage, usage: 0xE9)!), names: n), "Volume up")
        XCTAssertEqual(TrackpadZoneLabels.text(.nothing, names: n), "⊘")
        XCTAssertEqual(TrackpadZoneLabels.text(.mouse(.left), names: n), "Left click")
        XCTAssertEqual(TrackpadZoneLabels.text(.pad(.a), names: n), n.short(.a))
        XCTAssertEqual(TrackpadZoneLabels.name(zone: 0), "Zone 1")
        XCTAssertEqual(TrackpadZoneLabels.controlID(zone: 4), "zone5")
        XCTAssertEqual(TrackpadZoneLabels.zone(ofControlID: "zone5"), 4)
        XCTAssertNil(TrackpadZoneLabels.zone(ofControlID: "zone0"))
        XCTAssertNil(TrackpadZoneLabels.zone(ofControlID: "a"))
    }

    // MARK: The editor model

    private func editor(_ zones: [TrackpadZone] = [], saves: UnsafeMutablePointer<[TrackpadZoneSet]>? = nil) -> TrackpadZoneEditor {
        TrackpadZoneEditor(control: "sax_left", controlLabel: "Side button left", profileName: "WoW", zoneSet: TrackpadZoneSet(zones: zones), names: omega.padButtonNames) { set in
            saves?.pointee.append(set)
        }
    }

    func testTheEditorIsNamedAndStartsFromAGrid() {
        var saves: [TrackpadZoneSet] = []
        let ed = editor(saves: &saves)
        XCTAssertEqual(ed.title, "Zone editor · Side button left · profile WoW")
        XCTAssertTrue(ed.message.contains("No zones yet"))
        for n in [2, 3, 4, 6, 8, 9] {
            ed.startFrom(zones: n)
            XCTAssertEqual(ed.zones.count, n)
            XCTAssertEqual(saves.last?.zones.count, n, "saved at once")
        }
        XCTAssertEqual(ed.message, "9 zones, in a grid. Click one to choose what it sends.")
        let before = ed.zones
        ed.startFrom(zones: 5)
        XCTAssertEqual(ed.zones, before, "no such grid")
    }

    func testAddingAZoneByDraggingWhereNoZoneIsAndRefusalsInWords() {
        var saves: [TrackpadZoneSet] = []
        let ed = editor([TrackpadZone(x: 0, y: 0, w: 0.5, h: 1)], saves: &saves)
        ed.beginAdd()
        XCTAssertEqual(ed.tool, .add)
        XCTAssertEqual(ed.message, "Drag on the pad to draw a new zone (where no zone is).")
        // Starting on a zone is refused in words.
        ed.beginDraft(atX: 0.2, y: 0.5)
        XCTAssertNil(ed.draft)
        XCTAssertEqual(ed.message, "There is a zone there already: start where no zone is.")
        // A drag that runs into one is refused as an overlap, in words, and the tool stays.
        ed.beginDraft(atX: 0.9, y: 0.1)
        ed.updateDraft(toX: 0.4, y: 0.6)
        XCTAssertNotNil(ed.draft)
        ed.endDraft()
        XCTAssertEqual(ed.zones.count, 1)
        XCTAssertEqual(ed.message, TrackpadZoneRefusal.overlaps.words)
        XCTAssertTrue(ed.message.contains("may not overlap"))
        XCTAssertEqual(ed.tool, .add)
        // Too small.
        ed.beginDraft(atX: 0.6, y: 0.1); ed.updateDraft(toX: 0.62, y: 0.12); ed.endDraft()
        XCTAssertEqual(ed.message, TrackpadZoneRefusal.tooSmall.words)
        XCTAssertEqual(ed.zones.count, 1)
        XCTAssertTrue(saves.isEmpty, "a refusal saves nothing")
        // A good one.
        ed.beginDraft(atX: 0.6, y: 0.1); ed.updateDraft(toX: 0.9, y: 0.6); ed.endDraft()
        XCTAssertEqual(ed.zones.count, 2)
        XCTAssertEqual(ed.zones[1].pick, .nothing)
        XCTAssertEqual(ed.selected, 1)
        XCTAssertEqual(ed.tool, .pick)
        XCTAssertEqual(ed.message, "Zone 2 added. Click it to choose what it sends.")
        XCTAssertEqual(saves.count, 1)
        XCTAssertNil(ed.draft)
    }

    func testTheThirteenthZoneIsRefused() {
        let ed = editor(TrackpadZoneRules.grid(columns: 4, rows: 3))
        ed.beginAdd()
        XCTAssertEqual(ed.tool, .pick, "the tool does not even start")
        XCTAssertEqual(ed.message, TrackpadZoneRefusal.tooMany.words)
    }

    func testDeleteZoneDeletesTheSelectedOneOrTheNextClickedOne() {
        var saves: [TrackpadZoneSet] = []
        let ed = editor(TrackpadZoneRules.preset(zones: 4)!, saves: &saves)
        XCTAssertEqual(ed.click(atX: 0.1, y: 0.1), 0, "a click selects the zone and says which, for its menu")
        XCTAssertEqual(ed.selected, 0)
        ed.beginDelete()
        XCTAssertEqual(ed.zones.count, 3, "the selected one goes at once")
        XCTAssertEqual(ed.message, "Zone 1 deleted.")
        XCTAssertNil(ed.selected)
        ed.beginDelete()
        XCTAssertEqual(ed.tool, .delete)
        XCTAssertEqual(ed.message, "Click the zone to delete.")
        XCTAssertNil(ed.click(atX: 0.1, y: 0.1), "in the gap where it was: nothing")
        XCTAssertEqual(ed.zones.count, 3)
        _ = ed.click(atX: 0.9, y: 0.9)
        XCTAssertEqual(ed.zones.count, 2)
        XCTAssertEqual(ed.tool, .pick)
        XCTAssertEqual(saves.count, 2)
        let none = editor()
        none.beginDelete()
        XCTAssertEqual(none.message, "There are no zones to delete.")
        XCTAssertEqual(none.tool, .pick)
    }

    func testDraggingAnEdgeResizesAndSavesWhenLetGo() {
        var saves: [TrackpadZoneSet] = []
        let ed = editor([TrackpadZone(x: 0, y: 0, w: 0.4, h: 1), TrackpadZone(x: 0.6, y: 0, w: 0.4, h: 1)], saves: &saves)
        let hit = ed.hitEdge(atX: 0.41, y: 0.5, tolX: 0.02, tolY: 0.02)
        XCTAssertEqual(hit?.zone, 0)
        XCTAssertEqual(hit?.edge, .right)
        XCTAssertNil(ed.hitEdge(atX: 0.5, y: 0.5, tolX: 0.02, tolY: 0.02), "the gap")
        XCTAssertNil(ed.hitEdge(atX: 0.2, y: 0.5, tolX: 0.02, tolY: 0.02), "inside a zone, away from its edges")
        XCTAssertEqual(ed.hitEdge(atX: 0.2, y: 0.01, tolX: 0.02, tolY: 0.02)?.edge, .top)
        XCTAssertEqual(ed.hitEdge(atX: 0.59, y: 0.5, tolX: 0.02, tolY: 0.02)?.zone, 1, "the nearest")
        ed.beginResize(zone: 0, edge: .right)
        ed.resize(to: 0.55)
        XCTAssertEqual(ed.zones[0].w, 0.55, accuracy: 1e-9)
        XCTAssertTrue(saves.isEmpty, "nothing is saved while the drag goes on")
        ed.resize(to: 0.8)
        XCTAssertEqual(ed.zones[0].right, 0.6, accuracy: 1e-9, "it stops at the next zone, and says so")
        XCTAssertEqual(ed.message, "Stopped at the next zone: zones may not overlap.")
        ed.resize(to: 0.5)
        XCTAssertEqual(ed.zones[0].w, 0.5, accuracy: 1e-9, "and follows the pointer back, as the drag started from the first size")
        ed.endResize()
        XCTAssertEqual(saves.count, 1)
        XCTAssertEqual(saves[0].zones[0].w, 0.5, accuracy: 1e-9)
        ed.beginResize(zone: 0, edge: .left)
        ed.resize(to: 0)
        ed.endResize()
        XCTAssertEqual(saves.count, 1, "no change, no save")
    }

    func testAZonesPickIsSavedAtOnceAndOnlyWhatAZoneCanSend() {
        var saves: [TrackpadZoneSet] = []
        let ed = editor(TrackpadZoneRules.preset(zones: 2)!, saves: &saves)
        ed.setPick(.key(q), forZone: 0)
        XCTAssertEqual(ed.zones[0].pick, .key(q))
        XCTAssertEqual(saves.last?.zones[0].pick, .key(q))
        XCTAssertEqual(ed.message, "Zone 1 sends Q.")
        ed.setPick(.shifter(1), forZone: 1)
        ed.setPick(.pointer(.slow), forZone: 1)
        ed.setPick(.trackpadShifter, forZone: 1)
        ed.setPick(.key(e), forZone: 9)
        XCTAssertEqual(saves.count, 1, "a zone sends no shifter and no stick choice")
        ed.adopt(TrackpadZoneSet(zones: [TrackpadZone(x: 0, y: 0, w: 1, h: 1, pick: .mouse(.left))]))
        XCTAssertEqual(ed.zones.count, 1, "the profile changed under it: it follows")
    }

    // MARK: The pick menu through the presenter's host

    func testTheEditorIsTheHostOfTheSharedPickMenuForEachZone() throws {
        var saves: [TrackpadZoneSet] = []
        let ed = editor(TrackpadZoneRules.preset(zones: 3)!, saves: &saves)
        XCTAssertTrue(ed.isRemapping)
        XCTAssertTrue(ed.clickOpensMenu)
        XCTAssertNil(ed.remapLayout)
        let pseudo = try XCTUnwrap(ed.pseudoControl(id: "zone2"))
        XCTAssertEqual(pseudo.label, "Zone 2")
        XCTAssertNil(ed.pseudoControl(id: "zone9"))
        XCTAssertNil(ed.pseudoControl(id: "a"))
        let specs = try XCTUnwrap(ed.menuSpecs(for: pseudo, recentKeys: [q]))
        XCTAssertEqual(specs.first?.title, "Zone 2 sends")
        XCTAssertTrue(specs.first { $0.title == "Keyboard" }!.children.contains { $0.pick == .output(.key(q)) }, "the recent keys, as a button's menu")
        // A pick of the menu arrives as the presenter delivers it: `setOutput` for the pseudo control.
        ed.setOutput(.key(e), for: "zone2")
        XCTAssertEqual(ed.zones[1].pick, .key(e))
        XCTAssertEqual(ed.mapping.effectiveOutput("zone2"), .key(e), "what the key window reads as the zone's current key")
        ed.setRemapMenuControl("zone2")
        XCTAssertEqual(ed.menuZone, 1)
        ed.setRemapMenuControl(nil)
        XCTAssertNil(ed.menuZone)
        ed.resetOutput(for: "zone2")
        XCTAssertEqual(ed.zones[1].pick, .nothing)
        // The presenter pops from its own anchors: with none registered it declines, as it does for a button.
        let presenter = RemapMenuPresenter()
        presenter.present(controlID: "zone1", side: .front, at: .zero, device: ed)
        XCTAssertTrue(presenter.pending, "the editor is accepted as a host (the pop itself needs a window)")
    }

    // MARK: The page: making a TrackPad Shifter and editing its zones

    func testChoosingTrackPadShifterMakesTheButtonOneAndSendsNothingAndItsLabelSaysSo() throws {
        let m = model()
        m.setOutput(.pad(.b), for: "a")
        m.setOutput(.trackpadShifter, for: "y")
        m.setOutput(.trackpadShifter, for: "g5")
        m.setOutput(.trackpadShifter, for: "left_stick")
        m.setOutput(.trackpadShifter, for: "touchpad_left")
        let p = try XCTUnwrap(saved())
        XCTAssertEqual(Set(p.outputs.keys), ["a", "y", "g5"], "any number of buttons; not a stick, not a half of the touchpad")
        XCTAssertEqual(p.outputs["y"], .trackpadShifter)
        XCTAssertEqual(m.mapping.trackpadShifters, ["g5", "y"])
        let label = m.label(for: control("y"))
        XCTAssertEqual(label.suffix?.glyph, .text("⇧▭"))
        XCTAssertEqual(label.tooltip, "△: TrackPad Shifter, 0 zones. Hold it and touch the pad's zones; it sends nothing by itself.")
        m.saveZones(TrackpadZoneSet(zones: TrackpadZoneRules.preset(zones: 6)!), of: "y")
        XCTAssertEqual(m.label(for: control("y")).tooltip, "△: TrackPad Shifter, 6 zones. Hold it and touch the pad's zones; it sends nothing by itself.")
        XCTAssertEqual(saved()?.zones["y"]?.zones.count, 6, "the zones are saved with the shifter, in the profile")
    }

    func testAButtonShifterAndATrackPadShifterWorkTogetherAndOnePickReplacesTheOther() throws {
        let m = model()
        m.setOutput(.shifter(1), for: "g5")
        m.setOutput(.trackpadShifter, for: "y")
        XCTAssertEqual(m.mapping.shifterControls, [1: "g5"])
        XCTAssertEqual(m.mapping.trackpadShifters, ["y"])
        m.setOutput(.shifter(2), for: "y")
        XCTAssertEqual(m.mapping.trackpadShifters, [])
        XCTAssertEqual(m.mapping.shifterControls, [1: "g5", 2: "y"])
        m.setOutput(.trackpadShifter, for: "g5")
        XCTAssertEqual(m.mapping.shifterControls, [2: "y"], "a control is one thing")
        XCTAssertEqual(m.mapping.trackpadShifters, ["g5"])
    }

    func testEditItsZonesOpensTheEditorWithDoneAndEverythingIsSavedInTheActiveProfile() throws {
        let m = model()
        m.setOutput(.trackpadShifter, for: "y")
        XCTAssertTrue(m.beginRemapping())
        m.editZones(for: "a")
        XCTAssertNil(m.zoneEditor, "only a TrackPad Shifter has zones to edit")
        m.editZones(for: "y")
        let ed = try XCTUnwrap(m.zoneEditor)
        XCTAssertEqual(ed.title, "Zone editor · △ · profile \(m.activeProfile.name)")
        XCTAssertTrue(m.editingLevel, "the engine switches no profile under it")
        ed.startFrom(zones: 4)
        ed.setOutput(.key(q), for: "zone1")
        ed.beginAdd()
        let p = try XCTUnwrap(saved())
        XCTAssertEqual(p.zones["y"]?.zones.count, 4)
        XCTAssertEqual(p.zones["y"]?.zones.first?.pick, .key(q))
        XCTAssertEqual(m.mapping.zoneSet(of: "y")?.zones.first?.pick, .key(q), "the page's mapping has it at once")
        m.endZoneEditor()
        XCTAssertNil(m.zoneEditor)
        XCTAssertTrue(m.isRemapping, "Done leaves the editor, not Mapping")
    }

    func testTheEditorClosesWhenMappingEndsOrTheControlStopsBeingAShifterAndFollowsAnotherCopy() throws {
        let m = model()
        m.setOutput(.trackpadShifter, for: "y")
        m.beginRemapping()
        m.editZones(for: "y")
        XCTAssertNotNil(m.zoneEditor)
        // Another copy of the app (or a script) changed the zones: the editor shows them.
        var file = try XCTUnwrap(library.load())
        let id = file.profiles.first { $0.device == "omega" }!.id
        XCTAssertTrue(file.setZones(TrackpadZoneSet(zones: [TrackpadZone(x: 0, y: 0, w: 1, h: 1, pick: .mouse(.left))]), of: "y", in: id))
        library.save(file)
        m.adoptExternalProfiles(file)
        XCTAssertEqual(m.zoneEditor?.zones.count, 1)
        // The button is plain again: the editor goes.
        m.resetOutput(for: "y")
        XCTAssertNil(m.zoneEditor)
        m.setOutput(.trackpadShifter, for: "y")
        m.editZones(for: "y")
        XCTAssertNotNil(m.zoneEditor)
        m.endRemapping()
        XCTAssertNil(m.zoneEditor, "leaving Mapping leaves the editor")
        XCTAssertFalse(m.beginProfiles() && m.zoneEditor != nil)
    }

    func testShowZonesOnScreenIsASettingOfTheShifterSavedWithItsZones() throws {
        let m = model()
        m.setOutput(.trackpadShifter, for: "y")
        m.saveZones(TrackpadZoneSet(zones: TrackpadZoneRules.preset(zones: 2)!), of: "y")
        XCTAssertEqual(m.zoneSet(of: "y")?.showOnScreen, true)
        m.setZoneStrip(false, for: "y")
        XCTAssertEqual(m.zoneSet(of: "y")?.showOnScreen, false)
        XCTAssertEqual(saved()?.zones["y"]?.showOnScreen, false)
        XCTAssertEqual(saved()?.zones["y"]?.zones.count, 2, "the zones are kept")
        m.setZoneStrip(true, for: "y")
        XCTAssertEqual(saved()?.zones["y"]?.showOnScreen, true)
        m.setZoneStrip(false, for: "a")
        XCTAssertNil(m.zoneSet(of: "a"))
    }

    func testTheModelsMenuOfAButtonOffersTrackPadShifterAndATrackPadShiftersMenuItsZones() throws {
        let m = model()
        let plain = try XCTUnwrap(m.menuSpecs(for: control("a"), recentKeys: []))
        XCTAssertEqual(plain.first { $0.title == "Shifter" }?.children.last?.title, "TrackPad Shifter")
        XCTAssertFalse(plain.contains { $0.title == "Edit its zones…" })
        m.setOutput(.trackpadShifter, for: "a")
        m.saveZones(TrackpadZoneSet(zones: TrackpadZoneRules.preset(zones: 3)!), of: "a")
        let specs = try XCTUnwrap(m.menuSpecs(for: control("a"), recentKeys: []))
        XCTAssertEqual(specs.first { $0.title == "Edit its zones…" }?.tags, ["3 zones"])
        XCTAssertEqual(specs.first { $0.title == "Show zones on screen" }?.isOn, true)
        XCTAssertFalse(try XCTUnwrap(m.menuSpecs(for: control("left_stick"), recentKeys: [])).contains { $0.title == "Edit its zones…" })
    }

    // MARK: Hosted

    private func settle(_ host: NSView) {
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    }

    private func picture(_ host: NSView) throws -> Data {
        settle(host)
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func testTheEditorViewIsHostedWithItsNameAndDoneAtTheTopAndFollowsTheModel() throws {
        let ed = editor(TrackpadZoneRules.preset(zones: 6)!)
        var done = 0
        let host = NSHostingView(rootView: TrackpadZoneEditorView(editor: ed, presenter: RemapMenuPresenter(), onDone: { done += 1 }).defaultAppStorage(suite).frame(width: 900, height: 600))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        windows.append(window)
        let six = try picture(host)
        XCTAssertFalse(six.isEmpty)
        ed.startFrom(zones: 2)
        XCTAssertNotEqual(try picture(host), six, "the pad shows the new grid")
        ed.setPick(.key(q), forZone: 0)
        let picked = try picture(host)
        XCTAssertNotEqual(picked, try { ed.setPick(.nothing, forZone: 0); return try picture(host) }(), "and each zone's pick")
        XCTAssertEqual(done, 0)
    }

    func testThePageShowsTheEditorInTheDrawingsPlaceAndTheDrawingComesBackWithDone() throws {
        let sub = dir.appendingPathComponent("page")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let f = DeviceFiles.device("omega").inFolder(sub)
        let own = ListedMappingStores(files: f, mapping: MappingStore(files: f), profiles: ProfilesStore(url: sub.appendingPathComponent("envision-pro-profiles.json")),
                                      state: .forDevice(f))
        let d = ListedDevice(description: omega, layout: layout, mappingStores: own)
        let m = try XCTUnwrap(d.mapping)
        m.setOutput(.trackpadShifter, for: "y")
        let host = NSHostingView(rootView: AnyView(ListedDeviceScreen(device: d).defaultAppStorage(suite).frame(width: 1100, height: 760)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: 1100, height: 760)
        windows.append(window)
        XCTAssertTrue(m.beginRemapping())
        let drawing = try picture(host)
        m.editZones(for: "y")
        let editing = try picture(host)
        XCTAssertNotEqual(editing, drawing, "the editor fills the drawing's place")
        m.endZoneEditor()
        XCTAssertEqual(try picture(host), drawing, "Done: the drawing is back")
    }
}
