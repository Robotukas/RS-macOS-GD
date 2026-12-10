import XCTest
@testable import GDHub

/// O7n of docs/plans/omega-plan.md (the owner, 2026-12-10 11:26: "I remapped: Side buttons to F13-F14, Paddles to F15-F18, G1-G5 to F19-F23 in
/// hardware"): the G-keys are learnable like the paddles and side buttons. A key learned for a G-key replaces the description's own source of that
/// G-key (its digit, and a factory Consumer usage on G2 and G4) everywhere the engine and the app use the G-key sources; a G-key with nothing learned
/// keeps today's default; a file without G-keys behaves exactly as before. Nothing here opens a device or reads the owner's data folder: the pad is
/// driven by synthetic reports and the files are in a throw-away folder.
final class OmegaLearnedGKeysTests: XCTestCase {
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let keyboardHex = "scuf-omega/captures/desc_pc_if1_keyboard.hex"
    private let f13 = 0x68, f14 = 0x69, f15 = 0x6A, f19 = 0x6E, f20 = 0x6F, f21 = 0x70, f22 = 0x71, f23 = 0x72
    private let q = KeyChord.key(20)!, e = KeyChord.key(8)!
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-gkeys-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private var groups: [[String]] { omega.learnableGroups }

    /// Keys learned for controls, as the store would hold them.
    private func learned(_ pairs: [String: Int]) -> LearnedKeys {
        var keys = LearnedKeys()
        for (control, usage) in pairs.sorted(by: { $0.key < $1.key }) { keys = keys.assigning(usage, to: omega.learnableGroup(of: control)!, in: groups) }
        return keys
    }

    private func source(_ sources: [GKeySource], _ g: Int) -> [(page: Int, usage: Int)] {
        sources.filter { $0.gKey == g }.map { ($0.page, $0.usage) }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
    }

    private let digit3 = 0x20, digit2 = 0x1F

    // MARK: The description and the sources

    func testTheDescriptionListsTheGKeysAfterTheSideButtonsAndSaysSo() {
        XCTAssertEqual(groups.suffix(5).map(\.first), ["g1", "g2", "g3", "g4", "g5"])
        XCTAssertEqual(groups.prefix(6).compactMap(\.first), ["paddle_outer_left", "paddle_inner_left", "paddle_inner_right", "paddle_outer_right", "sax_left", "sax_right"])
        XCTAssertEqual(omega.learnableWords, "a paddle, side button or G-key")
        XCTAssertNil(omega.problem)
        XCTAssertEqual(omega.frameGroups.count, 6, "a G-key keeps its place in the canonical frame: no button after the learnable groups'")
    }

    func testAFileWithoutGKeysBehavesExactlyAsToday() {
        let defaults = GKeySources.derive(from: omega)
        XCTAssertEqual(GKeySources.derive(from: omega, learned: .empty), defaults)
        let paddles = learned(["paddle_inner_left": f13, "sax_right": f14])
        XCTAssertEqual(GKeySources.derive(from: omega, learned: paddles), defaults, "a learned paddle changes no G-key's source")
        XCTAssertEqual(source(defaults, 1).map(\.usage), [0x1E])
        XCTAssertEqual(source(defaults, 2).map { "\($0.page):\($0.usage)" }, ["7:\(digit2)", "12:234"], "G2: its digit and the factory Consumer 0xea")
        XCTAssertEqual(source(defaults, 4).map { "\($0.page):\($0.usage)" }, ["7:\(0x21)", "12:233"], "G4: its digit and the factory Consumer 0xe9")
        // The plan is the paddles' alone, as ever: the same buttons, the same usages.
        let plan = LearnedKeyPlan(groups: omega.frameGroups, keys: paddles)
        XCTAssertEqual(plan.ownButtons, ["paddle_inner_left": 21, "sax_right": 25])
        XCTAssertEqual(KeyMute.owning(plan: plan, sources: defaults), Set(plan.usages.map(KeyMute.learnedUsage)).union(KeyMute.allUsages(of: defaults)))
    }

