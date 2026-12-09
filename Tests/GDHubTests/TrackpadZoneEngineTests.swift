import XCTest
@testable import GDHub

/// O7f of docs/plans/omega-plan.md (mockup E v2 sections 4-5): what the engine does with TrackPad Shifters. While one is held (the last pressed decides) the
/// touchpad's fingers press that shifter's zones instead of moving the pointer: a zone presses when a finger touches it and lets go when the finger lifts or
/// slides out (and the zone it slides into presses); two fingers press two zones; the shifter let go lets go of every zone; nothing moves, taps or scrolls
/// meanwhile. A zone's key, mouse button, wheel step or media key goes through the poster, its pad output is a bit of the frame. Orthogonal to the Button
/// Shifters' layers. The frames are the canonical ones (`ControlMapping.default`: A 1, B 2, X 4, Y 8 as bit values).
final class TrackpadZoneEngineTests: XCTestCase {
    private let envision = "envision-pro", omega = "omega"
    private let desc: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let q = KeyChord.key(20)!, e = KeyChord.key(8)!, r = KeyChord.key(21)!
    private let volumeUp = KeyChord(page: KeyChord.consumerPage, usage: 0xE9)!

    private final class Effects: PadArbiterEffects {
        func releaseHeldOutputs() {}
        func padNeutral() {}
        func resetEchoState() {}
        func setMapping(forDevice id: String) {}
        func controllerStatus(_ status: ControllerStatus) {}
        func invalidateMapping() {}
        func driverChanged(from: String?, to: String?) {}
    }
    private final class Clock: @unchecked Sendable { var ns: UInt64 = 10_000_000_000 }

    private final class Poster: OutputPosting {
        let pointerInput = PointerInput()
        var events: [String] = []
        func press(source: String, output: PostedOutput, down: Bool) { events.append("\(down ? "down" : "up") \(source) \(output.controlOutput.string)") }
        func pointerWake() {}
        func releaseAll(_ reason: ReleaseReason, wait: Bool) { events.append("release \(reason.rawValue)") }
        func setNeeded(_ needed: Bool) { events.append("needed \(needed)") }
        func take() -> [String] { defer { events = [] }; return events }
    }

    private enum B { static let a: UInt32 = 1, b: UInt32 = 2, x: UInt32 = 4, y: UInt32 = 8 }
    private enum Pos {
        // Six zones, three across and two down (the 6 grid): their middles, in the pad's units (X 0-1919, Y 0-1079).
        static let z1 = (x: 300, y: 250), z2 = (x: 960, y: 250), z3 = (x: 1600, y: 250)
        static let z4 = (x: 300, y: 800), z5 = (x: 960, y: 800), z6 = (x: 1600, y: 800)
    }

    private var clock = Clock()
    private var arbiter: PadArbiter!
    private var pad: OmegaPad!
    private var poster = Poster()
    private var trackpad = TrackpadOutputTests.RecordingTrackpad()
    private var delivered: [GamepadFrame] = []
    private var layout: TouchLayout { desc.touchLayout! }
    private var buttons: UInt32 = 0
    private let leftBit: UInt32 = 1 << 25

    /// Six zones for Y: Q, E, A (the pad's), left click, wheel up, volume up. Two for X (wide, with a gap between).
    private var sixZones: TrackpadZoneSet {
        var z = TrackpadZoneRules.preset(zones: 6)!
        z[0].pick = .key(q); z[1].pick = .key(e); z[2].pick = .pad(.a); z[3].pick = .mouse(.left); z[4].pick = .wheel(.up); z[5].pick = .key(volumeUp)
        return TrackpadZoneSet(zones: z)
    }
    private var gapZones: TrackpadZoneSet {
        TrackpadZoneSet(zones: [TrackpadZone(x: 0, y: 0, w: 0.3, h: 1, pick: .key(r)), TrackpadZone(x: 0.7, y: 0, w: 0.3, h: 1, pick: .key(e))])
    }

    private func mapping(_ extra: [String: ControlOutput] = [:]) -> ControlMapping {
        var m = ControlMapping.default
        m.outputs = ["y": .trackpadShifter, "x": .trackpadShifter].merging(extra) { _, mine in mine }
        m.zones = ["y": sixZones, "x": gapZones]
        return m
    }

