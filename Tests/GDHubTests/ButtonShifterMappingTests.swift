import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// O7e of docs/plans/omega-plan.md (mockup F v2): the Omega's Mapping mode with Button Shifters. Shifter ▸ in every Base menu (buttons only, each of the
/// eight with the control that has it now), "As in Base" in a layer's menu, one owner for each number, the Layer chip that lists Base and only the
/// layers that have a shifter, the labels of the layer shown (dimmed "As in Base", "(held)", ⇧n), where a pick is saved, and the Live view following a
/// shifter held on the controller (a hosted view, with its own folder: nothing touches the real data folder).
@MainActor
final class ButtonShifterMappingTests: XCTestCase {
    private var dir: URL!
    private var suite: UserDefaults!
    private var windows: [NSWindow] = []
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let layout = ControlLayout.loadBundled(forDevice: "omega")!
    private let q = KeyChord.key(20)!, e = KeyChord.key(8)!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-shifters-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        suite = UserDefaults(suiteName: "gdhub-shifters-\(UUID().uuidString)")!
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

    /// The Omega's profile in the library as the model saved it.
    private func saved() -> Profile? { library.load()?.profiles.first { $0.device == "omega" } }

    // MARK: The menu

    private func menu(_ id: String, mapping: ControlMapping = .default, layer: Int = 0, shifters: Int = 8, owners: [Int: String] = [:],
                      baseShifter: Int? = nil) -> [RemapMenuItemSpec] {
        let roles = ListedControlRoles(description: omega, layout: layout)
        var m = ListedRemapMenuModel(control: control(id), role: roles.role(of: id)!, mapping: mapping, names: omega.padButtonNames,
                                     ownFunctionKey: roles.ownFunctionKeys[id])
        m.touchHalf = omega.touchHalf(of: id)?.word
        m.layer = layer; m.shifters = shifters; m.shifterOwners = owners; m.baseShifter = baseShifter
        return m.itemSpecs()
    }

    private func titles(_ specs: [RemapMenuItemSpec]) -> [String] { specs.filter { $0.kind == .submenu || $0.kind == .entry || $0.kind == .reset }.map(\.title) }

    func testEveryButtonsBaseMenuHasShifterWithEightButtonShifters() {
        for id in ["a", "lt", "dpad_up", "start", "g1", "g5"] {
            let specs = menu(id, owners: [1: "Paddle outer left", 3: "G5"])
            XCTAssertEqual(titles(specs).prefix(5), ["Controller", "Keyboard", "Mouse", "Media", "Shifter"], id)
            let shifter = specs.first { $0.title == "Shifter" }!
            XCTAssertEqual(shifter.kind, .submenu)
            XCTAssertEqual(shifter.children.map(\.title), (1...8).map { "Button Shifter \($0)" }, "eight, and no TrackPad Shifter row until it is built (O7f)")
            XCTAssertEqual(shifter.children.map(\.pick), (1...8).map { .output(.shifter($0)) })
            XCTAssertEqual(shifter.children[0].tags, ["Paddle outer left"], "each with the control that has it now, in grey")
            XCTAssertEqual(shifter.children[2].tags, ["G5"])
            XCTAssertEqual(shifter.children[1].tags, [])
        }
    }

    func testShifterIsHiddenInALayerOnSticksOnTheTouchpadsHalvesAndWhereTheControllerHasNone() {
        XCTAssertFalse(titles(menu("a", layer: 1)).contains("Shifter"), "a layer's menu has none: a shifter is made in Base")
        XCTAssertFalse(titles(menu("a", shifters: 0)).contains("Shifter"), "a controller with no Button Shifters (the Envision's capability) has none")
        for id in ["left_stick", "right_stick"] { XCTAssertFalse(menu(id).contains { $0.title == "Shifter" || $0.children.contains { $0.title.hasPrefix("Button Shifter") } }, id) }
        var withPad = ControlMapping.default
        withPad.ownDefaults = omega.ownDefaultOutputs
        withPad.extraControlIDs = omega.ownExtraControls
        for id in ["touchpad_left", "touchpad_right"] { XCTAssertFalse(titles(menu(id, mapping: withPad)).contains("Shifter"), id) }
        XCTAssertTrue(titles(menu("a", mapping: withPad)).contains("Shifter"))
    }

