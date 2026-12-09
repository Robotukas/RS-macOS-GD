import XCTest
import CoreGraphics
@testable import GDHub

/// O7d of docs/plans/omega-plan.md: the trackpad's output. `TrackpadDriver` makes whole pixels of what the recogniser says and hands them on; the poster
/// posts them through the same gates and the same way out as every other key and mouse output; `CGEventSink` posts a smooth scroll as a continuous
/// pixel event with its phase, `DriverHIDSink` as wheel steps turned the way macOS will turn them back. Nothing here posts a real event.
final class TrackpadOutputTests: XCTestCase {
    /// Records what the driver asks of its poster.
    final class RecordingTrackpad: TrackpadPosting {
        enum Call: Equatable {
            case move(Int, Int), button(MouseButton, Bool), tap(MouseButton), scroll(Int, Int, ScrollPhase)
        }
        var calls: [Call] = []
        func trackpadMove(dx: Int, dy: Int) { calls.append(.move(dx, dy)) }
        func trackpadButton(_ button: MouseButton, down: Bool) { calls.append(.button(button, down)) }
        func trackpadTap(_ button: MouseButton) { calls.append(.tap(button)) }
        func trackpadScroll(dx: Int, dy: Int, phase: ScrollPhase) { calls.append(.scroll(dx, dy, phase)) }
        var moves: (dx: Int, dy: Int) {
            calls.reduce((0, 0)) { if case .move(let x, let y) = $1 { return ($0.0 + x, $0.1 + y) } else { return $0 } }
        }
        var scrolled: (dx: Int, dy: Int) {
            calls.reduce((0, 0)) { if case .scroll(let x, let y, _) = $1 { return ($0.0 + x, $0.1 + y) } else { return $0 } }
        }
    }

    private func sample(_ a: (Int, Int)? = nil, _ b: (Int, Int)? = nil, click: Bool = false) -> TouchSample {
        var s = TouchSample()
        if let a { s.first = TouchFinger(down: true, id: 2, x: a.0, y: a.1) }
        if let b { s.second = TouchFinger(down: true, id: 3, x: b.0, y: b.1) }
        s.click = click
        return s
    }

    // MARK: The driver

    func testEverythingTheFingerMovesIsPostedAsWholePixelsAndNothingIsLost() {
        let poster = RecordingTrackpad()
        let driver = TrackpadDriver(poster: poster, macNatural: { true })
        var t: UInt64 = 1_000_000_000
        driver.feed(sample((100, 100)), atNs: t, clickIsTrackpad: true)
        var x = 100
        var expected = 0.0
        for _ in 0..<200 {
            t += 1_300_000                                     // 760 reports a second
            x += 3
            driver.feed(sample((x, 100)), atNs: t, clickIsTrackpad: true)
        }
        t += 1_300_000
        driver.feed(sample(), atNs: t, clickIsTrackpad: true)  // the lift flushes what is left
        // Posts are at most one every 4 ms, so far fewer than the 200 reports.
        let posts = poster.calls.filter { if case .move = $0 { return true } else { return false } }.count
        XCTAssertLessThan(posts, 120); XCTAssertGreaterThan(posts, 10)
        // What was posted is the whole pixels of what the recogniser asked, and less than a pixel is left (the lift flushed it).
        var rec = TrackpadRecogniser(config: .init(TouchSettings.standard, macNatural: true))
        var tt: UInt64 = 1_000_000_000
        _ = rec.step(sample((100, 100)), atNs: tt, clickIsTrackpad: true)
        var xx = 100
        for _ in 0..<200 {
            tt += 1_300_000; xx += 3
            for case .move(let dx, _) in rec.step(sample((xx, 100)), atNs: tt, clickIsTrackpad: true) { expected += dx }
        }
        XCTAssertEqual(Double(poster.moves.dx), expected, accuracy: 1.0)
        XCTAssertEqual(poster.moves.dy, 0)
    }

