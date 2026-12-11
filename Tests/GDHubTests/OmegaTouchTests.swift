import XCTest
@testable import GDHub

/// O7c of docs/plans/omega-plan.md: the engine's touchpad. The pad's click is two frame buttons (the half told by finger 1's X at the down edge, the
/// release letting go of the half that was pressed), the fingers ride the frame to the pad's touch fields, both only from the driving controller and
/// only while both readers are open and the Xbox stream is live, both let go wherever the G-keys are, and the mirror tells the app the click's edges
/// (uncapped) and the fingers (edges uncapped, sliding capped at 100 a second).
final class OmegaTouchTests: XCTestCase {
    private let envision = "envision-pro", omega = "omega"
    private let desc: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!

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

    private var layout: TouchLayout { desc.touchLayout! }

    override func setUp() {
        env = ManualScheduler(); clock = Clock(); delivered = []; got = []
        arbiter = PadArbiter(devices: [.init(id: envision, displayName: "SCUF Envision Pro", hasDriverPath: true),
                                       .init(id: omega, displayName: "SCUF Omega", hasDriverPath: false)], scheduler: env, effects: Recorder())
        let c = clock
        pad = OmegaPad(id: omega, displayName: "SCUF Omega", queue: nil, arbiter: arbiter, clock: { c.ns })
        pad.deliver = { [unowned self] f, _ in delivered.append(f) }
        mirror = InputMirror(device: omega, map: OmegaPadParts.mirrorMap(desc, .none), clock: { c.ns })
        pad.attach(mirror)
        pad.setTouch(layout: layout, buttons: desc.touchControls.compactMap { desc.touchButtons[$0] })
        pad.xinputOpenChanged(true)
        pad.keyboardOpenChanged(true)
        clock.ns += 2_000_000
        pad.xinput(frame: GamepadFrame(), atNs: clock.ns)
        delivered = []
    }

    private func touch(_ f1: (x: Int, y: Int)? = nil, _ f2: (x: Int, y: Int)? = nil, click: Bool = false, id1: Int = 2) {
        pad.touch(layout.sample(TouchReportTests.report(f1, f2, click: click, id1: id1))!)
    }

    private func subscribe() { mirror.add(token: "t") { [unowned self] in got += $0 } }

    private let leftBit: UInt32 = 1 << 25, rightBit: UInt32 = 1 << 26        // buttons 26 and 27

    // MARK: The click

    func testAClickOnTheLeftHalfIsTheLeftHalfsFrameButton() {
        touch((300, 500), click: true)
        XCTAssertEqual(delivered.last?.buttons, leftBit, "button 26, after the learnable groups' 20 to 25")
        touch((300, 500))
        XCTAssertEqual(delivered.last?.buttons, 0)
        touch((1500, 500), click: true)
        XCTAssertEqual(delivered.last?.buttons, rightBit, "button 27")
        touch((1500, 500))
        XCTAssertEqual(delivered.last?.buttons, 0)
    }

    func testTheReleaseLetsGoOfTheHalfThatWasPressedEvenWhenTheFingerSlidAcross() {
        touch((300, 500), click: true)
        touch((1700, 500), click: true)                       // slid across while the pad is down
        XCTAssertEqual(delivered.last?.buttons, leftBit, "still the left half")
        touch((1700, 500))
        XCTAssertEqual(delivered.last?.buttons, 0, "the left half is let go of; the right half was never pressed")
    }

    func testTheHalvesAreSeparateButtonsInTheMergedFrameAndKeepTheOtherButtons() {
        var f = GamepadFrame(); f.buttons = 1; f.x = 9000
        clock.ns += 2_000_000
        pad.xinput(frame: f, atNs: clock.ns)
        touch((100, 100), click: true)
        XCTAssertEqual(delivered.last?.buttons, 1 | leftBit)
        XCTAssertEqual(delivered.last?.x, 9000)
        pad.keys(reportID: 1, bits: 0b00010, usages: [0x1F])
        XCTAssertEqual(delivered.last?.buttons, 1 | (1 << 12) | leftBit, "G2 and the click together, each its own bit")
        XCTAssertEqual(pad.heldGKeys, 0b10, "the G-keys are the key word's alone")
        XCTAssertEqual(pad.heldLearned, 0)
    }

    func testAClickChangeIsActivityAndAFingerAloneIsNot() {
        arbiter.presence(envision, .active)
        arbiter.activity(envision)
        XCTAssertEqual(arbiter.driver, envision)
        delivered = []
        touch((300, 500))
        touch((320, 500), (900, 40))
        XCTAssertEqual(arbiter.driver, envision, "a thumb resting on the pad takes nothing over")
        XCTAssertTrue(delivered.isEmpty)
        touch((320, 500), click: true)
        XCTAssertEqual(arbiter.driver, omega, "the click is a press: the last pressed drives")
        XCTAssertEqual(delivered.last?.buttons, leftBit)
    }

