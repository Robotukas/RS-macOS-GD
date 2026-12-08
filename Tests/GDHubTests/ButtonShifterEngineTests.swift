import XCTest
@testable import GDHub

/// O7e of docs/plans/omega-plan.md: what the engine does with Button Shifters. The layer that is on is the one of the shifter pressed last of those
/// held; a control that goes down keeps the layer it went down in until it is let go (nothing sticks, nothing fires twice); a shifter sends nothing;
/// a control with no pick in a layer sends its Base pick; a G-key with a pick in some layer is switched off and typed by the engine where the layer
/// on leaves it "as the controller sends it". The Envision has no layers and works as it did.
///
/// The frames are the canonical ones (`ControlMapping.default`'s buttons: A 1, B 2, X 3, Y 4 ... G1 12 ... G5 16).
final class ButtonShifterEngineTests: XCTestCase {
    private let q = KeyChord.key(20)!, e = KeyChord.key(8)!, w = KeyChord.key(26)!, r = KeyChord.key(21)!
    private let digit3 = KeyChord.key(0x20)!, digit1 = KeyChord.key(0x1e)!

    private final class Poster: OutputPosting {
        let pointerInput = PointerInput()
        var events: [String] = []
        func press(source: String, output: PostedOutput, down: Bool) { events.append("\(down ? "down" : "up") \(source) \(output.controlOutput.string)") }
        func pointerWake() { events.append("wake") }
        func releaseAll(_ reason: ReleaseReason, wait: Bool) { events.append("release \(reason.rawValue)") }
        func setNeeded(_ needed: Bool) { events.append("needed \(needed)") }
        func take() -> [String] { defer { events = [] }; return events }
    }

    private enum B { static let a: UInt32 = 1, b: UInt32 = 2, x: UInt32 = 4, y: UInt32 = 8, g1: UInt32 = 1 << 11, g2: UInt32 = 1 << 12, g3: UInt32 = 1 << 13 }

    private func frame(_ buttons: UInt32 = 0, x: Int16 = 0, y: Int16 = 0) -> GamepadFrame {
        var f = GamepadFrame()
        f.buttons = buttons; f.x = x; f.y = y
        return f
    }

    /// A mapping with Shift 1 on G1 and Shift 2 on G2 (the numbers are the shifters', the layers their own picks).
    private func mapping(base: [String: ControlOutput] = [:], layers: [Int: [String: ControlOutput]]) -> ControlMapping {
        var m = ControlMapping.default
        m.outputs = ["g1": .shifter(1), "g2": .shifter(2)].merging(base) { _, mine in mine }
        m.layers = layers
        return m
    }

    private func rig(_ m: ControlMapping, ownKeys: [String: KeyChord] = [:]) -> (OutputRouter, Poster) {
        let p = Poster()
        let router = OutputRouter(poster: p)
        router.setOwnKeys(ownKeys)
        router.setMapping(m)
        router.step(frame())
        _ = p.take()
        return (router, p)
    }

    // MARK: The layer that is on

    func testTheLayerThatIsOnIsTheOneOfTheShifterPressedLast() {
        let (r, p) = rig(mapping(layers: [1: ["y": .key(q)], 2: ["y": .key(e)]]))
        r.step(frame(B.y)); XCTAssertEqual(p.take(), [], "no shifter held: Base, and Y sends the pad's Y")
        r.step(frame())
        XCTAssertEqual(r.activeLayer, 0)
        r.step(frame(B.g1)); XCTAssertEqual(r.activeLayer, 1)
        r.step(frame(B.g1 | B.y)); XCTAssertEqual(p.take(), ["down y key:7:20"], "Shift 1: Y is Q")
        r.step(frame(B.g1)); XCTAssertEqual(p.take(), ["up y key:7:20"])
        r.step(frame(B.g1 | B.g2)); XCTAssertEqual(r.activeLayer, 2, "both held: the one pressed last decides")
        XCTAssertEqual(r.heldShifterNumbers, [1, 2])
        r.step(frame(B.g1 | B.g2 | B.y)); XCTAssertEqual(p.take(), ["down y key:7:8"], "Shift 2: Y is E")
        r.step(frame(B.g1 | B.g2)); _ = p.take()
        r.step(frame(B.g1)); XCTAssertEqual(r.activeLayer, 1, "the later one let go: the earlier one decides again")
        r.step(frame(B.g1 | B.y)); XCTAssertEqual(p.take(), ["down y key:7:20"])
        r.step(frame(B.y)); XCTAssertEqual(r.activeLayer, 0, "and with none held it is Base")
    }

