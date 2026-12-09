import XCTest
import AppKit
import CoreGraphics
@testable import GDHub

// MARK: - Fakes (nothing here posts a real event)

final class RecordingEventSink: OutputEventSink, @unchecked Sendable {
    enum Call: Equatable, CustomStringConvertible {
        case key(String, Bool)
        case mouse(MouseButton, Bool)
        case move(Int, Int, Int, Int, MouseButton?)         // x, y, dx, dy
        case scroll(Int)
        case smooth(Int, Int, ScrollPhase)                  // the page's dx, dy in pixels, and the phase (the trackpad's scroll)
        var description: String {
            switch self {
            case .key(let k, let d): return "\(k) \(d ? "down" : "up")"
            case .mouse(let b, let d): return "\(b.rawValue) \(d ? "down" : "up")"
            case .move(let x, let y, let dx, let dy, let b): return "move to \(x),\(y) by \(dx),\(dy)\(b.map { " dragging \($0.rawValue)" } ?? "")"
            case .scroll(let n): return "scroll \(n)"
            case .smooth(let dx, let dy, let p): return "smooth scroll \(dx),\(dy) \(p.rawValue)"
            }
        }
    }
    let log = Locked<[Call]>([])
    var location = CGPoint(x: 500, y: 400)
    var displays = [CGRect(x: 0, y: 0, width: 1000, height: 800)]
    var calls: [Call] { log.get() }
    func clear() { log.update { $0.removeAll() } }

    func key(_ chord: KeyChord, down: Bool) { log.update { $0.append(.key(chord.string, down)) } }
    func mouseButton(_ button: MouseButton, down: Bool) { log.update { $0.append(.mouse(button, down)) } }
    func movePointer(to p: CGPoint, dx: Int, dy: Int, dragging: MouseButton?) {
        location = p
        log.update { $0.append(.move(Int(p.x), Int(p.y), dx, dy, dragging)) }
    }
    func scroll(lines: Int) { log.update { $0.append(.scroll(lines)) } }
    func scroll(contentDX: Int, contentDY: Int, phase: ScrollPhase) { log.update { $0.append(.smooth(contentDX, contentDY, phase)) } }
    func pointerLocation() -> CGPoint { location }
    func displayBounds() -> [CGRect] { displays }
}

final class FakePostAccess: PostEventAccessChecking, @unchecked Sendable {
    let flag = Locked(true)
    var allowed: Bool { get { flag.get() } set { flag.update { $0 = newValue } } }
    func isAllowed() -> Bool { allowed }
}

final class MemoryJournal: HeldJournalStoring, @unchecked Sendable {
    let held = Locked<[String]>([])
    let writes = Locked<[[String]]>([])
    /// The way the held set went down on (`OutputRoute`): what the next `read` says, and the last `write`'s.
    let route = Locked<OutputRoute>(.events)
    /// Shared with the sink's log in one test: every write is also a line there.
    var onWrite: (([String]) -> Void)?
    func read() -> (route: OutputRoute, held: [String]) { (route.get(), held.get()) }
    func write(_ h: [String], route r: OutputRoute) { held.update { $0 = h }; route.update { $0 = r }; writes.update { $0.append(h) }; onWrite?(h) }
}

/// The poster with a manual clock on its own queue: `advance` runs the timers on that queue, as the real ones do.
final class PosterRig {
    let sink = RecordingEventSink()
    let access = FakePostAccess()
    let journal = MemoryJournal()
    let scheduler = ManualScheduler()
    let queue = DispatchQueue(label: "test.poster")
    let poster: OutputPoster

    init(started: Bool = true, journal useJournal: Bool = true, journalStore: MemoryJournal? = nil) {
        let sched = scheduler
        let store = useJournal ? (journalStore ?? journal) : nil
        poster = OutputPoster(sink: sink, access: access, scheduler: scheduler, queue: queue, clock: { sched.now }, journal: store)
        if started { poster.start(); flush() }
    }

    func flush() { queue.sync {} }
    func advance(ms: Int) { queue.sync { scheduler.advance(by: ms) } }
    var calls: [RecordingEventSink.Call] { flush(); return sink.calls }

    func press(_ source: String, _ output: PostedOutput, _ down: Bool = true) { poster.press(source: source, output: output, down: down); flush() }
    func key(_ source: String, _ usage: UInt16, _ m: KeyModifiers = [], down: Bool = true) {
        press(source, .key(KeyChord.key(usage, m)!), down)
    }
}

// MARK: - The poster

final class OutputPosterTests: XCTestCase {
    func testAKeyIsDownWhileTheControlIsHeldWithItsModifiers() {
        let r = PosterRig()
        r.key("a", 26, .shift)
        XCTAssertEqual(r.calls, [.key("7:26+shift", true)])
        r.key("a", 26, .shift, down: false)
        XCTAssertEqual(r.calls, [.key("7:26+shift", true), .key("7:26+shift", false)])
        XCTAssertEqual(r.journal.writes.get(), [["key:7:26+shift"], []], "the journal says it before it goes down and after it came up")
    }

