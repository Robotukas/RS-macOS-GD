import XCTest
import SwiftUI
import AppKit
@testable import GDHub

/// O7b of docs/plans/omega-plan.md (mockup D v2, approved 2026-12-08 18:35; scope change 18:57: the touchpad is not learnable): the paddles and side
/// buttons get the G-keys' full menu once they send a key of their own, and GDHub learns the key itself ("Learn its key…"). The menus with and
/// without a learned key, the labels and tooltips, Learn end to end (through the real model, the real file and the real description), and a group of
/// two controls that shares one key (the mechanism is generic; tested on a pair of paddles). Stores are throw-away folders; nothing touches the real
/// data folder.
@MainActor
final class ListedLearnTests: XCTestCase {
    private var dir: URL!
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let layout = ControlLayout.loadBundled(forDevice: "omega")!
    private let f13 = 0x68, f14 = 0x69, f16 = 0x6B

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-learn-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private var files: DeviceFiles { DeviceFiles.device("omega").inFolder(dir) }
    private var groups: [[String]] { omega.learnableGroups }
    private var learnedStore: LearnedKeysStore { LearnedKeysStore(files: files, groups: groups) }
    private var library: ProfilesStore { ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")) }

    private func stores() -> ListedMappingStores {
        ListedMappingStores(files: files, mapping: MappingStore(files: files), profiles: library, state: .forDevice(files), learned: learnedStore)
    }

    /// The Omega's description with the two inner paddles as one group (a shared key): what the touchpad's halves would have been.
    private var pairDescription: DeviceDescription {
        var d = omega
        d.learnableControls = [["paddle_inner_left", "paddle_inner_right"], ["sax_left"]]
        return d
    }
    private var pairGroups: [[String]] { pairDescription.learnableGroups }
    private var pairStore: LearnedKeysStore { LearnedKeysStore(files: files, groups: pairGroups) }
    private func pairModel() -> ListedMappingModel {
        let s = ListedMappingStores(files: files, mapping: MappingStore(files: files), profiles: library, state: .forDevice(files), learned: pairStore)
        return ListedMappingModel(description: pairDescription, layout: layout, stores: s)
    }

    private func model(learned: [(Int, Int)] = []) -> ListedMappingModel {
        var keys = LearnedKeys()
        for (g, u) in learned { keys = keys.assigning(u, to: groups[g], in: groups) }
        if !learned.isEmpty { learnedStore.save(keys) }
        return ListedMappingModel(description: omega, layout: layout, stores: stores())
    }

    /// Mapping on, the engine's mirror up: Learn can be chosen.
    private func ready(_ m: ListedMappingModel) -> ListedMappingModel {
        m.beginRemapping()
        m.setMirror(up: true)
        return m
    }

    private func control(_ id: String) -> ControlLayout.Control { layout.control(id: id)! }
    private func label(_ id: String) -> String { control(id).label }
    private func titles(_ specs: [RemapMenuItemSpec]) -> [String] { specs.filter { $0.kind == .submenu || $0.kind == .entry || $0.kind == .reset }.map(\.title) }

    private func press(_ usage: Int) -> [EngineInputEntry] { [.usage(usage, down: true, tNs: 1)] }
    private func edge(_ control: String, down: Bool = true) -> [EngineInputEntry] { [.edge(control, down: down, tNs: 1)] }

    private func wait(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    // MARK: A learned key holds in every profile

    /// The owner, 2026-12-09: "make sure you don't ask to learn buttons for every new profile". A key is learned once for the controller (its own file,
    /// never a profile): a profile made afterwards, with nothing in it, shows every learned control ready to map (no "Learn its key… (press it once)"
    /// row, only "Learn its key again…"), and its mapping knows their frame buttons exactly as the profile the keys were learned on does.
    func testALearnedKeyHoldsInEveryProfileMadeAfterItWithNothingToLearnAgain() {
        let m = ready(model(learned: groups.indices.map { ($0, 0x04 + $0) }))
        let learnedIDs = omega.frameGroups.flatMap { $0 }               // the G-keys keep their own place in the frame (O7n); they are tested apart
        let before = m.mapping.ownButtons
        for id in learnedIDs { XCTAssertNotNil(before[id], "\(id) has a frame button on the first profile") }
        // A brand-new, empty profile, in force.
        let fresh = Profile(name: "Brand new", device: "omega")
        XCTAssertTrue(m.editProfiles { f in f.profiles.append(fresh); return true })
        m.adoptActiveProfile(id: fresh.id)
        XCTAssertEqual(m.mapping.ownButtons, before, "the new profile's mapping knows the learned controls' buttons")
        for id in learnedIDs {
            guard case .mappable? = m.roles.role(of: id) else { return XCTFail("\(id) is not ready to map in the new profile") }
            let t = titles(m.menuSpecs(for: control(id), recentKeys: []) ?? [])
            XCTAssertFalse(t.contains(ListedRemapMenuModel.learnTitle), "\(id) asks to be learned in the new profile")
            XCTAssertTrue(t.contains(ListedRemapMenuModel.learnAgainTitle), "\(id) can still be taught another key")
        }
        // The keys stay in the controller's own file, once; the new profile carries none of them.
        for (g, group) in groups.enumerated() { XCTAssertEqual(learnedStore.load().usage(of: group[0]), 0x04 + g) }
        XCTAssertEqual(library.load()?.profile(id: fresh.id)?.outputs, [:])
    }

    // MARK: Roles

    func testWithoutAKeyAPaddleAndASideButtonAreNotesThatOfferLearnAndTheTouchpadKeepsItsNote() {
        let roles = ListedControlRoles(description: omega, layout: layout)
        for id in ["paddle_outer_left", "paddle_inner_left", "paddle_inner_right", "paddle_outer_right", "sax_left", "sax_right"] {
            guard case .note(let n)? = roles.role(of: id) else { return XCTFail("\(id) has no note") }
            XCTAssertEqual(n.kind, .copies, id)
            XCTAssertEqual(n.learn, [id], "\(id) learns a key of its own")
            XCTAssertEqual(n.lines, ["\(label(id)): copies another button now (the controller's own profile decides which). Give it a key in SCUF's app, then Learn its key."])
        }
        for id in ["touchpad_left", "touchpad_right"] {
            // O7c (mockup D v3): the halves have a signal of their own now (the receiver's report 0x02), so the full menu; no note, no Learn.
            XCTAssertEqual(roles.role(of: id), .mappable, "\(id) is not learnable and needs no key: its click and the finger's place are its own signal")
        }
        guard case .note(let p)? = roles.role(of: "profile") else { return XCTFail("Profile has no note") }
        XCTAssertEqual(p.lines, ["Profile: GDHub cannot see this button."])
        XCTAssertNil(p.learn, "Profile keeps its note and cannot learn")
        XCTAssertEqual(roles.ownFunctionKeys, ["g1": "1", "g2": "2", "g3": "3", "g4": "4", "g5": "5"])
        XCTAssertNil(roles.learnLabels["touchpad_left"])
        XCTAssertEqual(roles.learnLabels["paddle_inner_left"], "Paddle inner left")
    }

    func testAControlWithALearnedKeyIsMappableAndSendsItsKeyAsItsOwnFunction() {
        var keys = LearnedKeys()
        keys = keys.assigning(f13, to: ["paddle_outer_left"], in: groups).assigning(f16, to: ["sax_right"], in: groups)
        let roles = ListedControlRoles(description: omega, layout: layout, learned: keys)
        XCTAssertEqual(roles.role(of: "paddle_outer_left"), .mappable)
        XCTAssertEqual(roles.role(of: "sax_right"), .mappable)
        XCTAssertEqual(roles.ownFunctionKeys["paddle_outer_left"], "F13")
        XCTAssertEqual(roles.ownFunctionKeys["sax_right"], "F16")
        XCTAssertEqual(roles.role(of: "touchpad_left"), .mappable, "the touchpad's halves have their own signal (O7c)")
        // A group of two shares one key in the roles.
        let pair = ListedControlRoles(description: pairDescription, layout: layout, learned: LearnedKeys().assigning(f13, to: pairGroups[0], in: pairGroups))
        XCTAssertEqual(pair.role(of: "paddle_inner_left"), .mappable); XCTAssertEqual(pair.role(of: "paddle_inner_right"), .mappable)
        XCTAssertEqual(pair.ownFunctionKeys["paddle_inner_left"], "F13"); XCTAssertEqual(pair.ownFunctionKeys["paddle_inner_right"], "F13")
        XCTAssertEqual(pair.learnLabels["paddle_inner_right"], "Paddle inner")
        XCTAssertEqual(roles.ownFunctionKeys["g1"], "1")
        if case .note? = roles.role(of: "paddle_inner_left") {} else { XCTFail("one with no key is still a note") }
        XCTAssertEqual(roles.role(of: "left_stick"), .stick)
        XCTAssertEqual(roles.role(of: "a"), .mappable)
    }

    func testTheRolesFollowTheDescriptionsGroupsNotAnyControlsName() {
        var other = omega
        other.learnableControls = [["a", "b"]]                        // any id of the layout, any grouping
        let roles = ListedControlRoles(description: other, layout: layout, learned: LearnedKeys().assigning(0x2B, to: ["a", "b"], in: [["a", "b"]]))
        XCTAssertEqual(roles.ownFunctionKeys["a"], "Tab"); XCTAssertEqual(roles.ownFunctionKeys["b"], "Tab")
        var none = omega
        none.learnableControls = nil
        if case .note(let n)? = ListedControlRoles(description: none, layout: layout).role(of: "paddle_outer_left") {
            XCTAssertNil(n.learn); XCTAssertEqual(n.kind, .copies)
            XCTAssertTrue(n.lines[0].hasSuffix("Not mapped on its own."), "without learnable controls the note is as it was")
        } else { XCTFail("no note") }
    }

    // MARK: The menus

    private func menuSpecs(_ m: ListedMappingModel, _ id: String) -> [RemapMenuItemSpec] { m.menuSpecs(for: control(id), recentKeys: [])! }

    func testALearnedControlHasAGKeysMenuWithTheKeyInTheHeaderAndLearnAgainLast() {
        let m = ready(model(learned: [(0, f13)]))
        let specs = menuSpecs(m, "paddle_outer_left")
        XCTAssertEqual(specs.first?.title, "Paddle outer left (sends the key F13 now)")
        // O7e: Shifter ▸ is in every button's Base menu on a controller that has Button Shifters, a learned control's included.
        XCTAssertEqual(titles(specs), ["Controller", "Keyboard", "Mouse", "Media", "Shifter", "Nothing", "As the controller sends it (types F13)", "Learn its key again…"])
        XCTAssertEqual(specs.first { $0.kind == .reset }?.isOn, true)
        XCTAssertEqual(specs.last?.pick, .learnKey)
        XCTAssertFalse(specs.contains { $0.tags.contains("default") }, "a key of its own has no pad default")
        // The same rows as G1's, apart from the header, the key's name and the Learn row.
        let g1 = menuSpecs(m, "g1")
        XCTAssertEqual(specs.first { $0.title == "Controller" }?.children.map(\.title), g1.first { $0.title == "Controller" }?.children.map(\.title))
        XCTAssertEqual(specs.first { $0.title == "Keyboard" }, g1.first { $0.title == "Keyboard" })
        XCTAssertFalse(titles(g1).contains("Learn its key again…"), "a G-key with nothing learned: not 'again'")
        XCTAssertTrue(titles(g1).contains(ListedRemapMenuModel.learnTitle), "O7n: it offers to learn its key")
    }

    func testTheLearnRowsAreOfferedOnlyWhereTheyCanBeChosen() {
        let m = model(learned: [(0, f13)])
        m.beginRemapping()                                            // the mirror is not up
        XCTAssertFalse(titles(menuSpecs(m, "paddle_outer_left")).contains("Learn its key again…"))
        XCTAssertFalse(menuSpecs(m, "paddle_inner_left").contains { $0.pick == .learnKey }, "hidden, not greyed")
        m.setMirror(up: true)
        XCTAssertTrue(menuSpecs(m, "paddle_inner_left").contains { $0.pick == .learnKey })
        m.endRemapping()
        XCTAssertFalse(menuSpecs(m, "paddle_inner_left").contains { $0.pick == .learnKey }, "not in the live view")
    }

    func testAControlWithoutAKeyHasAShortMenuTheNoteAndLearn() {
        let m = ready(model())
        let specs = menuSpecs(m, "sax_left")
        XCTAssertEqual(specs.map(\.kind), [.header, .footer, .separator, .entry])
        XCTAssertEqual(specs[0].title, "Side button left")
        XCTAssertEqual(specs[1].title, "Side button left: copies another button now (the controller's own profile decides which). Give it a key in SCUF's app, then Learn its key.")
        XCTAssertEqual(specs[3].title, "Learn its key… (press it once)")
        XCTAssertEqual(specs[3].pick, .learnKey)
        XCTAssertFalse(specs.contains { $0.kind == .submenu || $0.kind == .reset }, "no row that does nothing")
        let pad = menuSpecs(m, "touchpad_right")
        XCTAssertEqual(pad.first?.title, "Touchpad right (the click on the right half)", "the touchpad has the full menu of O7c, not a note")
        XCTAssertFalse(pad.contains { $0.pick == .learnKey }, "and gets no Learn row")
        let profile = menuSpecs(m, "profile")
        XCTAssertEqual(profile.map(\.title), ["Profile", "Profile: GDHub cannot see this button."], "Profile keeps its note and no Learn")
        XCTAssertFalse(profile.contains { $0.pick == .learnKey })
    }

    func testTheNativeMenuShowsTheLearnRowsToTheSideAndAsRows() {
        let m = ready(model(learned: [(0, f13)]))
        let target = RemapMenuTarget { _ in }
        let learned = RemapNSMenuBuilder.menu(for: menuSpecs(m, "paddle_outer_left"), target: target)
        XCTAssertEqual(learned.items.map(\.title).filter { !$0.isEmpty }.last, "Learn its key again…")
        for name in ["Controller", "Keyboard", "Mouse", "Media"] { XCTAssertNotNil(learned.items.first { $0.title == name }?.submenu, name) }
        let note = RemapNSMenuBuilder.menu(for: menuSpecs(m, "paddle_inner_left"), target: target)
        let learnItem = note.items.first { $0.title == "Learn its key… (press it once)" }
        XCTAssertNotNil(learnItem); XCTAssertTrue(learnItem?.isEnabled ?? false)
        XCTAssertEqual((learnItem?.representedObject as? RemapPickBox)?.pick, .learnKey)
    }

    func testTheEnvisionsMenuAndHostAreUnchanged() {
        let specs = RemapMenuModel(controlID: "paddle_outer_left", label: "Paddle outer left", kind: .button, mapping: .default).itemSpecs()
        XCTAssertFalse(specs.contains { $0.pick == .learnKey || $0.title.contains("Learn") })
        let roles = ListedControlRoles(description: DeviceRegistry.envision, layout: layout)
        XCTAssertTrue(roles.ownFunctionKeys.isEmpty)
        XCTAssertTrue(DeviceRegistry.envision.learnableGroups.isEmpty)
        XCTAssertEqual(Profile.normalised(["paddle_outer_left": .pad(.a), "touchpad_left": .pad(.a), "g2": .builtIn]), ["paddle_outer_left": .pad(.a)],
                       "the Envision's profiles hold no touchpad pick, and the paddle as before")
        XCTAssertEqual(ControlMapping.default.effectiveOutput("touchpad_left"), .nothing)
        XCTAssertTrue(ControlMapping.default.ownButtons.isEmpty && ControlMapping.default.extraControlIDs.isEmpty)
    }

    // MARK: Labels and tooltips are a G-key's

    func testALearnedControlsLabelAndTooltipAreAGKeys() {
        let m = ready(model(learned: [(0, f13)]))
        let own = m.roles.ownFunctionKeys
        let names = omega.padButtonNames
        var mapping = m.mapping
        let plain = RemapLabel(label: "Paddle outer left", id: "paddle_outer_left", mapping: mapping, mode: .mapping, names: names, ownFunction: own)
        XCTAssertEqual(plain.text, "Paddle outer left"); XCTAssertNil(plain.suffix)
        XCTAssertEqual(plain.tooltip, "Paddle outer left sends: the key F13 (the controller's own setting). Map it to switch the key F13 off.")
        mapping.outputs["paddle_outer_left"] = .key(KeyChord.key(20, .shift)!)
        let key = RemapLabel(label: "Paddle outer left", id: "paddle_outer_left", mapping: mapping, mode: .mapping, names: names, ownFunction: own)
        XCTAssertTrue(key.symbolOnly, "only the pick's symbol, in orange")
        XCTAssertEqual(key.suffix?.style, .remapped); XCTAssertEqual(key.suffix?.glyph, .text("⇧Q"))
        XCTAssertEqual(key.tooltip, "Paddle outer left sends: ⇧ Shift + Q · the key F13 is switched off")
        mapping.outputs["paddle_outer_left"] = .nothing
        let none = RemapLabel(label: "Paddle outer left", id: "paddle_outer_left", mapping: mapping, mode: .mapping, names: names, ownFunction: own)
        XCTAssertTrue(none.symbolOnly); XCTAssertEqual(none.suffix?.style, .nothing); XCTAssertEqual(none.suffix?.glyph, .nothing)
        XCTAssertEqual(none.tooltip, "Paddle outer left sends: Nothing · the key F13 is switched off")
        mapping.outputs["paddle_outer_left"] = .pad(.a)
        let pad = RemapLabel(label: "Paddle outer left", id: "paddle_outer_left", mapping: mapping, mode: .mapping, names: names, ownFunction: own)
        XCTAssertEqual(pad.suffix?.glyph, .text("✕"))
        XCTAssertEqual(pad.tooltip, "Paddle outer left sends: ✕ Cross · the key F13 is switched off")
        // What the page itself says through the model.
        XCTAssertEqual(m.label(for: control("paddle_outer_left")).tooltip, plain.tooltip)
        XCTAssertTrue(m.label(for: control("paddle_inner_left")).tooltip.hasPrefix("Paddle inner left: copies another button now"), "a note's tooltip is its words")
    }

    func testAnEnvisionLabelOfAPaddleIsStillTheFullNameWithAnArrow() {
        var m = ControlMapping.default
        m.outputs["paddle_outer_left"] = .pad(.a)
        let l = RemapLabel(label: "Paddle outer left", id: "paddle_outer_left", mapping: m, mode: .mapping)
        XCTAssertFalse(l.symbolOnly)
        XCTAssertEqual(l.suffix?.text, "→ A")
    }

    // MARK: Learn

    func testLearnShowsPressOnceStoresTheKeyAndSaysSo() throws {
        let m = ready(model())
        m.learnKey(for: "paddle_inner_left")
        XCTAssertEqual(m.learning, "paddle_inner_left")
        XCTAssertEqual(ListedMappingHint.text(m), "Press Paddle inner left once…")
        m.receive(input: press(f13))
        XCTAssertNil(m.learning)
        XCTAssertEqual(ListedMappingHint.text(m), "Learned: Paddle inner left sends the key F13.")
        XCTAssertEqual(m.learned.keys, ["paddle_inner_left": f13])
        XCTAssertEqual(learnedStore.load().keys, ["paddle_inner_left": f13], "kept in the controller's own file")
        XCTAssertEqual(m.roles.role(of: "paddle_inner_left"), .mappable, "now the G-key's menu")
        XCTAssertEqual(menuSpecs(m, "paddle_inner_left").first?.title, "Paddle inner left (sends the key F13 now)")
        XCTAssertEqual(m.mapping.ownButtons, ["paddle_inner_left": 21, "touchpad_left": 26, "touchpad_right": 27], "a frame button after the G-keys, and the touchpad's two (O7c) after the learnable groups'")
        // Another page of the app reading the same file sees the same.
        XCTAssertEqual(ListedMappingModel(description: omega, layout: layout, stores: stores()).roles.role(of: "paddle_inner_left"), .mappable)
    }

    func testAGroupOfTwoSharesTheOneKeyAndMapsTogether() throws {
        let m = pairModel()
        m.beginRemapping(); m.setMirror(up: true)
        m.learnKey(for: "paddle_inner_right")
        XCTAssertEqual(ListedMappingHint.text(m), "Press Paddle inner once…")
        m.receive(input: press(f16))
        XCTAssertEqual(ListedMappingHint.text(m), "Learned: Paddle inner sends the key F16.")
        XCTAssertEqual(m.learned.keys, ["paddle_inner_left": f16, "paddle_inner_right": f16])
        XCTAssertEqual(m.roles.role(of: "paddle_inner_left"), .mappable); XCTAssertEqual(m.roles.role(of: "paddle_inner_right"), .mappable)
        XCTAssertEqual(m.mapping.ownButtons["paddle_inner_left"], m.mapping.ownButtons["paddle_inner_right"])
        m.setOutput(.pad(.view), for: "paddle_inner_left")             // a pick on one is a pick for both
        XCTAssertEqual(m.mapping.effectiveOutput("paddle_inner_left"), .pad(.view)); XCTAssertEqual(m.mapping.effectiveOutput("paddle_inner_right"), .pad(.view))
        let saved = try XCTUnwrap(try library.loadStrict()?.view(for: "omega")?.profiles[0].outputs)
        XCTAssertEqual(saved["paddle_inner_left"], .pad(.view)); XCTAssertEqual(saved["paddle_inner_right"], .pad(.view))
        XCTAssertEqual(KeyMute.usages(for: m.mapping, sources: GKeySources.derive(from: omega), learned: LearnedKeyPlan(groups: pairGroups, keys: m.learned).controlUsages),
                       [(UInt64(7) << 32) | UInt64(f16)], "the key is switched off while the group is mapped")
        m.resetOutput(for: "paddle_inner_right")
        XCTAssertFalse(m.mapping.isRemapped("paddle_inner_left")); XCTAssertFalse(m.mapping.isRemapped("paddle_inner_right"))
    }

    func testTheTouchpadCannotLearnAKey() {
        let m = ready(model())
        m.learnKey(for: "touchpad_left")
        XCTAssertNil(m.learning)
        XCTAssertNil(m.learnHint)
        XCTAssertFalse(menuSpecs(m, "touchpad_left").contains { $0.pick == .learnKey })
    }

    func testAKeyThatBelongsToAnotherLearnableControlMovesToThisOne() {
        let m = ready(model(learned: [(0, f13)]))
        m.learnKey(for: "paddle_inner_left")
        m.receive(input: edge("paddle_outer_left"))                   // the first paddle's own press (it has its key: a control's edge)
        XCTAssertEqual(ListedMappingHint.text(m), "F13 was Paddle outer left's; now Paddle inner left's")
        XCTAssertEqual(m.learned.keys, ["paddle_inner_left": f13])
        XCTAssertEqual(learnedStore.load().keys, ["paddle_inner_left": f13])
        if case .note? = m.roles.role(of: "paddle_outer_left") {} else { XCTFail("the first one lost its key") }
        XCTAssertEqual(m.roles.role(of: "paddle_inner_left"), .mappable)
    }

    func testLearningTheKeyAControlAlreadyHasChangesNothing() {
        let m = ready(model(learned: [(0, f13)]))
        m.learnKey(for: "paddle_outer_left")
        m.receive(input: edge("paddle_outer_left"))
        XCTAssertEqual(ListedMappingHint.text(m), "Learned: Paddle outer left sends the key F13.")
        XCTAssertEqual(m.learned.keys, ["paddle_outer_left": f13])
        XCTAssertTrue(learnedStore.backups().isEmpty, "nothing was written")
    }

    func testLearnAgainReplacesTheKeyAndTheProfilesPicksStay() throws {
        let m = ready(model(learned: [(0, f13)]))
        m.setOutput(.pad(.b), for: "paddle_outer_left")
        m.learnKey(for: "paddle_outer_left")
        m.receive(input: press(f14))
        XCTAssertEqual(ListedMappingHint.text(m), "Learned: Paddle outer left sends the key F14.")
        XCTAssertEqual(m.learned.keys, ["paddle_outer_left": f14])
        XCTAssertEqual(m.mapping.effectiveOutput("paddle_outer_left"), .pad(.b), "the pick belongs to the control, not to the key")
        XCTAssertEqual(try library.loadStrict()?.view(for: "omega")?.profiles[0].outputs["paddle_outer_left"], .pad(.b))
        XCTAssertEqual(learnedStore.backups().count, 1, "the file it replaced is kept")
        XCTAssertEqual(menuSpecs(m, "paddle_outer_left").first?.title, "Paddle outer left (the key F14 is switched off)")
    }

    func testAGKeyAndAModifierAreRefusedAndAPadButtonMeansNoKey() {
        let m = ready(model())
        m.learnKey(for: "sax_left")
        m.receive(input: edge("g1"))
        XCTAssertNil(m.learning)
        XCTAssertEqual(ListedMappingHint.text(m), "It sent G1's key. Choose another key for it in SCUF's app.")
        XCTAssertTrue(m.learned.keys.isEmpty)
        m.learnKey(for: "sax_left")
        m.receive(input: press(0xE1))
        XCTAssertEqual(ListedMappingHint.text(m), "It sent ⇧ (a modifier). Choose a normal key in SCUF's app.")
        XCTAssertTrue(m.learned.keys.isEmpty)
        m.learnKey(for: "sax_left")
        m.receive(input: edge("a"))
        XCTAssertEqual(ListedMappingHint.text(m), "It sent no key: it still copies a button. Give it a key in SCUF's app first.")
        m.learnKey(for: "sax_left")
        m.receive(input: [.trigger("lt", down: true, value: 600, tNs: 1)])
        XCTAssertEqual(ListedMappingHint.text(m), "It sent no key: it still copies a button. Give it a key in SCUF's app first.", "a trigger is a button too")
        XCTAssertTrue(m.learned.keys.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: learnedStore.url.path))
    }

    func testWhatDoesNotCountIsSkippedAndTheFirstThatDoesEndsTheWait() {
        let m = ready(model())
        m.learnKey(for: "sax_right")
        m.receive(input: [.stick("left_stick", x: 9000, y: 0, tNs: 1), .trigger("rt", down: nil, value: 100, tNs: 1)])
        m.receive(input: edge("a", down: false))
        m.receive(input: [.usage(f13, down: false, tNs: 1)])
        XCTAssertEqual(m.learning, "sax_right", "sticks, small trigger movement and releases do not count")
        m.receive(input: press(f13) + press(f14))
        XCTAssertEqual(m.learned.keys, ["sax_right": f13], "the first key")
    }

    func testItWaitsTenSecondsThenSaysNothingArrived() {
        XCTAssertEqual(ready(model()).learnTimeout, 10)
        let m = ready(model())
        m.learnTimeout = 0.05
        m.learnKey(for: "sax_left")
        XCTAssertEqual(ListedMappingHint.text(m), "Press Side button left once…")
        wait(0.3)
        XCTAssertNil(m.learning)
        XCTAssertEqual(ListedMappingHint.text(m), "Nothing arrived in 10 s.")
        m.receive(input: press(f13))
        XCTAssertTrue(m.learned.keys.isEmpty, "a key after the wait is no Learn's")
    }

    func testEscapeLeavingMappingAndTheMirrorGoingAllCancel() {
        let m = ready(model())
        m.learnKey(for: "sax_left")
        m.cancelLearn()                                               // Escape
        XCTAssertNil(m.learning)
        XCTAssertEqual(ListedMappingHint.text(m), RemapHint.mappingOn)
        m.receive(input: press(f13))
        XCTAssertTrue(m.learned.keys.isEmpty)
        m.learnKey(for: "sax_left")
        m.endRemapping()                                              // leaving Mapping
        XCTAssertNil(m.learning); XCTAssertNil(m.learnHint)
        m.beginRemapping()
        m.learnKey(for: "sax_left")
        m.setMirror(up: false)                                        // nothing can arrive any more
        XCTAssertNil(m.learning); XCTAssertNil(m.learnHint)
        m.setMirror(up: true)
        m.learnTimeout = 0.05
        m.learnKey(for: "sax_left")
        m.cancelLearn()
        wait(0.2)
        XCTAssertNil(m.learnHint, "a cancelled wait never times out afterwards")
    }

    func testLearnNeedsMappingTheMirrorAndALearnableControl() {
        let m = model()
        m.learnKey(for: "sax_left")
        XCTAssertNil(m.learning, "Mapping is off")
        m.beginRemapping()
        m.learnKey(for: "sax_left")
        XCTAssertNil(m.learning, "the mirror is not up")
        m.setMirror(up: true)
        m.learnKey(for: "g1")
        XCTAssertEqual(m.learning, "g1", "O7n: a G-key's key is the owner's setting in SCUF's app, and GDHub learns it")
        m.cancelLearn()
        m.learnKey(for: "a")
        XCTAssertNil(m.learning)
        m.learnKey(for: "profile")
        XCTAssertNil(m.learning)
        m.learnKey(for: "sax_left")
        XCTAssertEqual(m.learning, "sax_left")
        m.displayOnly = true
        m.cancelLearn()
        m.learnKey(for: "sax_left")
        XCTAssertNil(m.learning, "a copy that does not own the engine changes nothing")
    }

    func testAPickClearsTheLearnHintAndLearnedKeysWatchedInTheFileAreFollowed() {
        let m = ready(model())
        m.learnKey(for: "sax_left"); m.receive(input: press(f13))
        XCTAssertNotNil(m.learnHint)
        m.setOutput(.pad(.a), for: "sax_left")
        XCTAssertNil(m.learnHint)
        XCTAssertEqual(ListedMappingHint.text(m), RemapHint.mappingOn)
        // The file changes by another hand: the page follows (as it follows the profiles file).
        learnedStore.save(LearnedKeys().assigning(f14, to: ["paddle_inner_right"], in: groups))
        m.adoptLearned(learnedStore.load())
        XCTAssertEqual(m.roles.ownFunctionKeys["paddle_inner_right"], "F14")
        if case .note? = m.roles.role(of: "sax_left") {} else { XCTFail("sax_left has no key any more") }
        XCTAssertEqual(m.mapping.ownButtons, ["paddle_inner_right": 22, "touchpad_left": 26, "touchpad_right": 27])
    }

    func testAFileThatGivesAControlAModifierIsReadWithoutIt() {
        // Learned keys come from the mirror's keys no control owns; a file that gives a learnable control a modifier is read as nothing.
        learnedStore.save(LearnedKeys(keys: ["sax_left": 0xE1, "sax_right": f13]))
        let m = model()
        XCTAssertEqual(m.learned.keys, ["sax_right": f13])
    }

    func testTheDeviceRoutesTheMirrorsEntriesToLearnAndNeverToTheLights() {
        let d = ListedDevice(description: omega, layout: layout, mappingStores: stores())
        let mirror = FakeInputMirror()
        d.inputMirror = mirror
        d.setEngineLink(up: true); d.setPageShown(true)
        wait(0.1)
        XCTAssertTrue(d.pressLights.isUp)
        let m = d.mapping!
        XCTAssertTrue(m.mirrorUp, "Learn can be chosen once the mirror is up")
        m.beginRemapping()
        m.learnKey(for: "paddle_outer_right")
        d.receive(inputChanges: press(f13))
        XCTAssertEqual(m.learned.keys, ["paddle_outer_right": f13])
        XCTAssertTrue(d.pressLights.live.isNeutral, "a key no control owns lights nothing")
        d.receive(inputChanges: edge("paddle_outer_right"))
        XCTAssertEqual(d.pressLights.live.down, ["paddle_outer_right"])
        d.setPageShown(false)
        XCTAssertFalse(m.mirrorUp)
    }
}