    func testALearnedKeyForAGKeyReplacesItsDefaultAndNothingElse() {
        let defaults = GKeySources.derive(from: omega)
        let s = GKeySources.derive(from: omega, learned: learned(["g3": f21]))
        XCTAssertEqual(source(s, 3).map { "\($0.page):\($0.usage)" }, ["7:\(f21)"], "G3 is F21 alone: its digit is gone")
        for g in [1, 2, 4, 5] { XCTAssertEqual(source(s, g).map { "\($0.page):\($0.usage)" }, source(defaults, g).map { "\($0.page):\($0.usage)" }, "G\(g) is as it was") }
        let both = GKeySources.derive(from: omega, learned: learned(["g2": f20, "g4": f22]))
        XCTAssertEqual(source(both, 2).map { "\($0.page):\($0.usage)" }, ["7:\(f20)"], "a learned G2 is a plain key: no Consumer source, so no volume")
        XCTAssertEqual(source(both, 4).map { "\($0.page):\($0.usage)" }, ["7:\(f22)"])
        // A learned key that is another G-key's default digit takes it over: the other G-key keeps no second source on that usage.
        let clash = GKeySources.derive(from: omega, learned: learned(["g3": digit2]))
        XCTAssertEqual(source(clash, 3).map { "\($0.page):\($0.usage)" }, ["7:\(digit2)"])
        XCTAssertEqual(source(clash, 2).map { "\($0.page):\($0.usage)" }, ["12:234"], "G2's digit gave way (a hand-edited file cannot make one key two G-keys)")
        // A modifier or an error code is no key: it is not learned.
        XCTAssertEqual(GKeySources.derive(from: omega, learned: LearnedKeys(keys: ["g3": 0xE1])), defaults)
    }

    // MARK: The key list decoder

    private func decoder(_ keys: LearnedKeys) throws -> KeyListDecoder {
        try XCTUnwrap(KeyListDecoder(descriptor: ListenFixtures.descriptor(keyboardHex), sources: GKeySources.derive(from: omega, learned: keys),
                                     keyListReportID: try XCTUnwrap(omega.engineRead).keyList.reportID))
    }

