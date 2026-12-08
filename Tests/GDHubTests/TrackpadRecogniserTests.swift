import XCTest
@testable import GDHub

/// O7d of docs/plans/omega-plan.md: the gestures of the touchpad as a trackpad (mockup E v2, section 2), as a pure type fed with touch frames and
/// the time they came at. The thresholds are `TrackpadTuning`'s.
final class TrackpadRecogniserTests: XCTestCase {
    /// One touch, frame by frame: a clock that moves by `ms` with every frame, the recogniser and everything it said.
    private struct Rig {
        var r: TrackpadRecogniser
        var t: UInt64 = 5_000_000_000
        var all: [TrackpadEvent] = []

        init(_ config: TrackpadRecogniser.Config = .init()) { r = TrackpadRecogniser(config: config) }

        typealias P = (x: Int, y: Int)

        /// One frame `ms` after the last: finger 1 and 2 (contact ids 2 and 3 unless said), the press.
        @discardableResult
        mutating func frame(_ a: P? = nil, _ b: P? = nil, click: Bool = false, ms: Double = 2, ids: (Int, Int) = (2, 3), mine: Bool = true) -> [TrackpadEvent] {
            t += UInt64(ms * 1_000_000)
            var s = TouchSample()
            if let a { s.first = TouchFinger(down: true, id: ids.0, x: a.x, y: a.y) }
            if let b { s.second = TouchFinger(down: true, id: ids.1, x: b.x, y: b.y) }
            s.click = click
            let out = r.step(s, atNs: t, clickIsTrackpad: mine)
            all += out
            return out
        }

        /// Finger 1 slides from `from` to `to` in `steps` frames, `ms` apart.
        mutating func slide(from: P, to: P, steps: Int, ms: Double = 2, second: P? = nil, click: Bool = false) {
            for i in 1...steps {
                let f = Double(i) / Double(steps)
                frame((from.x + Int(Double(to.x - from.x) * f), from.y + Int(Double(to.y - from.y) * f)), second, click: click, ms: ms)
            }
        }
    }

    private func sumMove(_ events: [TrackpadEvent]) -> (dx: Double, dy: Double) {
        events.reduce((0.0, 0.0)) { acc, e in if case .move(let dx, let dy) = e { return (acc.0 + dx, acc.1 + dy) } else { return acc } }
    }

    private func scrolls(_ events: [TrackpadEvent]) -> [(dx: Double, dy: Double, phase: ScrollPhase)] {
        events.compactMap { if case .scroll(let dx, let dy, let p) = $0 { return (dx, dy, p) } else { return nil } }
    }

    private func sumScroll(_ events: [TrackpadEvent]) -> (dx: Double, dy: Double) {
        scrolls(events).reduce((0.0, 0.0)) { ($0.0 + $1.dx, $0.1 + $1.dy) }
    }

    // MARK: One finger moves the pointer

    func testOneFingerSlidingMovesThePointerByItsTravelAtTheProfilesSpeedAndNeverOnLanding() {
        var rig = Rig()
        XCTAssertTrue(rig.frame((500, 500)).isEmpty, "a finger that lands moves nothing")
        rig.slide(from: (500, 500), to: (700, 500), steps: 40, ms: 10)             // 200 counts in 400 ms: 500 counts a second
        let m = sumMove(rig.all)
        XCTAssertGreaterThan(m.dx, 0); XCTAssertEqual(m.dy, 0)
        // 200 counts less the slop at 0.35 px a count, a little accelerated (500 counts/s is nearly 1.08 times).
        XCTAssertEqual(m.dx, (200 - TrackpadTuning.slopCounts) * TrackpadTuning.pixelsPerCount * 1.08, accuracy: 8)
    }

