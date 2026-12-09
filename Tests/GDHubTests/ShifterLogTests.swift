import XCTest
@testable import GDHub

/// O7j: the Button Shifters say in the engine log what they did (diagnostics for "still uses old values"): a shifter on and off, a tracked control
/// going down in a layer or in Base, the race of a control that went down just before its shifter came on (it stays in Base), and a release. Pure
/// logging: what a press sends is covered by `ButtonShifterEngineTests`.
final class ShifterLogTests: XCTestCase {
    private let five = KeyChord.key(0x22)!, seven = KeyChord.key(0x24)!
    private enum B { static let a: UInt32 = 1, b: UInt32 = 2, y: UInt32 = 8, g1: UInt32 = 1 << 11, g2: UInt32 = 1 << 12 }

    private final class Rig {
        var now: UInt64 = 1_000_000_000
        var lines: [String] = []
        var reads = 0
        let tracker: LayerTracker
        init(_ m: ControlMapping) {
            var clockRef: (() -> UInt64)?
            tracker = LayerTracker(clock: { clockRef?() ?? 0 })
            clockRef = { [unowned self] in self.reads += 1; return self.now }
            tracker.onNotice = { [unowned self] in self.lines.append($0) }
            tracker.setMapping(m)
            tracker.step(GamepadFrame())
            lines = []; reads = 0
        }
        func step(_ buttons: UInt32 = 0, afterMs ms: UInt64 = 0) {
            now += ms * 1_000_000
            var f = GamepadFrame()
            f.buttons = buttons
            tracker.step(f)
        }
        func take() -> [String] { defer { lines = [] }; return lines }
    }

    /// Shift 1 on G1, Shift 2 on G2; layer 2: A is key 5, B is key 7 (A and B are the tracked controls).
    private func rig() -> Rig {
        var m = ControlMapping.default
        m.outputs = ["g1": .shifter(1), "g2": .shifter(2)]
        m.layers = [1: ["b": .key(KeyChord.key(0x23)!)], 2: ["a": .key(five), "b": .key(seven)]]
        return Rig(m)
    }

    func testAShifterOnAndOffIsOneLineEach() {
        let r = rig()
        r.step(B.g2)
        XCTAssertEqual(r.take(), ["shift: Shift 2 on (g2)"])
        r.step(B.g2, afterMs: 1840)
        XCTAssertEqual(r.take(), [])
        r.step(0)
        XCTAssertEqual(r.take(), ["shift: Shift 2 off (g2, held 1.84 s)"])
    }

    func testTwoHeldSaysWhichOneDecides() {
        let r = rig()
        r.step(B.g1)
        _ = r.take()
        r.step(B.g1 | B.g2, afterMs: 100)
        XCTAssertEqual(r.take(), ["shift: Shift 2 on (g2); held Shift 1, Shift 2: Shift 2 decides"])
        r.step(B.g1, afterMs: 100)
        XCTAssertEqual(r.take(), ["shift: Shift 2 off (g2, held 0.10 s); Shift 1 decides now"])
    }

    func testAPressInALayerNamesTheLayerAndTheOutput() {
        let r = rig()
        r.step(B.g2); _ = r.take()
        r.step(B.g2 | B.a, afterMs: 50)
        XCTAssertEqual(r.take(), ["shift: a down in Shift 2 -> key 5"])
        r.step(B.g2 | B.a, afterMs: 50)
        XCTAssertEqual(r.take(), [], "nothing changed, nothing said")
        r.step(B.g2, afterMs: 50)
        XCTAssertEqual(r.take(), ["shift: a up (was in Shift 2)"])
    }

    func testAPressInBaseSaysSoAndItsReleaseIsSilent() {
        let r = rig()
        r.step(B.a)
        XCTAssertEqual(r.take(), ["shift: a down in Base -> pad a"])
        r.step(0, afterMs: 80)
        XCTAssertEqual(r.take(), [], "a release from Base is not said")
    }