    func testAPressIsPostedAfterTheMovesBeforeItAndAMoveWhilePressedIsADragTheButtonIsTheClickersOwn() {
        let poster = RecordingTrackpad()
        let driver = TrackpadDriver(poster: poster, macNatural: { true })
        var t: UInt64 = 1_000_000_000
        driver.feed(sample((100, 100)), atNs: t, clickIsTrackpad: true)
        for i in 1...10 { t += 10_000_000; driver.feed(sample((100 + i * 20, 100)), atNs: t, clickIsTrackpad: true) }
        t += 10_000_000
        driver.feed(sample((300, 100), click: true), atNs: t, clickIsTrackpad: true)
        guard let down = poster.calls.firstIndex(of: .button(.left, true)) else { return XCTFail("no press") }
        XCTAssertTrue(poster.calls[..<down].contains { if case .move = $0 { return true } else { return false } }, "the pointer got there first")
        t += 10_000_000
        driver.feed(sample((300, 100), click: false), atNs: t, clickIsTrackpad: true)
        XCTAssertEqual(poster.calls.last, .button(.left, false))
    }

    func testATapIsOneTapCallAndAScrollBeginsMovesAndEndsWithItsPixels() {
        let tap = RecordingTrackpad()
        let a = TrackpadDriver(poster: tap, macNatural: { true })
        var t: UInt64 = 1_000_000_000
        a.feed(sample((500, 500)), atNs: t, clickIsTrackpad: true)
        t += 80_000_000
        a.feed(sample(), atNs: t, clickIsTrackpad: true)
        XCTAssertEqual(tap.calls, [.tap(.left)])

        let poster = RecordingTrackpad()
        let driver = TrackpadDriver(poster: poster, macNatural: { true })
        t = 1_000_000_000
        driver.feed(sample((800, 500), (1000, 500)), atNs: t, clickIsTrackpad: true)
        for i in 1...40 { t += 10_000_000; driver.feed(sample((800, 500 + i * 10), (1000, 500 + i * 10)), atNs: t, clickIsTrackpad: true) }
        t += 10_000_000
        driver.feed(sample((800, 900)), atNs: t, clickIsTrackpad: true)
        let phases = poster.calls.compactMap { c -> ScrollPhase? in if case .scroll(_, _, let p) = c { return p } else { return nil } }
        XCTAssertEqual(phases.first, .began); XCTAssertEqual(phases.last, .ended)
        XCTAssertEqual(phases.filter { $0 == .began }.count, 1)
        XCTAssertEqual(Double(poster.scrolled.dy), 400 * TrackpadTuning.scrollPixelsPerCount, accuracy: 1.0, "400 counts of travel, natural: with the fingers")
        XCTAssertEqual(poster.scrolled.dx, 0)
        XCTAssertEqual(poster.moves.dy, 0, "two fingers never move the pointer")
    }

    func testTheDirectionIsTheProfilesOrElseTheMacsAskedWhenATouchBegins() {
        func scroll(natural: Bool?, mac: Bool) -> Int {
            let poster = RecordingTrackpad()
            var settings = TouchSettings.standard
            settings.naturalScrolling = natural
            let driver = TrackpadDriver(poster: poster, macNatural: { mac })
            driver.configure(settings)
            var t: UInt64 = 1_000_000_000
            driver.feed(sample((800, 500), (1000, 500)), atNs: t, clickIsTrackpad: true)
            for i in 1...20 { t += 10_000_000; driver.feed(sample((800, 500 + i * 10), (1000, 500 + i * 10)), atNs: t, clickIsTrackpad: true) }
            driver.feed(sample(), atNs: t + 10_000_000, clickIsTrackpad: true)
            return poster.scrolled.dy
        }
        XCTAssertGreaterThan(scroll(natural: nil, mac: true), 0, "as the Mac's: natural, the page follows the fingers down")
        XCTAssertLessThan(scroll(natural: nil, mac: false), 0, "as the Mac's: not natural, it goes against them")
        XCTAssertGreaterThan(scroll(natural: true, mac: false), 0)
        XCTAssertLessThan(scroll(natural: false, mac: true), 0)
    }

    func testChangingTheSettingsLetsGoOfTheClickAndEndsTheScroll() {
        let poster = RecordingTrackpad()
        let driver = TrackpadDriver(poster: poster, macNatural: { true })
        var t: UInt64 = 1_000_000_000
        driver.feed(sample((500, 500)), atNs: t, clickIsTrackpad: true)
        t += 10_000_000
        driver.feed(sample((500, 500), click: true), atNs: t, clickIsTrackpad: true)
        driver.configure(TouchSettings(speed: .fast))
        XCTAssertEqual(poster.calls, [.button(.left, true), .button(.left, false)])
        driver.reset()
        XCTAssertEqual(poster.calls.count, 2, "nothing more to let go of")
    }

