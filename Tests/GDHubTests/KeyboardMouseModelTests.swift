import XCTest
@testable import GDHub

/// K (docs/plans/app-profiles-plan.md): the keyboard and mouse outputs of a control as data: their text form, who may hold which, what the
/// driver and the pad do with them, the pointer and stick maths, and the router that turns frames into presses.
final class KeyboardMouseModelTests: XCTestCase {
    private func chord(_ usage: UInt16, _ m: KeyModifiers = []) -> KeyChord { KeyChord.key(usage, m)! }
    private let shiftW = KeyChord.key(26, .shift)!

    // MARK: Text form

    func testTheDocumentedDiskFormsAreExactlyThese() {
        XCTAssertEqual(ControlOutput.key(KeyChord.key(26, [.shift, .command])!).string, "key:7:26+shift+command")
        XCTAssertEqual(ControlOutput.key(KeyChord(page: 12, usage: 233)!).string, "key:12:233")
        XCTAssertEqual(ControlOutput.key(KeyChord.modifiersOnly(.shift)!).string, "key:7:0+shift")
        XCTAssertEqual(ControlOutput.mouse(.back).string, "mouse:back")
        XCTAssertEqual(ControlOutput.wheel(.up).string, "wheel:up")
        XCTAssertEqual(ControlOutput.pointer(.medium).string, "pointer:medium")
        XCTAssertEqual(ControlOutput.stickKeys(.wasd).string, "keys:wasd")
        XCTAssertEqual(ControlOutput.stickKeys(.arrows).string, "keys:arrows")
        XCTAssertEqual(ControlOutput(string: "key:7:26+shift+command"), .key(KeyChord.key(26, [.shift, .command])!))
    }

    func testEveryNewOutputRoundTripsThroughItsString() {
        var all: [ControlOutput] = []
        let mods: [KeyModifiers] = [[], .shift, .control, .option, .command, [.shift, .control, .option, .command], [.option, .command]]
        for key in KeyTable.allKeys {
            for m in mods where !key.isMedia || m.isEmpty { all.append(.key(KeyChord(page: key.page, usage: key.usage, modifiers: m)!)) }
        }
        for m in mods where !m.isEmpty { all.append(.key(KeyChord.modifiersOnly(m)!)) }
        all += MouseButton.allCases.map { .mouse($0) }
        all += WheelStep.allCases.map { .wheel($0) }
        all += PointerSpeed.allCases.map { .pointer($0) }
        all += StickKeySet.allCases.map { .stickKeys($0) }
        XCTAssertGreaterThan(all.count, 300)
        for o in all {
            XCTAssertEqual(ControlOutput(string: o.string), o, o.string)
            XCTAssertTrue(o.isKeyboardOrMouse)
        }
        XCTAssertEqual(Set(all.map(\.string)).count, all.count, "one text per output")
    }

    func testTextThatIsNotAnOutputIsNotOne() {
        for bad in ["key:", "key:7", "key:7:", "key:7:26+", "key:7:26+shift+shift", "key:7:26+command+shift", "key:7:26+meta",
                    "key:7:0", "key:7:999", "key:9:4", "key:12:233+shift", "key:12:1", "key:7:-1", "key:7:26:1", "key:A",
                    "mouse:", "mouse:wheel", "mouse:Left", "wheel:left", "pointer:ludicrous", "keys:qwerty", "stick:wasd", "key", ":"] {
            XCTAssertNil(ControlOutput(string: bad), bad)
        }
        XCTAssertEqual(ControlOutput(string: "nothing"), .nothing)
        XCTAssertEqual(ControlOutput(string: "y"), .pad(.y))
    }