    func testTwoControlsOnTheSameKeyShareOneDownAndTheLastUp() {
        let r = PosterRig()
        r.key("a", 4); r.key("b", 4)
        XCTAssertEqual(r.calls, [.key("7:4", true)])
        r.key("a", 4, down: false)
        XCTAssertEqual(r.calls.count, 1, "B still holds it")
        r.key("b", 4, down: false)
        XCTAssertEqual(r.calls, [.key("7:4", true), .key("7:4", false)])
    }

    func testAnUpWithoutADownAndADoubleDownDoNothing() {
        let r = PosterRig()
        r.key("a", 4, down: false)
        r.key("a", 4); r.key("a", 4)
        XCTAssertEqual(r.calls, [.key("7:4", true)])
    }

    func testTheJournalIsWrittenBeforeTheKeyGoesDown() {
        let r = PosterRig()
        let order = Locked<[String]>([])
        r.journal.onWrite = { h in order.update { $0.append("journal \(h)") } }
        r.queue.sync {}
        r.key("a", 4)
        r.key("a", 4, down: false)
        let sinkOrder = r.calls.map(\.description)
        XCTAssertEqual(sinkOrder, ["7:4 down", "7:4 up"])
        XCTAssertEqual(order.get(), ["journal [\"key:7:4\"]", "journal []"])
        // down: journal first. Check the interleaving with one shared log.
        let shared = Locked<[String]>([])
        let r2 = PosterRig()
        r2.journal.onWrite = { h in shared.update { $0.append("journal \(h.count)") } }
        r2.sink.log.update { _ in }
        r2.key("a", 4)
        shared.update { $0.append("sink \(r2.sink.calls.count)") }
        XCTAssertEqual(shared.get(), ["journal 1", "sink 1"])
    }

    func testNothingIsPostedWithoutThePermission() {
        let r = PosterRig(started: false)
        r.access.allowed = false
        r.poster.start(); r.flush()
        XCTAssertEqual(r.poster.status, OutputPostingStatus(needed: false, allowed: false))
        r.key("a", 4)
        r.press("b", .mouse(.left))
        r.press("c", .wheel(.up))
        r.poster.pointerInput.set(slot: 0, x: 1, y: 0, speed: .fast)
        r.poster.pointerWake(); r.flush()
        r.advance(ms: 1000)
        XCTAssertEqual(r.calls, [])
    }

    func testThePermissionIsReadAtStartAndEveryFiveSecondsWhileNeeded() {
        let r = PosterRig(started: false)
        r.access.allowed = false
        r.poster.start(); r.flush()
        r.poster.setNeeded(true); r.flush()
        XCTAssertEqual(r.poster.status, OutputPostingStatus(needed: true, allowed: false))
        r.access.allowed = true
        r.advance(ms: 4900)
        XCTAssertFalse(r.poster.status.allowed, "not looked at before the 5 s are up")
        r.advance(ms: 200)
        XCTAssertTrue(r.poster.status.allowed)
        r.key("a", 4)
        XCTAssertEqual(r.calls, [.key("7:4", true)])
        // not needed: not watched
        r.poster.setNeeded(false); r.flush()
        XCTAssertEqual(r.scheduler.activeTimers, 0)
    }

    func testLosingThePermissionLetsGoWithoutPosting() {
        let r = PosterRig()
        r.poster.setNeeded(true); r.flush()
        r.key("a", 4)
        r.press("b", .mouse(.left))
        r.sink.clear()
        r.access.allowed = false
        r.advance(ms: 5100)
        XCTAssertEqual(r.calls, [], "an untrusted post would put up macOS's dialog")
        XCTAssertFalse(r.poster.status.allowed)
        XCTAssertEqual(r.journal.held.get(), [], "the journal is cleared all the same")
        r.key("a", 4, down: false)
        XCTAssertEqual(r.calls, [])
    }

    func testNothingIsPostedWhileGDHubIsInFrontAndEverythingHeldIsLetGoWhenItComes() {
        let r = PosterRig()
        r.key("a", 4)
        r.press("b", .mouse(.right))
        r.sink.clear()
        r.poster.setGUIFront(true); r.flush()
        XCTAssertEqual(Set(r.calls.map(\.description)), ["7:4 up", "right up"])
        r.sink.clear()
        r.key("c", 5); r.press("d", .wheel(.down))
        r.advance(ms: 1000)
        XCTAssertEqual(r.calls, [], "nothing while GDHub is in front")
        r.poster.setGUIFront(false); r.flush()
        r.key("c", 5)
        XCTAssertEqual(r.calls, [.key("7:5", true)])
    }

    // MARK: The gates of keys (O7g): GDHub in front, a Developer run, and the editing level only for its grace