    func testTheSpeedsAreTheMockupsMultiples() {
        XCTAssertEqual(TouchSettings.Speed.allCases.map(\.gain), [0.6, 1, 1.6, 2.4])
        var totals: [Double] = []
        for speed in TouchSettings.Speed.allCases {
            var rig = Rig(.init(speed: speed.gain))
            rig.frame((500, 500))
            rig.slide(from: (500, 500), to: (800, 300), steps: 30, ms: 8)
            totals.append(sumMove(rig.all).dx)
        }
        XCTAssertEqual(totals[0] / totals[1], 0.6, accuracy: 1e-9)
        XCTAssertEqual(totals[2] / totals[1], 1.6, accuracy: 1e-9)
        XCTAssertEqual(totals[3] / totals[1], 2.4, accuracy: 1e-9)
    }

    func testAQuickFlickMovesFurtherThanASlowDragOfTheSameDistanceButNeverMoreThanTwoAndAHalfTimes() {
        var slow = Rig(), flick = Rig()
        slow.frame((100, 500)); flick.frame((100, 500))
        slow.slide(from: (100, 500), to: (1100, 500), steps: 100, ms: 20)           // 500 counts a second
        flick.slide(from: (100, 500), to: (1100, 500), steps: 20, ms: 1)            // 50 000 counts a second
        let a = sumMove(slow.all).dx, b = sumMove(flick.all).dx
        XCTAssertGreaterThan(b, a * 1.5, "acceleration, as a trackpad has it")
        XCTAssertLessThanOrEqual(b, 1000 * TrackpadTuning.pixelsPerCount * (1 + TrackpadTuning.accelerationMax) + 1, "the curve tops out at 2.5 times")
    }

    func testNothingMovesUntilTheFingerHasTravelledThePastTheSlop() {
        var rig = Rig()
        rig.frame((500, 500))
        for dx in [2, 4, 6, 7] { XCTAssertTrue(rig.frame((500 + dx, 500)).isEmpty, "inside the slop") }
        XCTAssertFalse(rig.frame((520, 500)).isEmpty, "past it")
    }

    func testNoJumpWhenASecondFingerLandsOrWhenTheFirstLiftsAndTheSecondStays() {
        var rig = Rig()
        rig.frame((100, 100))
        rig.frame((100, 100), (1700, 900))                        // the second finger lands far away
        XCTAssertTrue(rig.all.isEmpty, "nothing moved: a landing is no travel")
        rig.frame(nil, (1700, 900), ms: 400)                      // the first lifts (after a while: no tap), the second stays where it was: still nothing
        XCTAssertTrue(sumMove(rig.all).dx == 0 && sumMove(rig.all).dy == 0)
        rig.frame(nil, (1730, 900), ms: 10)                       // the second slides 30 counts: it is its own travel that moves the pointer
        let m = sumMove(rig.all)
        XCTAssertGreaterThan(m.dx, 0)
        XCTAssertLessThan(m.dx, 30 * TrackpadTuning.pixelsPerCount * (1 + TrackpadTuning.accelerationMax) + 0.001)
        XCTAssertEqual(m.dy, 0)
    }

    func testTheTwoReportSlotsSwappingMovesNothing() {
        var rig = Rig()
        rig.frame((300, 300), (900, 700))
        // The receiver reports finger 3 first now and finger 2 second: the same two fingers, in the other slots.
        rig.frame((900, 700), (300, 300), ids: (3, 2))
        XCTAssertTrue(rig.all.isEmpty)
        rig.frame((900, 700), (300, 300), ids: (3, 2))
        XCTAssertTrue(rig.all.isEmpty)
    }

    func testAFingerThatLiftsAndComesBackLandsAgainWithNoJump() {
        var rig = Rig()
        rig.frame((100, 100)); rig.slide(from: (100, 100), to: (300, 100), steps: 10)
        let before = sumMove(rig.all)
        rig.frame(nil, ms: 20)
        rig.frame((1500, 900), ms: 200, ids: (4, 5))
        rig.frame((1500, 900), ids: (4, 5))
        let after = sumMove(rig.all)
        XCTAssertEqual(before.dx, after.dx, "landing far away is no movement")
        XCTAssertEqual(before.dy, after.dy)
    }

    // MARK: The click

    func testPressingThePadIsALeftClickAndLettingGoIsItsUp() {
        var rig = Rig()
        rig.frame((500, 500))
        XCTAssertEqual(rig.frame((500, 500), click: true), [.button(.left, down: true)])
        XCTAssertEqual(rig.frame((500, 500), click: false), [.button(.left, down: false)])
    }