    func testTheKeysTheMockupOffersAreAllThere() {
        let names = Set(KeyTable.keyboardNames.values)
        for n in ["Esc", "§", "`", "Tab", "Return", "Space", "Delete", "Forward delete", "Home", "End", "Page Up", "Page Down", "Insert",
                  "Right arrow", "Left arrow", "Down arrow", "Up arrow", "-", "=", "[", "]", ";", "'", "#", ",", ".", "/", "\\"] {
            XCTAssertTrue(names.contains(n), n)
        }
        for i in 1...19 { XCTAssertTrue(names.contains("F\(i)"), "F\(i)") }
        for c in "ABCDEFGHIJKLMNOPQRSTUVWXYZ1234567890" { XCTAssertTrue(names.contains(String(c)), String(c)) }
        XCTAssertEqual(KeyTable.mediaNames.count, 6)
        for (usage, name) in [(0xE9, "Volume up"), (0xEA, "Volume down"), (0xE2, "Mute"), (0xCD, "Play/Pause"), (0xB5, "Next track"), (0xB6, "Previous track")] {
            XCTAssertEqual(KeyChord(page: 12, usage: UInt16(usage))?.name, name)
        }
        // every key has a macOS virtual key code and every media key a system key type
        for usage in KeyTable.keyboardNames.keys { XCTAssertNotNil(KeyCodes.virtualKeyCode(usage: usage), "usage \(usage)") }
        for usage in KeyTable.mediaNames.keys { XCTAssertNotNil(KeyCodes.mediaKeyType(usage: usage), "media \(usage)") }
    }

    func testPlainWordNames() {
        XCTAssertEqual(shiftW.name, "⇧ W")
        XCTAssertEqual(chord(43, .command).name, "⌘ Tab")
        XCTAssertEqual(chord(44).name, "Space")
        XCTAssertEqual(KeyChord(page: 12, usage: 0xE9)!.name, "Volume up")
        XCTAssertEqual(KeyChord.modifiersOnly(.shift)!.name, "⇧")
        XCTAssertEqual(chord(4, [.command, .shift, .control, .option]).name, "⌃ ⌥ ⇧ ⌘ A", "macOS's order")
        XCTAssertEqual(ControlOutput.mouse(.right).inputName, "Right click")
        XCTAssertEqual(ControlOutput.wheel(.down).inputName, "Wheel down")
        XCTAssertEqual(ControlOutput.pointer(.fast).inputName, "Mouse pointer (fast)")
        XCTAssertEqual(ControlOutput.stickKeys(.wasd).inputName, "W A S D keys")
        XCTAssertEqual(ControlOutput.stickKeys(.arrows).inputName, "Arrow keys")
        XCTAssertNil(ControlOutput.pad(.a).inputName)
    }

    func testAChordCannotBeNothingOrAModifiedMediaKey() {
        XCTAssertNil(KeyChord(page: 7, usage: 0))
        XCTAssertNil(KeyChord(page: 7, usage: 0, modifiers: []))
        XCTAssertNil(KeyChord(page: 12, usage: 0xE9, modifiers: .shift))
        XCTAssertNil(KeyChord(page: 7, usage: 1000))
        XCTAssertNil(KeyChord(page: 0, usage: 4))
    }

    // MARK: Who may hold what

    func testAButtonTakesKeysMouseAndWheelButNoStickChoice() {
        for id in ControlMapping.remappableIDs {
            var m = ControlMapping()
            m.setOutput(.key(shiftW), for: id)
            XCTAssertEqual(m.effectiveOutput(id), .key(shiftW), id)
            m.setOutput(.mouse(.left), for: id)
            XCTAssertEqual(m.effectiveOutput(id), .mouse(.left), id)
            m.setOutput(.wheel(.up), for: id)
            XCTAssertEqual(m.effectiveOutput(id), .wheel(.up), id)
            m.setOutput(.pointer(.slow), for: id)
            XCTAssertEqual(m.effectiveOutput(id), .wheel(.up), "\(id) refuses the pointer and stays as it was")
            m.setOutput(.stickKeys(.wasd), for: id)
            XCTAssertEqual(m.effectiveOutput(id), .wheel(.up), id)
        }
    }