    func testTheEditingLevelHoldsKeysBackOnlyForItsGraceAndLetsGoOfWhatIsHeldAtOnce() {
        let r = PosterRig()
        r.key("a", 4); r.sink.clear()
        r.poster.setEditing(true); r.flush()
        XCTAssertEqual(r.calls, [.key("7:4", false)], "turning the level on lets go of what is held")
        r.sink.clear()
        r.key("a", 4); r.key("b", 5)
        XCTAssertEqual(r.calls, [], "a press within the grace is not sent")
        r.advance(ms: 1_400)
        r.key("c", 6); r.press("d", .mouse(.left)); r.press("e", .wheel(.up))
        XCTAssertEqual(r.calls, [], "still inside 1.5 s: key, mouse button and wheel are all held back")
        r.advance(ms: 200)                                      // 1.6 s since it was set
        r.key("c", 6)
        XCTAssertEqual(r.calls, [.key("7:6", true)], "after the grace, with GDHub not in front, it is sent")
        r.press("d", .mouse(.left))
        XCTAssertEqual(r.calls.last, .mouse(.left, true))
        r.poster.setEditing(false); r.flush()
        r.key("e", 8)
        XCTAssertEqual(r.calls.last, .key("7:8", true))
    }

    func testTheEditingGraceIsOneAndAHalfSecondsAndCountsFromWhenTheLevelWasSet() {
        XCTAssertEqual(OutputPoster.editingGraceNs, 1_500_000_000)
        XCTAssertGreaterThan(Double(OutputPoster.editingGraceNs) / 1e9, FrontAppWatcher.interval + 0.1, "the front-app look's interval and its leeway are covered")
        let r = PosterRig()
        r.advance(ms: 10_000)
        r.poster.setEditing(true); r.flush()
        r.advance(ms: 1_499)
        r.key("a", 4); XCTAssertEqual(r.calls, [], "1499 ms")
        r.advance(ms: 1)
        r.key("a", 4); XCTAssertEqual(r.calls, [.key("7:4", true)], "1500 ms: the grace is over")
        r.key("a", 4, down: false)
        r.poster.setEditing(true); r.flush()                    // already set: the grace does not start again
        r.key("b", 5)
        XCTAssertEqual(r.calls.last, .key("7:5", true))
        r.key("b", 5, down: false)
        r.poster.setEditing(false); r.flush(); r.poster.setEditing(true); r.flush()     // off and on again: a new grace
        r.sink.clear()
        r.key("b", 5)
        XCTAssertEqual(r.calls, [], "set again, so held back again")
    }

    func testGDHubInFrontHoldsKeysBackWhateverTheEditingLevelsAge() {
        let r = PosterRig()
        r.poster.setEditing(true); r.flush()
        r.advance(ms: 5_000)
        r.poster.setGUIFront(true); r.flush()
        r.key("a", 4); r.press("b", .mouse(.left)); r.press("c", .wheel(.down))
        r.advance(ms: 1_000)
        XCTAssertEqual(r.calls, [], "Mapping with GDHub in front posts nothing")
        r.poster.setEditing(false); r.flush()
        r.key("a", 4)
        XCTAssertEqual(r.calls, [], "no editing level and GDHub still in front")
        r.poster.setGUIFront(false); r.flush()
        r.key("a", 4)
        XCTAssertEqual(r.calls, [.key("7:4", true)])
    }

    func testMappingLeftOnWithAnotherAppInFrontPostsKeysAfterTheGrace() {
        let r = PosterRig()
        r.poster.setEditing(true); r.flush()                    // the owner left Mapping on and switched to the game
        r.advance(ms: 2_000)
        r.key("w", 26); r.press("b", .mouse(.right))
        XCTAssertEqual(r.calls, [.key("7:26", true), .mouse(.right, true)])
    }

    func testADeveloperRunHoldsKeysBackWhateverTheTime() {
        let r = PosterRig()
        r.key("a", 4); r.sink.clear()
        r.poster.setDeveloperRun(true); r.flush()
        XCTAssertEqual(r.calls, [.key("7:4", false)], "a run beginning lets go of what is held")
        r.sink.clear()
        r.key("a", 4)
        r.advance(ms: 60_000)
        r.key("a", 4); r.press("b", .mouse(.left)); r.press("c", .wheel(.up))
        XCTAssertEqual(r.calls, [], "a minute into the run, with no editing level at all")
        r.poster.setEditing(true); r.flush(); r.advance(ms: 10_000)
        r.key("a", 4)
        XCTAssertEqual(r.calls, [], "and with a stale editing level")
        r.poster.setDeveloperRun(false); r.flush()
        r.key("a", 4)
        XCTAssertEqual(r.calls, [.key("7:4", true)], "the run ended")
    }

    // MARK: The notice of a held-back press (O7g)