    func testTheOrderIsTheOrderOfThePressNotOfTheNumber() {
        let (r, _) = rig(mapping(layers: [1: ["y": .key(q)], 2: ["y": .key(e)]]))
        r.step(frame(B.g2)); XCTAssertEqual(r.activeLayer, 2)
        r.step(frame(B.g2 | B.g1)); XCTAssertEqual(r.activeLayer, 1, "Shift 1 was pressed after Shift 2")
        r.step(frame(B.g1)); XCTAssertEqual(r.activeLayer, 1)
        r.step(frame(B.g1 | B.g2)); XCTAssertEqual(r.activeLayer, 2)
    }

    // MARK: Latching

    func testAControlPressedUnderAShifterKeepsItsLayerWhenTheShifterIsLetGoFirst() {
        let (r, p) = rig(mapping(layers: [1: ["y": .key(q)]]))
        r.step(frame(B.g1)); r.step(frame(B.g1 | B.y)); XCTAssertEqual(p.take(), ["down y key:7:20"])
        r.step(frame(B.y)); XCTAssertEqual(p.take(), [], "the shifter went first: Y still holds Q, nothing is let go, nothing else is pressed")
        XCTAssertEqual(r.activeLayer, 0)
        r.step(frame(B.y)); XCTAssertEqual(p.take(), [])
        r.step(frame()); XCTAssertEqual(p.take(), ["up y key:7:20"], "and it goes up with Y: nothing sticks down")
        r.step(frame(B.y)); XCTAssertEqual(p.take(), [], "pressed again with no shifter it is Base: the pad's Y, no key")
    }

    func testAControlPressedBeforeTheShifterKeepsBase() {
        let (r, p) = rig(mapping(base: ["y": .key(w)], layers: [1: ["y": .key(q)]]))
        r.step(frame(B.y)); XCTAssertEqual(p.take(), ["down y key:7:26"], "Base: W")
        r.step(frame(B.y | B.g1)); XCTAssertEqual(p.take(), [], "the shifter comes later: Y does not change, nothing double-fires")
        r.step(frame(B.g1)); XCTAssertEqual(p.take(), ["up y key:7:26"], "it is let go as W")
        r.step(frame(B.g1 | B.y)); XCTAssertEqual(p.take(), ["down y key:7:20"], "and pressed again under the shifter it is Q")
    }

    func testTwoControlsLatchedToDifferentLayersGoUpTheirOwnWay() {
        let (r, p) = rig(mapping(base: ["a": .key(w)], layers: [1: ["y": .key(q)], 2: ["y": .key(e)]]))
        r.step(frame(B.g1 | B.y)); _ = p.take()
        r.step(frame(B.g1 | B.g2 | B.y | B.a)); XCTAssertEqual(p.take(), ["down a key:7:26"], "A is pressed in Shift 2, which has no pick for it: Base")
        r.step(frame(B.g2 | B.a)); XCTAssertEqual(p.take(), ["up y key:7:20"], "Y goes up as Q even though Shift 2 is the layer on")
        r.step(frame(B.g2 | B.y)); XCTAssertEqual(p.take(), ["up a key:7:26", "down y key:7:8"], "Y again, now in Shift 2")
    }

    func testTheShifterSendsNothingByItself() {
        let m = mapping(layers: [1: ["y": .key(q)]])
        let (r, p) = rig(m)
        r.step(frame(B.g1))
        XCTAssertEqual(p.take(), [], "no key, no mouse")
        let layered = r.layered!
        XCTAssertTrue(PassthroughPadMapper.padState(frame(B.g1), layered.mapping).buttons.isEmpty, "and nothing on the pad")
        XCTAssertEqual(PassthroughPadMapper.padState(frame(B.g1 | B.g2), layered.mapping).buttons, [])
        // Not even with a pick in the shifter's own layer: a shifter has none, and stays one in every layer.
        var m2 = m
        m2.layers = [1: ["y": .key(q), "g1": .key(w)], 2: ["g1": .key(e)]]
        let (r2, p2) = rig(m2)
        r2.step(frame(B.g1)); r2.step(frame(B.g1 | B.g2)); r2.step(frame(B.g2))
        XCTAssertEqual(p2.take(), [])
    }

    // MARK: As in Base

