import XCTest
import SwiftUI
import AppKit
import Combine
@testable import GDHub

/// Mapping mode on a described controller's page (docs/plans/omega-plan.md O7, mockup D): which controls get a menu and which a note (from data), the
/// menu's rows and names, the labels, where a pick is saved (the controller's own profile in the shared library, never the Envision's) and what the
/// engine makes of it, the profile chip without Colour, and the drawing.
@MainActor
final class ListedMappingTests: XCTestCase {
    private var dir: URL!
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let layout = ControlLayout.loadBundled(forDevice: "omega")!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-listed-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private var files: DeviceFiles { DeviceFiles.device("omega").inFolder(dir) }
    private var library: ProfilesStore { ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")) }

    private func stores() -> ListedMappingStores {
        ListedMappingStores(files: files, mapping: MappingStore(files: files), profiles: library, state: .forDevice(files))
    }

    private func model() -> ListedMappingModel { ListedMappingModel(description: omega, layout: layout, stores: stores()) }

    /// The owner's Envision library: two profiles of its own, one with a pad pick for G1.
    private func envisionLibrary() -> ProfilesFile {
        ProfilesFile(profiles: [Profile(id: "E1", name: "Default", colour: "#00FF00", outputs: ["g1": .pad(.y)]),
                                Profile(id: "E2", name: "Racing", colour: "#FF0000")], otherApps: ["E1", "E2"])
    }

    private func control(_ id: String) -> ControlLayout.Control { layout.control(id: id)! }

    // MARK: Which controls get a menu and which a note (data, not names)

    func testEveryControlWithItsOwnSignalGetsAMenuAndTheRestANote() {
        let roles = ListedControlRoles(description: omega, layout: layout)
        for id in ["a", "b", "x", "y", "lb", "rb", "lt", "rt", "l3", "r3", "view", "menu", "start", "dpad_up", "dpad_down", "dpad_left", "dpad_right",
                   "g1", "g2", "g3", "g4", "g5"] {
            XCTAssertEqual(roles.role(of: id), .mappable, id)
        }
        XCTAssertEqual(roles.role(of: "left_stick"), .stick)
        XCTAssertEqual(roles.role(of: "right_stick"), .stick)
        for id in ["paddle_outer_left", "paddle_inner_left", "paddle_inner_right", "paddle_outer_right", "sax_left", "sax_right"] {
            guard case .note(let n)? = roles.role(of: id) else { return XCTFail("\(id) has no note") }
            XCTAssertEqual(n.kind, .copies)
            // O7b (mockup D v2): it can be given a key in SCUF's app and then learned (ListedLearnTests has the words).
            XCTAssertEqual(n.learn, [id])
            XCTAssertEqual(n.lines, ["\(control(id).label): copies another button now (the controller's own profile decides which). Give it a key in SCUF's app, then Learn its key."])
        }
        for id in ["touchpad_left", "touchpad_right"] {
            guard case .note(let n)? = roles.role(of: id) else { return XCTFail("\(id) has no note") }
            XCTAssertEqual(n.kind, .sameSignal(as: "view"))
            XCTAssertNil(n.learn, "the touchpad's halves are told apart by report 0x02, built separately: today's note, no Learn")
            XCTAssertEqual(n.lines, ["\(control(id).label): in the PC position its click is the same signal as Create. Map Create."])
        }
        guard case .note(let p)? = roles.role(of: "profile") else { return XCTFail("Profile has no note") }
        XCTAssertEqual(p.kind, .unseen)
        XCTAssertEqual(p.lines, ["Profile: GDHub cannot see this button."])
        XCTAssertEqual(roles.ownFunctionKeys, ["g1": "1", "g2": "2", "g3": "3", "g4": "4", "g5": "5"])
    }

    func testTheRolesFollowTheDescriptionNotTheControlsNames() {
        // The same layout under a description with no signals at all: nothing has a signal of its own, so every button is unseen.
        var bare = omega
        bare.signals = nil; bare.ownFunctionControls = nil
        let roles = ListedControlRoles(description: bare, layout: layout)
        XCTAssertEqual(roles.role(of: "left_stick"), .stick)
        if case .note(let n)? = roles.role(of: "a") { XCTAssertEqual(n.kind, .unseen) } else { XCTFail("a has no note") }
        XCTAssertTrue(roles.ownFunctionKeys.isEmpty)
    }

    func testOnlyAControllerTheEngineReadsHasAMappingMode() {
        XCTAssertTrue(omega.allowsMapping)
        XCTAssertFalse(DeviceRegistry.envision.allowsMapping, "the Envision has its own page and its own Mapping mode")
        XCTAssertNotNil(ListedDevice(description: omega, layout: layout).mapping)
        XCTAssertNil(ListedDevice(description: omega, layout: nil).mapping, "no drawing, no Mapping mode")
        var plain = omega; plain.engineRead = nil
        XCTAssertNil(ListedDevice(description: plain, layout: layout).mapping)
    }

    // MARK: The menu

    private func menu(_ id: String, mapping: ControlMapping = .default, names: PadButtonNames? = nil, developer: Bool = false) -> [RemapMenuItemSpec] {
        let roles = ListedControlRoles(description: omega, layout: layout)
        return ListedRemapMenuModel(control: control(id), role: roles.role(of: id)!, mapping: mapping, names: names ?? omega.padButtonNames,
                                    ownFunctionKey: roles.ownFunctionKeys[id]).itemSpecs()
    }

    private func titles(_ specs: [RemapMenuItemSpec]) -> [String] { specs.filter { $0.kind == .submenu || $0.kind == .entry || $0.kind == .reset }.map(\.title) }

    func testAGKeyHasTheFullMenuInMockupDsOrderAndSaysWhatItSendsNow() {
        let specs = menu("g1")
        XCTAssertEqual(specs.first?.title, "G1 (sends the key 1 now)")
        XCTAssertEqual(titles(specs), ["Controller", "Keyboard", "Mouse", "Media", "Nothing", "As the controller sends it (types 1)"])
        XCTAssertEqual(specs.first { $0.kind == .reset }?.isOn, true, "unmapped: it sends what it always did")
        XCTAssertEqual(specs.first { $0.title == "Nothing" }?.isOn, false)
        XCTAssertFalse(specs.contains { $0.tags.contains("default") }, "a key of its own has no pad default")
    }

    func testControllerNamesFollowThePadsIdentityAndTheStoredIdsStayNeutral() {
        let specs = menu("a")
        let controller = specs.first { $0.title == "Controller" }!
        let names = controller.children.filter { $0.kind == .entry }.map(\.title)
        XCTAssertEqual(names, ["✕ Cross", "○ Circle", "□ Square", "△ Triangle", "L1", "R1", "L2", "R2", "L3", "R3", "Create", "Options", "PS",
                               "D-pad up", "D-pad down", "D-pad left", "D-pad right"])
        let picks = controller.children.compactMap(\.pick)
        XCTAssertTrue(picks.contains(.output(.pad(.a))), "✕ stores the neutral id a")
        XCTAssertTrue(picks.contains(.output(.pad(.view))), "Create stores view")
        XCTAssertTrue(picks.contains(.output(.pad(.guide))), "PS stores guide")
        XCTAssertEqual(controller.children.first { $0.pick == .output(.pad(.a)) }?.tags, ["default"], "✕ is ✕'s own")
        // The same control under an Xbox pad's names.
        let xbox = menu("a", names: .xbox).first { $0.title == "Controller" }!.children.filter { $0.kind == .entry }.map(\.title)
        XCTAssertEqual(Array(xbox.prefix(4)), ["A", "B", "X", "Y"])
        XCTAssertEqual(xbox.last, "D-pad right")
        XCTAssertTrue(xbox.contains("Guide (Xbox button)"))
    }

    func testTheNamesComeFromTheControllersPadIdentity() {
        XCTAssertEqual(omega.padButtonNames, .playStation)
        XCTAssertEqual(DeviceRegistry.envision.padButtonNames, PadIdentity.default.buttonNames)
        XCTAssertEqual(PadIdentity.default.buttonNames, .xbox)
        XCTAssertEqual(PadButtonNames.playStation.short(.view), "Create")
        XCTAssertEqual(PadButtonNames.playStation.short(.menu), "Options")
        XCTAssertEqual(PadButtonNames.playStation.short(.guide), "PS")
        XCTAssertEqual(PadButtonNames.xbox.short(.view), "View")
        XCTAssertEqual(PadButtonNames.xbox.menu(.guide), "Guide (Xbox button)", "the Envision's menu title, unchanged")
        for p in PadOutput.allCases { XCTAssertEqual(PadButtonNames.xbox.menu(p), p.menuTitle); XCTAssertEqual(PadButtonNames.xbox.short(p), p.shortName) }
    }

    func testAStandardControlSaysItSendsAndResetsToTheControllersOwn() {
        let specs = menu("a")
        XCTAssertEqual(specs.first?.title, "✕ sends")
        XCTAssertEqual(titles(specs), ["Controller", "Keyboard", "Mouse", "Media", "Nothing", "As the controller sends it"])
        var m = ControlMapping.default
        m.outputs["a"] = .key(KeyChord.key(20)!)
        let mapped = menu("a", mapping: m)
        XCTAssertEqual(mapped.first { $0.kind == .reset }?.isOn, false)
        XCTAssertEqual(mapped.first { $0.title == "Keyboard" }?.isOn, true)
        XCTAssertEqual(mapped.first { $0.title == "Controller" }?.isOn, false)
        m.outputs["a"] = .nothing
        XCTAssertEqual(menu("a", mapping: m).first { $0.title == "Nothing" }?.isOn, true)
        XCTAssertEqual(menu("lt").first { $0.kind == .footer }?.title, RemapMenuModel.triggerNote, "a trigger says its keys are sent past half")
    }

    func testABoundGKeyShowsItsPickTickedAndSaysItsDigitIsOff() {
        var m = ControlMapping.default
        m.outputs["g1"] = .mouse(.right)
        let specs = menu("g1", mapping: m)
        XCTAssertEqual(specs.first?.title, "G1 (the digit 1 is switched off)")
        XCTAssertEqual(specs.first { $0.title == "Mouse" }?.isOn, true)
        XCTAssertEqual(specs.first { $0.kind == .reset }?.isOn, false)
        m.outputs["g1"] = .nothing
        let off = menu("g1", mapping: m)
        XCTAssertEqual(off.first { $0.title == "Nothing" }?.isOn, true, "mapped to Nothing is mapped: its digit is off")
    }

    func testANoteIsAHeaderAndItsWordsAndNothingToPick() {
        for id in ["paddle_outer_left", "sax_left", "touchpad_left", "profile"] {
            let specs = menu(id)
            XCTAssertEqual(specs.first?.title, control(id).label)
            XCTAssertTrue(specs.dropFirst().allSatisfy { $0.kind == .footer && $0.pick == nil }, id)
            XCTAssertFalse(specs.contains { $0.kind == .submenu || $0.kind == .entry || $0.kind == .reset }, "\(id): no row that does nothing")
        }
        XCTAssertEqual(menu("profile").dropFirst().map(\.title), ["Profile: GDHub cannot see this button."])
        XCTAssertEqual(menu("paddle_inner_right").dropFirst().count, 1, "its note; Learn is offered only where the page can run it (ListedLearnTests)")
        XCTAssertEqual(menu("touchpad_right").dropFirst().map(\.title), ["Touchpad right: in the PC position its click is the same signal as Create. Map Create."])
    }

    func testASticksMenuIsTheEnvisionsStickMenu() {
        let titles = menu("left_stick").map(\.title)
        XCTAssertTrue(titles.contains("Mouse pointer"))
        XCTAssertTrue(titles.contains("W A S D keys"))
        XCTAssertTrue(titles.contains("Arrow keys"))
        XCTAssertFalse(titles.contains("Controller"))
    }

    func testTheKeyboardMouseAndMediaRowsAreTheEnvisionsOwn() {
        let envision = RemapMenuModel(controlID: "g1", label: "G1", kind: .button, mapping: .default).itemSpecs()
        let listed = menu("g1")
        for name in ["Keyboard", "Mouse", "Media"] {
            XCTAssertEqual(envision.first { $0.title == name }, listed.first { $0.title == name }, name)
        }
    }

    func testTheNativeMenuOpensSubmenusToTheSideAndShowsANoteAsWords() {
        let target = RemapMenuTarget { _ in }
        let g1 = RemapNSMenuBuilder.menu(for: menu("g1"), target: target)
        XCTAssertEqual(g1.items.map(\.title).filter { !$0.isEmpty }, ["G1 (sends the key 1 now)", "Controller", "Keyboard", "Mouse", "Media", "Nothing",
                                                                      "As the controller sends it (types 1)"])
        for name in ["Controller", "Keyboard", "Mouse", "Media"] { XCTAssertNotNil(g1.items.first { $0.title == name }?.submenu, name) }
        XCTAssertEqual(g1.items.first { $0.title == "Controller" }?.submenu?.items.filter { !$0.isSeparatorItem }.count, 17)
        let note = RemapNSMenuBuilder.menu(for: menu("paddle_outer_left"), target: target)
        XCTAssertEqual(note.items.count, 2, "its name and its words, nothing to pick (no Learn row without a mirror)")
        XCTAssertTrue(note.items.allSatisfy { !$0.isEnabled })
        XCTAssertTrue(note.items.dropFirst().allSatisfy { $0.view != nil })
    }

    func testTheHintSaysWhatAClickDoesAndWarnsOnlyWhenAPickNeedsMacOSsOK() {
        let m = model()
        XCTAssertEqual(ListedMappingHint.text(m), RemapHint.live)
        m.beginRemapping()
        XCTAssertEqual(ListedMappingHint.text(m), RemapHint.mappingOn)
        m.setOutput(.pad(.y), for: "g1")
        XCTAssertEqual(ListedMappingHint.text(m), RemapHint.mappingOn, "a pad pick needs no permission")
        m.setOutput(.key(KeyChord.key(20)!), for: "g2")
        XCTAssertEqual(ListedMappingHint.text(m), RemapHint.needsOK)
        m.noteKeys(allowed: true, path: nil)
        XCTAssertEqual(ListedMappingHint.text(m), RemapHint.mappingOn)
        m.noteKeys(allowed: false, path: .driver)
        XCTAssertEqual(ListedMappingHint.text(m), RemapHint.mappingOn, "the driver's keyboard needs no permission")
        m.developerChanged(on: true)
        XCTAssertNil(ListedMappingHint.text(m).flatMap { $0 == RemapHint.live ? nil : $0 }, "Developer mode: no mode switch, nothing to say")
    }

    // MARK: Labels

    func testALabelShowsOnlyThePicksSymbolInOrangeForAGKeyAndGreyForNothing() {
        let names = omega.padButtonNames
        let own = ListedControlRoles(description: omega, layout: layout).ownFunctionKeys
        var m = ControlMapping.default
        let plain = RemapLabel(label: "G1", id: "g1", mapping: m, mode: .mapping, names: names, ownFunction: own)
        XCTAssertFalse(plain.isRemapped); XCTAssertEqual(plain.text, "G1"); XCTAssertNil(plain.suffix)
        XCTAssertEqual(plain.tooltip, "G1 sends: the key 1 (the controller's own setting). Map it to switch the digit 1 off.")
        m.outputs["g1"] = .key(KeyChord.key(20, .shift)!)                      // ⇧Q
        let key = RemapLabel(label: "G1", id: "g1", mapping: m, mode: .mapping, names: names, ownFunction: own)
        XCTAssertTrue(key.symbolOnly); XCTAssertEqual(key.suffix?.style, .remapped); XCTAssertEqual(key.suffix?.glyph, .text("⇧Q"))
        XCTAssertEqual(key.tooltip, "G1 sends: ⇧ Shift + Q · the digit 1 is switched off")
        m.outputs["g1"] = .nothing
        let none = RemapLabel(label: "G1", id: "g1", mapping: m, mode: .mapping, names: names, ownFunction: own)
        XCTAssertTrue(none.symbolOnly); XCTAssertEqual(none.suffix?.style, .nothing); XCTAssertEqual(none.suffix?.glyph, .nothing)
        XCTAssertEqual(none.tooltip, "G1 sends: Nothing · the digit 1 is switched off")
        m.outputs["g5"] = .pad(.a)
        let pad = RemapLabel(label: "G5", id: "g5", mapping: m, mode: .mapping, names: names, ownFunction: own)
        XCTAssertEqual(pad.suffix?.glyph, .text("✕"), "a PlayStation pad's own symbol, not A")
        XCTAssertEqual(pad.tooltip, "G5 sends: ✕ Cross · the digit 5 is switched off")
    }

    func testAStandardLabelKeepsItsNameAndAddsNameAndSymbol() {
        let names = omega.padButtonNames
        var m = ControlMapping.default
        m.outputs["a"] = .pad(.b)
        let l = RemapLabel(label: "✕", id: "a", mapping: m, mode: .mapping, names: names, ownFunction: [:])
        XCTAssertFalse(l.symbolOnly); XCTAssertEqual(l.suffix?.text, "→ ○"); XCTAssertEqual(l.fullText, "✕ → ○")
        XCTAssertEqual(l.tooltip, "✕ sends: ○ Circle")
        m.outputs["view"] = .nothing
        XCTAssertEqual(RemapLabel(label: "Create", id: "view", mapping: m, mode: .mapping, names: names, ownFunction: [:]).suffix?.text, "→ Nothing")
    }

    func testTheEnvisionsLabelsAreExactlyWhatTheyWere() {
        var m = ControlMapping.default
        m.outputs["a"] = .pad(.y); m.outputs["g1"] = .pad(.y); m.outputs["g2"] = .nothing
        let a = RemapLabel(label: "A", id: "a", mapping: m, mode: .mapping)
        XCTAssertEqual(a.suffix?.text, "→ Y"); XCTAssertEqual(a.tooltip, "A sends: Y")
        let g1 = RemapLabel(label: "G1", id: "g1", mapping: m, mode: .mapping)
        XCTAssertEqual(g1.suffix?.glyph, .text("Y")); XCTAssertEqual(g1.tooltip, "G1 sends: Y")
        XCTAssertEqual(RemapLabel(label: "G3", id: "g3", mapping: m, mode: .mapping).tooltip, "G3 sends: Volume up, as built in (default)")
        XCTAssertEqual(RemapLabel(label: "G4", id: "g4", mapping: .default, mode: .live).tooltip, "G4 sends: Mute, as built in (default)")
    }

    // MARK: A pick is saved into the controller's own profile and the engine applies it

    func testTheFirstPickMakesTheControllersDefaultInTheLibraryAndLeavesTheEnvisionsProfilesAsTheyWere() throws {
        library.save(envisionLibrary())
        let before = try Data(contentsOf: library.url)
        let m = model()
        XCTAssertEqual(m.profiles.profiles.count, 1)
        XCTAssertEqual(m.profiles.profiles[0].name, "Default")
        m.setOutput(.key(KeyChord.key(20)!), for: "g1")                          // Q
        let saved = try XCTUnwrap(try library.loadStrict())
        XCTAssertEqual(saved.profiles.count, 3)
        let mine = try XCTUnwrap(saved.view(for: "omega"))
        XCTAssertEqual(mine.profiles.count, 1)
        XCTAssertEqual(mine.profiles[0].device, "omega")
        XCTAssertEqual(mine.profiles[0].outputs["g1"], .key(KeyChord.key(20)!))
        // The Envision's two profiles are as the owner had them.
        let envision = try XCTUnwrap(saved.view(for: "envision-pro"))
        XCTAssertEqual(envision.profiles, envisionLibrary().profiles)
        XCTAssertEqual(envision.otherApps, ["E1", "E2"])
        XCTAssertEqual(saved.profile(id: "E1")?.outputs["g1"], .pad(.y))
        XCTAssertNotEqual(try Data(contentsOf: library.url), before)
        XCTAssertEqual(m.mapping.effectiveOutput("g1"), .key(KeyChord.key(20)!))
        XCTAssertEqual(m.mapping.isRemapped("g1"), true)
        XCTAssertEqual(library.backups().count, 1, "the library as it was is kept")
    }

    func testAPickNeverReachesTheEnvisionsFilesOrTheMappingFile() throws {
        library.save(envisionLibrary())
        let m = model()
        m.setOutput(.pad(.y), for: "a")
        m.setOutput(.nothing, for: "g3")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        XCTAssertEqual(names, ["envision-pro-profiles.json", "profile-backups"], "only the library and its backups; no layout, mapping or state file was made")
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.mappingURL.path))
    }

    func testNothingOnAGKeyIsStoredAndMeansItsDigitIsOffAndAsTheControllerSendsItRemovesIt() throws {
        let m = model()
        m.setOutput(.nothing, for: "g1")
        XCTAssertEqual(try library.loadStrict()?.view(for: "omega")?.profiles[0].outputs["g1"], .nothing)
        XCTAssertTrue(m.mapping.isRemapped("g1"))
        XCTAssertEqual(KeyMute.usages(for: m.mapping, sources: GKeySources.derive(from: omega)), [0x7_0000_001E])
        m.setOutput(.builtIn, for: "g1")
        XCTAssertNil(try library.loadStrict()?.view(for: "omega")?.profiles[0].outputs["g1"])
        m.setOutput(.pad(.x), for: "g5")
        m.resetOutput(for: "g5")
        XCTAssertFalse(m.mapping.isRemapped("g5"))
        XCTAssertEqual(KeyMute.usages(for: m.mapping, sources: GKeySources.derive(from: omega)), [])
        // On a standard control Nothing is a pick and the control's own output is the absence of one.
        m.setOutput(.nothing, for: "a")
        XCTAssertEqual(m.mapping.effectiveOutput("a"), .nothing)
        m.setOutput(.pad(.a), for: "a")
        XCTAssertFalse(m.mapping.isRemapped("a"), "a pick equal to the control's own output clears the pick")
    }

    func testTheEngineComposesWhatWasPickedAndFollowsAChange() throws {
        library.save(envisionLibrary())
        let m = model()
        m.setOutput(.mouse(.right), for: "g1")
        m.setOutput(.pad(.b), for: "lb")
        let engine = EngineProfiles(shared: MappingStore(files: files).load(), device: "omega", mapping: MappingStore(files: files), profiles: library,
                                    state: .forDevice(files), marker: .forDevice(files), watchesMapping: false,
                                    queue: DispatchQueue(label: "listed.test"))
        let composed = engine.composed()
        XCTAssertEqual(composed.effectiveOutput("g1"), .mouse(.right))
        XCTAssertEqual(composed.effectiveOutput("lb"), .pad(.b))
        XCTAssertEqual(composed.effectiveOutput("a"), .pad(.a))
        XCTAssertEqual(KeyMute.usages(for: composed, sources: GKeySources.derive(from: omega)), [0x7_0000_001E], "only the bound G-key's digit is off")
        // The Envision's own engine view is the Envision's: its G1 is still Y and nothing of the Omega's is in it.
        let envisionEngine = EngineProfiles(shared: .default, device: "envision-pro", mapping: MappingStore(url: dir.appendingPathComponent("e.json")),
                                            profiles: library, state: .forDevice(.envision.inFolder(dir)), marker: .forDevice(.envision.inFolder(dir)),
                                            watchesMapping: false, queue: DispatchQueue(label: "listed.test.env"))
        XCTAssertEqual(envisionEngine.composed().effectiveOutput("g1"), .pad(.y))
        XCTAssertEqual(envisionEngine.composed().effectiveOutput("lb"), .pad(.lb))
    }

    func testRebindingAndUnbindingUpdateTheKeySilencesSet() {
        let m = model()
        let sources = GKeySources.derive(from: omega)
        m.setOutput(.pad(.y), for: "g1"); m.setOutput(.pad(.x), for: "g4")
        XCTAssertEqual(KeyMute.usages(for: m.mapping, sources: sources), [0x7_0000_001E, 0x7_0000_0021, 0xC_0000_00E9])
        m.setOutput(.pad(.y), for: "g2")
        XCTAssertTrue(KeyMute.usages(for: m.mapping, sources: sources).isSuperset(of: [0x7_0000_001F, 0xC_0000_00EA]))
        m.resetOutput(for: "g1")
        XCTAssertFalse(KeyMute.usages(for: m.mapping, sources: sources).contains(0x7_0000_001E))
    }

    func testTheProfileTheEngineSaysIsActiveIsTheOneShownAndEditedNotTheFirst() throws {
        let m = model()
        m.setOutput(.pad(.y), for: "g1")                                         // the Default is now in the library
        m.editProfiles { f in f.addProfile(copyOf: f.defaultProfile.id, name: "Elden Ring", folder: nil, to: nil, id: "P2") != nil }
        XCTAssertEqual(m.profiles.profiles.map(\.name), ["Default", "Elden Ring"])
        m.receive(engine: EngineDeviceStatus(id: "omega", status: "active", driving: true, layoutKnown: true,
                                             profile: ProfileReadout(id: "P2", name: "Elden Ring", colour: "#FF0000")))
        m.setOutput(.nothing, for: "g2")
        let saved = try XCTUnwrap(try library.loadStrict()?.view(for: "omega"))
        XCTAssertEqual(saved.profile(id: "P2")?.outputs["g2"], .nothing)
        XCTAssertNil(saved.defaultProfile.outputs["g2"], "the Default is as it was")
    }

    // MARK: Modes and what is hidden

    func testMappingIsOfferedOnlyWhereItDoesSomething() {
        let m = model()
        XCTAssertTrue(m.mappingSwitchShown)
        XCTAssertTrue(m.beginRemapping()); XCTAssertTrue(m.isRemapping); XCTAssertTrue(m.editingLevel)
        m.developerChanged(on: true)
        XCTAssertFalse(m.isRemapping, "Developer mode ends it")
        XCTAssertFalse(m.mappingSwitchShown); XCTAssertFalse(m.beginRemapping())
        m.developerChanged(on: false)
        XCTAssertTrue(m.beginProfiles()); XCTAssertTrue(m.isEditingProfiles); XCTAssertFalse(m.beginRemapping(), "Profiles mode is on")
        m.endProfiles()
        XCTAssertFalse(m.editingLevel)
        let copy = model(); copy.displayOnly = true
        XCTAssertFalse(copy.mappingSwitchShown, "a copy that does not own the engine: hidden, not greyed")
        copy.setOutput(.nothing, for: "a")
        XCTAssertNil(try? library.loadStrict(), "and it changes nothing")
    }

    func testAClickOpensAMenuOnlyWhileMappingIsOn() {
        let m = model()
        XCTAssertFalse(m.clickOpensMenu)
        m.beginRemapping()
        XCTAssertTrue(m.clickOpensMenu)
        XCTAssertNotNil(m.menuSpecs(for: control("g1"), recentKeys: []))
        XCTAssertNil(m.menuSpecs(for: ControlLayout.Control(id: "nothing-here", label: "?", kind: .button, order: 0, view: .front, x: 0.5, y: 0.5), recentKeys: []))
    }

    // MARK: The profile chip

    func testTheChipListsOnlyTheControllersProfilesWithNoColourAndTheEnvisionsKeepTheirs() throws {
        library.save(envisionLibrary())
        let m = model()
        m.setOutput(.pad(.y), for: "g1")
        m.receive(engine: EngineDeviceStatus(id: "omega", status: "active", driving: true, layoutKnown: true,
                                             profile: ProfileReadout(id: "default", name: "Default", colour: "#00FF00")))
        let omegaMenu = m.profileScreens.chipModel.menu()
        func flat(_ specs: [ProfileMenuSpec]) -> [String] { specs.map(\.title) }
        XCTAssertFalse(flat(omegaMenu).contains("Racing"), "the Envision's profiles are not listed here")
        XCTAssertFalse(omegaMenu.contains { $0.title == "Colour" }, "no Colour ▸ where the light cannot be set")
        XCTAssertTrue(flat(omegaMenu).contains("New profile…"))
        XCTAssertTrue(flat(omegaMenu).contains { $0.hasPrefix("Rename") })
        XCTAssertTrue(flat(omegaMenu).contains("Edit profiles…"))
        // The Envision's chip, over the same library, keeps its Colour and does not list the Omega's.
        let device = EnvisionProDevice(layout: nil, store: MappingStore(url: dir.appendingPathComponent("envision-pro-mapping.json")))
        let envisionMenu = ProfilesController(device: device, control: ControllerStatusModel(lights: .bundled, remote: nil)).chipModel.menu()
        XCTAssertTrue(envisionMenu.contains { $0.title == "Colour" })
        XCTAssertFalse(flat(envisionMenu).contains("Default") && m.profiles.profiles.count == 2)
        // The panel's menus drop Colour and the volume tick for the Omega too, and keep them for the Envision.
        XCTAssertEqual(m.profileMenuOptions, ProfileMenuOptions(colour: false, volumeKeys: false))
        XCTAssertEqual(device.profileMenuOptions, ProfileMenuOptions())
        let panel = m.profileScreens.panelModel
        XCTAssertFalse(panel.looseMenu(profile: "default").contains { $0.title == "Colour" })
        XCTAssertFalse(panel.chipMenu(profile: "default", in: .otherApps).contains { $0.title == "Colour" || $0.title.contains("volume") })
    }

    func testTheChipIsHiddenUntilTheEngineHoldsTheControllerAndSaysAProfile() {
        let m = model()
        XCTAssertFalse(m.profileScreens.chipAvailable, "no engine link: hidden, not greyed")
        m.selectsProfile = { _, _ in }
        XCTAssertFalse(m.profileScreens.chipAvailable, "no profile said yet")
        m.receive(engine: EngineDeviceStatus(id: "omega", status: "active", driving: false, layoutKnown: true,
                                             profile: ProfileReadout(id: "default", name: "Default", colour: "#00FF00")))
        XCTAssertTrue(m.profileScreens.chipAvailable)
    }

    func testASwitchIsAskedOfTheEngineForThatControllerAndWritesNoFile() {
        library.save(envisionLibrary())
        let m = model()
        var asked: [(String, String)] = []
        m.selectsProfile = { d, p in asked.append((d, p)) }
        m.selectProfile(id: "P9")
        XCTAssertEqual(asked.map { "\($0.0):\($0.1)" }, ["omega:P9"])
        XCTAssertEqual(try? Data(contentsOf: library.url), try? Data(contentsOf: library.url))
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.profilesStateURL.path), "the engine writes the state, never the app")
    }

    func testNewProfileFromTheChipMakesACopyOwnedByTheController() throws {
        library.save(envisionLibrary())
        let m = model()
        m.setOutput(.pad(.y), for: "g1")
        let c = m.profileScreens
        c.confirmNewProfile(name: "Elden Ring", folder: nil, from: "default", list: nil)
        let saved = try XCTUnwrap(try library.loadStrict())
        XCTAssertEqual(saved.profiles.filter { $0.device == "omega" }.map(\.name), ["Default", "Elden Ring"])
        XCTAssertEqual(saved.view(for: "envision-pro")?.profiles.map(\.name), ["Default", "Racing"])
        XCTAssertEqual(saved.profiles.first { $0.name == "Elden Ring" }?.outputs["g1"], .pad(.y), "a copy of the Default, with its picks")
    }

    // MARK: The engine's side of the chip

    func testTheDeviceStatusCarriesTheControllersProfileAndTheAppInFrontAndAnOlderFileStillReads() throws {
        var r = EngineControllerStatus()
        r.devices = [EngineDeviceStatus(id: "omega", status: "active", driving: true, layoutKnown: true,
                                        profile: ProfileReadout(id: "P", name: "Elden Ring", colour: "#FF0000"),
                                        frontApp: FrontAppReadout(bundleID: "com.example.game", name: "Game"))]
        let back = try XCTUnwrap(EngineControllerStatus.decode(try XCTUnwrap(r.encoded())))
        XCTAssertEqual(back.devices?.first?.profile?.name, "Elden Ring")
        XCTAssertEqual(back.devices?.first?.frontApp?.name, "Game")
        let old = Data(#"{"id":"omega","status":"active","driving":true,"layoutKnown":true}"#.utf8)
        let device = try JSONDecoder().decode(EngineDeviceStatus.self, from: old)
        XCTAssertNil(device.profile); XCTAssertNil(device.frontApp)
    }

    private final class Spy: ProfileSelecting, @unchecked Sendable {
        var picked: [String] = []
        func selectProfile(id: String) -> String? { picked.append(id); return id == "bad" ? "no such profile" : nil }
    }

    func testTheCommandSwitchesThatControllersProfileAndOnlyThat() {
        let envisionSpy = Spy(), omegaSpy = Spy()
        let h = EngineControllerHandler(status: { EngineControllerStatus() }, selecting: envisionSpy, deviceSelecting: ["omega": omegaSpy])
        let ctx = EngineCallContext(peer: EnginePeer(pid: 1, executablePath: nil), scope: ConnectionScopedState(), mayChangeController: true)
        var reply: EngineReply?
        h.read(.selectDeviceProfile(device: "omega", id: "P2"), context: ctx) { reply = $0 }
        XCTAssertEqual(reply?.ok, true)
        XCTAssertEqual(omegaSpy.picked, ["P2"]); XCTAssertEqual(envisionSpy.picked, [])
        h.read(.selectDeviceProfile(device: "omega", id: "bad"), context: ctx) { reply = $0 }
        XCTAssertEqual(reply?.ok, false); XCTAssertEqual(reply?.error, "no such profile")
        h.read(.selectDeviceProfile(device: "elsewhere", id: "P2"), context: ctx) { reply = $0 }
        XCTAssertEqual(reply?.ok, false)
        h.read(.selectProfile(id: "E2"), context: ctx) { reply = $0 }
        XCTAssertEqual(envisionSpy.picked, ["E2"], "the Envision's own command is as it was")
        XCTAssertEqual(EngineCommand.selectDeviceProfile(device: "omega", id: "x").kind, .read)
    }

    func testOneEditingLevelHoldsBothControllersSwitchers() throws {
        let level = EditingLevel()
        let scope = ConnectionScopedState()
        let seen = Locked<[Bool]>([])
        level.addObserver { on in seen.update { $0.append(on) } }
        level.addObserver { on in seen.update { $0.append(on) } }                     // the Omega's switcher listens to the same level
        level.set(true, scope: scope)
        XCTAssertEqual(seen.get(), [true, true])
        XCTAssertTrue(level.isSet)
        let text = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Engine/EngineService.swift"), encoding: .utf8)
        XCTAssertTrue(text.contains("editing: switcher.editing"), "the Omega's switcher is wired to the app's editing level")
        XCTAssertTrue(text.contains("deviceSelecting: deviceSelectors"))
        let switcher = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Engine/ProfileSwitcher.swift"), encoding: .utf8)
        XCTAssertFalse(switcher.contains("editing.onChange ="), "a switcher listens as an observer, so several can share one level")
    }

    // MARK: Drawing

    private func render<V: View>(_ view: V, width: CGFloat, height: CGFloat, name: String) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.frame(width: width, height: height).background(Color(nsColor: .windowBackgroundColor)))
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let keep = ProcessInfo.processInfo.environment["GDHUB_SNAPSHOT_DIR"], let png = rep.representation(using: .png, properties: [:]) {
            try? FileManager.default.createDirectory(atPath: keep, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: keep).appendingPathComponent("\(name).png"))
        }
        return rep
    }

    func testThePageDrawsInTheLiveViewAndInMappingModeWithBoundKeys() throws {
        let m = model()
        m.setOutput(.key(KeyChord.key(20, .shift)!), for: "g1")
        m.setOutput(.nothing, for: "g2")
        m.setOutput(.pad(.b), for: "a")
        let host = ListedDevice(description: omega, layout: layout, mappingStores: stores())
        host.mapping?.setOutput(.key(KeyChord.key(20, .shift)!), for: "g1")
        host.mapping?.setOutput(.nothing, for: "g2")
        host.mapping?.setOutput(.pad(.b), for: "a")
        let live = try render(ListedDeviceScreen(device: host), width: 1100, height: 760, name: "omega-live")
        XCTAssertNotNil(live)
        host.mapping?.beginRemapping()
        let mapping = try render(ListedDeviceScreen(device: host), width: 1100, height: 760, name: "omega-mapping")
        XCTAssertNotNil(mapping)
        let narrow = try render(ListedDeviceScreen(device: host), width: 700, height: 600, name: "omega-mapping-narrow")
        XCTAssertNotNil(narrow)
    }
}
