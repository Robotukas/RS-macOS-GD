import XCTest
@testable import GDHub

/// O7b of docs/plans/omega-plan.md: the engine reads every key of the receiver's keyboard interface. A key a controller's learned keys name is that
/// control's frame button (after the G-keys), so the mapping, the pad, the lighting and the mirror treat it as a G-key; a key nobody owns reaches the
/// mirror only; G1-G5 are as they were.
final class OmegaLearnedKeysTests: XCTestCase {
    private let envision = "envision-pro", omega = "omega"
    private let keyboardHex = "scuf-omega/captures/desc_pc_if1_keyboard.hex"
    /// The Omega's desc with a two-control group added as the seventh (the touchpad's halves are not learnable in the Omega's own description:
    /// docs/plans/omega-plan.md O7b scope change; the engine's groups are generic, so a shared key is tested here).
    private let desc: DeviceDescription = {
        var d = DeviceRegistry.all.first { $0.id == "omega" }!
        d.learnableControls = (d.learnableControls ?? []) + [["touchpad_left", "touchpad_right"]]
        d.engineRead?.keyList.touch = nil           // O7c reads the halves from the touch report; this tests the generic shared-key mechanism without it
        return d
    }()

    private final class Recorder: PadArbiterEffects {
        func releaseHeldOutputs() {}
        func padNeutral() {}
        func resetEchoState() {}
        func setMapping(forDevice id: String) {}
        func controllerStatus(_ status: ControllerStatus) {}
        func invalidateMapping() {}
        func driverChanged(from: String?, to: String?) {}
    }
    private final class Clock: @unchecked Sendable { var ns: UInt64 = 10_000_000_000 }

    private var env = ManualScheduler()
    private var clock = Clock()
    private var arbiter: PadArbiter!
    private var pad: OmegaPad!
    private var mirror: InputMirror!
    private var delivered: [GamepadFrame] = []
    private var got: [EngineInputEntry] = []
    private var held: [Bool] = []

    // The F13 key of the inner left paddle, F16 of the touchpad (usages 0x68, 0x6B), as the owner might give them.
    private let f13 = 0x68, f16 = 0x6B, f17 = 0x6C
    private var groups: [[String]] { desc.frameGroups }          // O7n: the groups with a frame button (the G-keys keep their own)

    override func setUp() {
        env = ManualScheduler(); clock = Clock(); delivered = []; got = []; held = []
        arbiter = PadArbiter(devices: [.init(id: envision, displayName: "SCUF Envision Pro", hasDriverPath: true),
                                       .init(id: omega, displayName: "SCUF Omega", hasDriverPath: false)], scheduler: env, effects: Recorder())
        let c = clock
        pad = OmegaPad(id: omega, displayName: "SCUF Omega", queue: nil, arbiter: arbiter, clock: { c.ns })
        pad.deliver = { [unowned self] f, _ in delivered.append(f) }
        pad.onGKeysHeldChange = { [unowned self] h in held.append(h) }
        mirror = InputMirror(device: omega, map: OmegaPadParts.mirrorMap(desc, .none), clock: { c.ns })
        pad.attach(mirror)
        pad.setGKeyUsages(Set(GKeySources.derive(from: desc).filter { $0.page == 7 }.map(\.usage)))
        pad.xinputOpenChanged(true)
        pad.keyboardOpenChanged(true)
        clock.ns += 2_000_000
        pad.xinput(frame: GamepadFrame(), atNs: clock.ns)
        delivered = []
    }

    private func plan(_ pairs: [(group: Int, usage: Int)]) -> LearnedKeyPlan {
        var keys = LearnedKeys()
        for p in pairs { keys = keys.assigning(p.usage, to: groups[p.group], in: groups) }
        return LearnedKeyPlan(groups: groups, keys: keys)
    }

    private func learn(_ p: LearnedKeyPlan) {
        pad.setLearned(buttonsByUsage: p.buttonsByUsage)
        mirror.setMap(OmegaPadParts.mirrorMap(desc, p))
    }

    private func subscribe() { mirror.add(token: "t") { [unowned self] in got += $0 } }

    // MARK: The decoder reads every key of the list

    private func decoder() throws -> KeyListDecoder {
        try XCTUnwrap(KeyListDecoder(descriptor: ListenFixtures.descriptor(keyboardHex), sources: GKeySources.derive(from: desc),
                                     keyListReportID: try XCTUnwrap(desc.engineRead).keyList.reportID))
    }