    func testPressAndSlideIsADragTheButtonStaysDownWhileThePointerMoves() {
        var rig = Rig()
        rig.frame((500, 500))
        rig.frame((500, 500), click: true)
        rig.slide(from: (500, 500), to: (800, 500), steps: 30, ms: 5, click: true)
        rig.frame((800, 500), click: false)
        XCTAssertEqual(rig.all.first, .button(.left, down: true))
        XCTAssertEqual(rig.all.last, .button(.left, down: false))
        let between = rig.all.dropFirst().dropLast()
        XCTAssertTrue(between.allSatisfy { if case .move = $0 { return true } else { return false } }, "only moves while the button is down")
        XCTAssertGreaterThan(sumMove(rig.all).dx, 50)
        XCTAssertEqual(rig.all.filter { if case .button(_, true) = $0 { return true } else { return false } }.count, 1)
    }

    func testTwoFingersOnThePadAndAPressIsARightClick() {
        var rig = Rig()
        rig.frame((500, 500), (700, 500))
        XCTAssertEqual(rig.frame((500, 500), (700, 500), click: true), [.button(.right, down: true)])
        XCTAssertEqual(rig.frame((500, 500), (700, 500), click: false), [.button(.right, down: false)])
    }

    func testAPressWithNoFingerOnThePadIsALeftClick() {
        var rig = Rig()
        XCTAssertEqual(rig.frame(click: true), [.button(.left, down: true)])
        XCTAssertEqual(rig.frame(click: false), [.button(.left, down: false)])
    }

    func testAPressThatIsNotOursIsNotClickedAndIsNeverATap() {
        var rig = Rig()
        rig.frame((500, 500))
        XCTAssertTrue(rig.frame((500, 500), click: true, mine: false).isEmpty, "the half has a pick of its own")
        XCTAssertTrue(rig.frame((500, 500), click: false, mine: false).isEmpty)
        XCTAssertTrue(rig.frame(nil).isEmpty, "the light lift after a press is not a tap")
    }

    // MARK: Taps

    func testALightShortStillTouchIsALeftClickWhenTapToClickIsOn() {
        var rig = Rig()
        rig.frame((500, 500))
        rig.frame((503, 502), ms: 40)
        XCTAssertEqual(rig.frame(nil, ms: 60), [.tap(.left)])
    }

    func testNoTapWhenTapToClickIsOff() {
        var rig = Rig(.init(tapToClick: false))
        rig.frame((500, 500))
        XCTAssertTrue(rig.frame(nil, ms: 60).isEmpty)
        rig.frame((500, 500)); rig.frame((500, 500), (800, 500))
        XCTAssertTrue(rig.frame((500, 500), ms: 30).isEmpty, "nor a two-finger tap")
    }

    func testATouchThatLastsTooLongOrTravelsTooFarOrWasPressedIsNoTap() {
        var slow = Rig()
        slow.frame((500, 500))
        XCTAssertTrue(slow.frame(nil, ms: Double(TrackpadTuning.tapMaxNs / 1_000_000) + 20).isEmpty, "a touch that rests is not a tap")
        var far = Rig()
        far.frame((500, 500))
        far.frame((500 + Int(TrackpadTuning.tapMaxTravel) + 20, 500), ms: 20)
        XCTAssertFalse(sumMove(far.all).dx == 0)
        XCTAssertTrue(far.frame(nil, ms: 20).isEmpty, "a slide is not a tap")
        var pressed = Rig()
        pressed.frame((500, 500))
        pressed.frame((500, 500), click: true); pressed.frame((500, 500), click: false)
        XCTAssertTrue(pressed.frame(nil, ms: 20).isEmpty)
        XCTAssertEqual(pressed.all.filter { if case .tap = $0 { return true } else { return false } }.count, 0)
    }