    func testTheHoldBackReasonIsOneFunctionOfTheGates() {
        func reason(_ rule: OutputPoster.PostingRule = .keys, stopped: Bool = false, route: Bool = true, front: Bool = false, run: Bool = false,
                    editingFor: UInt64? = nil) -> OutputPoster.HoldBackReason? {
            OutputPoster.holdBackReason(rule: rule, stopped: stopped, hasRoute: route, guiFront: front, developerRun: run, editingFor: editingFor)
        }
        XCTAssertNil(reason())
        XCTAssertEqual(reason(front: true), .guiFront)
        XCTAssertEqual(reason(editingFor: 0), .mappingOpen)
        XCTAssertEqual(reason(editingFor: OutputPoster.editingGraceNs - 1), .mappingOpen)
        XCTAssertNil(reason(editingFor: OutputPoster.editingGraceNs), "after the grace the editing level alone holds nothing")
        XCTAssertEqual(reason(front: true, editingFor: 10_000_000_000), .guiFront, "GDHub in front decides alone after the grace")
        XCTAssertEqual(reason(run: true), .developerRun)
        XCTAssertEqual(reason(run: true, editingFor: 10_000_000_000), .developerRun)
        XCTAssertEqual(reason(route: false), .noWayOut)
        XCTAssertEqual(reason(stopped: true), .stopped)
        XCTAssertEqual(reason(stopped: true, route: false, front: true), .stopped)
        // The trackpad: only no way out, stopped and a Developer run.
        XCTAssertNil(reason(.trackpad, front: true, editingFor: 0))
        XCTAssertEqual(reason(.trackpad, run: true), .developerRun)
        XCTAssertEqual(reason(.trackpad, route: false), .noWayOut)
        XCTAssertEqual(reason(.trackpad, stopped: true), .stopped)
        XCTAssertEqual(OutputPoster.HoldBackReason.guiFront.rawValue, "GDHub is in front")
        XCTAssertEqual(OutputPoster.HoldBackReason.mappingOpen.rawValue, "Mapping or Profiles is open in GDHub")
        XCTAssertEqual(OutputPoster.HoldBackReason.developerRun.rawValue, "a Developer run")
        XCTAssertEqual(OutputPoster.HoldBackReason.noWayOut.rawValue, "no way out: no permission and no driver keyboard")
        XCTAssertEqual(OutputPoster.HoldBackReason.stopped.rawValue, "stopped")
    }

    func testAHeldBackPressLogsOnlyWhenTheReasonChangesAndAfterAPressWentOut() {
        let r = PosterRig()
        let notices = Locked<[String]>([])
        r.poster.onHoldBackNotice = { t in notices.update { $0.append(t) } }
        r.poster.setGUIFront(true); r.flush()
        r.key("a", 4); r.key("b", 5); r.press("c", .mouse(.left))
        XCTAssertEqual(notices.get(), ["keys: a press was held back (GDHub is in front)"], "the same reason three times: one line")
        r.poster.setGUIFront(false); r.poster.setEditing(true); r.flush()
        r.key("a", 4)
        XCTAssertEqual(notices.get().last, "keys: a press was held back (Mapping or Profiles is open in GDHub)")
        XCTAssertEqual(notices.get().count, 2)
        r.advance(ms: 2_000)
        r.key("a", 4)                                           // goes out: the remembered reason is cleared
        r.key("a", 4, down: false)
        r.poster.setEditing(false); r.poster.setGUIFront(true); r.flush()
        r.key("a", 4)
        XCTAssertEqual(notices.get().count, 3)
        XCTAssertEqual(notices.get().last, "keys: a press was held back (GDHub is in front)", "logged again because a press went out in between")
        r.poster.setGUIFront(false); r.poster.setDeveloperRun(true); r.flush()
        r.key("a", 4)
        XCTAssertEqual(notices.get().last, "keys: a press was held back (a Developer run)")
        r.poster.shutdown()
        r.key("a", 4)
        XCTAssertEqual(notices.get().last, "keys: a press was held back (stopped)")
        XCTAssertEqual(notices.get().count, 5)
    }

    func testReleasesAndTheTrackpadNeverLogAHoldBack() {
        let r = PosterRig()
        let notices = Locked<[String]>([])
        r.poster.onHoldBackNotice = { t in notices.update { $0.append(t) } }
        r.poster.setGUIFront(true); r.flush()
        r.key("a", 4, down: false)
        r.poster.trackpadButton(.left, down: true); r.flush()
        XCTAssertEqual(notices.get(), [], "an up that was never down, and a trackpad click that goes out")
    }

    func testMouseButtonsAndTheDragWhileHeld() {
        let r = PosterRig()
        r.press("rt", .mouse(.left))
        r.poster.pointerInput.set(slot: 1, x: 1, y: 0, speed: .fast)
        r.poster.pointerWake(); r.flush()
        r.advance(ms: 4)
        let c = r.calls
        XCTAssertEqual(c.first, .mouse(.left, true))
        guard case .move(_, _, let dx, let dy, let dragging)? = c.last else { return XCTFail("no move: \(c)") }
        XCTAssertEqual(dragging, .left, "a move with a held button is a drag")
        XCTAssertGreaterThan(dx, 0); XCTAssertEqual(dy, 0)
        r.press("rt", .mouse(.left), false)
        r.sink.clear()
        r.advance(ms: 4)
        guard case .move(_, _, _, _, let after)? = r.calls.last else { return XCTFail("no move") }
        XCTAssertNil(after, "button up: plain moves again")
        XCTAssertEqual(r.calls.first, .move(Int(r.sink.location.x), Int(r.sink.location.y), 12, 0, nil))
    }