    override func setUp() {
        clock = Clock(); delivered = []; poster = Poster(); trackpad = TrackpadOutputTests.RecordingTrackpad(); buttons = 0
        arbiter = PadArbiter(devices: [.init(id: envision, displayName: "SCUF Envision Pro", hasDriverPath: true),
                                       .init(id: omega, displayName: "SCUF Omega", hasDriverPath: false)], scheduler: ManualScheduler(), effects: Effects())
        let c = clock
        pad = OmegaPad(id: omega, displayName: "SCUF Omega", queue: nil, arbiter: arbiter, clock: { c.ns })
        pad.deliver = { [unowned self] f, _ in delivered.append(f) }
        pad.setTouch(layout: layout, buttons: desc.touchControls.compactMap { desc.touchButtons[$0] })
        pad.trackpad = TrackpadDriver(poster: trackpad, macNatural: { true })
        pad.zones = TrackpadZoneRunner(poster: poster)
        pad.setTouchPlan(TouchPlan(settings: .standard, pickedHalves: [false, false]))
        pad.setZoneMapping(mapping())
        pad.xinputOpenChanged(true)
        pad.keyboardOpenChanged(true)
        clock.ns += 2_000_000
        pad.xinput(frame: GamepadFrame(), atNs: clock.ns)
        delivered = []
        _ = poster.take()
    }

    /// The Xbox packet says these buttons are held now.
    private func hold(_ bits: UInt32) {
        buttons = bits
        clock.ns += 2_000_000
        var f = GamepadFrame()
        f.buttons = bits
        pad.xinput(frame: f, atNs: clock.ns)
    }

    private func touch(_ f1: (x: Int, y: Int)? = nil, _ f2: (x: Int, y: Int)? = nil, click: Bool = false, ms: Double = 2) {
        clock.ns += UInt64(ms * 1_000_000)
        pad.touch(layout.sample(TouchReportTests.report(f1, f2, click: click))!)
    }

    // MARK: A held TrackPad Shifter is never let go because the packets repeat (O7g)

    func testATrackPadShifterHeldOnTheKeyListForTenMinutesOfIdenticalPacketsStillPressesItsZones() {
        var m = ControlMapping.default
        m.outputs = ["g1": .trackpadShifter]
        m.zones = ["g1": sixZones]
        pad.setZoneMapping(m)
        pad.keys(reportID: 1, bits: 1)                                    // G1 held: a key-list report, no Xbox packet changes
        XCTAssertTrue(pad.zones!.isEngaged)
        _ = poster.take()
        for i in 0..<60_000 {                                             // 10 minutes of identical packets at 100 a second
            clock.ns += 10_000_000
            pad.xinput(frame: GamepadFrame(), atNs: clock.ns)
            if i % 10 == 0 { pad.presence.tick() }
        }
        XCTAssertEqual(pad.presence.status, .active)
        XCTAssertTrue(pad.zones!.isEngaged, "the zones are still the touchpad")
        XCTAssertEqual(poster.take(), [])
        touch(Pos.z1)
        XCTAssertEqual(poster.take(), ["down zone:g1.1 key:7:20"], "Q, from the held shifter's zone")
    }

    // MARK: The zones press where the fingers are

    func testAZonePressesWhenAFingerTouchesItAndLetsGoWhenItLifts() {
        hold(B.y)
        XCTAssertTrue(pad.zones!.isEngaged)
        XCTAssertEqual(poster.take(), [], "the shifter sends nothing by itself")
        touch(Pos.z1)
        XCTAssertEqual(poster.take(), ["down zone:y.1 key:7:20"], "Q")
        touch(Pos.z1, ms: 5)
        XCTAssertEqual(poster.take(), [], "resting in it presses nothing more")
        touch()
        XCTAssertEqual(poster.take(), ["up zone:y.1 key:7:20"])
    }

    func testEveryKindOfPickSendsWhatAButtonWould() {
        hold(B.y)
        touch(Pos.z4); XCTAssertEqual(poster.take(), ["down zone:y.4 mouse:left"])
        touch(Pos.z5); XCTAssertEqual(poster.take(), ["up zone:y.4 mouse:left", "down zone:y.5 wheel:up"])
        touch(Pos.z6); XCTAssertEqual(poster.take(), ["up zone:y.5 wheel:up", "down zone:y.6 key:12:233"], "a media key")
        touch(Pos.z3)
        XCTAssertEqual(poster.take(), ["up zone:y.6 key:12:233"], "a pad output is not the poster's")
        XCTAssertEqual(delivered.last?.zonePad, PadOutput.a.zoneBit, "it is a bit of the frame the pad is given")
        touch()
        XCTAssertEqual(delivered.last?.zonePad, 0)
        XCTAssertEqual(pad.mergedFrame.zonePad, 0)
    }