    func testTheShifterRowTicksTheOneThisControlIs() {
        var m = ControlMapping.default
        m.setOutput(.shifter(3), for: "g5")
        let row = menu("g5", mapping: m, owners: [3: "G5"]).first { $0.title == "Shifter" }!
        XCTAssertTrue(row.isOn)
        XCTAssertEqual(row.detail, .text("⇧3"))
        XCTAssertEqual(row.children.map(\.isOn), [false, false, true, false, false, false, false, false])
        XCTAssertFalse(menu("a", mapping: m).first { $0.title == "Shifter" }!.isOn)
    }

    func testALayersMenuIsTheFullMenuWithAsInBase() {
        var picks = ControlMapping.default
        picks.outputs = ["y": .key(q)]
        let specs = menu("y", mapping: picks, layer: 2)
        XCTAssertEqual(specs.first?.title, "△ in Shift 2 sends")
        XCTAssertEqual(titles(specs), ["Controller", "Keyboard", "Mouse", "Media", "Nothing", "As in Base"])
        XCTAssertEqual(specs.first { $0.kind == .reset }?.isOn, false, "it has a pick here")
        XCTAssertFalse(specs.contains { $0.title == "As the controller sends it" }, "never the Base wording in a layer")
        XCTAssertFalse(specs.contains { $0.tags.contains("default") || $0.children.contains { $0.tags.contains("default") } }, "no default in a layer: the default is Base")
        let none = menu("a", mapping: .default, layer: 2)
        XCTAssertEqual(none.first { $0.kind == .reset }?.isOn, true, "no pick: As in Base is ticked")
        XCTAssertEqual(none.first { $0.title == "Nothing" }?.isOn, false)
        let g = menu("g1", mapping: .default, layer: 1)
        XCTAssertEqual(titles(g).last, "As in Base", "a G-key too (no \"types 1\" in a layer's wording)")
    }

    func testAStickInALayerHasItsMenuWithAsInBase() {
        let specs = menu("left_stick", mapping: .default, layer: 1)
        XCTAssertEqual(specs.first?.title, "Left stick in Shift 1 sends")
        let stick = specs.first { $0.kind == .entry && $0.pick == .output(.nothing) }!
        XCTAssertFalse(stick.isOn, "the pad's stick is ticked only when the layer gives it explicitly")
        XCTAssertTrue(stick.tags.isEmpty)
        XCTAssertEqual(specs.last?.title, "As in Base")
        XCTAssertEqual(specs.last?.kind, .reset)
        XCTAssertEqual(specs.last?.isOn, true)
        XCTAssertNotNil(specs.first { $0.title == "Mouse pointer" })
        var given = ControlMapping.default
        given.outputs = ["left_stick": .pointer(.slow)]
        let again = menu("left_stick", mapping: given, layer: 1)
        XCTAssertEqual(again.last?.isOn, false)
        XCTAssertEqual(again.filter { $0.kind == .reset }.count, 1)
    }

    func testAShifterInALayerIsANoteSayingWhereToChangeIt() {
        let own = menu("g5", layer: 3, baseShifter: 3)
        XCTAssertEqual(own.map(\.title), ["G5", "G5: holding it turns Shift 3 on. It has no pick in Shift 3. Change it in Base."])
        let other = menu("g5", layer: 1, baseShifter: 3)
        XCTAssertEqual(other.last?.title, "G5: Button Shifter 3, in every layer. It sends nothing by itself. Change it in Base.")
        XCTAssertTrue(other.allSatisfy { $0.pick == nil }, "nothing to pick")
    }

    // MARK: Where a pick is saved

    func testAShifterPickIsSavedInTheProfileAndMovesWithTheNumber() {
        let m = model()
        m.setOutput(.shifter(3), for: "g5")
        XCTAssertEqual(saved()?.outputs["g5"], .shifter(3))
        XCTAssertEqual(m.mapping.shifterControl(3), "g5")
        m.setOutput(.shifter(3), for: "y")
        XCTAssertEqual(saved()?.outputs["y"], .shifter(3))
        XCTAssertNil(saved()?.outputs["g5"], "assigning it elsewhere moved it")
        XCTAssertEqual(m.mapping.shifterControls, [3: "y"])
        m.setOutput(.shifter(1), for: "y")
        XCTAssertEqual(m.mapping.shifterControls, [1: "y"], "a control is one shifter at a time")
        m.setOutput(.key(q), for: "y")
        XCTAssertEqual(m.mapping.shifterControls, [:], "a pick of another kind takes the shifter away")
    }