    // MARK: The poster

    private func rig() -> PosterRig { PosterRig() }

    func testThePosterMovesThePointerByWholePixelsClampedToTheDisplays() {
        let r = rig()
        r.poster.trackpadMove(dx: 12, dy: -5); r.flush()
        XCTAssertEqual(r.calls, [.move(512, 395, 12, -5, nil)])
        r.poster.trackpadMove(dx: 5000, dy: 0); r.flush()
        XCTAssertEqual(r.calls.last, .move(999, 395, 5000, 0, nil), "never off the screens; the delta is what was asked")
    }

    func testAHeldClickMakesTheMovesDragsAndLettingGoEndsIt() {
        let r = rig()
        r.poster.trackpadButton(.left, down: true); r.flush()
        r.poster.trackpadMove(dx: 10, dy: 0); r.flush()
        r.poster.trackpadButton(.left, down: false); r.flush()
        XCTAssertEqual(r.calls, [.mouse(.left, true), .move(510, 400, 10, 0, .left), .mouse(.left, false)])
    }

    func testATapIsADownAndAnUpAfterTheHoldTime() {
        let r = rig()
        r.poster.trackpadTap(.right); r.flush()
        XCTAssertEqual(r.calls, [.mouse(.right, true)])
        r.advance(ms: Int(TrackpadTuning.tapHoldNs / 1_000_000) - 5)
        XCTAssertEqual(r.calls.count, 1, "still held")
        r.advance(ms: 10)
        XCTAssertEqual(r.calls, [.mouse(.right, true), .mouse(.right, false)])
        r.poster.trackpadTap(.left); r.flush(); r.advance(ms: 40)
        XCTAssertEqual(r.calls.suffix(2), [.mouse(.left, true), .mouse(.left, false)])
    }

    func testAScrollIsPostedAsASmoothScrollWithItsPhase() {
        let r = rig()
        r.poster.trackpadScroll(dx: 0, dy: 14, phase: .began)
        r.poster.trackpadScroll(dx: -3, dy: 20, phase: .changed)
        r.poster.trackpadScroll(dx: 0, dy: 0, phase: .ended); r.flush()
        XCTAssertEqual(r.calls, [.smooth(0, 14, .began), .smooth(-3, 20, .changed), .smooth(0, 0, .ended)])
    }

    private func attemptEverything(_ r: PosterRig) {
        r.poster.trackpadMove(dx: 5, dy: 5); r.poster.trackpadButton(.left, down: true); r.poster.trackpadButton(.left, down: false)
        r.poster.trackpadTap(.left); r.poster.trackpadScroll(dx: 0, dy: 9, phase: .changed); r.flush(); r.advance(ms: 50)
    }

    // The trackpad's rule (`OutputPoster.PostingRule.trackpad`): a pointing device like a real mouse. It works with GDHub in front and while Mapping or
    // Profiles (the editing level) is open; it is held back with no way out, with the engine stopped and in a Developer run. Keys keep the old gates.

    func testTheTrackpadPostsWithGDHubInFront() {
        let r = rig()
        r.poster.setGUIFront(true); r.flush()
        attemptEverything(r)
        XCTAssertTrue(r.calls.contains(.mouse(.left, true)) && r.calls.contains(.mouse(.left, false)), "a press and a tap")
        XCTAssertTrue(r.calls.contains(.smooth(0, 9, .changed)))
        XCTAssertTrue(r.calls.contains { if case .move(_, _, 5, 5, _) = $0 { return true } else { return false } })
    }

    func testTheTrackpadPostsWhileMappingOrProfilesIsOpen() {
        let r = rig()
        r.poster.setEditing(true); r.flush()                       // Mapping, Profiles, a learn, Edit layout
        attemptEverything(r)
        XCTAssertTrue(r.calls.contains(.mouse(.left, true)) && r.calls.contains(.mouse(.left, false)))
        XCTAssertTrue(r.calls.contains(.smooth(0, 9, .changed)))
        XCTAssertTrue(r.calls.contains { if case .move(_, _, 5, 5, _) = $0 { return true } else { return false } })
    }