    func testAControlThatWentDownJustBeforeItsShifterCameOnStaysInBase() {
        let r = rig()
        r.step(B.a)
        XCTAssertEqual(r.take(), ["shift: a down in Base -> pad a"])
        r.step(B.a | B.g2, afterMs: 23)
        XCTAssertEqual(r.take(), ["shift: Shift 2 on (g2)",
                                  "shift: a went down 23 ms before Shift 2 came on: it stays in Base until let go (latched)"])
        r.step(B.g2, afterMs: 100)
        XCTAssertEqual(r.take(), ["shift: a up (was in Base)"], "the latch note was logged, so the release is too")
    }

    func testTheRaceNoteIsOnlyWithinHalfAFifthOfASecond() {
        let r = rig()
        r.step(B.a); _ = r.take()
        r.step(B.a | B.g2, afterMs: 200)
        XCTAssertEqual(r.take(), ["shift: Shift 2 on (g2)"], "200 ms later is a held button, not a race")
        r.step(0, afterMs: 50)
        XCTAssertEqual(r.take(), ["shift: Shift 2 off (g2, held 0.05 s)"], "the release from Base stays silent")
    }

    func testAControlThatWentDownJustAfterAShifterWentOffSaysSo() {
        let r = rig()
        r.step(B.g2); r.step(0, afterMs: 500)
        _ = r.take()
        r.step(B.a, afterMs: 12)
        XCTAssertEqual(r.take(), ["shift: a down in Base -> pad a", "shift: a went down 12 ms after Shift 2 went off: Base"])
        r.step(0, afterMs: 10)
        r.step(B.b, afterMs: 400)
        XCTAssertEqual(r.take(), ["shift: b down in Base -> pad b"], "400 ms after: no note")
    }

    func testTheRateGuardCapsALineCountAndSummarisesTheBurst() {
        let r = rig()
        for _ in 0..<15 { r.step(B.g1); r.step(0) }                // 30 lines of shifter on and off within one second
        let first = r.take()
        XCTAssertEqual(first.count, LayerTracker.linesPerSecond)
        r.step(B.g1, afterMs: 1500)                                 // the next second: the burst is summed up first
        let next = r.take()
        XCTAssertEqual(next.count, 2)
        XCTAssertEqual(next[0], "shift: 10 more lines in the last second were not logged (over 20 a second)")
        XCTAssertEqual(next[1], "shift: Shift 1 on (g1)")
    }

    func testAFrameThatChangesNothingReadsNoClockAndSaysNothing() {
        let r = rig()
        for _ in 0..<50 { r.step(0, afterMs: 1) }
        XCTAssertEqual(r.reads, 0)
        XCTAssertEqual(r.take(), [])
        r.step(B.g2); r.step(B.g2)
        XCTAssertEqual(r.reads, 1)
    }

    func testTheRouterForwardsTheNoticesAndSendsWhatItSent() {
        final class Poster: OutputPosting {
            let pointerInput = PointerInput()
            var events: [String] = []
            func press(source: String, output: PostedOutput, down: Bool) { events.append("\(down ? "down" : "up") \(source) \(output.controlOutput.string)") }
            func pointerWake() {}
            func releaseAll(_ reason: ReleaseReason, wait: Bool) {}
            func setNeeded(_ needed: Bool) {}
        }
        var m = ControlMapping.default
        m.outputs = ["g2": .shifter(2)]
        m.layers = [2: ["a": .key(five)]]
        let p = Poster()
        var t: UInt64 = 5_000_000_000
        let router = OutputRouter(poster: p, clock: { t })
        var lines: [String] = []
        router.onShiftNotice = { lines.append($0) }
        router.setMapping(m)
        router.step(GamepadFrame())
        var f = GamepadFrame(); f.buttons = B.g2; router.step(f)
        t += 30_000_000
        f.buttons = B.g2 | B.a; router.step(f)
        XCTAssertEqual(lines, ["shift: Shift 2 on (g2)", "shift: a down in Shift 2 -> key 5"])
        XCTAssertEqual(p.events, ["down a key:7:34"])
    }
}