    func testOnlyAButtonOfTheOmegaCanBeAShifter() {
        let m = model()
        m.setOutput(.shifter(1), for: "left_stick")
        m.setOutput(.shifter(1), for: "touchpad_left")
        m.setOutput(.shifter(9), for: "a")
        m.setOutput(.shifter(0), for: "a")
        XCTAssertNil(saved(), "nothing was saved: none of those was allowed")
        XCTAssertTrue(m.mapping.shifterControls.isEmpty)
        m.setOutput(.shifter(8), for: "lt")
        XCTAssertEqual(saved()?.outputs["lt"], .shifter(8))
    }

    func testALayerPickIsSavedInTheLayerAndBaseIsLeftAlone() {
        let m = model()
        m.setOutput(.shifter(1), for: "g5")
        m.setOutput(.pad(.b), for: "a")
        XCTAssertTrue(m.beginRemapping())
        m.setViewLayer(1)
        XCTAssertEqual(m.editingLayer, 1)
        m.setOutput(.key(q), for: "y")
        m.setOutput(.pad(.x), for: "a")
        m.setOutput(.pointer(.slow), for: "left_stick")
        m.setOutput(.nothing, for: "g1")
        let p = saved()!
        XCTAssertEqual(p.layers, [1: ["y": .key(q), "a": .pad(.x), "left_stick": .pointer(.slow), "g1": .nothing]])
        XCTAssertEqual(p.outputs, ["g5": .shifter(1), "a": .pad(.b)], "Base is as it was")
        m.setOutput(.pad(.a), for: "a")                                  // "as the controller sends it" is a pick in a layer when Base took A elsewhere
        XCTAssertEqual(saved()?.layers[1]?["a"], .pad(.a))
        m.resetOutput(for: "a")
        XCTAssertNil(saved()?.layers[1]?["a"], "As in Base takes the pick away")
        XCTAssertEqual(saved()?.outputs["a"], .pad(.b), "and leaves Base's")
        m.setViewLayer(0)
        m.setOutput(.key(e), for: "y")
        XCTAssertEqual(saved()?.outputs["y"], .key(e), "in Base a pick is Base's")
        XCTAssertEqual(saved()?.layers[1]?["y"], .key(q))
    }

    func testAPickInLiveViewIsNeverALayersAndALayerCannotBeChosenWithoutAShifter() {
        let m = model()
        m.setViewLayer(2)
        XCTAssertEqual(m.viewLayer, 0, "there is no Shift 2 until a button is its shifter")
        m.setOutput(.shifter(2), for: "g5")
        XCTAssertTrue(m.beginRemapping())
        m.setViewLayer(2)
        XCTAssertEqual(m.viewLayer, 2)
        m.endRemapping()
        XCTAssertEqual(m.viewLayer, 0, "leaving Mapping puts the chip back on Base")
        XCTAssertEqual(m.editingLayer, 0)
    }

    func testALayerWhoseShifterWasMovedAwayIsShownAsBaseNotAsAGhost() {
        let m = model()
        m.setOutput(.shifter(1), for: "g5")
        m.beginRemapping(); m.setViewLayer(1)
        m.setOutput(.key(q), for: "y")
        XCTAssertEqual(m.displayedLayer, 1)
        // Another copy of the app (or a profile switch) takes the shifter away while layer 1 is chosen.
        m.editProfiles { f in f.setOutputs(["g5": .key(self.e)], for: f.defaultProfile.id) }
        XCTAssertEqual(m.displayedLayer, 0)
        XCTAssertEqual(m.layerChoices.map(\.layer), [0])
        XCTAssertEqual(saved()?.layers[1]?["y"], .key(q), "the picks are kept for when a button is Shifter 1 again")
    }

    // MARK: The Layer chip

    func testTheLayerChipListsBaseAndOnlyTheLayersThatHaveAShifter() {
        let m = model()
        XCTAssertEqual(m.layerChoices, [.init(layer: 0, title: "Base", isOn: true)])
        m.setOutput(.shifter(3), for: "paddle_outer_left")                // a note control (no key learned): not allowed
        XCTAssertEqual(m.layerChoices.map(\.layer), [0])
        m.setOutput(.shifter(3), for: "g5")
        m.setOutput(.shifter(1), for: "sax_left")                         // also a note control
        m.setOutput(.shifter(5), for: "lb")
        XCTAssertEqual(m.layerChoices.map(\.title), ["Base", "Shift 3 · G5", "Shift 5 · L1"], "in order, with the shifter's name; 1, 2, 4, 6, 7 and 8 are not listed")
        XCTAssertEqual(m.layerChoices.map(\.isOn), [true, false, false])
        XCTAssertTrue(m.beginRemapping())
        m.setViewLayer(5)
        XCTAssertEqual(m.layerChoices.map(\.isOn), [false, false, true])
        XCTAssertEqual(m.layerChipText, "Layer: Shift 5")
        m.setViewLayer(0)
        XCTAssertEqual(m.layerChipText, "Layer: Base")
        XCTAssertTrue(ListedMappingModel.layerChipNote.contains("Button Shifter"), "and says how to make one")
    }