    func testSlidingFromOneZoneIntoAnotherLetsTheFirstGoThenPressesTheNext() {
        hold(B.y)
        touch(Pos.z1)
        _ = poster.take()
        touch((x: 700, y: 250), ms: 4)
        XCTAssertEqual(poster.take(), ["up zone:y.1 key:7:20", "down zone:y.2 key:7:8"])
        touch((x: 1000, y: 250), ms: 4)
        XCTAssertEqual(poster.take(), [], "still in it")
        touch((x: 1000, y: 800), ms: 4)
        XCTAssertEqual(poster.take(), ["up zone:y.2 key:7:8", "down zone:y.5 wheel:up"])
    }

    func testSlidingOutOfEveryZoneLetsGoAndSlidingBackPressesAgain() {
        pad.setZoneMapping(mapping())
        hold(B.x)
        touch((x: 100, y: 500))
        XCTAssertEqual(poster.take(), ["down zone:x.1 key:7:21"])
        touch((x: 960, y: 500), ms: 4)
        XCTAssertEqual(poster.take(), ["up zone:x.1 key:7:21"], "in the gap there is no zone")
        touch((x: 1800, y: 500), ms: 4)
        XCTAssertEqual(poster.take(), ["down zone:x.2 key:7:8"])
        touch((x: 960, y: 500), ms: 4)
        XCTAssertEqual(poster.take(), ["up zone:x.2 key:7:8"])
    }

    func testTwoFingersPressTwoZonesAndTwoInOneZoneAreOnePress() {
        hold(B.y)
        touch(Pos.z1, Pos.z3)
        XCTAssertEqual(poster.take(), ["down zone:y.1 key:7:20"], "the third zone's pad output is not the poster's")
        XCTAssertEqual(delivered.last?.zonePad, PadOutput.a.zoneBit, "Q went to the poster, A is in the frame")
        touch(Pos.z1, Pos.z2)
        XCTAssertEqual(poster.take(), ["down zone:y.2 key:7:8"])
        XCTAssertEqual(delivered.last?.zonePad, 0, "the third zone let go")
        touch(Pos.z1)
        XCTAssertEqual(poster.take(), ["up zone:y.2 key:7:8"], "the finger that lifted lets go of its own zone only")
        touch(Pos.z1, (x: 400, y: 300))
        XCTAssertEqual(poster.take(), [], "two fingers in one zone are one press")
        touch((x: 400, y: 300))
        XCTAssertEqual(poster.take(), [], "and the first finger lifting does not let it go: the other is still in it")
        touch()
        XCTAssertEqual(poster.take(), ["up zone:y.1 key:7:20"])
    }

    func testLettingGoOfTheShifterLetsGoOfEveryZoneAndAFingerStillOnThePadPressesNothingMore() {
        hold(B.y)
        touch(Pos.z1, Pos.z4)
        _ = poster.take()
        hold(0)
        XCTAssertEqual(Set(poster.take()), ["up zone:y.1 key:7:20", "up zone:y.4 mouse:left"])
        XCTAssertFalse(pad.zones!.isEngaged)
        touch(Pos.z2, Pos.z5, ms: 4)
        XCTAssertEqual(poster.take(), [], "no shifter: no zone")
        XCTAssertEqual(pad.zones!.pressedZones, [])
    }

    func testAFingerAlreadyOnThePadPressesItsZoneWhenTheShifterGoesDown() {
        touch(Pos.z1)
        XCTAssertEqual(poster.take(), [])
        hold(B.y)
        XCTAssertEqual(poster.take(), ["down zone:y.1 key:7:20"])
        hold(0)
        XCTAssertEqual(poster.take(), ["up zone:y.1 key:7:20"])
    }

    // MARK: The pointer is the zones' while held

    func testThePointerStaysStillAndNothingTapsOrScrollsWhileAShifterIsHeld() {
        touch((x: 500, y: 500))
        for i in 1...30 { touch((x: 500 + i * 12, y: 500), ms: 4) }
        touch()
        XCTAssertGreaterThan(trackpad.moves.dx, 20, "with no shifter the pad is a trackpad")
        trackpad.calls = []
        hold(B.y)
        touch((x: 500, y: 500))
        for i in 1...30 { touch((x: 500 + i * 12, y: 500), ms: 4) }
        touch()
        touch((x: 500, y: 500)); touch(ms: 60)                                       // a tap
        touch((x: 800, y: 500), (x: 1000, y: 500))
        for i in 1...30 { touch((x: 800, y: 500 + i * 10), (x: 1000, y: 500 + i * 10), ms: 10) }   // a two-finger scroll
        touch()
        XCTAssertEqual(trackpad.calls, [], "the pointer does not move, nothing taps, nothing scrolls")
        hold(0)
        touch((x: 500, y: 500))
        for i in 1...30 { touch((x: 500 + i * 12, y: 500), ms: 4) }
        touch()
        XCTAssertGreaterThan(trackpad.moves.dx, 20, "and the shifter let go: the pad moves the pointer again")
    }