    private func keyReport(_ keys: [UInt8] = []) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 17)
        b[0] = 1
        for (i, k) in keys.enumerated() { b[2 + i] = k }
        return b
    }

    func testTheDecodersGKeyBitIsTheLearnedKeysAndTheDigitIsNoLongerOne() throws {
        let plain = try decoder(.empty)
        XCTAssertEqual(plain.decode(reportID: 1, bytes: keyReport([UInt8(f21)]))?.bits, 0, "unlearned: F21 is a key nobody owns")
        XCTAssertEqual(plain.decode(reportID: 1, bytes: keyReport([UInt8(digit3)]))?.bits, 0b00100, "unlearned: the digit 3 is G3")
        let d = try decoder(learned(["g3": f21]))
        let on = try XCTUnwrap(d.decode(reportID: 1, bytes: keyReport([UInt8(f21)])))
        XCTAssertEqual(on.bits, 0b00100, "F21 is G3's bit")
        XCTAssertEqual(on.keys, [f21], "and still a key of the report, for the pad to know it is G3's")
        XCTAssertEqual(d.decode(reportID: 1, bytes: keyReport([UInt8(digit3)]))?.bits, 0, "the digit 3 is no G-key any more")
        XCTAssertEqual(d.decode(reportID: 1, bytes: keyReport([UInt8(0x1E), UInt8(f21)]))?.bits, 0b00101, "G1 (its digit) and G3 (F21) together")
    }

    func testALearnedG2HasNoConsumerBitAndWhenBothConsumerGKeysAreLearnedTheConsumerReportIsNotWatched() throws {
        let plain = try decoder(.empty)
        XCTAssertEqual(plain.watchedReportIDs, [1, 3])
        XCTAssertEqual(plain.decode(reportID: 3, bytes: [3, 0x02, 0])?.bits, 0b00010, "unlearned G2: the factory Consumer key (volume down) is its bit")
        XCTAssertEqual(plain.decode(reportID: 3, bytes: [3, 0x01, 0])?.bits, 0b01000, "unlearned G4: the factory Consumer key (volume up)")
        let g2 = try decoder(learned(["g2": f20]))
        XCTAssertEqual(g2.decode(reportID: 3, bytes: [3, 0x02, 0])?.bits, 0, "G2 learned: the Consumer key is no G-key")
        XCTAssertEqual(g2.decode(reportID: 3, bytes: [3, 0x01, 0])?.bits, 0b01000, "G4 as it was")
        XCTAssertEqual(g2.decode(reportID: 1, bytes: keyReport([UInt8(f20)]))?.bits, 0b00010)
        let both = try decoder(learned(["g2": f20, "g4": f22]))
        XCTAssertEqual(both.watchedReportIDs, [1], "no source on the Consumer page any more")
    }

    // MARK: The key silence

    func testTheKeySilenceSwitchesOffTheLearnedKeyOfABoundGKeyNotItsDigit() {
        var m = ControlMapping.default
        m.outputs["g3"] = .nothing
        m.outputs["g2"] = .key(q)
        let defaults = GKeySources.derive(from: omega)
        let plain = KeyMute.usages(for: m, sources: defaults)
        XCTAssertEqual(plain, [(UInt64(7) << 32) | UInt64(digit3), (UInt64(7) << 32) | UInt64(digit2), (UInt64(12) << 32) | 234])
        let s = GKeySources.derive(from: omega, learned: learned(["g3": f21, "g2": f20]))
        XCTAssertEqual(KeyMute.usages(for: m, sources: s), [(UInt64(7) << 32) | UInt64(f21), (UInt64(7) << 32) | UInt64(f20)],
                       "F21 and F20 are switched off; neither digit, and no Consumer key for the learned G2")
        var unbound = ControlMapping.default
        unbound.outputs["g1"] = .nothing
        XCTAssertEqual(KeyMute.usages(for: unbound, sources: s), [(UInt64(7) << 32) | 0x1E], "an unbound learned G-key keeps typing its key")
        // Every usage a learned G-key can make the silence write is one it owns (and takes off again).
        let plan = LearnedKeyPlan(groups: omega.frameGroups, keys: .empty)
        XCTAssertTrue(KeyMute.owning(plan: plan, sources: s).isSuperset(of: [(UInt64(7) << 32) | UInt64(f21), (UInt64(7) << 32) | UInt64(f20)]))
    }

    // MARK: The keys the controls send by themselves (as sent)

    func testOwnKeysAsSentFollowTheLearnedKeyAndALearnedG2HasNoMediaRule() {
        let defaults = GKeySources.derive(from: omega)
        let plain = OwnKeys.make(sources: defaults, learned: [])
        XCTAssertEqual(plain["g3"], KeyChord.key(UInt16(digit3)))
        XCTAssertEqual(Set(OwnKeys.media(sources: defaults).keys), ["g2", "g4"])
        let s = GKeySources.derive(from: omega, learned: learned(["g1": f19, "g2": f20, "g3": f21]))
        let own = OwnKeys.make(sources: s, learned: [])
        XCTAssertEqual(own["g1"], KeyChord.key(UInt16(f19)), "F19 is typed as sent")
        XCTAssertNil(own["g2"], "F20 is not in the key table either: nothing is typed as sent (and not the digit 2)")
        XCTAssertNil(own["g3"], "F21 has no key on a Mac: nothing is typed as sent, and not the digit 3 either")
        XCTAssertEqual(own["g4"], KeyChord.key(UInt16(0x21)), "unlearned G4 types its digit")
        XCTAssertEqual(Set(OwnKeys.media(sources: s).keys), ["g4"], "G2 learned: a plain key, no volume; G4 keeps its factory media key")
    }

    // MARK: The pad, the mirror, the forwarder

    private final class Recorder: PadArbiterEffects {
        var onRelease: () -> Void = {}
        func releaseHeldOutputs() { onRelease() }
        func padNeutral() {}
        func resetEchoState() {}
        func setMapping(forDevice id: String) {}
        func controllerStatus(_ status: ControllerStatus) {}
        func invalidateMapping() {}
        func driverChanged(from: String?, to: String?) {}
    }

    private final class RecPoster: OutputPosting {
        let pointerInput = PointerInput()
        var events: [String] = []
        func press(source: String, output: PostedOutput, down: Bool) { events.append("\(down ? "down" : "up") \(source) \(output.controlOutput.string)") }
        func pointerWake() {}
        func releaseAll(_ reason: ReleaseReason, wait: Bool) { events.append("release \(reason.rawValue)") }
        func setNeeded(_ needed: Bool) {}
        func take() -> [String] { defer { events = [] }; return events }
    }

    /// The Omega's pad, router, mirror and forwarder, wired as `EngineService` wires them, with the keys learned for the G-keys applied.
    private final class Rig {
        let env = ManualScheduler()
        let arbiter: PadArbiter
        let pad: OmegaPad
        let router: OutputRouter
        let poster = RecPoster()
        let mirror: InputMirror
        var got: [EngineInputEntry] = []
        var delivered: [GamepadFrame] = []
        private let effects = Recorder()
        let desc: DeviceDescription

        init(desc: DeviceDescription, keys: LearnedKeys, exclusive: Bool = false, mapping edit: (inout ControlMapping) -> Void = { _ in }) {
            self.desc = desc
            let plan = LearnedKeyPlan(groups: desc.frameGroups, keys: keys)
            let sources = GKeySources.derive(from: desc, learned: keys)
            router = OutputRouter(poster: poster)
            let fx = effects, env = self.env
            arbiter = PadArbiter(devices: [.init(id: "envision-pro", displayName: "SCUF Envision Pro", hasDriverPath: true),
                                           .init(id: "omega", displayName: "SCUF Omega", hasDriverPath: false)], scheduler: env, effects: fx)
            pad = OmegaPad(id: "omega", displayName: "SCUF Omega", queue: nil, arbiter: arbiter, clock: { env.now })
            let router = self.router, pad = self.pad
            fx.onRelease = { [poster] in router.reset(); poster.releaseAll(.controllerGone, wait: false) }
            mirror = InputMirror(device: "omega", map: OmegaPadParts.mirrorMap(desc, plan), clock: { env.now })
            pad.attach(mirror)
            pad.deliver = { [unowned self] f, _ in delivered.append(f); if router.isActive { router.step(f) } }
            pad.setGKeyUsages(OmegaPadParts.keyboardUsages(of: sources))
            pad.setGKeySources(sources)
            pad.setLearned(buttonsByUsage: plan.buttonsByUsage)
            pad.unowned = UnownedKeyForwarder(poster: poster)
            router.ownMediaHeld = { [unowned pad] id in pad.isHeldViaConsumer(control: id) }
            router.ownKeysApply = { _ in true }
            router.setOwnKeys(OwnKeys.make(sources: sources, learned: plan.controlUsages), media: OwnKeys.media(sources: sources), exclusive: exclusive)
            var m = ControlMapping.default
            m.ownButtons = desc.ownButtons(plan: plan)
            m.extraControlIDs = desc.ownExtraControls
            m.ownDefaults = desc.ownDefaultOutputs
            edit(&m)
            router.setMapping(m)
            pad.xinputOpenChanged(true)
            pad.keyboardOpenChanged(true, exclusive: exclusive)
            env.advance(by: 2)
            pad.xinput(frame: GamepadFrame(), atNs: env.now)
            var a = GamepadFrame(); a.buttons = 1
            env.advance(by: 2); pad.xinput(frame: a, atNs: env.now)
            env.advance(by: 2); pad.xinput(frame: GamepadFrame(), atNs: env.now)
            delivered = []
            _ = poster.take()
            mirror.add(token: "t") { [unowned self] in got += $0 }
        }

        func xinput(_ buttons: UInt32) { env.advance(by: 10); var f = GamepadFrame(); f.buttons = buttons; pad.xinput(frame: f, atNs: env.now) }
    }

    func testALearnedGKeyIsItsFrameButtonAndTheMirrorNamesItLikeAnyGKey() {
        let r = Rig(desc: omega, keys: learned(["g3": f21]))
        r.pad.keys(reportID: 1, bits: 0b00100, usages: [f21])                // the decoder's G3 bit for F21
        XCTAssertEqual(r.pad.heldGKeys, 0b00100)
        XCTAssertEqual(r.delivered.last?.buttons, 1 << 13, "button 14: G3's own place in the frame, not a button after the learnable groups'")
        XCTAssertEqual(r.got.map(\.control), ["g3"], "the mirror (and the Input monitor's engine path: \"G3 down\") says G3")
        XCTAssertEqual(r.got.map(\.down), [true])
        XCTAssertTrue(r.got.allSatisfy { $0.usage == nil }, "F21 is not also reported as a key nobody owns")
        r.pad.keys(reportID: 1, bits: 0, usages: [])
        XCTAssertEqual(r.got.map(\.down), [true, false])
        XCTAssertEqual(r.delivered.last?.buttons, 0)
        // Unlearned: the same key is a key nobody owns.
        let plain = Rig(desc: omega, keys: .empty)
        plain.pad.keys(reportID: 1, bits: 0, usages: [f21])
        XCTAssertEqual(plain.got.map(\.usage), [f21])
        XCTAssertEqual(plain.pad.heldGKeys, 0)
        XCTAssertTrue(plain.delivered.isEmpty)
    }

    func testTheDigitOfALearnedGKeyIsAKeyNobodyOwnsAndAnUnlearnedGKeysDigitIsStillItsOwn() {
        let r = Rig(desc: omega, keys: learned(["g3": f21]))
        r.pad.keys(reportID: 1, bits: 0, usages: [digit3])
        XCTAssertEqual(r.got.map(\.usage), [digit3], "G3's digit is nobody's now (Learn may hand it to a paddle)")
        r.pad.keys(reportID: 1, bits: 0, usages: [])
        r.got = []
        r.pad.keys(reportID: 1, bits: 0b00001, usages: [0x1E])
        XCTAssertEqual(r.got.map(\.control), ["g1"], "G1 unlearned: its digit is G1")
    }

    func testALearnedG2IsAPlainKeyNoVolumeAndAnUnlearnedOneKeepsTheMediaRule() {
        let plain = Rig(desc: omega, keys: .empty)
        plain.pad.keys(reportID: 3, bits: 0b00010, usages: [])               // the factory Consumer key
        XCTAssertTrue(plain.pad.isHeldViaConsumer(control: "g2"), "unlearned: G2 arrives as volume down")
        let r = Rig(desc: omega, keys: learned(["g2": f20]))
        r.pad.keys(reportID: 1, bits: 0b00010, usages: [f20])
        XCTAssertFalse(r.pad.isHeldViaConsumer(control: "g2"), "learned: a plain key")
        XCTAssertEqual(r.pad.heldGKeys, 0b00010)
    }

    func testTheForwarderOfKeysNobodyOwnsLetsTheLearnedKeyOfAGKeyBe() {
        // F19 can be typed (macOS has a key for it); exclusive: a key nobody owns is sent as itself.
        let plain = Rig(desc: omega, keys: .empty, exclusive: true)
        plain.pad.keys(reportID: 1, bits: 0, usages: [f19])
        XCTAssertEqual(plain.poster.take(), ["down unowned.\(f19) key:7:\(f19)"], "unlearned: F19 is nobody's, so it is sent as itself")
        let r = Rig(desc: omega, keys: learned(["g1": f19]), exclusive: true)
        r.pad.keys(reportID: 1, bits: 0b00001, usages: [f19])
        XCTAssertEqual(r.poster.take(), ["down g1 key:7:\(f19)"], "learned: it is G1's, typed as G1's own key, not forwarded as an unowned one")
        r.pad.keys(reportID: 1, bits: 0, usages: [])
        XCTAssertEqual(r.poster.take(), ["up g1 key:7:\(f19)"])
    }

    func testTheOwnersSetUpEveryGKeyLearnedAndEveryOneIsItsOwnControl() {
        // G1-G5 on F19-F23 and the paddles on F15-F18 and the side buttons on F13-F14: one by one, each is its own control and nothing is unowned.
        var pairs = ["sax_left": f13, "sax_right": f14, "paddle_outer_left": f15]
        pairs["paddle_inner_left"] = 0x6B; pairs["paddle_inner_right"] = 0x6C; pairs["paddle_outer_right"] = 0x6D
        for (i, u) in [f19, f20, f21, f22, f23].enumerated() { pairs["g\(i + 1)"] = u }
        let keys = learned(pairs)
        XCTAssertEqual(keys.keys.count, 11)
        let r = Rig(desc: omega, keys: keys)
        for (i, u) in [f19, f20, f21, f22, f23].enumerated() {
            r.got = []
            r.pad.keys(reportID: 1, bits: UInt8(1 << i), usages: [u])
            XCTAssertEqual(r.got.map(\.control), ["g\(i + 1)"])
            XCTAssertEqual(r.pad.heldGKeys, UInt8(1 << i))
            r.pad.keys(reportID: 1, bits: 0, usages: [])
        }
        XCTAssertTrue(r.got.allSatisfy { $0.usage == nil })
    }

    // MARK: Layers

    func testAGKeyButtonShifterOnALearnedKeyHoldsItsLayer() {
        let r = Rig(desc: omega, keys: learned(["g3": f21])) {
            $0.outputs["g3"] = .shifter(1)
            $0.layers = [1: ["a": .key(KeyChord.key(20)!)]]
        }
        r.pad.keys(reportID: 1, bits: 0b00100, usages: [f21])                // G3 (F21) down: Shift 1
        _ = r.poster.take()
        r.xinput(1)                                                          // A, pressed under Shift 1
        XCTAssertEqual(r.poster.take(), ["down a key:7:20"], "the layer of the shifter whose key is F21")
        r.xinput(0)
        XCTAssertEqual(r.poster.take(), ["up a key:7:20"])
        r.pad.keys(reportID: 1, bits: 0, usages: [])
        r.xinput(1)
        XCTAssertEqual(r.poster.take(), [], "no shifter: Base, and A sends the pad's A")
    }

    func testALayerPickOfALearnedGKeyTypesUnderTheShifter() {
        let r = Rig(desc: omega, keys: learned(["g3": f21])) {
            $0.outputs["g1"] = .shifter(1)
            $0.layers = [1: ["g3": .key(KeyChord.key(8)!)]]
        }
        r.pad.keys(reportID: 1, bits: 0b00001, usages: [0x1E])               // G1 (its digit, unlearned): Shift 1
        _ = r.poster.take()
        r.pad.keys(reportID: 1, bits: 0b00101, usages: [0x1E, f21])           // G3 (F21) under it
        XCTAssertEqual(r.poster.take(), ["down g3 key:7:8"], "G3's pick of Shift 1")
        r.pad.keys(reportID: 1, bits: 0b00001, usages: [0x1E])
        XCTAssertEqual(r.poster.take(), ["up g3 key:7:8"])
    }

    // MARK: The input monitor's rows

    func testTheInputMonitorNamesAGKeysLearnedKeyAsThatGKey() throws {
        let profile = try XCTUnwrap(DevInputMonitorProfile(description: omega, layout: ControlLayout.loadBundled(forDevice: "omega"), learned: learned(["g3": f21])))
        let table = try XCTUnwrap(profile.rows["pcMode"])
        XCTAssertEqual(table["key F21"]?.control, "g3")
        XCTAssertNil(table["key 3"], "G3's digit is not its row any more")
        XCTAssertEqual(table["key 1"]?.control, "g1", "G1 is as it was")
        let plain = try XCTUnwrap(DevInputMonitorProfile(description: omega, layout: nil))
        XCTAssertEqual(plain.rows["pcMode"]?["key 3"]?.control, "g3")
        XCTAssertNil(plain.rows["pcMode"]?["key F21"])
        // A key report with F21 is "key F21 = G3 down", and G3 lights.
        var c = DevInputMonitorCore(profile: profile)
        let keys = DevDeviceInterface(src: 2, vendorId: ListenFixtures.vendorId, productId: 0x3a2a, productString: ListenFixtures.productName, primaryUsagePage: 1,
                                      primaryUsage: 6, usagePairs: [DevUsagePair(usagePage: 1, usage: 6), DevUsagePair(usagePage: 0x0c, usage: 1)],
                                      maxInputReportSize: 64, descriptor: ListenFixtures.descriptor(keyboardHex))
        let t0: UInt64 = 10_000_000_000
        c.interface(.attached(keys), tNs: t0)
        c.report(src: 2, id: 3, bytes: [3, 0], tNs: t0 + 1_500_000_000)
        c.report(src: 2, id: 1, bytes: keyReport(), tNs: t0 + 1_501_000_000)
        c.report(src: 2, id: 1, bytes: keyReport([UInt8(f21)]), tNs: t0 + 1_502_000_000)
        let s = c.snapshot(nowNs: t0 + 1_510_000_000)
        XCTAssertEqual(s.log.first?.text, "key F21 = G3 down")
        XCTAssertEqual(s.lit, ["g3": .pressed])
    }

    // MARK: Learn: the words and the clashes

    private func entry(_ control: String) -> EngineInputEntry { .edge(control, down: true, tNs: 1) }
    private func key(_ usage: Int) -> EngineInputEntry { .usage(usage, down: true, tNs: 1) }

    private func step(_ control: String, _ e: EngineInputEntry, keys: LearnedKeys = .empty) -> KeyLearning.Step {
        let layout = ControlLayout.loadBundled(forDevice: "omega")!
        return KeyLearning(control: control, description: omega, label: { layout.control(id: $0)?.label ?? $0 }).step(e, learned: keys)
    }

    func testAGKeyLearnsTheKeyItSendsAndAKeyThatIsAnyOthersIsRefused() {
        XCTAssertEqual(step("g3", key(f21)), .learned(usage: f21))
        XCTAssertEqual(step("g3", key(f19)), .learned(usage: f19))
    }

    func testLearnRefusesAKeyThatBelongsToAnotherControlWhereAGKeyIsOneOfThem() {
        let keys = learned(["paddle_outer_left": f13, "g1": f19])
        // Learning a G-key: another control's learned key, or another G-key's current key, is refused.
        XCTAssertEqual(step("g3", entry("paddle_outer_left"), keys: keys),
                       .refused("F13 is Paddle outer left's key already. Choose another key for it in SCUF's app."))
        XCTAssertEqual(step("g3", entry("g1"), keys: keys), .refused("F19 is G1's key already. Choose another key for it in SCUF's app."), "G1's learned key")
        XCTAssertEqual(step("g3", entry("g2"), keys: keys), .refused("It sent G2's key. Choose another key for it in SCUF's app."), "G2's default key (its digit)")
        // Learning a paddle or a side button: a G-key's current key is refused, learned or default.
        XCTAssertEqual(step("sax_left", entry("g1"), keys: keys), .refused("F19 is G1's key already. Choose another key for it in SCUF's app."))
        XCTAssertEqual(step("sax_left", entry("g5"), keys: keys), .refused("It sent G5's key. Choose another key for it in SCUF's app."),
                       "a button that sends 1-5 is a G-key while that G-key has no learned key")
        // The key arriving as a key nobody owns (an owner's file edited by hand, a race): the same rules.
        XCTAssertEqual(step("sax_left", key(digit3), keys: keys), .refused("It sent G3's key. Choose another key for it in SCUF's app."))
        XCTAssertEqual(step("sax_left", key(f19), keys: keys), .refused("F19 is G1's key already. Choose another key for it in SCUF's app."))
        XCTAssertEqual(step("g3", key(f13), keys: keys), .refused("F13 is Paddle outer left's key already. Choose another key for it in SCUF's app."))
        // A G-key whose own key is learned again by pressing it changes nothing; a key that is free is learned.
        XCTAssertEqual(step("g1", entry("g1"), keys: keys), .learned(usage: f19))
        XCTAssertEqual(step("g1", key(f20), keys: keys), .learned(usage: f20))
        // The digit of a G-key that has a learned key is free again: a paddle may be given it.
        XCTAssertEqual(step("sax_left", key(0x1E), keys: keys), .learned(usage: 0x1E), "G1 has F19 now; its digit 1 is nobody's")
    }

    func testPaddlesStillMoveAKeyBetweenThemselves() {
        let keys = learned(["paddle_outer_left": f13])
        XCTAssertEqual(step("paddle_inner_left", entry("paddle_outer_left"), keys: keys), .learned(usage: f13),
                       "as before O7n: the key moves (the model says \"F13 was Paddle outer left's; now ...\")")
    }

    // MARK: Learn through the model, and the file

    @MainActor
    private func model(_ keys: LearnedKeys = .empty) -> (ListedMappingModel, LearnedKeysStore) {
        let files = DeviceFiles.device("omega").inFolder(dir)
        let store = LearnedKeysStore(files: files, groups: groups)
        if keys != .empty { store.save(keys) }
        let s = ListedMappingStores(files: files, mapping: MappingStore(files: files), profiles: ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")),
                                    state: .forDevice(files), learned: store)
        let m = ListedMappingModel(description: omega, layout: ControlLayout.loadBundled(forDevice: "omega")!, stores: s)
        m.beginRemapping()
        m.setMirror(up: true)
        return (m, store)
    }

    @MainActor
    func testLearningAGKeyKeepsItInTheSameFileAndMakesItsMenuTheLearnedKeys() {
        let (m, store) = model()
        m.learnKey(for: "g3")
        XCTAssertEqual(ListedMappingHint.text(m), "Press G3 once…")
        m.receive(input: [key(f21)])
        XCTAssertEqual(ListedMappingHint.text(m), "Learned: G3 sends the key F21.")
        XCTAssertEqual(store.load().keys, ["g3": f21], "learned-keys.json, keys by control id")
        XCTAssertEqual(m.roles.ownFunctionKeys["g3"], "F21", "its menu's own function is the learned key")
        XCTAssertEqual(m.roles.ownFunctionKeys["g1"], "1", "G1 is as it was")
        XCTAssertEqual(m.mapping.ownButtons["g3"], nil, "a G-key is not given a button after the learnable groups': it keeps its place in the frame")
        XCTAssertEqual(m.mapping.ownButtons["paddle_outer_left"], nil)
        let specs = m.menuSpecs(for: ControlLayout.loadBundled(forDevice: "omega")!.control(id: "g3")!, recentKeys: []) ?? []
        XCTAssertTrue(specs.contains { $0.title == ListedRemapMenuModel.learnAgainTitle }, "learned: it offers to learn it again")
    }

    @MainActor
    func testLearnRefusesAClashingKeyThroughTheModelAndWritesNothing() {
        let (m, store) = model(learned(["paddle_outer_left": f13]))
        let before = store.load()
        m.learnKey(for: "g3")
        m.receive(input: [entry("paddle_outer_left")])
        XCTAssertEqual(ListedMappingHint.text(m), "F13 is Paddle outer left's key already. Choose another key for it in SCUF's app.")
        XCTAssertEqual(store.load(), before)
        m.learnKey(for: "paddle_inner_left")
        m.receive(input: [entry("g2")])
        XCTAssertEqual(ListedMappingHint.text(m), "It sent G2's key. Choose another key for it in SCUF's app.")
        XCTAssertEqual(store.load(), before)
        XCTAssertTrue(store.backups().isEmpty)
    }

    func testAnOldFileLoadsUnchangedAndAGKeyFileRoundTripsWithTheVersionUnchanged() throws {
        let files = DeviceFiles.device("omega").inFolder(dir)
        let store = LearnedKeysStore(files: files, groups: groups)
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let old = #"{"keys":{"paddle_inner_left":104,"sax_right":105},"version":1}"#
        try Data(old.utf8).write(to: store.url)
        XCTAssertEqual(store.load().keys, ["paddle_inner_left": 104, "sax_right": 105], "the file before O7n loads as it was")
        XCTAssertEqual(GKeySources.derive(from: omega, learned: store.load()), GKeySources.derive(from: omega))
        XCTAssertEqual(LearnedKeys.version, 1, "the format allows the ids g1...g5: the version is unchanged")
        var keys = store.load()
        keys = keys.assigning(f21, to: ["g3"], in: groups)
        XCTAssertTrue(store.save(keys))
        let text = try String(contentsOf: store.url, encoding: .utf8)
        XCTAssertTrue(text.contains("\"g3\" : 112") && text.contains("\"version\" : 1"), text)
        XCTAssertEqual(store.load().keys, ["paddle_inner_left": 104, "sax_right": 105, "g3": f21])
        // A file that gives a G-key a key a paddle has: the paddle (earlier in the list) keeps it.
        try Data(#"{"keys":{"sax_right":105,"g2":105},"version":1}"#.utf8).write(to: store.url)
        XCTAssertEqual(store.load().keys, ["sax_right": 105])
    }

    @MainActor
    func testLearnAllWalksThePaddlesThenTheSideButtonsThenG1ToG5() {
        let (m, _) = model()
        m.walkPause = 0.02
        XCTAssertTrue(m.startLearnAll())
        XCTAssertEqual(m.walk?.controls, ["paddle_outer_left", "paddle_inner_left", "paddle_inner_right", "paddle_outer_right", "sax_left", "sax_right",
                                          "g1", "g2", "g3", "g4", "g5"])
        XCTAssertEqual(ListedMappingHint.text(m), "Learn 1 of 11 · Paddle outer left — press it once…")
        m.endLearnAll()
    }
}