    func testTheLayerChipIsOnlyInMappingOnAControllerWithShifters() {
        let m = model()
        XCTAssertFalse(m.layerChipShown, "Live view: no chip")
        m.beginRemapping()
        XCTAssertTrue(m.layerChipShown)
        var none = omega
        none.capabilities = nil
        let plain = ListedMappingModel(description: none, layout: layout, stores: stores())
        plain.beginRemapping()
        XCTAssertFalse(plain.layerChipShown, "a description with no Button Shifters offers no layers")
        XCTAssertFalse(plain.hasShifters)
    }

    // MARK: The labels

    private func labelled() -> ListedMappingModel {
        let m = model()
        m.setOutput(.shifter(1), for: "g5")
        m.setOutput(.shifter(2), for: "lb")
        m.setOutput(.key(KeyChord.key(26)!), for: "a")
        m.beginRemapping()
        m.setViewLayer(1)
        m.setOutput(.key(q), for: "y")
        m.setOutput(.pad(.b), for: "x")
        m.setOutput(.pointer(.slow), for: "right_stick")
        m.setOutput(.nothing, for: "g1")
        return m
    }

    func testTheLabelsShowTheLayerChosen() {
        let m = labelled()
        let y = m.label(for: control("y"))
        XCTAssertEqual(y.suffix?.glyph, .text("Q"), "Shift 1's pick")
        XCTAssertTrue(y.tooltip.hasPrefix("△ in Shift 1 sends:"), y.tooltip)
        XCTAssertFalse(y.asInBase)
        XCTAssertEqual(m.label(for: control("x")).suffix?.text, "→ ○")
        XCTAssertEqual(m.label(for: control("right_stick")).suffix?.glyph, .pointer(.slow))
        let g1 = m.label(for: control("g1"))
        XCTAssertEqual(g1.suffix?.style, .nothing, "G1: Nothing in this layer")
        XCTAssertTrue(g1.symbolOnly)
        // A control with no pick here is dimmed, and its tooltip says what it sends in Base.
        let a = m.label(for: control("a"))
        XCTAssertTrue(a.asInBase)
        XCTAssertNil(a.suffix)
        XCTAssertEqual(a.text, "✕")
        XCTAssertTrue(a.tooltip.hasPrefix("✕ in Shift 1: as in Base ("), a.tooltip)
        XCTAssertTrue(a.tooltip.contains("W"), a.tooltip)
        // The layer's own shifter says it is held; the other one stays a shifter.
        let held = m.label(for: control("g5"))
        XCTAssertEqual(held.text, "G5 (held)")
        XCTAssertNil(held.suffix)
        XCTAssertEqual(held.tooltip, "G5: holding it turns Shift 1 on. It has no pick in Shift 1.")
        let other = m.label(for: control("lb"))
        XCTAssertEqual(other.suffix?.glyph, .text("⇧2"))
        XCTAssertFalse(other.asInBase)
        m.setViewLayer(0)
        XCTAssertEqual(m.label(for: control("y")).suffix, nil, "Base: nothing")
        XCTAssertEqual(m.label(for: control("g5")).suffix?.glyph, .text("⇧1"), "a shifter shows ⇧n in orange, words in the tooltip")
        XCTAssertTrue(m.label(for: control("g5")).symbolOnly, "a G-key shows the symbol alone")
        XCTAssertEqual(m.label(for: control("lb")).suffix?.text, "→")
        XCTAssertEqual(m.label(for: control("lb")).tooltip, "L1: Button Shifter 2. Hold it for layer 2; it sends nothing by itself.")
        XCTAssertFalse(m.label(for: control("a")).asInBase, "Base dims nothing")
    }