    // MARK: The fingers

    func testTheFingersRideTheFrameToThePadsTouchFieldsOnChangeOnly() {
        touch((784, 540))
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered[0].touch, PadTouch(first: PadTouchPoint(id: 2, x: 784, y: 540), second: nil))
        touch((784, 540))
        XCTAssertEqual(delivered.count, 1, "the same sample changes nothing")
        touch((790, 540), (1800, 20), id1: 2)
        XCTAssertEqual(delivered.count, 2)
        XCTAssertEqual(delivered[1].touch.second, PadTouchPoint(id: 3, x: 1800, y: 20))
        touch()
        XCTAssertEqual(delivered.last?.touch, PadTouch.none, "fingers up")
        XCTAssertEqual(delivered.count, 3)
        // A Xbox-protocol packet carries the fingers that are down, so a held finger is never dropped by the next stick move.
        touch((10, 20))
        clock.ns += 2_000_000
        var f = GamepadFrame(); f.x = 5000
        pad.xinput(frame: f, atNs: clock.ns)
        XCTAssertEqual(delivered.last?.touch.first, PadTouchPoint(id: 2, x: 10, y: 20))
        XCTAssertEqual(delivered.last?.x, 5000)
    }

    func testTheFingersReachThePadThroughTheDualSenseReport() {
        touch((784, 540), (100, 100))
        let mapped = PassthroughPadMapper.padState(delivered.last!, ControlMapping.default)
        let bytes = PadReportBuilders.dualSenseUSB(mapped)[0].bytes
        XCTAssertEqual(bytes[33], 2); XCTAssertEqual(bytes[37], 3)
        XCTAssertEqual(Int(bytes[34]) | Int(bytes[35] & 0x0F) << 8, 784)
        XCTAssertEqual(Int(bytes[35] >> 4) | Int(bytes[36]) << 4, 540)
    }

    // MARK: Only the driver's, only while live

    func testTheOmegaNeverDeliversTouchWhileItDoesNotDrive() {
        arbiter.presence(envision, .active)
        arbiter.activity(envision)
        delivered = []
        touch((300, 500))
        touch((300, 500), click: false)
        XCTAssertTrue(delivered.isEmpty)
        XCTAssertEqual(pad.droppedTouchChanges, 2)
        XCTAssertEqual(pad.mergedFrame.touch, .none)
        XCTAssertEqual(pad.mirrorFrame.touch.first?.x, 300, "the mirror sees it whoever drives")
    }

    func testNothingIsDeliveredBeforeBothReadersAreOpenAndTheStreamIsLive() {
        let fresh = OmegaPad(id: omega, displayName: "SCUF Omega", queue: nil, arbiter: arbiter, clock: { [clock] in clock.ns })
        var out: [GamepadFrame] = []
        fresh.deliver = { f, _ in out.append(f) }
        fresh.setTouch(layout: layout, buttons: [26, 27])
        fresh.touch(layout.sample(TouchReportTests.report((5, 5), click: true))!)
        XCTAssertTrue(out.isEmpty)
        XCTAssertEqual(fresh.droppedTouchChanges, 1)
        XCTAssertEqual(fresh.mergedFrame.buttons, 0)
    }

    func testAPadThatReadsNoTouchpadIgnoresTheCall() {
        let plain = OmegaPad(id: omega, displayName: "SCUF Omega", queue: nil, arbiter: arbiter, clock: { [clock] in clock.ns })
        var out: [GamepadFrame] = []
        plain.deliver = { f, _ in out.append(f) }
        plain.touch(layout.sample(TouchReportTests.report((5, 5), click: true))!)
        XCTAssertTrue(out.isEmpty); XCTAssertEqual(plain.touchChanges, 0)
    }

    // MARK: Let go wherever the keys are

    func testFingersAndTheClickAreLetGoWhenTheDriverChanges() {
        arbiter.presence(envision, .active)
        arbiter.activity(omega)
        touch((300, 500), click: true)
        XCTAssertEqual(delivered.last?.buttons, leftBit)
        arbiter.activity(envision)
        pad.driverChanged(from: omega, to: envision)
        XCTAssertEqual(pad.mergedFrame.touch, .none); XCTAssertEqual(pad.mergedFrame.buttons, 0)
        delivered = []
        touch((300, 500))                                      // the release arrives while the Envision drives
        XCTAssertTrue(delivered.isEmpty)
    }

    func testAFingerRestingOnThePadIsTheNewDriversTouchFromTheMomentItDrives() {
        arbiter.presence(envision, .active)
        arbiter.activity(envision)
        touch((300, 500))                                      // dropped: the Envision drives
        XCTAssertEqual(pad.mergedFrame.touch, .none)
        arbiter.activity(omega)
        pad.driverChanged(from: envision, to: omega)
        XCTAssertEqual(delivered.last?.touch.first, PadTouchPoint(id: 2, x: 300, y: 500), "adopted: the finger has not moved, but it is on the pad")
    }

    func testFingersAndTheClickAreLetGoOnWakeOnPresenceLostAndWhenTheKeyboardGoes() {
        touch((300, 500), (900, 60), click: true)
        XCTAssertEqual(delivered.last?.buttons, leftBit)
        pad.didWake()
        XCTAssertEqual(pad.mergedFrame.touch, .none); XCTAssertEqual(pad.mergedFrame.buttons, 0, "wake")
        // Live again, held again, then the keyboard interface goes away: a frame without them is delivered.
        clock.ns += 2_000_000
        pad.xinput(frame: GamepadFrame(), atNs: clock.ns)
        touch((300, 500), click: true)
        XCTAssertEqual(delivered.last?.buttons, leftBit)
        delivered = []
        pad.keyboardOpenChanged(false)
        XCTAssertEqual(delivered.last?.touch, PadTouch.none); XCTAssertEqual(delivered.last?.buttons, 0)
        XCTAssertEqual(pad.mirrorFrame.touch, .none)
        // And presence lost (the Xbox interface gone).
        pad.keyboardOpenChanged(true)
        touch((300, 500), click: true)
        XCTAssertEqual(delivered.last?.buttons, leftBit)
        pad.xinputOpenChanged(false)
        XCTAssertEqual(pad.mergedFrame.touch, .none); XCTAssertEqual(pad.mergedFrame.buttons, 0, "presence lost")
    }

    // MARK: The mirror

    func testTheMirrorTellsTheClickAsTheHalvesOwnEdgesWhoeverDrives() {
        subscribe()
        got = []
        touch((300, 500), click: true)
        touch((1700, 500), click: true)
        touch((1700, 500))
        touch((1700, 500), click: true)
        touch((100, 500))
        let edges = got.filter { $0.finger == nil && $0.usage == nil }.map { "\($0.control):\($0.down == true ? "down" : "up")" }
        XCTAssertEqual(edges, ["touchpad_left:down", "touchpad_left:up", "touchpad_right:down", "touchpad_right:up"])
        arbiter.presence(envision, .active)
        arbiter.activity(envision)
        got = []
        touch((300, 500), click: true)
        XCTAssertEqual(got.filter { $0.finger == nil }.map(\.control), ["touchpad_left"], "even while the Envision drives the pad")
    }

    func testTheMirrorTellsFingersTouchingAndLiftingAsEdgesAndSlidingCapped() {
        subscribe()
        got = []
        touch((100, 100))
        XCTAssertEqual(got.count, 1)
        XCTAssertEqual(got[0].finger, 1); XCTAssertEqual(got[0].down, true); XCTAssertEqual(got[0].x, 100); XCTAssertEqual(got[0].y, 100)
        XCTAssertTrue(got[0].isEdge)
        // Sliding: 20 reports in the same millisecond window: the first goes at once, the rest wait for the cap's interval.
        got = []
        for i in 1...20 { clock.ns += 100_000; touch((100 + i * 40, 100)) }
        let moves = got.filter { $0.finger == 1 && $0.down == nil }
        XCTAssertEqual(moves.count, 1, "movement is capped at \(EngineInputMirrorLimits.analogPerSecond) a second")
        XCTAssertFalse(moves[0].isEdge)
        // The finger now rests: the receiver's touch report stops changing, but the Xbox stream goes on (about 500 a second), and its next packet is what
        // tells the mirror the position the cap held back.
        clock.ns += EngineInputMirrorLimits.analogIntervalNs
        clock.ns += 2_000_000
        pad.xinput(frame: GamepadFrame(), atNs: clock.ns)
        XCTAssertEqual(got.last?.x, 900, "the position the finger rests at always arrives")
        // A second finger touching and both lifting are edges, never capped.
        got = []
        touch((900, 100), (50, 50))
        touch((900, 100))
        touch()
        let t = got.filter { $0.down != nil }.map { "\($0.finger ?? 0):\($0.down == true ? "down" : "up")" }
        XCTAssertEqual(t, ["2:down", "2:up", "1:up"])
        XCTAssertTrue(got.filter { $0.down != nil }.allSatisfy(\.isEdge))
    }

    func testAFirstSubscriberIsToldOfTheFingerThatIsOnThePad() {
        touch((300, 500), (1000, 900))
        subscribe()
        let fingers = got.filter { $0.finger != nil }
        XCTAssertEqual(fingers.map { [$0.finger!, $0.x!, $0.y!] }, [[1, 300, 500], [2, 1000, 900]])
        XCTAssertTrue(fingers.allSatisfy { $0.down == true })
    }

    func testNothingIsSentWhileNobodySubscribes() {
        touch((300, 500), click: true)
        touch()
        XCTAssertEqual(mirror.entriesSent, 0)
        XCTAssertEqual(mirror.stepsRun, 0)
    }

    func testTheAppPutsTheEntriesBackIntoItsFingersAndTheClickedHalf() {
        var live = EngineInputLive()
        live.apply([.finger(1, down: true, x: 784, y: 540, tNs: 1), .finger(2, down: true, x: 10, y: 20, tNs: 1), .edge("touchpad_right", down: true, tNs: 1)])
        XCTAssertEqual(live.fingers, [1: .init(x: 784, y: 540), 2: .init(x: 10, y: 20)])
        XCTAssertFalse(live.isNeutral)
        live.apply([.finger(1, slidTo: 800, 560, tNs: 2), .finger(2, down: false, tNs: 2)])
        XCTAssertEqual(live.fingers, [1: .init(x: 800, y: 560)])
        live.apply([.finger(1, down: false, tNs: 3), .edge("touchpad_right", down: false, tNs: 3)])
        XCTAssertTrue(live.isNeutral)
        let own = desc.ownButtons(plan: .none)
        var m = ControlMapping.default; m.ownButtons = own; m.extraControlIDs = desc.ownExtraControls; m.ownDefaults = desc.ownDefaultOutputs
        live.apply([.edge("touchpad_left", down: true, tNs: 4)])
        let frame = live.frame(ownButtons: m.ownButtons)
        XCTAssertEqual(frame.buttons, 1 << 25)
        XCTAssertTrue(m.isActive("touchpad_left", frame)); XCTAssertFalse(m.isActive("touchpad_right", frame))
    }

    func testTheEntriesSurviveTheWireAndAnOlderPeerReadsThem() throws {
        let entries: [EngineInputEntry] = [.finger(1, down: true, x: 5, y: 6, tNs: 7), .finger(2, slidTo: 8, 9, tNs: 10), .finger(1, down: false, tNs: 11)]
        let data = try JSONEncoder().encode(entries)
        XCTAssertEqual(try JSONDecoder().decode([EngineInputEntry].self, from: data), entries)
        let old = Data(#"{"control":"a","tNs":1,"down":true}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(EngineInputEntry.self, from: old).finger, "a message without `finger` is a control's change, as before")
    }

    // MARK: The hot path

    func testTheReaderComparesOnlyTheBytesThatMatterBeforeAnythingIsDecoded() throws {
        // Source guard: the callback tests the report id, then compares `touchSignificant` in place and returns; the decode, the allocation of a
        // sample and the call to the pad come only after a change. (K2c moved the compare into `KeyboardReportDecoding`, which the shared reader and the
        // driver's feed both call; the reader's callback keeps the first test.)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let decodingText = try String(contentsOf: root.appendingPathComponent("Sources/GDHub/Engine/Omega/KeyboardReportDecoding.swift"), encoding: .utf8)
        let body = try XCTUnwrap(decodingText.range(of: "mutating func touchChange").map { String(decodingText[$0.lowerBound...]) })
        let lines = body.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let compare = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("for i in touchSignificant where report[i] != touchLast[i]") })
        let decode = try XCTUnwrap(lines.firstIndex { $0.contains("layout.sample(") })
        let unchanged = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("guard changed else { return nil }") })
        XCTAssertLessThan(compare, unchanged); XCTAssertLessThan(unchanged, decode, "an unchanged report returns before the decode")
        let text = try String(contentsOf: root.appendingPathComponent("Sources/GDHub/Engine/Omega/KeyListReader.swift"), encoding: .utf8)
        let handle = try XCTUnwrap(text.range(of: "func handle(reportID"))
        let first = text[handle.lowerBound...].split(separator: "\n").prefix(4).joined(separator: "\n")
        XCTAssertTrue(first.contains("if reportID == decoding!.touchReportID { handleTouch"), "the report id is the first test in the callback")
    }
}