    func testAControlWithNoPickInTheLayerSendsItsBasePick() {
        let (r, p) = rig(mapping(base: ["a": .key(w), "b": .mouse(.left)], layers: [1: ["y": .key(q)], 2: ["a": .key(e)]]))
        r.step(frame(B.g1 | B.a)); XCTAssertEqual(p.take(), ["down a key:7:26"], "Shift 1 has no pick for A: Base's W")
        r.step(frame(B.g1 | B.a | B.b)); XCTAssertEqual(p.take(), ["down b mouse:left"])
        r.step(frame()); XCTAssertEqual(Set(p.take()), ["up a key:7:26", "up b mouse:left"])
        r.step(frame(B.g2 | B.a)); XCTAssertEqual(p.take(), ["down a key:7:8"], "Shift 2 has one: E")
    }

    func testAControlWithNoPickAnywhereSendsWhatTheControllerSends() {
        let m = mapping(layers: [1: ["y": .key(q)]])
        let (r, p) = rig(m)
        r.step(frame(B.g1 | B.b)); XCTAssertEqual(p.take(), [])
        XCTAssertEqual(PassthroughPadMapper.padState(frame(B.g1 | B.b), r.layered!.mapping).buttons, [.b], "B reaches the pad in the layer, as the controller sends it")
    }

    func testAPadPickInALayerReachesThePadAndLatches() {
        let (r, _) = rig(mapping(layers: [1: ["a": .pad(.b)]]))
        func pad(_ f: GamepadFrame) -> PadButtons {
            r.step(f)
            return PassthroughPadMapper.padState(f, r.layered!.mapping).buttons
        }
        XCTAssertEqual(pad(frame(B.a)), [.a], "Base")
        XCTAssertEqual(pad(frame()), [])
        XCTAssertEqual(pad(frame(B.g1)), [])
        XCTAssertEqual(pad(frame(B.g1 | B.a)), [.b], "Shift 1: A is B")
        XCTAssertEqual(pad(frame(B.a)), [.b], "the shifter let go first: still B until A is let go")
        XCTAssertEqual(pad(frame()), [])
        XCTAssertEqual(pad(frame(B.a)), [.a])
    }

    func testTheSinkRevisionNamesTheMappingTheFrameRan() {
        let (r, _) = rig(mapping(layers: [1: ["a": .pad(.b)]]))
        r.step(frame(B.a)); let base = r.layered!
        r.step(frame(B.g1)); r.step(frame(B.g1 | B.a)); let shifted = r.layered!
        XCTAssertNotEqual(base.id, shifted.id, "a frame equal to the last is dropped only under the same mapping")
        r.step(frame(B.g1)); r.step(frame(B.g1 | B.a)); XCTAssertEqual(r.layered!.id, shifted.id, "and the same combination is the same mapping")
        XCTAssertEqual(base.mapping.outputs["a"], nil)
        XCTAssertEqual(shifted.mapping.outputs["a"], .pad(.b))
        XCTAssertTrue(shifted.mapping.layers.isEmpty)
    }

    // MARK: G keys

    private func gMapping() -> ControlMapping {
        // G1 is Shift 1; G3 has a pick in Shift 1 only; G2 has a Base pick (and is no shifter here); nothing else is bound.
        mapping(base: ["g2": .key(w)], layers: [1: ["g3": .key(q)]])
    }

    func testAGKeyWithALayerPickIsSwitchedOffAndTypedByTheEngineWhereTheLayerLeavesItAsSent() {
        let m = gMapping()
        XCTAssertTrue(m.isBound("g3"), "it has a pick in a layer: in KeyMute's set")
        XCTAssertFalse(m.isBound("g4"))
        let (r, p) = rig(m, ownKeys: ["g1": digit1, "g2": KeyChord.key(0x1f)!, "g3": digit3, "g4": KeyChord.key(0x21)!])
        r.step(frame(B.g3)); XCTAssertEqual(p.take(), ["down g3 key:7:32"], "Base leaves G3 as sent: the engine types its 3 (G3's own is off)")
        r.step(frame()); XCTAssertEqual(p.take(), ["up g3 key:7:32"])
        r.step(frame(B.g1)); r.step(frame(B.g1 | B.g3)); XCTAssertEqual(p.take(), ["down g3 key:7:20"], "Shift 1: the layer's own pick, not the 3")
        r.step(frame(B.g1)); XCTAssertEqual(p.take(), ["up g3 key:7:20"])
    }