    func testAStickGivenNothingInALayerSaysItIsThePadsStick() {
        let m = model()
        m.setOutput(.shifter(1), for: "g5")
        m.setOutput(.pointer(.fast), for: "left_stick")
        m.beginRemapping(); m.setViewLayer(1)
        m.setOutput(.nothing, for: "left_stick")
        let l = m.label(for: control("left_stick"))
        XCTAssertEqual(l.suffix?.text, "→ Stick")
        XCTAssertEqual(l.tooltip, "Left stick in Shift 1 sends: its stick (as the controller sends it)")
    }

    func testTheMenuOfALayerEditsThatLayer() {
        let m = labelled()
        let specs = m.menuSpecs(for: control("y"), recentKeys: [])!
        XCTAssertEqual(specs.first?.title, "△ in Shift 1 sends")
        XCTAssertEqual(specs.last { $0.kind == .reset }?.title, "As in Base")
        XCTAssertEqual(specs.first { $0.title == "Keyboard" }?.detail, .text("Q"))
        XCTAssertFalse(specs.contains { $0.title == "Shifter" })
        m.setViewLayer(0)
        let base = m.menuSpecs(for: control("y"), recentKeys: [])!
        XCTAssertTrue(base.contains { $0.title == "Shifter" })
        XCTAssertEqual(base.first { $0.title == "Shifter" }?.children.first?.tags, ["G5"], "Button Shifter 1 is G5's")
        XCTAssertEqual(base.first { $0.title == "Shifter" }?.children[1].tags, ["L1"])
        XCTAssertEqual(base.last { $0.kind == .reset }?.title, "As the controller sends it")
        let g5 = m.menuSpecs(for: control("g5"), recentKeys: [])!
        XCTAssertEqual(g5.first { $0.title == "Shifter" }?.detail, .text("⇧1"))
    }

    func testTheHintLineSaysWhichLayerIsShown() {
        let m = labelled()
        m.noteKeys(allowed: true, path: nil)
        XCTAssertEqual(ListedMappingHint.text(m), "Shift 1: what each button sends while you hold G5. Dimmed means as in Base. Click a label to give it a pick in Shift 1.")
        m.setViewLayer(0)
        XCTAssertEqual(ListedMappingHint.text(m), RemapHint.mappingOn)
    }

    // MARK: Live view

    private func down(_ ids: String..., on: Bool = true) -> [EngineInputEntry] { ids.map { .edge($0, down: on, tNs: 1) } }

    func testLiveViewShowsTheLayerOfTheShifterHeldLast() {
        let m = model()
        m.setOutput(.shifter(1), for: "g5")
        m.setOutput(.shifter(2), for: "lb")
        m.beginRemapping()
        m.setViewLayer(1); m.setOutput(.key(q), for: "y")
        m.setViewLayer(2); m.setOutput(.key(e), for: "y")
        m.endRemapping()
        XCTAssertEqual(m.displayedLayer, 0)
        XCTAssertNil(m.label(for: control("y")).suffix, "nothing held: Base")
        m.noteHeld(down("g5"))
        XCTAssertEqual(m.liveLayer, 1)
        XCTAssertEqual(m.label(for: control("y")).suffix?.glyph, .text("Q"), "G5 held: Shift 1's picks, with no Mapping on")
        m.noteHeld(down("a"))
        XCTAssertEqual(m.heldShifters, ["g5"], "only shifters are kept")
        m.noteHeld(down("lb"))
        XCTAssertEqual(m.liveLayer, 2)
        XCTAssertEqual(m.label(for: control("y")).suffix?.glyph, .text("E"), "the one held last")
        m.noteHeld(down("lb", on: false))
        XCTAssertEqual(m.label(for: control("y")).suffix?.glyph, .text("Q"), "and Shift 1 again when it is let go")
        m.noteHeld(down("g5", on: false))
        XCTAssertNil(m.label(for: control("y")).suffix)
        XCTAssertEqual(m.editingLayer, 0, "a held shifter never makes a pick a layer's")
        m.noteHeld(down("g5"))
        m.setMirror(up: true); m.setMirror(up: false)
        XCTAssertEqual(m.heldShifters, [], "no mirror, nothing is held")
    }

    func testTheLinkedLightFollowsTheLayerToo() {
        let m = model()
        m.setOutput(.shifter(1), for: "g5")
        m.beginRemapping(); m.setViewLayer(1)
        m.setOutput(.pad(.b), for: "y")
        XCTAssertEqual(m.lightingMapping.effectiveOutput("y"), .pad(.b))
        m.setViewLayer(0)
        XCTAssertEqual(m.lightingMapping.effectiveOutput("y"), .pad(.y))
    }