    func testTheTrackpadPostsNothingInADeveloperRunAndLetsGoOfWhatItHeldWhenOneBegins() {
        let r = rig()
        r.poster.trackpadButton(.left, down: true); r.flush()
        r.poster.setEditing(true); r.poster.setDeveloperRun(true); r.flush()      // a Developer run holds the editing level too
        XCTAssertEqual(r.calls, [.mouse(.left, true), .mouse(.left, false)], "the held click comes up")
        r.sink.clear()
        attemptEverything(r)
        XCTAssertTrue(r.calls.isEmpty, "nothing while a Developer run is open, editing level or not")
        r.poster.setEditing(false); r.flush()
        attemptEverything(r)
        XCTAssertTrue(r.calls.isEmpty, "the run is what holds it, not the editing level")
        r.poster.setDeveloperRun(false); r.flush()
        attemptEverything(r)
        XCTAssertFalse(r.calls.isEmpty, "the run ended")
    }

    func testTheTrackpadPostsNothingWithNoWayOutOrAfterTheEngineStopped() {
        let r = rig()
        r.access.allowed = false
        r.poster.setNeeded(true); r.flush(); r.advance(ms: 5_100)    // the permission is polled while the poster is needed
        attemptEverything(r)
        XCTAssertTrue(r.calls.isEmpty, "no permission and no driver mouse")
        r.access.allowed = true; r.advance(ms: 5_100)
        r.poster.shutdown()
        attemptEverything(r)
        XCTAssertTrue(r.calls.isEmpty, "stopped")
    }

    func testAHeldTrackpadClickStaysDownThroughGDHubComingToTheFrontAndMappingOpeningButAKeyIsLetGo() {
        let r = rig()
        r.poster.trackpadButton(.left, down: true); r.flush()
        r.key("w", 26)
        XCTAssertEqual(r.calls, [.mouse(.left, true), .key("7:26", true)])
        r.poster.setGUIFront(true); r.flush()
        XCTAssertEqual(r.calls, [.mouse(.left, true), .key("7:26", true), .key("7:26", false)], "the key goes up, the drag does not")
        r.poster.setGUIFront(false); r.poster.setEditing(true); r.flush()
        r.poster.trackpadMove(dx: 10, dy: 0); r.flush()
        XCTAssertEqual(r.calls.last, .move(510, 400, 10, 0, .left), "still a drag")
        r.poster.trackpadButton(.left, down: false); r.flush()
        XCTAssertEqual(r.calls.last, .mouse(.left, false))
    }

    func testAMappedMouseButtonAndTheTrackpadsClickSharingOneButtonKeepTheCountWhenOnlyTheMappedOneIsLetGo() {
        let r = rig()
        r.press("a", .mouse(.left))
        r.poster.trackpadButton(.left, down: true); r.flush()
        r.poster.setGUIFront(true); r.flush()
        XCTAssertEqual(r.calls, [.mouse(.left, true)], "the trackpad still holds the button: no up")
        r.poster.trackpadButton(.left, down: false); r.flush()
        XCTAssertEqual(r.calls, [.mouse(.left, true), .mouse(.left, false)])
    }

    func testKeysAndAHalfsOwnPickKeepTheirGates() {
        let r = rig()
        r.poster.setGUIFront(true); r.flush()
        r.key("w", 26); r.press("touchpad_left", .mouse(.right)); r.press("g1", .wheel(.up))
        r.advance(ms: 500)
        XCTAssertTrue(r.calls.isEmpty, "GDHub in front: no key, no mouse button, no wheel")
        r.poster.setGUIFront(false); r.poster.setEditing(true); r.flush()
        r.key("w", 26); r.press("touchpad_left", .mouse(.right))
        XCTAssertTrue(r.calls.isEmpty, "the editing level, inside its 1.5 s grace: the same")
        r.advance(ms: 1_600)
        r.key("w", 26)
        XCTAssertEqual(r.calls, [.key("7:26", true)], "after the grace, with GDHub not in front, keys go (O7g)")
        r.key("w", 26, down: false); r.sink.clear()
        r.poster.setEditing(false); r.flush()
        r.key("w", 26)
        XCTAssertEqual(r.calls, [.key("7:26", true)])
    }