    func testAGKeyLeftAsSentInAnotherLayerIsTypedThereToo() {
        var m = mapping(layers: [1: ["g3": .key(q)]])
        m.outputs["g2"] = .shifter(2)
        m.layers[2] = ["a": .key(w)]
        let (r, p) = rig(m, ownKeys: ["g3": digit3])
        r.step(frame(B.g2)); r.step(frame(B.g2 | B.g3)); XCTAssertEqual(p.take(), ["down g3 key:7:32"], "Shift 2 has no pick for G3: as sent, so the 3")
    }

    func testATypedKeyIsLatchedToo() {
        let (r, p) = rig(gMapping(), ownKeys: ["g3": digit3])
        r.step(frame(B.g3)); XCTAssertEqual(p.take(), ["down g3 key:7:32"])
        r.step(frame(B.g3 | B.g1)); XCTAssertEqual(p.take(), [], "the shifter comes later: G3 stays what it was")
        r.step(frame(B.g1)); XCTAssertEqual(p.take(), ["up g3 key:7:32"], "and goes up as the 3, not as Q")
        r.step(frame(B.g1 | B.g3)); XCTAssertEqual(p.take(), ["down g3 key:7:20"])
    }

    func testAGKeyWithNoPickAnywhereIsLeftToTheController() {
        let (r, p) = rig(gMapping(), ownKeys: ["g4": KeyChord.key(0x21)!])
        r.step(frame(1 << 14)); XCTAssertEqual(p.take(), [], "G4 is not bound: the controller types its own 4 (KeyMute does not switch it off), GDHub types nothing")
    }

    func testAGKeyWithABasePickIsNotTypedAnywhere() {
        let (r, p) = rig(gMapping(), ownKeys: ["g2": KeyChord.key(0x1f)!])
        r.step(frame(B.g2)); XCTAssertEqual(p.take(), ["down g2 key:7:26"], "Base's pick; never the 2 as well")
        r.step(frame()); XCTAssertEqual(p.take(), ["up g2 key:7:26"])
        r.step(frame(B.g1)); r.step(frame(B.g1 | B.g2)); XCTAssertEqual(p.take(), ["down g2 key:7:26"], "Shift 1 has no pick for G2: as in Base")
    }

    func testAGKeyThatIsAShifterIsSwitchedOffAndTypesNothing() {
        let m = mapping(layers: [1: ["y": .key(q)]])
        XCTAssertTrue(m.isBound("g1"))
        let (r, p) = rig(m, ownKeys: ["g1": digit1])
        r.step(frame(B.g1)); r.step(frame()); XCTAssertEqual(p.take(), [])
    }

    func testALearnedControlIsTypedLikeAGKey() {
        var m = ControlMapping.default
        m.outputs = ["g1": .shifter(1)]
        m.layers = [1: ["paddle_outer_left": .key(q)]]
        m.ownButtons = ["paddle_outer_left": 20]
        m.extraControlIDs = []
        let (r, p) = rig(m, ownKeys: ["paddle_outer_left": KeyChord.key(0x68)!])
        let held: UInt32 = 1 << 19
        r.step(frame(held)); XCTAssertEqual(p.take(), ["down paddle_outer_left key:7:104"])
        r.step(frame()); _ = p.take()
        r.step(frame(B.g1)); r.step(frame(B.g1 | held)); XCTAssertEqual(p.take(), ["down paddle_outer_left key:7:20"])
    }

    // MARK: Sticks

    func testAStickInALayerMovesThePointerAndKeepsItWhileDeflected() {
        let (r, p) = rig(mapping(layers: [1: ["left_stick": .pointer(.slow)]]))
        r.step(frame(B.g1, x: 32767))
        XCTAssertEqual(p.take(), ["wake"])
        XCTAssertEqual(p.pointerInput.snapshot().0.speed, .slow)
        XCTAssertEqual(PassthroughPadMapper.padState(frame(B.g1, x: 32767), r.layered!.mapping).lx, 0, accuracy: 0.001, "the pad's stick stays at rest in the layer")
        r.step(frame(0, x: 32767))
        XCTAssertEqual(p.pointerInput.snapshot().0.speed, .slow, "the shifter let go first: the stick keeps the pointer until it is back in the middle")
        XCTAssertEqual(PassthroughPadMapper.padState(frame(0, x: 32767), r.layered!.mapping).lx, 0, accuracy: 0.001)
        r.step(frame(0, x: 0))
        XCTAssertFalse(p.pointerInput.snapshot().0.isActive)
        r.step(frame(0, x: 32767))
        XCTAssertEqual(PassthroughPadMapper.padState(frame(0, x: 32767), r.layered!.mapping).lx, 1, accuracy: 0.001, "deflected again with no shifter it is the pad's stick")
        XCTAssertFalse(p.pointerInput.snapshot().0.isActive)
    }