    func testAShifterPressedMidDragLetsGoOfTheTrackpadsClick() {
        touch((x: 500, y: 500)); touch((x: 500, y: 500), click: true)
        XCTAssertEqual(trackpad.calls.last, .button(.left, true))
        hold(B.y)
        XCTAssertEqual(trackpad.calls.last, .button(.left, false), "the trackpad lets go of what it held")
    }

    func testThePlayStationTouchpadGetsNoFingerWhileAShifterIsHeldAndGetsItBack() {
        pad.setTouchPlan(TouchPlan(settings: TouchSettings(mode: .playstation), pickedHalves: [false, false]))
        touch((x: 400, y: 300))
        XCTAssertEqual(delivered.last?.touch.first, PadTouchPoint(id: 2, x: 400, y: 300))
        hold(B.y)
        XCTAssertEqual(delivered.last?.touch, PadTouch.none, "the finger is the zones'")
        touch((x: 450, y: 320))
        XCTAssertEqual(delivered.last?.touch, PadTouch.none)
        hold(0)
        XCTAssertEqual(delivered.last?.touch.first, PadTouchPoint(id: 2, x: 450, y: 320), "let go: the pad has the finger again")
    }

    func testTheHalvesClickKeepsItsPickWhileAShifterIsHeld() {
        pad.setTouchPlan(TouchPlan(settings: .standard, pickedHalves: [true, false]))
        hold(B.y)
        touch(Pos.z1, click: true)                                                    // the left half, which has a pick of its own
        XCTAssertNotEqual(delivered.last.map { $0.buttons & leftBit }, 0, "the half's click still reaches the pad (the router sends its pick)")
        touch(Pos.z1)
        touch(Pos.z3, click: true)                                                    // the right half: no pick, the trackpad's click, which is off
        XCTAssertFalse(trackpad.calls.contains(.button(.left, true)), "no left click from the trackpad while the shifter is held")
        XCTAssertEqual(delivered.last.map { $0.buttons & (1 << 26) }, 0)
    }

    // MARK: Which shifter

    func testTheLastPressedTrackPadShifterDecidesAndLettingItGoFallsBack() {
        hold(B.y)
        touch(Pos.z1)
        XCTAssertEqual(poster.take(), ["down zone:y.1 key:7:20"])
        hold(B.y | B.x)
        XCTAssertEqual(pad.zones!.decidingShifter, "x", "X was pressed after Y")
        XCTAssertEqual(poster.take(), ["up zone:y.1 key:7:20", "down zone:x.1 key:7:21"], "the finger is in X's first zone now")
        hold(B.x)
        XCTAssertEqual(pad.zones!.decidingShifter, "x", "Y let go: X still decides")
        XCTAssertEqual(poster.take(), [])
        hold(B.x | B.y)
        XCTAssertEqual(pad.zones!.decidingShifter, "y", "pressed again, it is the last")
        _ = poster.take()
        hold(B.y)
        XCTAssertEqual(pad.zones!.decidingShifter, "y")
        hold(0)
        XCTAssertNil(pad.zones!.decidingShifter)
        XCTAssertEqual(pad.zones!.pressedZones, [])
        XCTAssertEqual(poster.take().filter { $0.hasPrefix("down") }, [], "nothing is left down")
    }

    func testATriggerCanBeAShifterWithTheRoutersHysteresis() {
        var m = mapping()
        m.outputs = ["lt": .trackpadShifter]
        m.zones = ["lt": gapZones]
        pad.setZoneMapping(m)
        func trigger(_ v: UInt16) {
            clock.ns += 2_000_000
            var f = GamepadFrame(); f.lt = v
            pad.xinput(frame: f, atNs: clock.ns)
        }
        trigger(300)
        XCTAssertFalse(pad.zones!.isEngaged, "a trigger pulled a little is not a press")
        trigger(700)
        XCTAssertTrue(pad.zones!.isEngaged)
        trigger(500)
        XCTAssertTrue(pad.zones!.isEngaged, "held between the press and release levels")
        trigger(100)
        XCTAssertFalse(pad.zones!.isEngaged)
    }

    // MARK: Orthogonal to the Button Shifters' layers