    func testTheDeveloperRunLevelIsAnEditingLevelOfItsOwnAndHeldPerConnection() {
        let editing = EditingLevel(), run = EditingLevel(key: "developerRun")
        let scope = ConnectionScopedState()
        run.set(true, scope: scope)
        XCTAssertTrue(run.isSet); XCTAssertFalse(editing.isSet, "the editing level is another level")
        editing.set(true, scope: scope)
        run.set(false, scope: scope)
        XCTAssertFalse(run.isSet); XCTAssertTrue(editing.isSet, "dropping one keeps the other on the same connection")
    }

    func testTheDriversMouseNeedsNoPermission() {
        let events = RecordingEventSink(), driver = RecordingEventSink()
        let access = FakePostAccess(); access.allowed = false
        let sched = ManualScheduler(), q = DispatchQueue(label: "test.poster.driver")
        let poster = OutputPoster(sink: events, driverSink: driver, access: access, scheduler: sched, queue: q, clock: { sched.now })
        poster.start(); poster.setDriverPath(true); q.sync {}
        poster.trackpadMove(dx: 4, dy: 0); poster.trackpadScroll(dx: 0, dy: 30, phase: .began); q.sync {}
        XCTAssertEqual(driver.calls, [.move(504, 400, 4, 0, nil), .smooth(0, 30, .began)])
        XCTAssertTrue(events.calls.isEmpty, "the events way is not used while the driver's mouse is up")
    }

    func testReleasingEverythingLetsGoOfAHeldTrackpadClick() {
        let r = rig()
        r.poster.trackpadButton(.left, down: true); r.flush()
        r.poster.releaseAll(.controllerGone, wait: true)
        XCTAssertEqual(r.calls, [.mouse(.left, true), .mouse(.left, false)])
        r.poster.trackpadButton(.left, down: false); r.flush()
        XCTAssertEqual(r.calls.count, 2, "a late up adds nothing")
    }

    func testTheTrackpadsClickAndAMappedButtonOnTheSameMouseButtonShareIt() {
        let r = rig()
        r.press("a", .mouse(.left))
        r.poster.trackpadButton(.left, down: true); r.flush()
        XCTAssertEqual(r.calls, [.mouse(.left, true)], "one down for both")
        r.poster.trackpadButton(.left, down: false); r.flush()
        XCTAssertEqual(r.calls.count, 1, "the other still holds it")
        r.press("a", .mouse(.left), false)
        XCTAssertEqual(r.calls, [.mouse(.left, true), .mouse(.left, false)])
    }

    // MARK: The sinks