    func testBackAndForwardAreButtons3And4() {
        XCTAssertEqual(MouseButton.back.number, 3); XCTAssertEqual(MouseButton.forward.number, 4)
        XCTAssertEqual(MouseButton.middle.number, 2)
    }

    func testTheWheelStepsOnThePressThenRepeatsAfter300msEvery80ms() {
        let r = PosterRig()
        r.press("dpad_up", .wheel(.up))
        XCTAssertEqual(r.calls, [.scroll(1)])
        r.advance(ms: 299); XCTAssertEqual(r.calls.count, 1)
        r.advance(ms: 1); XCTAssertEqual(r.calls.count, 2, "the first repeat at 300 ms")
        r.advance(ms: 79); XCTAssertEqual(r.calls.count, 2)
        r.advance(ms: 1); XCTAssertEqual(r.calls.count, 3, "then every 80 ms")
        r.advance(ms: 160); XCTAssertEqual(r.calls.count, 5)
        r.press("dpad_up", .wheel(.up), false)
        r.advance(ms: 1000); XCTAssertEqual(r.calls.count, 5, "let go: no more steps")
        r.press("dpad_down", .wheel(.down)); XCTAssertEqual(r.calls.last, .scroll(-1))
        r.press("dpad_down", .wheel(.down), false)
        r.advance(ms: 200)
        XCTAssertEqual(r.calls.count, 6, "released before 300 ms: just the one step")
    }

    func testThePointerMovesEvery4msAtMostAndTheCarryAddsUp() {
        let r = PosterRig()
        r.poster.pointerInput.set(slot: 0, x: 0, y: 1, speed: .slow)         // 900 px/s: 3.6 px per 4 ms
        r.poster.pointerWake(); r.flush()
        r.advance(ms: 40)
        let moves = r.calls
        XCTAssertEqual(moves.count, 10, "one move per 4 ms, no more")
        var total = 0
        for case .move(_, _, let dx, let dy, _) in moves { XCTAssertEqual(dx, 0); total += dy }
        XCTAssertEqual(total, 36, "3.6 px a step, the fractions carried")
        XCTAssertEqual(r.sink.location.y, 436)
        r.advance(ms: 960)
        XCTAssertEqual(r.sink.location.y, 799, "a second at 900 px/s runs into the bottom of the display and stays there")
        r.poster.pointerInput.clear()
        r.advance(ms: 4)
        XCTAssertEqual(r.scheduler.activeTimers, 0, "the timer stops itself when both sticks are at rest")
    }

    func testThePointerIsClampedToTheDisplaysButTheDeltasAreStillSet() {
        let r = PosterRig()
        r.sink.location = CGPoint(x: 998, y: 400)
        r.poster.pointerInput.set(slot: 0, x: 1, y: 0, speed: .fast)
        r.poster.pointerWake(); r.flush()
        r.advance(ms: 4)
        XCTAssertEqual(r.calls, [.move(999, 400, 12, 0, nil)], "at the edge, with the whole delta")
        r.advance(ms: 4)
        XCTAssertEqual(r.calls.last, .move(999, 400, 12, 0, nil))
    }

    func testTwoSticksOnThePointerAddUp() {
        let r = PosterRig()
        r.poster.pointerInput.set(slot: 0, x: 1, y: 0, speed: .fast)
        r.poster.pointerInput.set(slot: 1, x: 0, y: 1, speed: .fast)
        r.poster.pointerWake(); r.flush()
        r.advance(ms: 4)
        XCTAssertEqual(r.calls, [.move(512, 412, 12, 12, nil)])
    }

    func testAStallDoesNotThrowThePointer() {
        let r = PosterRig()
        r.poster.pointerInput.set(slot: 0, x: 1, y: 0, speed: .fast)
        r.poster.pointerWake(); r.flush()
        r.advance(ms: 2000)                                     // the manual timers fire every 4 ms; this is just the cap on `elapsed`
        for case .move(_, _, let dx, _, _) in r.calls { XCTAssertLessThanOrEqual(dx, 13) }
    }

    // MARK: Letting go

    private func holdThings(_ r: PosterRig) {
        r.key("a", 26, .shift)
        r.press("b", .mouse(.left))
        r.press("c", .wheel(.up))
        r.key("left_stick.up", 82)
        r.sink.clear()
    }

    func testEverythingHeldIsLetGoOnEachStopReason() {
        for reason in [ReleaseReason.controllerGone, .sleep, .mappingChanged, .holdEnded, .engineStopped, .guiInFront, .editing, .crashReplay] {
            let r = PosterRig()
            holdThings(r)
            r.poster.releaseAll(reason, wait: true)
            let ups = Set(r.calls.map(\.description))
            XCTAssertEqual(ups, ["7:26+shift up", "left up", "7:82 up"], "\(reason): a key-up or button-up each, mouse first")
            XCTAssertEqual(r.calls.first, .mouse(.left, false), "\(reason)")
            r.advance(ms: 1000)
            XCTAssertEqual(r.calls.count, 3, "\(reason): the wheel stops repeating")
            XCTAssertEqual(r.journal.held.get(), [], "\(reason)")
            // and what was held is no longer held: a second release posts nothing, and the controls' own ups do nothing
            r.sink.clear()
            r.poster.releaseAll(reason, wait: true)
            r.key("a", 26, .shift, down: false)
            XCTAssertEqual(r.calls, [], "\(reason)")
        }
    }