    func testAHeldButtonShifterStillSelectsTheButtonsLayerWhileATrackPadShifterSelectsTheZones() {
        var m = mapping(["b": .shifter(1)])
        m.layers = [1: ["a": .key(q)]]
        let router = OutputRouter(poster: poster)
        router.setMapping(m)
        pad.setZoneMapping(m)
        pad.deliver = { [unowned self] f, _ in delivered.append(f); if router.isActive { router.step(f) } }
        _ = poster.take()
        hold(B.y)
        XCTAssertEqual(router.activeLayer, 0, "a TrackPad Shifter turns no layer on")
        touch(Pos.z2)
        XCTAssertEqual(poster.take(), ["down zone:y.2 key:7:8"])
        hold(B.y | B.b)
        XCTAssertEqual(router.activeLayer, 1, "the Button Shifter does")
        XCTAssertTrue(pad.zones!.isEngaged, "and the zones are still the touchpad's")
        XCTAssertEqual(pad.zones!.pressedZones, [1])
        hold(B.y | B.b | B.a)
        XCTAssertEqual(poster.take(), ["down a key:7:20"], "A is Q in Shift 1, as always")
        touch(Pos.z1)
        XCTAssertEqual(poster.take(), ["up zone:y.2 key:7:8", "down zone:y.1 key:7:20"], "and the zone is a zone: two Qs, from two sources")
        hold(B.y | B.a)
        XCTAssertEqual(router.activeLayer, 0)
        XCTAssertTrue(pad.zones!.isEngaged)
        hold(B.b | B.a)
        XCTAssertFalse(pad.zones!.isEngaged, "the TrackPad Shifter let go: the zones are let go whatever the layer")
        XCTAssertTrue(poster.take().contains("up zone:y.1 key:7:20"))
    }

    // MARK: Letting go for every other reason

    func testANewMappingLetsGoOfTheZonesAndReadsTheFingersAgain() {
        hold(B.y)
        touch(Pos.z1)
        _ = poster.take()
        var m = mapping()
        var z = sixZones
        z.zones[0].pick = .key(r)
        m.zones["y"] = z
        pad.setZoneMapping(m)
        XCTAssertEqual(poster.take(), ["up zone:y.1 key:7:20", "down zone:y.1 key:7:21"], "the zone is let go and pressed again as what it is now")
        m.outputs["y"] = nil
        pad.setZoneMapping(m)
        XCTAssertEqual(poster.take(), ["up zone:y.1 key:7:21"], "the button is no shifter any more")
        XCTAssertFalse(pad.zones!.isEngaged)
        pad.setZoneMapping(m)
        XCTAssertEqual(poster.take(), [], "an equal mapping changes nothing")
    }

    func testTheReceiverGoingAwayLetsGoOfEveryZone() {
        hold(B.y)
        touch(Pos.z1, Pos.z3)
        _ = poster.take()
        pad.keyboardOpenChanged(false)
        XCTAssertEqual(poster.take(), ["up zone:y.1 key:7:20"])
        XCTAssertEqual(pad.zones!.pressedZones, [], "no finger can be on a pad the receiver does not report")
        XCTAssertEqual(pad.zones!.padBits, 0)
        XCTAssertEqual(delivered.last?.zonePad, 0)
    }

    func testAnotherControllerDrivingTheGamePadLetsGoOfTheZones() {
        hold(B.y)
        touch(Pos.z1)
        _ = poster.take()
        arbiter.activity(envision)                                                     // the Envision is the last pressed: it drives
        pad.driverChanged(from: omega, to: envision)
        XCTAssertEqual(poster.take(), ["up zone:y.1 key:7:20"])
        XCTAssertFalse(pad.zones!.isEngaged)
    }

    // MARK: The pad's mapper adds the zones' pad outputs

    func testThePadMapperAddsAZonesPadOutputsToWhatTheMappingSends() {
        var f = GamepadFrame()
        f.zonePad = PadOutput.a.zoneBit | PadOutput.rt.zoneBit | PadOutput.dpad_left.zoneBit
        let s = PassthroughPadMapper.padState(f, .default)
        XCTAssertTrue(s.buttons.contains(.a))
        XCTAssertTrue(s.buttons.contains(.dpadLeft))
        XCTAssertEqual(s.rt, 1)
        XCTAssertEqual(s.lt, 0)
        var held = f
        held.buttons = 2                                                               // B is held too
        XCTAssertTrue(PassthroughPadMapper.padState(held, .default).buttons.contains(.b))
        XCTAssertEqual(PassthroughPadMapper.padState(GamepadFrame(), .default).buttons, [], "and a frame with no zone output is as it was")
        var remapped = ControlMapping.default
        remapped.setOutput(.pad(.x), for: "a")
        var aHeld = GamepadFrame(); aHeld.buttons = 1; aHeld.zonePad = PadOutput.a.zoneBit
        let both = PassthroughPadMapper.padState(aHeld, remapped).buttons
        XCTAssertTrue(both.contains(.a) && both.contains(.x), "the zone's A is the pad's A, whatever the buttons are remapped to")
    }