    func testTheTapThresholdsAreJustInsideAndJustOutside() {
        func tap(afterMs ms: Double, travel: Int) -> Bool {
            var rig = Rig()
            rig.frame((500, 500))
            rig.frame((500 + travel, 500), ms: 1)
            return rig.frame(nil, ms: ms - 1).contains(.tap(.left))
        }
        let limit = Double(TrackpadTuning.tapMaxNs) / 1e6
        XCTAssertTrue(tap(afterMs: limit - 5, travel: 0))
        XCTAssertFalse(tap(afterMs: limit + 5, travel: 0))
        XCTAssertTrue(tap(afterMs: 50, travel: Int(TrackpadTuning.tapMaxTravel) - 5))
        XCTAssertFalse(tap(afterMs: 50, travel: Int(TrackpadTuning.tapMaxTravel) + 5))
    }

    func testTwoFingersTappingTogetherIsARightClick() {
        var rig = Rig()
        rig.frame((500, 500))
        rig.frame((500, 500), (800, 500), ms: 20)
        rig.frame((501, 500), (801, 500), ms: 30)
        XCTAssertEqual(rig.frame((501, 500), nil, ms: 40), [.tap(.right)], "the first lift is judged")
        XCTAssertTrue(rig.frame(nil, ms: 10).isEmpty, "the second lift adds nothing: no left click after it")
    }

    func testTwoFingersThatLandApartOrStayOrSlideAreNoTwoFingerTap() {
        var apart = Rig()
        apart.frame((500, 500))
        apart.frame((500, 500), (800, 500), ms: Double(TrackpadTuning.twoFingerLandGapNs / 1_000_000) + 40)
        XCTAssertTrue(apart.frame((500, 500), nil, ms: 20).isEmpty)
        var long = Rig()
        long.frame((500, 500), (800, 500))
        XCTAssertTrue(long.frame((500, 500), nil, ms: Double(TrackpadTuning.twoFingerTapMaxNs / 1_000_000) + 20).isEmpty)
        var slid = Rig()
        slid.frame((500, 500), (800, 500))
        slid.slide(from: (500, 500), to: (600, 500), steps: 5, ms: 10, second: (800, 500))
        XCTAssertFalse(slid.all.contains(.tap(.right)))
        XCTAssertFalse(slid.frame(nil, (800, 500), ms: 10).contains(.tap(.right)))
    }

    // MARK: Two-finger scroll

    private func twoFingerSwipe(_ rig: inout Rig, dx: Int, dy: Int, steps: Int = 20) {
        rig.frame((800, 500), (1000, 500))
        for i in 1...steps {
            let f = Double(i) / Double(steps)
            rig.frame((800 + Int(Double(dx) * f), 500 + Int(Double(dy) * f)), (1000 + Int(Double(dx) * f), 500 + Int(Double(dy) * f)), ms: 8)
        }
    }

    func testTwoFingersSlidingUpDownLeftAndRightScrollThePageAsTheFingersMoveWhenNaturalIsOn() {
        for (dx, dy) in [(0, -300), (0, 300), (-300, 0), (300, 0)] {
            var rig = Rig(.init(natural: true))
            twoFingerSwipe(&rig, dx: dx, dy: dy)
            let s = sumScroll(rig.all)
            XCTAssertEqual(s.dx, Double(dx) * TrackpadTuning.scrollPixelsPerCount, accuracy: 3, "\(dx),\(dy)")
            XCTAssertEqual(s.dy, Double(dy) * TrackpadTuning.scrollPixelsPerCount, accuracy: 3, "\(dx),\(dy)")
            XCTAssertTrue(sumMove(rig.all).dx == 0 && sumMove(rig.all).dy == 0, "the pointer does not move")
        }
    }

    func testWithNaturalOffThePageGoesTheOtherWay() {
        for (dx, dy) in [(0, -300), (0, 300), (-300, 0), (300, 0)] {
            var rig = Rig(.init(natural: false))
            twoFingerSwipe(&rig, dx: dx, dy: dy)
            let s = sumScroll(rig.all)
            XCTAssertEqual(s.dx, -Double(dx) * TrackpadTuning.scrollPixelsPerCount, accuracy: 3)
            XCTAssertEqual(s.dy, -Double(dy) * TrackpadTuning.scrollPixelsPerCount, accuracy: 3)
        }
    }