    func testPermissionLostIsTheOneReasonThatPostsNothing() {
        let r = PosterRig()
        holdThings(r)
        r.poster.releaseAll(.permissionLost, wait: true)
        XCTAssertEqual(r.calls, [])
        XCTAssertEqual(r.journal.held.get(), [])
    }

    func testShutdownLetsGoAndPostsNothingMore() {
        let r = PosterRig()
        holdThings(r)
        r.poster.shutdown()
        XCTAssertEqual(r.calls.count, 3)
        r.sink.clear()
        r.key("a", 4)
        r.poster.pointerInput.set(slot: 0, x: 1, y: 0, speed: .fast)
        r.poster.pointerWake(); r.advance(ms: 100)
        XCTAssertEqual(r.calls, [])
        XCTAssertEqual(r.scheduler.activeTimers, 0)
    }

    func testAMouseButtonIsLetGoBeforeItsKey() {
        let r = PosterRig()
        r.key("a", 4); r.press("b", .mouse(.right)); r.sink.clear()
        r.poster.releaseAll(.sleep, wait: true)
        XCTAssertEqual(r.calls, [.mouse(.right, false), .key("7:4", false)])
    }

    // MARK: After a crash

    func testTheJournalOfACrashedRunIsLetGoOfAtTheNextStart() {
        let store = MemoryJournal()
        let first = PosterRig(journalStore: store)
        first.key("a", 26, .shift)
        first.press("b", .mouse(.left))
        first.key("c", 4)
        XCTAssertEqual(Set(store.held.get()), ["key:7:26+shift", "mouse:left", "key:7:4"])
        // the process dies here: no release. The next engine start finds the journal.
        let second = PosterRig(started: false, journalStore: store)
        second.poster.start(); second.flush()
        XCTAssertEqual(Set(second.calls.map(\.description)), ["7:26+shift up", "left up", "7:4 up"])
        XCTAssertEqual(store.held.get(), [], "and the journal is emptied")
    }

    func testTheJournalIsClearedWithoutPostingWhenThePermissionIsGone() {
        let store = MemoryJournal()
        store.write(["key:7:4", "nonsense", "mouse:left"], route: .events)
        let r = PosterRig(started: false, journalStore: store)
        r.access.allowed = false
        r.poster.start(); r.flush()
        XCTAssertEqual(r.calls, [])
        XCTAssertEqual(store.held.get(), [])
    }