    func testEveryPadOutputHasItsOwnBit() {
        var seen = Set<UInt32>()
        for o in PadOutput.allCases {
            XCTAssertEqual(o.zoneBit.nonzeroBitCount, 1, o.rawValue)
            XCTAssertTrue(seen.insert(o.zoneBit).inserted, o.rawValue)
        }
    }

    func testTheRouterAsksForThePosterWhenAZoneSendsAKey() {
        let p = Poster()
        let router = OutputRouter(poster: p)
        router.setMapping(mapping())
        XCTAssertTrue(p.events.contains("needed true"), "a zone's key needs macOS's OK and the poster")
        let q2 = Poster()
        let router2 = OutputRouter(poster: q2)
        var padOnly = mapping()
        padOnly.zones = ["y": TrackpadZoneSet(zones: [TrackpadZone(x: 0, y: 0, w: 1, h: 1, pick: .pad(.a))])]
        router2.setMapping(padOnly)
        XCTAssertTrue(q2.events.contains("needed false"))
        XCTAssertFalse(router2.isActive, "and a TrackPad Shifter alone is no output of the router's")
    }

    // MARK: The mirror

    func testTheMirrorTellsWhichShifterDecidesAndWhichZonesArePressed() {
        let c = clock
        let mirror = InputMirror(device: omega, map: OmegaPadParts.mirrorMap(desc, .none), clock: { c.ns })
        pad.attach(mirror)
        var got: [EngineInputEntry] = []
        mirror.add(token: "app") { got.append(contentsOf: $0) }
        got = []
        hold(B.y)
        touch(Pos.z2, Pos.z3)
        touch(Pos.z2)
        hold(0)
        let zoneEntries = got.filter(\.isZone).map { "\($0.zoneShifter!) \($0.zone!) \($0.down == true ? "down" : "up")" }
        XCTAssertEqual(zoneEntries, ["y 0 down", "y 2 down", "y 3 down", "y 3 up", "y 2 up", " 0 up"],
                       "the shifter, zone 2, zone 3 (1-based), zone 3 let go, zone 2 let go with the shifter, and none decides")
        XCTAssertTrue(got.filter(\.isZone).allSatisfy { $0.control.isEmpty && $0.finger == nil && $0.usage == nil }, "not a control's edge")
    }

    func testASubscriberThatComesLaterIsToldWhatIsHeld() {
        hold(B.y)
        touch(Pos.z1, Pos.z4)
        let c = clock
        let mirror = InputMirror(device: omega, map: OmegaPadParts.mirrorMap(desc, .none), clock: { c.ns })
        pad.attach(mirror)
        var got: [EngineInputEntry] = []
        mirror.add(token: "app") { got.append(contentsOf: $0) }
        let zones = got.filter(\.isZone).map { "\($0.zoneShifter!) \($0.zone!)" }
        XCTAssertEqual(zones, ["y 0", "y 1", "y 4"])
        var live = EngineInputLive()
        live.apply(got)
        XCTAssertEqual(live.zoneShifter, "y")
        XCTAssertEqual(live.zonesPressed, [0, 3])
        XCTAssertFalse(live.down.contains(""), "no control with an empty name")
        live.apply([.zone("", 0, down: false, tNs: 1)])
        XCTAssertNil(live.zoneShifter)
        XCTAssertTrue(live.zonesPressed.isEmpty)
    }

    // MARK: The strip's own subscription (O7h)

    private func zoneSummary(_ entries: [EngineInputEntry]) -> [String] {
        entries.filter(\.isZone).map { "\($0.zoneShifter!) \($0.zone!) \($0.down == true ? "down" : "up")" }
    }

    private func attachMirror() -> InputMirror {
        let c = clock
        let mirror = InputMirror(device: omega, map: OmegaPadParts.mirrorMap(desc, .none), clock: { c.ns })
        pad.controlLabel = { "Label \($0)" }
        pad.attach(mirror)
        return mirror
    }