    func testTriggersTakeKeyMouseAndWheel() {
        for id in ["lt", "rt"] {
            var m = ControlMapping()
            m.setOutput(.mouse(.right), for: id)
            XCTAssertTrue(m.isRemapped(id))
            XCTAssertEqual(m.effectiveOutput(id), .mouse(.right))
            m.setOutput(.pad(PadOutput(rawValue: id)!), for: id)
            XCTAssertFalse(m.isRemapped(id), "back to the default")
        }
    }

    func testASticktakesThePointerOrKeysAndNothingElse() {
        for id in ControlMapping.stickIDs {
            var m = ControlMapping()
            XCTAssertEqual(m.effectiveOutput(id), .nothing, "the default: the pad's stick")
            XCTAssertNil(m.stickOutput(id))
            for refused: ControlOutput in [.pad(.a), .builtIn, .key(shiftW), .mouse(.left), .wheel(.up)] {
                m.setOutput(refused, for: id)
                XCTAssertTrue(m.outputs.isEmpty, "\(id) refuses \(refused.string)")
            }
            m.setOutput(.pointer(.fast), for: id)
            XCTAssertEqual(m.stickOutput(id), .pointer(.fast))
            m.setOutput(.stickKeys(.arrows), for: id)
            XCTAssertEqual(m.stickOutput(id), .stickKeys(.arrows))
            XCTAssertTrue(m.isRemapped(id))
            m.setOutput(.nothing, for: id)
            XCTAssertFalse(m.isRemapped(id), "Nothing is the stick's default, the pad's stick: it clears the choice")
            XCTAssertNil(m.stickOutput(id))
        }
        XCTAssertFalse(ControlMapping.remappableIDs.contains("left_stick"), "the remappable list, its order and its count are the pinned ones")
        XCTAssertEqual(ControlMapping.remappableIDs.count, 29)
        var m = ControlMapping()
        m.setOutput(.key(shiftW), for: "guide")
        m.setOutput(.key(shiftW), for: "nope")
        XCTAssertTrue(m.outputs.isEmpty)
    }

    func testAStrayStickChoiceOnAButtonOrAButtonOnAStickIsNotInForce() {
        var m = ControlMapping()
        m.outputs["a"] = .pointer(.slow)
        m.outputs["left_stick"] = .key(shiftW)
        XCTAssertEqual(m.effectiveOutput("a"), .pad(.a))
        XCTAssertEqual(m.effectiveOutput("left_stick"), .nothing)
        XCTAssertNil(m.stickOutput("left_stick"))
    }

    func testTheFileCarriesTheOutputsAndDropsTheWrongOnes() throws {
        var m = ControlMapping.default
        m.setOutput(.key(shiftW), for: "a")
        m.setOutput(.key(KeyChord(page: 12, usage: 0xCD)!), for: "g1")
        m.setOutput(.mouse(.left), for: "rt")
        m.setOutput(.wheel(.down), for: "dpad_down")
        m.setOutput(.pointer(.slow), for: "right_stick")
        m.setOutput(.stickKeys(.wasd), for: "left_stick")
        let data = try JSONEncoder().encode(m)
        XCTAssertEqual(try JSONDecoder().decode(ControlMapping.self, from: data), m)
        let json = #"{"buttons":{},"outputs":{"a":"pointer:slow","left_stick":"key:7:26","right_stick":"keys:arrows","b":"key:7:26+shift","lt":"mouse:left","g2":"built_in","x":"key:7:0"}}"#
        let decoded = try JSONDecoder().decode(ControlMapping.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.outputs, ["right_stick": .stickKeys(.arrows), "b": .key(shiftW), "lt": .mouse(.left)])
    }