    func testTheJournalFileRoundTripsInAThrowAwayFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-journal-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state/held-outputs.json")
        let file = HeldJournalFile(url: url)
        XCTAssertEqual(file.read().held, [])
        file.write(["key:7:26+shift", "mouse:left"], route: .events)
        XCTAssertEqual(file.read().held, ["key:7:26+shift", "mouse:left"])
        XCTAssertEqual(file.read().route, .events)
        file.write(["key:7:4"], route: .driver)
        XCTAssertEqual(file.read().route, .driver, "the way the held set went down on is kept")
        file.write([], route: .events)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "an empty set leaves no file")
        XCTAssertTrue(HeldJournalFile.fileName.hasSuffix("state/held-outputs.json"))
        try Data("not json".utf8).write(to: { try? FileManager.default.createDirectory(at: dir.appendingPathComponent("state"), withIntermediateDirectories: true); return url }())
        XCTAssertEqual(file.read().held, [])
        // The format the build before D8 wrote (schema 1, no way) reads as events.
        try Data(#"{"held":["key:7:4"],"schema":1}"#.utf8).write(to: url)
        XCTAssertEqual(file.read().held, ["key:7:4"])
        XCTAssertEqual(file.read().route, .events)
    }

    // MARK: Developer mode's test (row 24)

    func testTheTestIsRefusedWithAReasonWithoutThePermission() {
        let r = PosterRig()
        r.access.allowed = false
        let called = Locked(false)
        let refusal = r.poster.runTestInput { _, _ in called.update { $0 = true } }
        XCTAssertNotNil(refusal)
        XCTAssertTrue(refusal?.contains(PostEventPermission.settingsPath) == true, refusal ?? "")
        r.advance(ms: 20_000)
        XCTAssertFalse(called.get())
        XCTAssertEqual(r.calls, [])
    }

    func testTheTestWaits5sTypesGdhubMovesInASquareAndRightClicks() {
        let r = PosterRig()
        let result = Locked<(Bool, String?)?>(nil)
        XCTAssertNil(r.poster.runTestInput { ok, detail in result.update { $0 = (ok, detail) } })
        r.flush()
        r.advance(ms: 4900)
        XCTAssertEqual(r.calls, [], "nothing for 5 s")
        r.advance(ms: 5000)
        let c = r.calls
        XCTAssertNotNil(result.get())
        XCTAssertEqual(result.get()?.0, true)
        // gdhub: usages g 10, d 7, h 11, u 24, b 5
        let typed = c.prefix(10).map(\.description)
        XCTAssertEqual(typed, ["7:10 down", "7:10 up", "7:7 down", "7:7 up", "7:11 down", "7:11 up", "7:24 down", "7:24 up", "7:5 down", "7:5 up"])
        let moves = c.dropFirst(10).dropLast(2)
        XCTAssertEqual(moves.count, 40, "10 steps on each of 4 sides")
        var x = 0, y = 0
        for case .move(_, _, let dx, let dy, let b) in moves { x += dx; y += dy; XCTAssertNil(b) }
        XCTAssertEqual(x, 0); XCTAssertEqual(y, 0, "a closed square")
        let sides = [(20, 0), (0, 20), (-20, 0), (0, -20)]
        for (i, m) in moves.enumerated() {
            guard case .move(_, _, let dx, let dy, _) = m else { continue }
            XCTAssertEqual(dx, sides[i / 10].0); XCTAssertEqual(dy, sides[i / 10].1)
        }
        XCTAssertEqual(Array(c.suffix(2)), [.mouse(.right, true), .mouse(.right, false)])
        XCTAssertEqual(r.sink.location, CGPoint(x: 500, y: 400))
    }

    func testTheKeysTestWaits5sThenTypesThePositionKeysAndASpaceWithGaps() {
        let r = PosterRig()
        let result = Locked<(Bool, String?)?>(nil)
        XCTAssertNil(r.poster.runTestKeys { ok, d in result.update { $0 = (ok, d) } })
        r.flush()
        r.advance(ms: 4900)
        XCTAssertEqual(r.calls, [], "nothing for 5 s")
        r.advance(ms: 100)
        XCTAssertEqual(r.calls.count, 0, "the first key waits its gap after the 5 s")
        r.advance(ms: 2000)
        XCTAssertEqual(r.calls.map(\.description), ["7:53 down", "7:53 up", "7:44 down", "7:44 up", "7:100 down", "7:100 up"])
        XCTAssertEqual(result.get()?.0, true)
    }

    func testTheKeysTestIsRefusedWithoutThePermissionAndStopsWithGDHubInFront() {
        let r = PosterRig()
        r.access.allowed = false
        XCTAssertNotNil(r.poster.runTestKeys { _, _ in })
        XCTAssertNotNil(r.poster.runTestWheel { _, _ in })
        let r2 = PosterRig(), r3 = PosterRig()
        let a = Locked<(Bool, String?)?>(nil), b = Locked<(Bool, String?)?>(nil)
        XCTAssertNil(r2.poster.runTestKeys { ok, d in a.update { $0 = (ok, d) } })
        XCTAssertNil(r3.poster.runTestWheel { ok, d in b.update { $0 = (ok, d) } })
        r2.poster.setGUIFront(true); r3.poster.setGUIFront(true)
        r2.advance(ms: 10_000); r3.advance(ms: 10_000)
        XCTAssertEqual(a.get()?.0, false); XCTAssertEqual(b.get()?.0, false)
        XCTAssertEqual(a.get()?.1, "GDHub was in front after the 5 s, so nothing was sent")
        XCTAssertEqual(b.get()?.1, "GDHub was in front after the 5 s, so nothing was sent")
        XCTAssertEqual(r2.calls, []); XCTAssertEqual(r3.calls, [])
    }

    func testTheWheelTestWaits5sThenTurnsTheWheelFiveStepsUp() {
        let r = PosterRig()
        let result = Locked<(Bool, String?)?>(nil)
        XCTAssertNil(r.poster.runTestWheel { ok, d in result.update { $0 = (ok, d) } })
        r.flush()
        r.advance(ms: 4900)
        XCTAssertEqual(r.calls, [])
        r.advance(ms: 100)
        XCTAssertEqual(r.calls, [.scroll(1)], "the first step at the 5 s mark")
        r.advance(ms: 100)
        XCTAssertEqual(r.calls, [.scroll(1), .scroll(1)], "then every 100 ms")
        r.advance(ms: 1000)
        XCTAssertEqual(r.calls, Array(repeating: .scroll(1), count: 5))
        XCTAssertEqual(result.get()?.0, true)
    }

    func testTheTestRunsWhileTheEditingLevelIsSetButNotWithGDHubInFront() {
        let r = PosterRig()
        r.poster.setEditing(true); r.flush()                    // a Developer run is open
        let result = Locked<(Bool, String?)?>(nil)
        XCTAssertNil(r.poster.runTestInput { ok, d in result.update { $0 = (ok, d) } })
        r.advance(ms: 10_000)
        XCTAssertEqual(result.get()?.0, true)
        XCTAssertEqual(r.calls.count, 10 + 40 + 2)

        let r2 = PosterRig()
        let result2 = Locked<(Bool, String?)?>(nil)
        XCTAssertNil(r2.poster.runTestInput { ok, d in result2.update { $0 = (ok, d) } })
        r2.poster.setGUIFront(true)                             // the owner did not leave GDHub
        r2.advance(ms: 10_000)
        XCTAssertEqual(result2.get()?.0, false)
        XCTAssertEqual(result2.get()?.1, "GDHub was in front after the 5 s, so nothing was sent")
        XCTAssertEqual(r2.calls, [])
    }

    func testTheTestStopsWhenTheMacSleepsOrTheEngineStops() {
        for reason in [ReleaseReason.sleep, .engineStopped, .permissionLost] {
            let r = PosterRig()
            let result = Locked<(Bool, String?)?>(nil)
            XCTAssertNil(r.poster.runTestInput { ok, d in result.update { $0 = (ok, d) } })
            r.advance(ms: 5500)                                 // typing has begun
            let before = r.calls.count
            XCTAssertGreaterThan(before, 0)
            r.poster.releaseAll(reason, wait: true)
            r.advance(ms: 5000)
            XCTAssertEqual(result.get()?.0, false, "\(reason)")
            XCTAssertEqual(r.calls.count, before, "\(reason): nothing more after it")
        }
    }

    func testTheLinkCommandReachesThePosterAndRefusesWithItsReason() {
        // The command is an operation of the installed app; the handler hands it to the poster and passes the refusal on.
        let r = PosterRig()
        r.access.allowed = false
        let handler = EngineControllerHandler(status: { EngineControllerStatus() }, input: r.poster)
        let start = handler.begin(EngineOperation(opID: "x", name: "postTestInput", deadline: 30, command: .postTestInput(opID: "x")),
                                  context: EngineCallContext(peer: EnginePeer(pid: 1, executablePath: nil), scope: ConnectionScopedState(),
                                                             mayChangeController: true), finished: { _ in })
        guard case .refused(let why) = start else { return XCTFail("\(start)") }
        XCTAssertTrue(why.contains("not allowed to type and click"))
        let none = EngineControllerHandler(status: { EngineControllerStatus() })
        let s2 = none.begin(EngineOperation(opID: "y", name: "postTestInput", deadline: 30, command: .postTestInput(opID: "y")),
                            context: EngineCallContext(peer: EnginePeer(pid: 1, executablePath: nil), scope: ConnectionScopedState(),
                                                       mayChangeController: true), finished: { _ in })
        XCTAssertEqual(s2, .refused("this engine does not send keys or mouse"))
        XCTAssertEqual(EngineCommand.postTestInput(opID: "x").kind, .operation)
        let data = try? EngineIPC.encode(EngineCommand.postTestInput(opID: "x"))
        XCTAssertEqual(data.flatMap { try? EngineIPC.decode(EngineCommand.self, from: $0) }, .postTestInput(opID: "x"))
        for c in [EngineCommand.postTestKeys(opID: "k"), .postTestWheel(opID: "w")] {
            XCTAssertEqual(c.kind, .operation)
            XCTAssertEqual(try? EngineIPC.decode(EngineCommand.self, from: EngineIPC.encode(c)), c)
        }
        for (name, c) in [("postTestKeys", EngineCommand.postTestKeys(opID: "k")), ("postTestWheel", .postTestWheel(opID: "w"))] {
            let blocked = handler.begin(EngineOperation(opID: "k", name: name, deadline: 30, command: c),
                                        context: EngineCallContext(peer: EnginePeer(pid: 1, executablePath: nil), scope: ConnectionScopedState(),
                                                                   mayChangeController: true), finished: { _ in })
            guard case .refused(let why) = blocked else { return XCTFail("\(blocked)") }
            XCTAssertTrue(why.contains("not allowed to type and click"), name)
            let missing = none.begin(EngineOperation(opID: "y", name: name, deadline: 30, command: c),
                                     context: EngineCallContext(peer: EnginePeer(pid: 1, executablePath: nil), scope: ConnectionScopedState(),
                                                                mayChangeController: true), finished: { _ in })
            XCTAssertEqual(missing, .refused("this engine does not send keys or mouse"), name)
        }
    }

    func testTheStatusSaysWhetherKeysAreNeededAndAllowed() {
        let r = PosterRig()
        let changes = Locked(0)
        r.queue.sync { r.poster.onStatusChange = { changes.update { $0 += 1 } } }
        XCTAssertEqual(r.poster.status, OutputPostingStatus(needed: false, allowed: true))
        r.poster.setNeeded(true); r.flush()
        XCTAssertEqual(r.poster.status, OutputPostingStatus(needed: true, allowed: true))
        r.access.allowed = false
        r.advance(ms: 5100)
        XCTAssertEqual(r.poster.status, OutputPostingStatus(needed: true, allowed: false))
        XCTAssertEqual(changes.get(), 2)
        var s = EngineControllerStatus()
        s.keysNeeded = true; s.keysAllowed = false
        let back = EngineControllerStatus.decode(s.encoded()!)
        XCTAssertEqual(back?.keysNeeded, true); XCTAssertEqual(back?.keysAllowed, false)
        XCTAssertNotEqual(s.significant, EngineControllerStatus().significant)
        let old = EngineControllerStatus.decode(Data(#"{"schema":1}"#.utf8))
        XCTAssertEqual(old?.keysNeeded, false, "an old file reads")
    }
}