    func testAZonesOnlySubscriberTurnsOnTheZoneHookAndNeverTheFrameOrKeyHooks() {
        let mirror = attachMirror()
        XCTAssertNil(pad.mirrorZoneSink)
        var got: [EngineInputEntry] = []
        mirror.add(token: "strip", zonesOnly: true) { got.append(contentsOf: $0) }
        XCTAssertNotNil(pad.mirrorZoneSink, "the shifters reach it")
        XCTAssertNil(pad.mirrorSink, "no frame is encoded for it: the pad's hot path stays one nil check")
        XCTAssertNil(pad.mirrorUsageSink)
        XCTAssertEqual(mirror.zoneSubscriberCount, 1); XCTAssertEqual(mirror.fullSubscriberCount, 0)
        // Buttons, sticks and the G-keys, with no shifter: the mirror is never stepped.
        for i in 0..<200 {
            var f = GamepadFrame(); f.buttons = i % 2 == 0 ? B.a : 0; f.x = Int16(i * 100)
            clock.ns += 2_000_000
            pad.xinput(frame: f, atNs: clock.ns)
        }
        pad.keys(reportID: 1, bits: 0b10); pad.keys(reportID: 1, bits: 0)
        XCTAssertEqual(mirror.stepsRun, 0, "not a frame, not a key")
        XCTAssertEqual(mirror.entriesSent, 0)
        XCTAssertTrue(got.isEmpty)
        // A shifter: its entries, and only those.
        hold(B.y)
        touch(Pos.z2)
        touch()
        hold(0)
        XCTAssertEqual(zoneSummary(got), ["y 0 down", "y 2 down", "y 2 up", " 0 up"])
        XCTAssertEqual(got.count, 4, "nothing but the shifter's entries")
        XCTAssertTrue(got.allSatisfy(\.isZone))
    }

    func testTheEngagedEntryCarriesTheZonesAndTheControlsLabelAndNoneDecidesCarriesNothing() throws {
        let mirror = attachMirror()
        var got: [EngineInputEntry] = []
        mirror.add(token: "strip", zonesOnly: true) { got.append(contentsOf: $0) }
        hold(B.y)
        let engaged = try XCTUnwrap(got.first)
        XCTAssertEqual(engaged.zoneShifter, "y"); XCTAssertEqual(engaged.zone, 0); XCTAssertEqual(engaged.down, true)
        XCTAssertEqual(engaged.zoneLabel, "Label y")
        XCTAssertEqual(engaged.zoneSet?.trackpadZoneSet, sixZones, "the rectangles, the picks and the strip's setting, as the profile has them")
        XCTAssertEqual(engaged.zoneSet?.show, true)
        hold(0)
        let none = try XCTUnwrap(got.last)
        XCTAssertNil(none.zoneSet); XCTAssertNil(none.zoneLabel); XCTAssertEqual(none.down, false)
    }

    func testAZonesOnlySubscriberIsToldWhatIsHeldWhenItSubscribes() throws {
        hold(B.y)
        touch(Pos.z1, Pos.z4)
        let mirror = attachMirror()
        var got: [EngineInputEntry] = []
        mirror.add(token: "strip", zonesOnly: true) { got.append(contentsOf: $0) }
        XCTAssertEqual(zoneSummary(got), ["y 0 down", "y 1 down", "y 4 down"])
        XCTAssertEqual(got.count, 3, "no frame entry: the held Y button is not a thing it hears")
        XCTAssertEqual(got[0].zoneSet?.trackpadZoneSet, sixZones)
        XCTAssertEqual(got[0].zoneLabel, "Label y")
        XCTAssertNil(pad.mirrorSink)
    }

    func testAFullSubscriberAlongsideTheStripGetsBothAndEachLeavingKeepsTheOthersHooks() {
        let mirror = attachMirror()
        var strip: [EngineInputEntry] = [], app: [EngineInputEntry] = []
        mirror.add(token: "strip", zonesOnly: true) { strip.append(contentsOf: $0) }
        mirror.add(token: "app") { app.append(contentsOf: $0) }
        XCTAssertNotNil(pad.mirrorSink); XCTAssertNotNil(pad.mirrorUsageSink); XCTAssertNotNil(pad.mirrorZoneSink)
        XCTAssertEqual(mirror.subscriberCount, 2)
        strip = []; app = []
        hold(B.a)
        XCTAssertTrue(strip.isEmpty, "a button is not the strip's")
        XCTAssertEqual(app.map(\.control), ["a"])
        hold(B.y)
        XCTAssertEqual(zoneSummary(strip), ["y 0 down"]); XCTAssertEqual(zoneSummary(app), ["y 0 down"], "the app hears the shifters too")
        // The app leaves: the frame and key hooks go, the zone hook stays for the strip.
        mirror.remove(token: "app")
        XCTAssertNil(pad.mirrorSink); XCTAssertNil(pad.mirrorUsageSink); XCTAssertNotNil(pad.mirrorZoneSink)
        let before = strip.count
        touch(Pos.z3)
        XCTAssertEqual(zoneSummary(Array(strip[before...])), ["y 3 down"])
        // The strip leaves: nothing is hooked.
        mirror.remove(token: "strip")
        XCTAssertNil(pad.mirrorZoneSink); XCTAssertNil(pad.mirrorSink)
        XCTAssertFalse(mirror.isOn)
    }