    func testAProfileCarriesThemUnchanged() throws {
        let p = Profile(id: "p", name: "Shooter", outputs: ["a": .key(shiftW), "left_stick": .stickKeys(.wasd), "rt": .mouse(.left),
                                                              "right_stick": .pointer(.medium), "b": .pointer(.slow)])
        XCTAssertEqual(p.outputs.count, 4, "the stick choice on a button is dropped")
        let back = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back, p)
        let file = ProfilesFile(profiles: [p], otherApps: ["p"])
        let composer = ProfileComposer(shared: .default, profiles: file, activeID: "p")
        XCTAssertEqual(composer.composed().effectiveOutput("a"), .key(shiftW))
        XCTAssertEqual(composer.composed().stickOutput("left_stick"), .stickKeys(.wasd))
    }

    // MARK: The driver refuses

    func testTheDriverRefusesAnyKeyboardOrMouseOutputInWords() {
        var m = ControlMapping.default
        m.setOutput(.key(shiftW), for: "a")
        XCTAssertEqual(MapBlobEncoder.remapLimitInWords(m), "A sends ⇧ W: keys and mouse are sent by GDHub, not the driver")
        XCTAssertNotNil(MapBlobEncoder.remapLimit(m))
        XCTAssertEqual(MapBlobEncoder.encode(m, identity: .default, spec: [], revision: 1), .unsupported("A sends ⇧ W: keys and mouse are sent by GDHub, not the driver"))
        for (id, output, text) in [("rt", ControlOutput.mouse(.left), "RT sends Left click"),
                                   ("g3", .wheel(.down), "G3 sends Wheel down"),
                                   ("lt", .key(KeyChord(page: 12, usage: 0xE2)!), "LT sends Mute"),
                                   ("left_stick", .pointer(.fast), "Left stick sends Mouse pointer (fast)"),
                                   ("right_stick", .stickKeys(.arrows), "Right stick sends Arrow keys"),
                                   ("sax_left", .key(shiftW), "SAX left sends ⇧ W")] {
            var one = ControlMapping.default
            one.setOutput(output, for: id)
            XCTAssertEqual(MapBlobEncoder.remapLimitInWords(one), text + ": keys and mouse are sent by GDHub, not the driver", id)
            XCTAssertNotNil(MapBlobEncoder.remapLimit(one), id)
        }
        var padOnly = ControlMapping.default
        padOnly.setOutput(.pad(.b), for: "a")
        XCTAssertNil(MapBlobEncoder.remapLimit(padOnly), "pad remaps are as they were")
    }

    // MARK: The pad gets the control at rest

    private func frame(buttons: UInt32 = 0, lt: UInt16 = 0, rt: UInt16 = 0, x: Int16 = 0, y: Int16 = 0, z: Int16 = 0, rz: Int16 = 0,
                       extra: UInt16 = 0) -> GamepadFrame {
        var f = GamepadFrame()
        f.buttons = buttons; f.lt = lt; f.rt = rt; f.x = x; f.y = y; f.z = z; f.rz = rz; f.extra = extra
        return f
    }

    func testAControlThatSendsAKeyLeavesThePadAtRest() {
        var m = ControlMapping.default
        m.setOutput(.key(shiftW), for: "a")
        m.setOutput(.mouse(.left), for: "rt")
        m.setOutput(.wheel(.up), for: "dpad_up")
        let f = frame(buttons: 1 | 2, rt: 1023)                     // A and B pressed, RT fully pulled
        let s = PassthroughPadMapper.padState(f, m)
        XCTAssertEqual(s.buttons, .b, "A sends nothing to the pad; B still does")
        XCTAssertEqual(s.rt, 0)
        XCTAssertEqual(m.sources(of: .a), [])
        XCTAssertEqual(m.sources(of: .rt), [])
        XCTAssertEqual(PassthroughPadMapper.padState(frame(buttons: 1), .default).buttons, .a, "unchanged without the remap")
    }

    func testAStickOnThePointerOrKeysLeavesThePadAtRestAndTheOtherStickIsUntouched() {
        var m = ControlMapping.default
        m.setOutput(.pointer(.medium), for: "left_stick")
        let f = frame(x: 32767, y: 32767, z: 32767, rz: -32767)
        let s = PassthroughPadMapper.padState(f, m)
        XCTAssertEqual(s.lx, 0); XCTAssertEqual(s.ly, 0)
        XCTAssertEqual(s.rx, 1, accuracy: 0.001); XCTAssertEqual(s.ry, 1, accuracy: 0.001)
        m.setOutput(.stickKeys(.wasd), for: "right_stick")
        let t = PassthroughPadMapper.padState(f, m)
        XCTAssertEqual(t.rx, 0); XCTAssertEqual(t.ry, 0)
        let sources = m.sourcesByOutput()
        XCTAssertEqual(PassthroughPadMapper.padState(f, m, sources: sources), t, "the sink's cached-table form agrees")
    }

    // MARK: The maths

    func testPointerCurveDeadZoneAndSpeeds() {
        XCTAssertEqual(PointerMath.curve(0), 0)
        XCTAssertEqual(PointerMath.curve(0.08), 0, "inside and on the dead zone nothing moves")
        XCTAssertEqual(PointerMath.curve(1), 1, accuracy: 1e-12)
        XCTAssertEqual(PointerMath.curve(1.4), 1, accuracy: 1e-12, "a corner of the square gate is capped")
        let half = (0.54 - 0.08) / 0.92
        XCTAssertEqual(PointerMath.curve(0.54), half * half, accuracy: 1e-12, "m squared, after the dead zone is taken off")
        XCTAssertEqual(PointerSpeed.slow.pixelsPerSecond, 900)
        XCTAssertEqual(PointerSpeed.medium.pixelsPerSecond, 1800)
        XCTAssertEqual(PointerSpeed.fast.pixelsPerSecond, 3000)
        var carry = PointerMath.Carry()
        let d = PointerMath.step(x: 1, y: 0, speed: .fast, seconds: 0.1, carry: &carry)
        XCTAssertEqual(d.dx, 300); XCTAssertEqual(d.dy, 0)
    }

    func testSubPixelCarryAddsUpAcrossSteps() {
        var carry = PointerMath.Carry()
        var total = 0
        for _ in 0..<250 {                                      // one second in 4 ms steps at 900 px/s: 3.6 px a step
            total += PointerMath.step(x: 0, y: 1, speed: .slow, seconds: 0.004, carry: &carry).dy
        }
        XCTAssertEqual(total, 900, accuracy: 1, "nothing is lost to rounding")
        var c2 = PointerMath.Carry()
        let first = PointerMath.step(x: 0.3, y: 0, speed: .slow, seconds: 0.004, carry: &c2)
        XCTAssertEqual(first.dx, 0, "less than a pixel: carried, not lost")
        XCTAssertGreaterThan(c2.x, 0)
        _ = PointerMath.step(x: 0, y: 0.05, speed: .slow, seconds: 0.004, carry: &c2)
        XCTAssertEqual(c2, PointerMath.Carry(), "back in the dead zone: the carry is cleared")
    }

    func testThePointerMovesAlongTheStickDirectionAndNegativeRoundsTowardZero() {
        var carry = PointerMath.Carry()
        let d = PointerMath.step(x: -0.6, y: 0.8, speed: .medium, seconds: 0.01, carry: &carry)
        let pixels = PointerMath.curve(1) * 1800 * 0.01
        XCTAssertEqual(d.dx, Int((-0.6 * pixels).rounded(.towardZero)))
        XCTAssertEqual(d.dy, Int((0.8 * pixels).rounded(.towardZero)))
        XCTAssertLessThan(d.dx, 0); XCTAssertGreaterThan(d.dy, 0)
    }

    func testTheDisplayUnionClamp() {
        let main = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let side = CGRect(x: 1000, y: -200, width: 600, height: 1000)
        XCTAssertEqual(DisplayUnion.clamp(CGPoint(x: 500, y: 400), to: [main, side]), CGPoint(x: 500, y: 400))
        XCTAssertEqual(DisplayUnion.clamp(CGPoint(x: 1200, y: -100), to: [main, side]), CGPoint(x: 1200, y: -100), "on the other display")
        XCTAssertEqual(DisplayUnion.clamp(CGPoint(x: -50, y: 400), to: [main, side]), CGPoint(x: 0, y: 400))
        XCTAssertEqual(DisplayUnion.clamp(CGPoint(x: 400, y: 900), to: [main, side]), CGPoint(x: 400, y: 799))
        XCTAssertEqual(DisplayUnion.clamp(CGPoint(x: 5000, y: 5000), to: [main, side]), CGPoint(x: 1599, y: 799))
        XCTAssertEqual(DisplayUnion.clamp(CGPoint(x: 900, y: 1000), to: [main, side]), CGPoint(x: 900, y: 799), "nearest display wins")
        XCTAssertEqual(DisplayUnion.clamp(CGPoint(x: 7, y: 9), to: []), CGPoint(x: 7, y: 9), "no displays known: untouched")
    }

    func testStickKeysEightWays() {
        func d(_ x: Double, _ y: Double, was: StickKeysMath.Directions = .init()) -> StickKeysMath.Directions {
            StickKeysMath.directions(x: x, y: y, was: was)
        }
        typealias D = StickKeysMath.Directions
        XCTAssertEqual(d(0, 0), D())
        XCTAssertEqual(d(0.1, -0.1), D(), "inside the 0.15 dead zone")
        XCTAssertEqual(d(0, -0.4), D(), "past the dead zone, not yet 0.35 along it")
        XCTAssertEqual(d(0, -1), D(up: true))
        XCTAssertEqual(d(0, 1), D(down: true))
        XCTAssertEqual(d(-1, 0), D(left: true))
        XCTAssertEqual(d(1, 0), D(right: true))
        XCTAssertEqual(d(0.7071, -0.7071), D(up: true, right: true))
        XCTAssertEqual(d(-0.7071, -0.7071), D(up: true, left: true))
        XCTAssertEqual(d(-0.7071, 0.7071), D(left: true, down: true))
        XCTAssertEqual(d(0.7071, 0.7071), D(down: true, right: true))
        XCTAssertEqual(d(0.2, -1), D(up: true), "a little off up is still up")
        // a key stays down a little below where it went down (no chatter), and goes up below that
        let press = (0.15 + 0.35 * 0.85) + 0.001
        XCTAssertEqual(d(press, 0), D(right: true))
        XCTAssertEqual(d(press - 0.02, 0), D(), "below the press point it was not down")
        XCTAssertEqual(d(press - 0.02, 0, was: D(right: true)), D(right: true), "held a little below it")
        XCTAssertEqual(d(press - 0.05, 0, was: D(right: true)), D(), "and up below that")
    }

    func testTriggerHysteresis() {
        XCTAssertFalse(TriggerGate.isDown(0.49, was: false))
        XCTAssertTrue(TriggerGate.isDown(0.5, was: false))
        XCTAssertTrue(TriggerGate.isDown(0.46, was: true))
        XCTAssertTrue(TriggerGate.isDown(0.45, was: true))
        XCTAssertFalse(TriggerGate.isDown(0.449, was: true))
        XCTAssertFalse(TriggerGate.isDown(0.47, was: false), "between the two it keeps what it was")
    }

    // MARK: The router

    private final class RecordingPoster: OutputPosting {
        let pointerInput = PointerInput()
        var events: [String] = []
        func press(source: String, output: PostedOutput, down: Bool) { events.append("\(down ? "down" : "up") \(source) \(output.controlOutput.string)") }
        func pointerWake() { events.append("wake") }
        func releaseAll(_ reason: ReleaseReason, wait: Bool) { events.append("release \(reason.rawValue)") }
        func setNeeded(_ needed: Bool) { events.append("needed \(needed)") }
        func take() -> [String] { defer { events = [] }; return events }
    }

    private func router(_ m: ControlMapping) -> (OutputRouter, RecordingPoster) {
        let p = RecordingPoster()
        let r = OutputRouter(poster: p)
        r.setMapping(m)
        r.step(frame())                                  // a first look at the controller at rest: nothing is held from before
        _ = p.take()
        return (r, p)
    }

    func testWithNoKeyboardOrMouseOutputTheRouterIsOffAndSaysNothing() {
        let p = RecordingPoster()
        let r = OutputRouter(poster: p)
        var m = ControlMapping.default
        m.setOutput(.pad(.b), for: "a")
        r.setMapping(m)
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(p.take(), ["needed false"], "nothing held, nothing to let go")
        m.setOutput(.key(shiftW), for: "g1")
        r.setMapping(m)
        XCTAssertTrue(r.isActive)
        XCTAssertEqual(p.take(), ["release mappingChanged", "needed true"])
        r.setMapping(m)
        XCTAssertEqual(p.take(), [], "an equal mapping changes nothing")
        r.setMapping(.default)
        XCTAssertFalse(r.isActive)
        XCTAssertEqual(p.take(), ["release mappingChanged", "needed false"])
    }

    func testAButtonPressAndReleaseAreEdges() {
        var m = ControlMapping.default
        m.setOutput(.key(shiftW), for: "a")
        let (r, p) = router(m)
        r.step(frame()); XCTAssertEqual(p.take(), [])
        r.step(frame(buttons: 1)); XCTAssertEqual(p.take(), ["down a key:7:26+shift"])
        r.step(frame(buttons: 1)); XCTAssertEqual(p.take(), [], "held: no event per frame")
        r.step(frame(buttons: 1 | 2)); XCTAssertEqual(p.take(), [], "B is not mapped to a key")
        r.step(frame()); XCTAssertEqual(p.take(), ["up a key:7:26+shift"])
    }

    func testAPaddleSendsItsKeyByItsOwnBit() {
        var m = ControlMapping.default
        m.setOutput(.mouse(.left), for: "paddle_outer_left")
        let (r, p) = router(m)
        r.step(frame(extra: 8)); XCTAssertEqual(p.take(), ["down paddle_outer_left mouse:left"])
        r.step(frame(extra: 0)); XCTAssertEqual(p.take(), ["up paddle_outer_left mouse:left"])
    }

    func testTriggerHysteresisInTheRouter() {
        var m = ControlMapping.default
        m.setOutput(.mouse(.right), for: "lt")
        let (r, p) = router(m)
        func pull(_ v: Double) { r.step(frame(lt: UInt16((v * 1023).rounded()))) }
        pull(0.49); XCTAssertEqual(p.take(), [])
        pull(0.51); XCTAssertEqual(p.take(), ["down lt mouse:right"])
        pull(0.46); XCTAssertEqual(p.take(), [], "still down above 0.45")
        pull(0.52); XCTAssertEqual(p.take(), [])
        pull(0.44); XCTAssertEqual(p.take(), ["up lt mouse:right"])
        pull(0.48); XCTAssertEqual(p.take(), [], "up again only past 0.5")
        pull(0.50); XCTAssertEqual(p.take(), ["down lt mouse:right"])
    }

    func testAControlHeldWhenTheMappingChangesSendsNothingUntilLetGo() {
        var m = ControlMapping.default
        m.setOutput(.key(shiftW), for: "a")
        let (r, p) = router(m)
        r.step(frame(buttons: 1)); _ = p.take()
        var m2 = m
        m2.setOutput(.key(chord(7)), for: "a")                       // a profile switch: A now sends D
        r.setMapping(m2)
        XCTAssertEqual(p.take(), ["release mappingChanged", "needed true"])
        r.step(frame(buttons: 1)); XCTAssertEqual(p.take(), [], "A is still held from before: the new key is not pressed for it")
        r.step(frame()); XCTAssertEqual(p.take(), [])
        r.step(frame(buttons: 1)); XCTAssertEqual(p.take(), ["down a key:7:7"])
    }

    func testResetWhenTheControllerGoesAwayArmsTheSameWait() {
        var m = ControlMapping.default
        m.setOutput(.wheel(.up), for: "b")
        let (r, p) = router(m)
        r.step(frame(buttons: 2)); _ = p.take()
        r.reset()
        r.step(frame(buttons: 2)); XCTAssertEqual(p.take(), [])
        r.step(frame()); r.step(frame(buttons: 2)); XCTAssertEqual(p.take(), ["down b wheel:up"])
    }

    func testAStickOnKeysPressesTheKeysOfItsDirections() {
        var m = ControlMapping.default
        m.setOutput(.stickKeys(.wasd), for: "left_stick")
        let (r, p) = router(m)
        r.step(frame(y: -32767)); XCTAssertEqual(p.take(), ["down left_stick.up key:7:26"])          // up = W
        r.step(frame(x: 23170, y: -23170)); XCTAssertEqual(p.take(), ["down left_stick.right key:7:7"], "up and right: D joins W")
        r.step(frame(x: 32767)); XCTAssertEqual(p.take(), ["up left_stick.up key:7:26"])
        r.step(frame()); XCTAssertEqual(p.take(), ["up left_stick.right key:7:7"])
        r.step(frame(x: -32767, y: 32767)); XCTAssertEqual(Set(p.take()), ["down left_stick.left key:7:4", "down left_stick.down key:7:22"], "S and A")
        m.setOutput(.stickKeys(.arrows), for: "right_stick")
        r.setMapping(m); r.step(frame()); _ = p.take()
        r.step(frame(rz: -32767)); XCTAssertEqual(p.take(), ["down right_stick.up key:7:82"], "the arrow keys")
    }

    func testAStickOnThePointerWritesItsVectorAndWakesTheTimerOnce() {
        var m = ControlMapping.default
        m.setOutput(.pointer(.slow), for: "right_stick")
        let (r, p) = router(m)
        r.step(frame(z: 32767)); XCTAssertEqual(p.take(), ["wake"])
        XCTAssertEqual(p.pointerInput.snapshot().1.speed, .slow)
        XCTAssertEqual(p.pointerInput.snapshot().1.x, 1, accuracy: 0.001)
        XCTAssertEqual(p.pointerInput.snapshot().0, PointerInput.Slot(), "the other stick has no pointer")
        r.step(frame(z: 20000)); XCTAssertEqual(p.take(), [], "still moving: no second wake")
        r.step(frame(z: 100)); XCTAssertEqual(p.take(), [])
        r.step(frame(z: 32767)); XCTAssertEqual(p.take(), ["wake"], "back from the dead zone: the timer is asked again")
        r.reset()
        XCTAssertEqual(p.pointerInput.snapshot().1, PointerInput.Slot())
    }

    func testAStickHeldWhenTheMappingChangesWaitsToBeLetGo() {
        var m = ControlMapping.default
        m.setOutput(.stickKeys(.wasd), for: "left_stick")
        let (r, p) = router(m)
        r.step(frame(y: -32767)); _ = p.take()
        var m2 = m; m2.setOutput(.stickKeys(.arrows), for: "left_stick")
        r.setMapping(m2); _ = p.take()
        r.step(frame(y: -32767)); XCTAssertEqual(p.take(), [])
        r.step(frame()); r.step(frame(y: -32767)); XCTAssertEqual(p.take(), ["down left_stick.up key:7:82"])
    }
}