    // MARK: The drawing follows a held shifter (hosted)

    private func device(folder: String = "a", _ profileSetup: (ListedMappingModel) -> Void) -> ListedDevice {
        let sub = dir.appendingPathComponent(folder)
        try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let f = DeviceFiles.device("omega").inFolder(sub)
        let own = ListedMappingStores(files: f, mapping: MappingStore(files: f), profiles: ProfilesStore(url: sub.appendingPathComponent("envision-pro-profiles.json")),
                                      state: .forDevice(f))
        let d = ListedDevice(description: omega, layout: layout, mappingStores: own)
        d.inputMirror = FakeInputMirror()
        d.setEngineLink(up: true)
        profileSetup(d.mapping!)
        return d
    }

    private func place(_ device: ListedDevice) -> NSHostingView<AnyView> {
        let hosting = NSHostingView(rootView: AnyView(ListedDeviceScreen(device: device).defaultAppStorage(suite).frame(width: 1100, height: 760)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 1100, height: 760)
        windows.append(window)
        settle(hosting)
        return hosting
    }

    private func settle(_ host: NSView) {
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    }

    private func picture(_ host: NSView) throws -> Data {
        settle(host)
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func testTheDrawingShowsTheHeldShifterLayerAndGoesBackWhenItIsLetGo() throws {
        // Two pages that differ only in a layer's picks: with the same shifter held, the lighting is the same, so a different picture is the labels.
        let withPicks = device { m in
            m.setOutput(.shifter(1), for: "g5")
            m.beginRemapping(); m.setViewLayer(1)
            m.setOutput(.pad(.b), for: "y"); m.setOutput(.pad(.a), for: "x")
            m.endRemapping()
        }
        let without = device(folder: "b") { m in m.setOutput(.shifter(1), for: "g5") }
        let host = place(withPicks), bare = place(without)
        let idle = try picture(host)
        XCTAssertEqual(idle, try picture(bare), "nothing held: the labels are Base's on both")
        withPicks.receive(inputChanges: down("g5")); without.receive(inputChanges: down("g5"))
        let held = try picture(host)
        XCTAssertNotEqual(held, idle)
        XCTAssertNotEqual(held, try picture(bare), "the held shifter's layer is on the drawing (△ → ○ and □ → ✕ on the labels), with no Mapping and no change of tab")
        withPicks.receive(inputChanges: down("g5", on: false)); without.receive(inputChanges: down("g5", on: false))
        XCTAssertEqual(try picture(host), idle, "let go: Base's labels again")
    }

    func testTheLayerChosenInTheChipRedrawsTheLabelsOfThePage() throws {
        let d = device { m in
            m.setOutput(.shifter(1), for: "g5")
            m.beginRemapping(); m.setViewLayer(1)
            m.setOutput(.pad(.b), for: "y")
            m.endRemapping()
        }
        let host = place(d)
        XCTAssertTrue(d.mapping!.beginRemapping())
        let base = try picture(host)
        d.mapping!.setViewLayer(1)
        let shifted = try picture(host)
        XCTAssertNotEqual(base, shifted, "Shift 1's picks, dimmed where there is none, with no press and no change of tab")
        d.mapping!.setViewLayer(0)
        XCTAssertEqual(try picture(host), base)
    }

    func testTheLayerChipIsInTheToolbarInMappingAndFollowsTheLayerChosen() throws {
        let m = model()
        m.setOutput(.shifter(1), for: "g5")
        let host = NSHostingView(rootView: ListedMappingToolbar(model: m, profiles: m.profileScreens).defaultAppStorage(suite).frame(width: 700, height: 40))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 40), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 40)
        windows.append(window)
        settle(host)
        let live = try picture(host)
        XCTAssertTrue(m.beginRemapping())
        let base = try picture(host)
        XCTAssertNotEqual(live, base, "Mapping: the mode switch moves and the chip appears")
        m.setViewLayer(1)
        let shifted = try picture(host)
        XCTAssertNotEqual(base, shifted, "the chip says Shift 1")
        m.setViewLayer(0)
        XCTAssertEqual(try picture(host), base)
        // A page without Button Shifters has no chip: its toolbar in Mapping is the same whatever the chosen layer (there is none to choose).
        m.endRemapping()
        XCTAssertEqual(try picture(host), live)
    }
}