    func testTheStripLeavingFirstKeepsTheAppsHooksAndAppsComingSecondGetsItsFullSnapshot() {
        let mirror = attachMirror()
        var strip: [EngineInputEntry] = [], app: [EngineInputEntry] = []
        mirror.add(token: "strip", zonesOnly: true) { strip.append(contentsOf: $0) }
        hold(B.a | B.y)
        mirror.add(token: "app") { app.append(contentsOf: $0) }
        XCTAssertTrue(app.contains { $0.control == "a" && $0.down == true }, "a full snapshot has the held button")
        XCTAssertEqual(zoneSummary(app), ["y 0 down"], "and the shifter")
        mirror.remove(token: "strip")
        XCTAssertNotNil(pad.mirrorSink); XCTAssertNotNil(pad.mirrorZoneSink, "the app still hears the shifters")
        mirror.remove(token: "app")
        XCTAssertNil(pad.mirrorSink); XCTAssertNil(pad.mirrorZoneSink)
    }

    func testAZonesEditOrAProfileSwitchWhileHeldSendsTheEngagedEntryAgainWithTheNewSetAndNothingElseDoes() throws {
        let mirror = attachMirror()
        var got: [EngineInputEntry] = []
        mirror.add(token: "strip", zonesOnly: true) { got.append(contentsOf: $0) }
        hold(B.y)
        touch(Pos.z2)
        got = []
        // The same zones under another mapping elsewhere (a different pick for an unrelated button): nothing to tell.
        pad.setZoneMapping(mapping(["a": .pad(.b)]))
        XCTAssertTrue(got.filter { $0.zoneSet != nil }.isEmpty, "the set did not change")
        got = []
        // An edit of Y's zones: two zones now, the strip is turned off.
        var edited = mapping()
        edited.zones["y"] = TrackpadZoneSet(zones: [TrackpadZone(x: 0, y: 0, w: 0.5, h: 1, pick: .key(r)), TrackpadZone(x: 0.5, y: 0, w: 0.5, h: 1, pick: .key(e))], showOnScreen: false)
        pad.setZoneMapping(edited)
        let again = try XCTUnwrap(got.first { $0.zoneSet != nil })
        XCTAssertEqual(again.zoneShifter, "y"); XCTAssertEqual(again.zone, 0); XCTAssertEqual(again.down, true)
        XCTAssertEqual(again.zoneSet?.zones.count, 2)
        XCTAssertEqual(again.zoneSet?.show, false)
        XCTAssertEqual(again.zoneLabel, "Label y")
        XCTAssertEqual(got.filter { $0.zoneSet != nil }.count, 1, "once")
        let order = zoneSummary(got)
        XCTAssertEqual(order.first, "y 2 up", "the zone that was pressed is let go first, then the shifter says its new zones")
        XCTAssertEqual(order[1], "y 0 down")
        // A profile with no zones for Y at all (Y is no TrackPad Shifter there): none decides.
        got = []
        var plain = ControlMapping.default
        plain.outputs = [:]
        pad.setZoneMapping(plain)
        XCTAssertEqual(got.last?.down, false); XCTAssertEqual(got.last?.zoneShifter, "")
    }

    func testTheZoneSetTravelsAsTheProfileFilesSpellItAndAnUnknownPickKeepsItsPlace() throws {
        let set = TrackpadZoneSet(zones: sixZones.zones, showOnScreen: false)
        let wire = EngineZoneSet(set)
        XCTAssertEqual(wire.trackpadZoneSet, set)
        let data = try JSONEncoder().encode(EngineInputEntry.engaged("y", set: wire, label: "Y", tNs: 5))
        let back = try JSONDecoder().decode(EngineInputEntry.self, from: data)
        XCTAssertEqual(back.zoneSet?.trackpadZoneSet, set)
        XCTAssertEqual(back.zoneLabel, "Y")
        var odd = wire
        odd.zones[2].out = "no-such-output"
        XCTAssertEqual(odd.trackpadZoneSet.zones.count, 6)
        XCTAssertEqual(odd.trackpadZoneSet.zones[2].pick, .nothing, "the zone stays where it is: a pressed zone is named by its number")
        // An entry from an engine of before this change decodes with neither.
        let old = try JSONDecoder().decode(EngineInputEntry.self, from: JSONEncoder().encode(EngineInputEntry.zone("y", 0, down: true, tNs: 1)))
        XCTAssertNil(old.zoneSet); XCTAssertNil(old.zoneLabel)
    }
}