    func testAScrollHasThePhasesOfAGestureAndEndsWhenEitherFingerLifts() {
        var rig = Rig()
        twoFingerSwipe(&rig, dx: 0, dy: 200)
        rig.frame((800, 700), nil, ms: 5)
        let phases = scrolls(rig.all).map(\.phase)
        XCTAssertEqual(phases.first, .began)
        XCTAssertEqual(phases.last, .ended)
        XCTAssertEqual(phases.filter { $0 == .began }.count, 1)
        XCTAssertEqual(phases.filter { $0 == .ended }.count, 1)
        XCTAssertTrue(phases.dropFirst().dropLast().allSatisfy { $0 == .changed })
        XCTAssertEqual(scrolls(rig.all).last?.dy, 0)
    }

    func testAMostlyVerticalScrollKeepsToItsAxisAndADiagonalOneIsFree() {
        var vertical = Rig()
        twoFingerSwipe(&vertical, dx: 25, dy: 300)
        XCTAssertTrue(scrolls(vertical.all).allSatisfy { $0.dx == 0 }, "25 across against 300 down: only down")
        var diagonal = Rig()
        twoFingerSwipe(&diagonal, dx: 200, dy: 220)
        let s = sumScroll(diagonal.all)
        XCTAssertGreaterThan(s.dx, 50); XCTAssertGreaterThan(s.dy, 50)
    }

    func testNothingScrollsUntilTheFingersHaveTravelledAndTwoFingersHeldStillScrollNothing() {
        var rig = Rig()
        rig.frame((800, 500), (1000, 500))
        rig.frame((805, 500), (1005, 500))
        rig.frame((810, 500), (1010, 500))
        XCTAssertTrue(rig.all.isEmpty, "10 counts is under \(TrackpadTuning.scrollStartTravel)")
    }

    func testWithTwoFingerScrollOffTwoFingersMoveThePointerWithTheOneThatMovesMore() {
        var rig = Rig(.init(twoFingerScroll: false))
        rig.frame((800, 500), (1000, 500))
        for i in 1...10 { rig.frame((800 + i * 10, 500), (1000, 500), ms: 8) }
        XCTAssertTrue(scrolls(rig.all).isEmpty)
        XCTAssertGreaterThan(sumMove(rig.all).dx, 20)
    }

    func testAfterAScrollTheFingerLeftBehindMovesNothingUntilEveryFingerIsUp() {
        var rig = Rig()
        twoFingerSwipe(&rig, dx: 0, dy: 200)
        rig.frame((800, 700), nil, ms: 5)
        let count = rig.all.count
        rig.frame((800, 700), nil, ms: 5)
        for i in 1...10 { rig.frame((800 + i * 20, 700), nil, ms: 5) }
        XCTAssertEqual(rig.all.count, count, "no move, no scroll, no tap")
    }

    // MARK: Letting go

    func testResetLetsGoOfTheHeldClickAndEndsAScroll() {
        var rig = Rig()
        rig.frame((500, 500)); rig.frame((500, 500), click: true)
        XCTAssertEqual(rig.r.reset(), [.button(.left, down: false)])
        XCTAssertTrue(rig.r.isIdle)
        var scroll = Rig()
        twoFingerSwipe(&scroll, dx: 0, dy: 200)
        XCTAssertEqual(scroll.r.reset(), [.scroll(dx: 0, dy: 0, phase: .ended)])
        XCTAssertTrue(scroll.r.reset().isEmpty, "nothing is held now")
    }

    func testAfterAResetANewTouchStartsFresh() {
        var rig = Rig()
        rig.frame((500, 500)); rig.slide(from: (500, 500), to: (700, 500), steps: 10)
        _ = rig.r.reset()
        let m = sumMove(rig.all)
        rig.frame((100, 100))
        rig.frame((100, 100), ms: 20)
        XCTAssertEqual(sumMove(rig.all).dx, m.dx)
    }
}