    func testAStickInALayerCanPressKeysAndLetsGoWhenItChangesLayer() {
        var m = mapping(layers: [1: ["left_stick": .stickKeys(.wasd)]])
        m.outputs["left_stick"] = nil
        let (r, p) = rig(m)
        r.step(frame(B.g1, y: -32767)); XCTAssertEqual(p.take(), ["down left_stick.up key:7:26"])
        r.step(frame(0, y: -32767)); XCTAssertEqual(p.take(), [], "latched")
        r.step(frame()); XCTAssertEqual(p.take(), ["up left_stick.up key:7:26"])
        r.step(frame(0, y: -32767)); XCTAssertEqual(p.take(), [], "no shifter: the pad's stick")
    }

    func testAStickGivenNothingInALayerIsThePadsStickWhereBaseGaveItToThePointer() {
        let m = mapping(base: ["left_stick": .pointer(.fast)], layers: [1: ["left_stick": .nothing]])
        let (r, p) = rig(m)
        r.step(frame(0, x: 32767)); XCTAssertEqual(p.take(), ["wake"], "Base: the pointer")
        r.step(frame()); r.step(frame(B.g1)); r.step(frame(B.g1, x: 32767))
        XCTAssertFalse(p.pointerInput.snapshot().0.isActive, "Shift 1: the pointer is off")
        XCTAssertEqual(PassthroughPadMapper.padState(frame(B.g1, x: 32767), r.layered!.mapping).lx, 1, accuracy: 0.001)
    }

    // MARK: The router and the Envision

    func testWithNoLayersTheRouterIsAsItWas() {
        var m = ControlMapping.default
        m.setOutput(.key(w), for: "a")
        let (r, p) = rig(m)
        XCTAssertNil(r.layered, "no layer in play: the engine's own mapping runs")
        r.step(frame(B.a)); XCTAssertEqual(p.take(), ["down a key:7:26"])
        var plain = ControlMapping.default
        plain.setOutput(.pad(.b), for: "a")
        let (r2, p2) = rig(plain)
        XCTAssertFalse(r2.isActive)
        XCTAssertNil(r2.layered)
        XCTAssertEqual(p2.take(), [])
    }

    func testAShifterWithNoPickInAnyLayerChangesNothingButIsStillNothing() {
        var m = ControlMapping.default
        m.outputs = ["g1": .shifter(1)]
        let (r, p) = rig(m)
        XCTAssertNil(r.layered)
        r.step(frame(B.g1)); r.step(frame())
        XCTAssertEqual(p.take(), [])
    }

    func testTheRouterLetsGoOfWhatItHeldWhenTheMappingChanges() {
        let m = mapping(layers: [1: ["y": .key(q)]])
        let (r, p) = rig(m)
        r.step(frame(B.g1)); r.step(frame(B.g1 | B.y)); _ = p.take()
        var m2 = m
        m2.layers = [1: ["y": .key(e)]]
        r.setMapping(m2)
        XCTAssertEqual(p.take(), ["release mappingChanged", "needed true"])
        XCTAssertEqual(r.heldShifterNumbers, [], "what was held is forgotten")
        r.step(frame(B.g1 | B.y)); XCTAssertEqual(p.take(), [], "held from before: nothing is pressed for it")
        r.step(frame(B.g1)); r.step(frame(B.g1 | B.y)); XCTAssertEqual(p.take(), ["down y key:7:8"])
    }

    func testTheControllerGoingAwayForgetsTheLayer() {
        let (r, p) = rig(mapping(layers: [1: ["y": .key(q)]]))
        r.step(frame(B.g1)); XCTAssertEqual(r.activeLayer, 1)
        r.reset()
        XCTAssertEqual(r.activeLayer, 0)
        r.step(frame()); r.step(frame(B.y)); XCTAssertEqual(p.take(), [])
    }

    func testTheEnvisionsMappingComposesNoLayerWhateverTheLibrarySays() {
        let file = ProfilesFile(profiles: [Profile(id: "e", name: "Default", outputs: ["a": .shifter(1)], layers: [1: ["y": .key(q)]])], otherApps: ["e"])
        let m = ProfileComposer(shared: .default, profiles: file, activeID: "e").composed()
        XCTAssertTrue(m.layers.isEmpty)
        XCTAssertFalse(m.hasShifters)
        let (r, _) = rig(m)
        XCTAssertNil(r.layered)
    }
}