    func testTheEventSinkPostsAContinuousPixelScrollWithItsPhaseAndTheTag() throws {
        var events: [CGEvent] = []
        let sink = CGEventSink(post: { events.append($0) }, location: { .zero }, displays: { [] })
        sink.scroll(contentDX: -7, contentDY: 31, phase: .began)
        sink.scroll(contentDX: 0, contentDY: 0, phase: .ended)
        XCTAssertEqual(events.count, 2)
        let e = events[0]
        XCTAssertEqual(e.type, .scrollWheel)
        XCTAssertEqual(e.getIntegerValueField(.scrollWheelEventIsContinuous), 1)
        XCTAssertEqual(e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), 31, "down")
        XCTAssertEqual(e.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), -7)
        XCTAssertEqual(e.getIntegerValueField(CGEventField(rawValue: CGEventSink.scrollPhaseField)!), 1)
        XCTAssertEqual(events[1].getIntegerValueField(CGEventField(rawValue: CGEventSink.scrollPhaseField)!), 4)
        for e in events { XCTAssertEqual(e.getIntegerValueField(.eventSourceUserData), OutputEventTag.userData) }
    }

    func testTheDriversMouseTurnsPixelsIntoWheelStepsAndCarriesWhatIsLeft() {
        let q = DispatchQueue(label: "test.driver.scroll")
        let transport = FakeKeyTransport()
        let natural = Locked(false)
        let sink = DriverHIDSink(queue: q, transport: transport, systemNatural: { natural.get() })
        let per = DriverHIDSink.pixelsPerWheelStep
        sink.scroll(contentDX: 0, contentDY: per - 1, phase: .began); q.sync {}
        XCTAssertTrue(transport.posts.isEmpty, "less than a step: carried")
        sink.scroll(contentDX: 0, contentDY: 1, phase: .changed); q.sync {}
        // The page moving down is the wheel up (positive) when the Mac is not natural.
        XCTAssertEqual(transport.posts.map(\.bytes), [DriverHIDReports.mouse(buttons: 0, wheel: 1)])
        sink.scroll(contentDX: 3 * per + 2, contentDY: -2 * per, phase: .changed); q.sync {}
        XCTAssertEqual(transport.posts.last?.bytes, DriverHIDReports.mouse(buttons: 0, wheel: -2, pan: -3), "right is the pan left when not natural")
        sink.scroll(contentDX: 0, contentDY: 0, phase: .ended); q.sync {}
        XCTAssertEqual(transport.posts.count, 2, "the end posts nothing")
        sink.scroll(contentDX: 3, contentDY: per - 1, phase: .began); q.sync {}
        XCTAssertEqual(transport.posts.count, 2, "a gesture begins with nothing carried from the one before (it was cleared at its end)")
        sink.scroll(contentDX: 0, contentDY: 1, phase: .changed); q.sync {}
        XCTAssertEqual(transport.posts.count, 3)
    }

    func testWithNaturalScrollingOnTheMacTurnsTheWheelBackSoTheStepsAreReversedFirst() {
        let q = DispatchQueue(label: "test.driver.scroll.natural")
        let transport = FakeKeyTransport()
        let sink = DriverHIDSink(queue: q, transport: transport, systemNatural: { true })
        let per = DriverHIDSink.pixelsPerWheelStep
        sink.scroll(contentDX: 2 * per, contentDY: 4 * per, phase: .began); q.sync {}
        XCTAssertEqual(transport.posts.map(\.bytes), [DriverHIDReports.mouse(buttons: 0, wheel: -4, pan: 2)])
    }

    func testTheDriversWheelStepsCarryTheButtonsThatAreDownAndChunkAt127() {
        let q = DispatchQueue(label: "test.driver.scroll.buttons")
        let transport = FakeKeyTransport()
        let sink = DriverHIDSink(queue: q, transport: transport, systemNatural: { false })
        sink.mouseButton(.left, down: true); q.sync {}
        transport.clear()
        sink.scroll(contentDX: 0, contentDY: 130 * DriverHIDSink.pixelsPerWheelStep, phase: .began); q.sync {}
        XCTAssertEqual(transport.posts.map(\.bytes), [DriverHIDReports.mouse(buttons: 1, wheel: 127), DriverHIDReports.mouse(buttons: 1, wheel: 3)])
    }

    func testASinkThatCannotScrollSmoothlyDoesNothing() {
        final class Bare: OutputEventSink {
            func key(_ chord: KeyChord, down: Bool) {}
            func mouseButton(_ button: MouseButton, down: Bool) {}
            func movePointer(to location: CGPoint, dx: Int, dy: Int, dragging: MouseButton?) {}
            func scroll(lines: Int) {}
            func pointerLocation() -> CGPoint { .zero }
            func displayBounds() -> [CGRect] { [] }
        }
        Bare().scroll(contentDX: 1, contentDY: 1, phase: .began)       // compiles and does nothing: the default
    }

    // MARK: The router

    func testTheRouterNeedsThePosterWhileTheMappingsTouchpadIsATrackpadAndStopsWhenItIsNot() {
        final class Poster: OutputPosting {
            let pointerInput = PointerInput()
            var needed: [Bool] = []
            func press(source: String, output: PostedOutput, down: Bool) {}
            func pointerWake() {}
            func releaseAll(_ reason: ReleaseReason, wait: Bool) {}
            func setNeeded(_ n: Bool) { needed.append(n) }
        }
        let p = Poster()
        let router = OutputRouter(poster: p)
        var m = ControlMapping.default
        router.setMapping(m)
        XCTAssertEqual(p.needed, [false], "no touchpad, no key or mouse output: the poster is not needed")
        m.touch = .standard
        router.setMapping(m)
        XCTAssertTrue(router.trackpadNeeded); XCTAssertFalse(router.isActive)
        XCTAssertEqual(p.needed.last, true)
        m.touch = TouchSettings(mode: .playstation)
        router.setMapping(m)
        XCTAssertFalse(router.trackpadNeeded)
        XCTAssertEqual(p.needed.last, false)
        m.touch = TouchSettings(mode: .off)
        router.setMapping(m)
        XCTAssertEqual(p.needed.last, false)
    }
}