    private func keyReport(_ keys: [UInt8] = [], modifiers: UInt8 = 0) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 17)
        b[0] = 1; b[1] = modifiers
        for (i, k) in keys.enumerated() { b[2 + i] = k }
        return b
    }

    func testTheDecoderReportsEveryKeyOfTheListAndTheModifiersAndGKeysAsBefore() throws {
        let d = try decoder()
        XCTAssertEqual(d.watchedReportIDs, [1, 3], "the same reports as before: the touch pad's is not watched")
        XCTAssertEqual(d.decode(reportID: 1, bytes: keyReport())?.keys, [])
        let one = try XCTUnwrap(d.decode(reportID: 1, bytes: keyReport([0x68])))
        XCTAssertEqual(one.keys, [0x68]); XCTAssertEqual(one.bits, 0)
        let mixed = try XCTUnwrap(d.decode(reportID: 1, bytes: keyReport([0x6B, 0x1F, 0x68], modifiers: 0x02)))
        XCTAssertEqual(mixed.keys, [0x1F, 0x68, 0x6B, 0xE1], "the digit 2 (G2), F13, F16 and the left shift, once each, ascending")
        XCTAssertEqual(mixed.bits, 0b00010, "G2 as ever")
        XCTAssertEqual(d.gBits(reportID: 1, bytes: keyReport([0x1E])), 1, "gBits is unchanged")
        XCTAssertNil(d.decode(reportID: 1, bytes: keyReport([0x01, 0x01, 0x01])), "a rollover report says nothing")
        XCTAssertEqual(d.decode(reportID: 3, bytes: [3, 0x01, 0])?.bits, 0b01000, "the factory consumer key (G4) is as it was")
        XCTAssertEqual(d.decode(reportID: 3, bytes: [3, 0x01, 0])?.keys, [], "and is no key of the keyboard page")
        XCTAssertNil(d.decode(reportID: 2, bytes: [UInt8](repeating: 0, count: 14)))
    }

    // MARK: A learned usage is its control's frame button

    func testALearnedUsageBecomesItsControlsFrameButtonAndAFrameGoesToThePad() {
        learn(plan([(1, f13)]))                                       // the inner left paddle
        pad.keys(reportID: 1, bits: 0, usages: [f13])
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered[0].buttons, 1 << 20, "button 21: the second group's place after button 20")
        XCTAssertEqual(pad.heldLearned, 0b10, "the group's bit above the G-keys (bit 0 is the first group's)")
        XCTAssertEqual(pad.heldGKeys, 0)
        pad.keys(reportID: 1, bits: 0, usages: [])
        XCTAssertEqual(delivered.count, 2)
        XCTAssertEqual(delivered[1].buttons, 0)
    }

    func testItMapsThroughAProfilePickToThePadLikeAGKey() {
        let p = plan([(1, f13), (6, f16)])
        var m = p.applying(to: .default, extraControls: desc.learnableExtraControls)
        m.outputs["paddle_inner_left"] = .pad(.a)
        m.outputs["touchpad_left"] = .pad(.b)
        m.outputs["touchpad_right"] = .pad(.b)
        learn(p)
        pad.keys(reportID: 1, bits: 0, usages: [f13])
        XCTAssertTrue(PassthroughPadMapper.padState(delivered.last!, m).buttons.contains(.a), "the paddle's pick reaches the pad")
        XCTAssertFalse(PassthroughPadMapper.padState(delivered.last!, m).buttons.contains(.b))
        pad.keys(reportID: 1, bits: 0, usages: [f13, f16])
        let both = PassthroughPadMapper.padState(delivered.last!, m).buttons
        XCTAssertTrue(both.contains(.a) && both.contains(.b), "the touchpad's two halves are one key: both picks")
        pad.keys(reportID: 1, bits: 0, usages: [])
        XCTAssertTrue(PassthroughPadMapper.padState(delivered.last!, m).buttons.isEmpty)
        // The mapper never saw the key itself, only the frame bit; an unmapped learned control sends nothing to the pad.
        var plain = p.applying(to: .default, extraControls: desc.learnableExtraControls)
        plain.outputs = [:]
        pad.keys(reportID: 1, bits: 0, usages: [f13])
        XCTAssertTrue(PassthroughPadMapper.padState(delivered.last!, plain).buttons.isEmpty)
    }

    func testKeysAndPicksOfALearnedControlGoToTheRouterToo() {
        let p = plan([(0, f13)])
        var m = p.applying(to: .default, extraControls: desc.learnableExtraControls)
        m.outputs["paddle_outer_left"] = .key(KeyChord.key(20)!)
        XCTAssertEqual(m.effectiveOutput("paddle_outer_left"), .key(KeyChord.key(20)!))
        XCTAssertTrue(m.isRemapped("paddle_outer_left"))
        var f = GamepadFrame(); f.buttons = 1 << 19
        XCTAssertTrue(m.isActive("paddle_outer_left", f))
        // A control beyond the Envision's lists is mapped only where the controller names it.
        var t = p.applying(to: .default, extraControls: desc.learnableExtraControls)
        t.outputs["touchpad_right"] = .pad(.view)
        XCTAssertEqual(t.effectiveOutput("touchpad_right"), .pad(.view))
        XCTAssertEqual(ControlMapping.default.effectiveOutput("touchpad_right"), .nothing)
        var envisionLike = ControlMapping.default
        envisionLike.outputs["touchpad_right"] = .pad(.view)
        XCTAssertEqual(envisionLike.effectiveOutput("touchpad_right"), .nothing, "the Envision's mapping has no such control")
        XCTAssertEqual(t.sourcesByOutput()[.view]?.contains("touchpad_right"), true, "a control beyond the Envision's lists feeds the pad once the mapping names it")
    }

    func testAnUnlearnedUsageReachesOnlyTheMirrorNeverThePad() {
        subscribe()
        got = []
        pad.keys(reportID: 1, bits: 0, usages: [f13])
        XCTAssertTrue(delivered.isEmpty, "no frame for a key nobody owns")
        XCTAssertEqual(pad.heldGKeys, 0); XCTAssertEqual(pad.heldLearned, 0)
        XCTAssertEqual(got.map(\.usage), [f13]); XCTAssertEqual(got.map(\.down), [true]); XCTAssertEqual(got.map(\.control), [""])
        XCTAssertTrue(got[0].isEdge)
        pad.keys(reportID: 1, bits: 0, usages: [])
        XCTAssertEqual(got.map(\.down), [true, false], "and its release")
        XCTAssertTrue(delivered.isEmpty)
        // A modifier is an unlearned usage too (Learn refuses it by name).
        got = []
        pad.keys(reportID: 1, bits: 0, usages: [0xE1])
        XCTAssertEqual(got.map(\.usage), [0xE1])
        XCTAssertTrue(delivered.isEmpty)
    }

    func testNothingIsSentWhileNobodySubscribes() {
        pad.keys(reportID: 1, bits: 0, usages: [f13, 0xE1])
        pad.keys(reportID: 1, bits: 0, usages: [])
        XCTAssertEqual(mirror.entriesSent, 0)
        XCTAssertNil(pad.mirrorUsageSink)
        subscribe()
        XCTAssertNotNil(pad.mirrorUsageSink)
        mirror.remove(token: "t")
        XCTAssertNil(pad.mirrorUsageSink, "the hook is cleared with the last subscriber")
    }

    func testGKeysAreAsTheyWereAndTheirDigitIsNotAnUnlearnedUsage() {
        subscribe()
        got = []
        learn(plan([(1, f13)]))
        pad.keys(reportID: 1, bits: 0b00001, usages: [0x1E])           // G1: the digit 1 is in the key list as well
        XCTAssertEqual(pad.heldGKeys, 1)
        XCTAssertEqual(delivered.last?.buttons, 1 << 11, "button 12, as ever")
        XCTAssertEqual(got.map(\.control), ["g1"], "G1 as its own control; its digit is not reported as a key nobody owns")
        XCTAssertTrue(got.allSatisfy { $0.usage == nil })
        pad.keys(reportID: 1, bits: 0b00001, usages: [0x1E, f13])      // G1 and the paddle together
        XCTAssertEqual(delivered.last?.buttons, (1 << 11) | (1 << 20))
        pad.keys(reportID: 1, bits: 0, usages: [])
        XCTAssertEqual(delivered.last?.buttons, 0)
        XCTAssertEqual(got.map(\.control), ["g1", "paddle_inner_left", "g1", "paddle_inner_left"])
        XCTAssertEqual(got.map(\.down), [true, true, false, false])
    }

    func testTheMirrorSaysTheLearnedControlsIdLikeAGKeyAndBothTouchpadHalves() {
        subscribe()
        got = []
        learn(plan([(1, f13), (6, f16)]))
        pad.keys(reportID: 1, bits: 0, usages: [f13])
        pad.keys(reportID: 1, bits: 0, usages: [f13, f16])
        pad.keys(reportID: 1, bits: 0, usages: [])
        let edges = got.filter { $0.usage == nil }.map { "\($0.control):\($0.down == true ? "down" : "up")" }
        XCTAssertEqual(edges, ["paddle_inner_left:down", "touchpad_left:down", "touchpad_right:down",
                               "paddle_inner_left:up", "touchpad_left:up", "touchpad_right:up"])
        XCTAssertTrue(got.filter { $0.usage != nil }.isEmpty, "a learned key is never also a key nobody owns")
        // The app puts them back into a frame the page lights from.
        var live = EngineInputLive()
        live.apply([.edge("touchpad_left", down: true, tNs: 1), .edge("touchpad_right", down: true, tNs: 1), .usage(f13, down: true, tNs: 1)])
        XCTAssertEqual(live.down, ["touchpad_left", "touchpad_right"], "a key nobody owns lights nothing")
        let p = plan([(6, f16)])
        let m = p.applying(to: .default, extraControls: desc.learnableExtraControls)
        let frame = live.frame(ownButtons: m.ownButtons)
        XCTAssertEqual(frame.buttons, 1 << 25)
        XCTAssertTrue(m.isActive("touchpad_left", frame) && m.isActive("touchpad_right", frame))
        let levels = RemapLighting.levels(frame: frame, mapping: m, controls: ControlLayout.loadBundled(forDevice: "omega")!.controls)
        XCTAssertEqual(levels["touchpad_left"], .pressed); XCTAssertEqual(levels["touchpad_right"], .pressed)
        XCTAssertNil(levels["paddle_inner_left"])
    }

    func testAKeyLearnedWhileItIsHeldIsItsControlFromThatMomentAndTheMirrorIsTold() {
        subscribe()
        pad.keys(reportID: 1, bits: 0, usages: [f13])                 // pressed for Learn: a key nobody owns
        XCTAssertTrue(delivered.isEmpty)
        got = []
        learn(plan([(1, f13)]))                                       // Learn stored it while the key is still down
        XCTAssertEqual(delivered.last?.buttons, 1 << 20, "now the control's button is down in the pad's frame")
        let t = got.map { "\($0.control.isEmpty ? "key \($0.usage ?? 0)" : $0.control):\($0.down == true ? "down" : "up")" }
        XCTAssertTrue(t.contains("paddle_inner_left:down") && t.contains("key \(f13):up"), "\(t)")
        got = []
        pad.keys(reportID: 1, bits: 0, usages: [])
        XCTAssertEqual(got.map(\.control), ["paddle_inner_left"])
        XCTAssertEqual(delivered.last?.buttons, 0)
    }

    func testAKeyMovedToAnotherControlMovesTheButton() {
        subscribe()
        learn(plan([(1, f13)]))
        pad.keys(reportID: 1, bits: 0, usages: [f13])
        XCTAssertEqual(delivered.last?.buttons, 1 << 20)
        pad.keys(reportID: 1, bits: 0, usages: [])
        learn(plan([(2, f13)]))                                       // learned again for the inner right paddle
        delivered = []
        pad.keys(reportID: 1, bits: 0, usages: [f13])
        XCTAssertEqual(delivered.last?.buttons, 1 << 21)
        XCTAssertEqual(pad.heldLearned, 0b100)
    }

    func testTheMirrorMapKeepsWhatWasSentAndTellsAControlThatStopsBeingAButton() {
        subscribe()
        learn(plan([(1, f13)]))
        pad.keys(reportID: 1, bits: 0, usages: [f13])
        got = []
        learn(.none)                                                  // the file was removed while the key is held
        XCTAssertTrue(got.contains(.edge("paddle_inner_left", down: false, tNs: clock.ns)), "told let go: \(got)")
        XCTAssertEqual(got.filter { $0.usage != nil }.map(\.usage), [f13], "and the key is an unowned one again")
        XCTAssertEqual(mirror.map.digitals.contains("paddle_inner_left"), false)
    }

    // MARK: What counts as a key held (the key silence never changes mid-press)

    func testAnyKeyOfTheReceiversKeyboardCountsAsHeld() {
        pad.keys(reportID: 1, bits: 0, usages: [f13])                 // not a G-key, not learned
        XCTAssertEqual(held, [true])
        pad.keys(reportID: 1, bits: 0, usages: [])
        XCTAssertEqual(held, [true, false])
        learn(plan([(1, f13)]))
        pad.keys(reportID: 1, bits: 0, usages: [f13])
        XCTAssertEqual(held, [true, false, true], "a learned control's key too")
        pad.keys(reportID: 1, bits: 0b00001, usages: [f13, 0x1E])
        XCTAssertEqual(held, [true, false, true], "no change of 'any'")
        pad.keys(reportID: 1, bits: 0, usages: [])
        XCTAssertEqual(held.last, false)
    }

    func testTheKeysAreClearedWhenTheKeyboardGoesAway() {
        learn(plan([(1, f13)]))
        pad.keys(reportID: 1, bits: 0, usages: [f13])
        XCTAssertEqual(pad.heldLearned, 0b10)
        pad.keyboardOpenChanged(false)
        XCTAssertEqual(pad.heldLearned, 0)
        XCTAssertEqual(delivered.last?.buttons, 0)
        XCTAssertEqual(held.last, false)
    }

    func testAKeyChangeWithTheGateClosedIsDroppedForALearnedControlAsForAGKey() {
        learn(plan([(1, f13)]))
        pad.keyboardOpenChanged(false)
        delivered = []
        pad.keys(reportID: 1, bits: 0, usages: [f13])
        XCTAssertTrue(delivered.isEmpty)
        XCTAssertEqual(pad.droppedKeyChanges, 1)
        XCTAssertEqual(pad.heldLearned, 0)
    }
}
