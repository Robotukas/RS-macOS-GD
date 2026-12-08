import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// O7c of docs/plans/omega-plan.md (mockup D v3, approved 2026-12-08 18:57 "Yes, build it"): the Omega's touchpad halves are two buttons with the
/// full menu (the half told by where the finger is as it clicks), "As the controller sends it" is the pad's touchpad click, the picks are kept per
/// half in the profile, and a finger on the pad is a dot on the drawing (Live view and Mapping) with the clicked half lit. Stores are throw-away
/// folders; nothing touches the real data folder.
@MainActor
final class ListedTouchpadTests: XCTestCase {
    private var dirs: [URL] = []
    private var windows: [NSWindow] = []
    private var suite: UserDefaults!
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let layout = ControlLayout.loadBundled(forDevice: "omega")!

    override func setUp() { suite = UserDefaults(suiteName: "gdhub-touchpad-\(UUID().uuidString)")! }

    override func tearDown() {
        for w in windows { w.contentView = nil }
        windows = []
        for d in dirs { try? FileManager.default.removeItem(at: d) }
        dirs = []
    }

    private func folder() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-touchpad-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        return dir
    }

    private func stores(_ dir: URL) -> ListedMappingStores {
        let files = DeviceFiles.device("omega").inFolder(dir)
        return ListedMappingStores(files: files, mapping: MappingStore(files: files),
                                   profiles: ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")), state: .forDevice(files))
    }

    private func model(_ dir: URL? = nil) -> ListedMappingModel {
        let m = ListedMappingModel(description: omega, layout: layout, stores: stores(dir ?? folder()))
        m.beginRemapping()
        return m
    }

    private func control(_ id: String) -> ControlLayout.Control { layout.control(id: id)! }
    private func specs(_ m: ListedMappingModel, _ id: String) -> [RemapMenuItemSpec] { m.menuSpecs(for: control(id), recentKeys: [])! }

    // MARK: Roles and menus (mockup D v3)

    func testBothHalvesHaveTheFullMenuFromTheDescriptionsSignals() {
        let roles = ListedControlRoles(description: omega, layout: layout)
        XCTAssertEqual(roles.role(of: "touchpad_left"), .mappable)
        XCTAssertEqual(roles.role(of: "touchpad_right"), .mappable)
        XCTAssertTrue(roles.mappableIDs.contains("touchpad_left") && roles.mappableIDs.contains("touchpad_right"))
        // The role is the data's: with the rows taken out of the description the halves are notes again (no control is named in the code).
        var without = omega
        without.signals = without.signals?.map { g in var g = g; g.rows = g.rows.filter { !$0.key.hasPrefix("Touchpad click") }; return g }
        if case .note(let n)? = ListedControlRoles(description: without, layout: layout).role(of: "touchpad_left") {
            XCTAssertEqual(n.kind, .sameSignal(as: "view"), "the old note, from the Back row")
        } else { XCTFail("without its rows the half is a note again") }
    }

    func testTheMenuHeaderAndTheControllerSubmenuAndTheResetRowAsTheMockupShowsThem() throws {
        let m = model()
        let s = specs(m, "touchpad_left")
        XCTAssertEqual(s[0].title, "Touchpad left (the click on the left half)")
        XCTAssertEqual(specs(m, "touchpad_right")[0].title, "Touchpad right (the click on the right half)")
        XCTAssertEqual(s.filter { $0.kind == .submenu }.map(\.title), ["Controller", "Keyboard", "Mouse", "Media"])
        let controller = try XCTUnwrap(s.first { $0.title == "Controller" }).children
        let titles = controller.filter { $0.kind == .entry }.map(\.title)
        XCTAssertEqual(titles, ["✕ Cross", "○ Circle", "□ Square", "△ Triangle", "L1", "R1", "L2", "R2", "L3", "R3", "Create", "Options", "PS",
                                "Touchpad click", "D-pad up", "D-pad down", "D-pad left", "D-pad right"], "the touchpad click between PS and the D-pad, as the mockup")
        let click = try XCTUnwrap(controller.first { $0.title == "Touchpad click" })
        XCTAssertTrue(click.isOn, "it is what the half sends now")
        XCTAssertEqual(click.tags, ["default"])
        XCTAssertEqual(click.pick, .output(.pad(.touchpad)))
        let reset = try XCTUnwrap(s.first { $0.kind == .reset })
        XCTAssertEqual(reset.title, "As the controller sends it (left click, as a trackpad)", "Trackpad is the default mode (O7d); TouchMenuTests has the other modes")
        XCTAssertTrue(reset.isOn)
        XCTAssertTrue(s.contains { $0.title == "Nothing" })
        XCTAssertFalse(s.contains { $0.pick == .learnKey || $0.title.contains("Learn") }, "no key from SCUF's app and no Learn")
    }

    func testTheTouchpadClickIsOfferedOnlyWhereThePadHasOne() {
        let ps = model()
        for id in ["a", "g1", "touchpad_right"] {
            XCTAssertNotNil(specs(ps, id).first { $0.title == "Controller" }?.children.first { $0.title == "Touchpad click" }, "\(id): the Omega's pad is a DualSense")
        }
        // The Envision's menu never has it (hidden, not greyed).
        let envision = RemapMenuModel(controlID: "a", label: "A", kind: .button, mapping: .default)
        XCTAssertFalse(envision.entries.contains { $0.output == .pad(.touchpad) })
        XCTAssertFalse(RemapMenuModel(controlID: "a", label: "A", kind: .button, mapping: .default).itemSpecs().flatMap { [$0] + $0.children }
            .contains { $0.title.contains("Touchpad") })
        // A described controller whose pad is an Xbox one does not offer it either.
        var xbox = omega
        xbox.padIdentity = "xbox-bt16-02e0"
        let m = ListedMappingModel(description: xbox, layout: layout, stores: stores(folder()))
        m.beginRemapping()
        XCTAssertNil(m.menuSpecs(for: control("a"), recentKeys: [])?.first { $0.title == "Controller" }?.children.first { $0.title.contains("Touchpad") })
    }

    func testTheTooltipSaysWhatTheHalfSendsWhichHalfAndWhatMustBeOn() {
        let m = model()
        m.setTouch(.mode(.playstation))                      // Trackpad is the default (O7d, TouchMenuTests): these are the PlayStation touchpad's words
        let words = m.label(for: control("touchpad_left"))
        XCTAssertEqual(words.tooltip, "Touchpad left sends: the touchpad click (as the controller sends it; a click with your finger on the left half). Needs \"Mobile Settings\" on in SCUF's app.")
        XCTAssertEqual(m.label(for: control("touchpad_right")).tooltip,
                       "Touchpad right sends: the touchpad click (as the controller sends it; a click with your finger on the right half). Needs \"Mobile Settings\" on in SCUF's app.")
        XCTAssertFalse(words.isRemapped); XCTAssertEqual(words.text, "Touchpad left")
        m.setOutput(.pad(.x), for: "touchpad_left")
        let mapped = m.label(for: control("touchpad_left"))
        XCTAssertEqual(mapped.tooltip, "Touchpad left sends: □ Square")
        XCTAssertEqual(mapped.fullText, "Touchpad left → □")
        XCTAssertEqual(m.label(for: control("touchpad_right")).fullText, "Touchpad right", "the other half is untouched")
    }

    // MARK: Picks

    func testEachHalfHasItsOwnPickAndItIsSavedInTheActiveProfile() throws {
        let dir = folder()
        let m = model(dir)
        XCTAssertEqual(m.mapping.effectiveOutput("touchpad_left"), .pad(.touchpad))
        XCTAssertFalse(m.mapping.isRemapped("touchpad_left"))
        m.setOutput(.pad(.x), for: "touchpad_left")
        XCTAssertEqual(m.mapping.effectiveOutput("touchpad_left"), .pad(.x))
        XCTAssertEqual(m.mapping.effectiveOutput("touchpad_right"), .pad(.touchpad), "the right half stays the touchpad click")
        m.setOutput(.nothing, for: "touchpad_right")
        XCTAssertEqual(m.mapping.effectiveOutput("touchpad_right"), .nothing, "Nothing is a pick for a half: its click is off")
        XCTAssertTrue(m.mapping.isRemapped("touchpad_right"))
        let saved = try XCTUnwrap(try ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")).loadStrict()?.view(for: "omega")?.profiles[0].outputs)
        XCTAssertEqual(saved["touchpad_left"], .pad(.x)); XCTAssertEqual(saved["touchpad_right"], .nothing)
        m.setOutput(.pad(.touchpad), for: "touchpad_left")                 // the pick equal to what it sends anyway is no remap
        XCTAssertFalse(m.mapping.isRemapped("touchpad_left"))
        m.resetOutput(for: "touchpad_right")
        XCTAssertEqual(m.mapping.effectiveOutput("touchpad_right"), .pad(.touchpad))
        XCTAssertFalse(m.mapping.isRemapped("touchpad_right"))
        XCTAssertEqual(try ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")).loadStrict()?.view(for: "omega")?.profiles[0].outputs, [:])
        // A key and a mouse button, too.
        m.setOutput(.key(KeyChord.key(20)!), for: "touchpad_left")
        XCTAssertEqual(m.mapping.effectiveOutput("touchpad_left"), .key(KeyChord.key(20)!))
        XCTAssertTrue(m.mapping.extraControlIDs.contains("touchpad_left"), "the router reads it with the other controls")
    }

    func testAProfileKeepsAHalfsPickWhichNormalisedDropsForTheEnvision() {
        let kept = Profile.normalised(["touchpad_left": .pad(.y), "touchpad_right": .nothing, "g1": .pad(.a)], owner: "omega")
        XCTAssertEqual(kept["touchpad_left"], .pad(.y)); XCTAssertEqual(kept["touchpad_right"], .nothing); XCTAssertEqual(kept["g1"], .pad(.a))
        XCTAssertEqual(Profile.normalised(["touchpad_left": .pad(.touchpad)], owner: "omega"), [:], "equal to what it sends anyway: no remap")
        XCTAssertEqual(Profile.normalised(["touchpad_left": .pointer(.slow)], owner: "omega"), [:], "no stick choice on a button")
        XCTAssertEqual(Profile.normalised(["touchpad_left": .pad(.y)], owner: nil), [:], "the Envision has no touchpad")
        XCTAssertEqual(ControlSet.ownDefaults(of: nil), [:])
    }

    func testTheMappingTheEngineDrivesHasTheClickForBothHalvesAndTheEnvisionsHasNone() {
        var c = ProfileComposer(shared: .default, profiles: ProfilesFile.inMemoryDefault(from: .default, id: "d", device: "omega", in: nil),
                                ownButtons: omega.ownButtons(plan: .none), extraControls: omega.ownExtraControls, ownDefaults: omega.ownDefaultOutputs)
        let m = c.composed()
        XCTAssertEqual(m.sources(of: .touchpad).sorted(), ["touchpad_left", "touchpad_right"])
        XCTAssertEqual(m.defaultOutput("touchpad_left"), .pad(.touchpad))
        c.ownDefaults = [:]
        XCTAssertEqual(c.composed().sources(of: .touchpad), [])
        XCTAssertEqual(ControlMapping.default.sources(of: .touchpad), [], "the Envision's mapping never sends it")
        XCTAssertTrue(ControlMapping.default.ownDefaults.isEmpty)
        // The driver (GDHM v1) cannot say the click: the engine's own mapper does.
        switch MapBlobEncoder.encode(m, identity: PadIdentity.xboxBT16_02E0, spec: [], revision: 1) {
        case .unsupported(let why): XCTAssertTrue(why.contains("touchpad click"), why)
        case .blob: XCTFail("a mapping that sends the touchpad click is not expressible in GDHM v1")
        }
    }

    func testAFingerOnThePadDoesNotEndLearnAndNoHalfCanLearn() {
        let m = model()
        m.setMirror(up: true)
        m.learnKey(for: "paddle_inner_left")
        XCTAssertEqual(m.learning, "paddle_inner_left")
        m.receive(input: [.finger(1, down: true, x: 10, y: 10, tNs: 1), .finger(1, slidTo: 50, 50, tNs: 2)])
        XCTAssertEqual(m.learning, "paddle_inner_left", "a finger touching the pad is not a key")
        m.cancelLearn()
        m.learnKey(for: "touchpad_left")
        XCTAssertNil(m.learning, "the halves are the touch report's, never learned")
    }

    // MARK: The drawing

    private func device() -> (ListedDevice, FakeInputMirror) {
        let d = ListedDevice(description: omega, layout: layout, mappingStores: stores(folder()))
        let m = FakeInputMirror()
        d.inputMirror = m
        d.setEngineLink(up: true)
        return (d, m)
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

    private func fresh(mapping: Bool, _ entries: [EngineInputEntry]) throws -> Data {
        let (d, _) = device()
        let host = place(d)
        if mapping { d.mapping?.beginRemapping() }
        d.receive(inputChanges: entries)
        return try picture(host)
    }

    func testTheLightingPlacesAFingerOnThePadAndNothingWithoutTheMirror() {
        var live = EngineInputLive()
        live.apply([.finger(1, down: true, x: 960, y: 540, tNs: 1), .finger(2, down: true, x: 1919, y: 0, tNs: 1)])
        let touch = omega.touchLayout
        let up = PressLighting.make(live: live, shown: true, mapping: .default, controls: layout.controls, alone: false, touch: touch)
        XCTAssertEqual(up.fingers[1]!.x, 960.0 / 1919.0, accuracy: 1e-9); XCTAssertEqual(up.fingers[1]!.y, 540.0 / 1079.0, accuracy: 1e-9)
        XCTAssertEqual(up.fingers[2], CGPoint(x: 1, y: 0))
        XCTAssertEqual(up.fingerPad, ["touchpad_left", "touchpad_right"])
        XCTAssertFalse(up.isEmpty)
        XCTAssertTrue(PressLighting.make(live: live, shown: false, mapping: .default, controls: layout.controls, alone: false, touch: touch).isEmpty,
                      "without the mirror nothing is drawn")
        XCTAssertTrue(PressLighting.make(live: live, shown: true, mapping: .default, controls: layout.controls, alone: false).fingers.isEmpty,
                      "a controller without a touchpad draws no dot")
    }

    func testTheFingerDotsSitOverTheTwoZonesTogether() throws {
        let side = ControlLayout.Side.front
        let info = layout.images.info(for: side)
        let view = ViewGeometry(originX: 0, originY: 0, imgW: 1000, imgH: 1000 / info.aspectRatio)
        let controls = layout.controls.filter { $0.view == side }
        let rect = try XCTUnwrap(LayoutFingerDots.padRect(["touchpad_left", "touchpad_right"], controls: controls, layout: layout,
                                                          zoneGeometry: [:], view: view))
        let l = ZoneDrawing.hotspotFrame(ZoneDrawing.geometry(of: control("touchpad_left"), layout: layout, cache: [:]), in: view)
        let r = ZoneDrawing.hotspotFrame(ZoneDrawing.geometry(of: control("touchpad_right"), layout: layout, cache: [:]), in: view)
        XCTAssertEqual(rect, l.union(r))
        XCTAssertGreaterThan(rect.width, l.width * 1.9)
        XCTAssertNil(LayoutFingerDots.padRect(["touchpad_left"], controls: layout.controls.filter { $0.view != .front }, layout: layout, zoneGeometry: [:], view: view),
                     "a view without the pad draws no dot")
    }

    func testAFingerIsADotInLiveViewAndInMappingAndLiftingPutsItOut() throws {
        for mapping in [false, true] {
            let (d, _) = device()
            let host = place(d)
            if mapping { XCTAssertTrue(d.mapping?.beginRemapping() ?? false) }
            let idle = try picture(host)
            let one: [EngineInputEntry] = [.finger(1, down: true, x: 400, y: 300, tNs: 1)]
            d.receive(inputChanges: one)
            let dot = try picture(host)
            XCTAssertNotEqual(idle, dot, "a finger on the pad is a dot (mapping \(mapping))")
            XCTAssertEqual(dot, try fresh(mapping: mapping, one), "as a page opened with the finger already down")
            d.receive(inputChanges: [.finger(1, slidTo: 1500, 800, tNs: 2)])
            let slid = try picture(host)
            XCTAssertNotEqual(slid, dot, "the dot follows the finger")
            d.receive(inputChanges: [.finger(2, down: true, x: 100, y: 100, tNs: 3)])
            let two = try picture(host)
            XCTAssertNotEqual(two, slid, "two fingers, two dots")
            d.receive(inputChanges: [.finger(1, down: false, tNs: 4), .finger(2, down: false, tNs: 4)])
            XCTAssertEqual(try picture(host), idle, "lifted: no dot (mapping \(mapping))")
        }
    }

    func testAClickLightsItsHalfAndLiftingItPutsItOut() throws {
        let (d, _) = device()
        let host = place(d)
        let idle = try picture(host)
        d.receive(inputChanges: [.edge("touchpad_left", down: true, tNs: 1)])
        let left = try picture(host)
        XCTAssertNotEqual(idle, left, "the left half is lit")
        d.receive(inputChanges: [.edge("touchpad_left", down: false, tNs: 2), .edge("touchpad_right", down: true, tNs: 2)])
        let right = try picture(host)
        XCTAssertNotEqual(right, left, "the right half, not the left")
        XCTAssertEqual(right, try fresh(mapping: false, [.edge("touchpad_right", down: true, tNs: 2)]))
        d.receive(inputChanges: [.edge("touchpad_right", down: false, tNs: 3)])
        XCTAssertEqual(try picture(host), idle)
    }

    func testNoDotWithoutTheMirror() throws {
        let d = ListedDevice(description: omega, layout: layout, mappingStores: stores(folder()))
        let host = place(d)
        let idle = try picture(host)
        d.receive(inputChanges: [.finger(1, down: true, x: 400, y: 300, tNs: 1)])
        XCTAssertEqual(try picture(host), idle, "the link is not up: nothing asked, nothing shown")
    }

    func testTheEnvisionsPageHasNoFingerCode() throws {
        // The Envision's lighting is the same value type with no fingers: its pictures cannot change.
        XCTAssertTrue(PressLighting.none.fingers.isEmpty)
        XCTAssertNil(DeviceRegistry.envision.touchLayout)
        XCTAssertEqual(PressLighting.none, PressLighting())
    }
}
