import XCTest
@testable import GDHub

/// P5: what the edge reader makes of Profile and G1...G5 (`ControllerFrameEdges`), and the held Profile's silence of G2-G4's media keys in
/// time, with the real `ConsumerKeyMute` over a fake HID service. No controller, no queue of the engine.
final class ProfileCombosTests: XCTestCase {
    /// The tests' own clock: every `step(_:)` without a time advances it by 1 ms; `TestClock.jump(ms:)` moves it ahead.
    override func setUp() { TestClock.now = 1_000_000_000 }

    private let g1: UInt32 = 1 << 11, g2: UInt32 = 1 << 12, g3: UInt32 = 1 << 13, g4: UInt32 = 1 << 14, g5: UInt32 = 1 << 15
    private let profile: UInt32 = 1 << 16

    private func frame(_ buttons: UInt32 = 0, software: Bool = true) -> GamepadFrame {
        var f = GamepadFrame()
        f.buttons = buttons
        f.extra = software ? GamepadFrame.softwareModeExtraMask : 0
        return f
    }

    private func ms(_ n: UInt64) -> UInt64 { n * 1_000_000 }

    /// Steps the reader through `frames`, returning what each said.
    private func run(_ edges: inout ControllerFrameEdges, _ frames: [GamepadFrame]) -> [ControllerFrameEdges.Change] {
        frames.map { edges.step($0) }
    }

    // MARK: Short press and jumps

    func testAShortPressStepsOnItsRelease() {
        var e = ControllerFrameEdges()
        _ = e.step(frame())                                                       // software mode on
        XCTAssertFalse(e.step(frame(profile)).contains(.profileNext), "nothing on the press")
        XCTAssertTrue(e.profileHeld)
        for _ in 0..<500 { XCTAssertEqual(e.step(frame(profile)), [], "a held key costs nothing") }
        let up = e.step(frame())
        XCTAssertTrue(up.contains(.profileNext))
        XCTAssertFalse(up.contains(.profileJump))
        XCTAssertFalse(e.profileHeld)
        XCTAssertEqual(e.step(frame()), [], "and says it once")
    }

    func testAGKeyDuringTheHoldJumpsAndTheReleaseThenDoesNothing() {
        for (i, g) in [g1, g2, g3, g4, g5].enumerated() {
            var e = ControllerFrameEdges()
            _ = e.step(frame())
            _ = e.step(frame(profile))
            let press = e.step(frame(profile | g))
            XCTAssertTrue(press.contains(.profileJump), "G\(i + 1)")
            XCTAssertEqual(e.jumpPosition, i + 1)
            XCTAssertFalse(press.contains(.profileNext))
            XCTAssertEqual(e.step(frame(profile)), .keys, "G up: still held, nothing said")
            XCTAssertFalse(e.step(frame()).contains(.profileNext), "Profile's release after a jump does nothing")
        }
    }

    func testTheReleaseOrderDoesNotMatterAndEachKeyJumps() {
        var e = ControllerFrameEdges()
        _ = e.step(frame())
        _ = e.step(frame(profile))
        XCTAssertTrue(e.step(frame(profile | g3)).contains(.profileJump)); XCTAssertEqual(e.jumpPosition, 3)
        XCTAssertFalse(e.step(frame(g3)).contains(.profileNext), "Profile first, then the G key")
        XCTAssertEqual(e.step(frame()), [.keys, .mute], "the last key of the hold is up: the silence ends")
        _ = e.step(frame(profile))
        XCTAssertTrue(e.step(frame(profile | g5)).contains(.profileJump)); XCTAssertEqual(e.jumpPosition, 5)
        _ = e.step(frame(profile))
        XCTAssertTrue(e.step(frame(profile | g1)).contains(.profileJump), "a second key in one hold jumps again"); XCTAssertEqual(e.jumpPosition, 1)
    }

    func testTwoGKeysInOneFrameTakeTheLowest() {
        var e = ControllerFrameEdges()
        _ = e.step(frame())
        _ = e.step(frame(profile))
        XCTAssertTrue(e.step(frame(profile | g4 | g2)).contains(.profileJump))
        XCTAssertEqual(e.jumpPosition, 2)
    }

    func testAGKeyPressedAndLetGoDuringTheHoldCancelsTheShortPress() {
        var e = ControllerFrameEdges()
        _ = e.step(frame()); _ = e.step(frame(profile)); _ = e.step(frame(profile | g2)); _ = e.step(frame(profile))
        XCTAssertFalse(e.step(frame()).contains(.profileNext))
    }

    func testAGKeyHeldBeforeTheProfilePressIsNotAJumpAndDoesNotCancelTheShortPress() {
        var e = ControllerFrameEdges()
        _ = e.step(frame()); _ = e.step(frame(g1))                                // G1 down in software mode ...
        TestClock.jump(ms: 300)                                                   // ... a good while before Profile
        XCTAssertFalse(e.step(frame(profile | g1)).contains(.profileJump))
        XCTAssertTrue(e.step(frame(g1)).contains(.profileNext), "no G key was pressed during the hold")
    }

    // MARK: Either order (a G key a few milliseconds before Profile)

    func testAGKeyJustBeforeProfileJumpsAtTheProfilePress() {
        var e = ControllerFrameEdges()
        let t = TestClock.now
        _ = e.step(frame(), nowNs: t)
        XCTAssertEqual(e.step(frame(g2), nowNs: t + ms(100)), .keys, "G2 alone: a plain press")
        let press = e.step(frame(profile | g2), nowNs: t + ms(120))
        XCTAssertTrue(press.contains(.profileJump))
        XCTAssertEqual(e.jumpPosition, 2)
        XCTAssertTrue(press.contains(.mute)); XCTAssertTrue(e.muteWanted)
        XCTAssertEqual(e.padFrame(frame(profile | g2)).buttons, profile, "G2 is hidden from the Profile press until its release")
        let profileUp = e.step(frame(g2), nowNs: t + ms(200))
        XCTAssertFalse(profileUp.contains(.profileNext), "Profile's release after the combo is no step")
        XCTAssertFalse(profileUp.contains(.profileJump))
        XCTAssertEqual(e.padFrame(frame(g2)).buttons, 0, "G2 is still hidden")
        XCTAssertTrue(e.muteWanted, "G2 is still down")
        let end = e.step(frame(), nowNs: t + ms(250))
        XCTAssertTrue(end.contains(.mute)); XCTAssertFalse(e.muteWanted)
        XCTAssertEqual(e.padMask, 0)
    }

    func testAGKeyLongBeforeProfileIsNoComboAndProfileStillSteps() {
        var e = ControllerFrameEdges()
        let t = TestClock.now
        _ = e.step(frame(), nowNs: t)
        _ = e.step(frame(g2), nowNs: t + ms(100))
        let press = e.step(frame(profile | g2), nowNs: t + ms(250))               // 150 ms later: outside the window
        XCTAssertFalse(press.contains(.profileJump))
        XCTAssertFalse(e.muteWanted, "a G2 that was down before is no part of the hold")
        XCTAssertTrue(e.step(frame(g2), nowNs: t + ms(300)).contains(.profileNext), "Profile's release steps, as before")
    }

    func testJustInsideAndJustOutsideTheWindow() {
        let t = TestClock.now
        var inside = ControllerFrameEdges()
        _ = inside.step(frame(), nowNs: t); _ = inside.step(frame(g3), nowNs: t + ms(10))
        XCTAssertTrue(inside.step(frame(profile | g3), nowNs: t + ms(10) + ControllerFrameEdges.comboWindowNs).contains(.profileJump))
        var outside = ControllerFrameEdges()
        _ = outside.step(frame(), nowNs: t); _ = outside.step(frame(g3), nowNs: t + ms(10))
        XCTAssertFalse(outside.step(frame(profile | g3), nowNs: t + ms(10) + ControllerFrameEdges.comboWindowNs + 1).contains(.profileJump))
    }

    func testAnEarlierG2StillDownKeepsTheSilenceOffWhenAnotherKeyJoins() {
        var e = ControllerFrameEdges()
        let t = TestClock.now
        _ = e.step(frame(), nowNs: t)
        _ = e.step(frame(g2), nowNs: t + ms(10))                                  // G2 held 300 ms ...
        _ = e.step(frame(profile | g2), nowNs: t + ms(310))                       // ... then Profile
        XCTAssertFalse(e.muteWanted)
        let press = e.step(frame(profile | g2 | g3), nowNs: t + ms(330))
        XCTAssertTrue(press.contains(.profileJump)); XCTAssertEqual(e.jumpPosition, 3)
        XCTAssertFalse(e.muteWanted, "the earlier G2 means the silence is not armed")
        XCTAssertFalse(press.contains(.mute))
        XCTAssertEqual(e.padFrame(frame(profile | g2 | g3)).buttons, profile)
    }

    func testTwoGKeysJustBeforeProfileTakeTheLowest() {
        var e = ControllerFrameEdges()
        let t = TestClock.now
        _ = e.step(frame(), nowNs: t)
        _ = e.step(frame(g3), nowNs: t + ms(10))
        _ = e.step(frame(g3 | g1), nowNs: t + ms(30))
        XCTAssertTrue(e.step(frame(profile | g3 | g1), nowNs: t + ms(50)).contains(.profileJump))
        XCTAssertEqual(e.jumpPosition, 1)
        XCTAssertTrue(e.muteWanted, "G3 is part of the combo too")
        XCTAssertEqual(e.padMask, g1 | g3)
    }

    func testAGKeyAndProfileInOneFrameIsACombo() {
        var e = ControllerFrameEdges()
        _ = e.step(frame())
        XCTAssertTrue(e.step(frame(profile | g4)).contains(.profileJump))
        XCTAssertEqual(e.jumpPosition, 4)
    }

    func testAGKeyJustBeforeProfileInTheControllersOwnModeDoesNothing() {
        var e = ControllerFrameEdges()
        let seen = run(&e, [frame(software: false), frame(g2, software: false), frame(profile | g2, software: false),
                            frame(g2, software: false), frame(software: false)])
        let all = seen.reduce(ControllerFrameEdges.Change()) { $0.union($1) }
        XCTAssertFalse(all.contains(.profileJump)); XCTAssertFalse(all.contains(.profileNext)); XCTAssertFalse(all.contains(.mute))
        XCTAssertEqual(e.padMask, 0)
    }

    func testAGKeyDownWhenTheModeCameOnIsNeverRecent() {
        var e = ControllerFrameEdges()
        let t = TestClock.now
        _ = e.step(frame(g2), nowNs: t)                                           // the mode comes on with G2 already down
        XCTAssertFalse(e.step(frame(profile | g2), nowNs: t + ms(5)).contains(.profileJump))
    }

    func testAResetForgetsTheDownTimes() {
        var e = ControllerFrameEdges()
        let t = TestClock.now
        _ = e.step(frame(), nowNs: t); _ = e.step(frame(g2), nowNs: t + ms(5))
        e.reset()
        _ = e.step(frame(g2), nowNs: t + ms(10))                                  // the mode comes on with G2 down again
        XCTAssertFalse(e.step(frame(profile | g2), nowNs: t + ms(15)).contains(.profileJump))
    }

    // MARK: Only in software mode

    func testNothingHappensInTheControllersOwnMode() {
        var e = ControllerFrameEdges()
        let seen = run(&e, [frame(software: false), frame(profile, software: false), frame(profile | g2, software: false),
                            frame(profile, software: false), frame(software: false)])
        let all = seen.reduce(ControllerFrameEdges.Change()) { $0.union($1) }
        XCTAssertFalse(all.contains(.profileNext)); XCTAssertFalse(all.contains(.profileJump)); XCTAssertFalse(all.contains(.mute))
        XCTAssertEqual(e.padMask, 0)
        XCTAssertFalse(e.profileHeld)
        XCTAssertEqual(e.padFrame(frame(profile | g2, software: false)).buttons, profile | g2, "the pad sees every key")
    }

    func testAProfilePressThatBeganInOwnModeIsNotACombo() {
        var e = ControllerFrameEdges()
        _ = e.step(frame(profile, software: false))
        _ = e.step(frame(profile))                                                // the mode comes on with Profile already down
        XCTAssertFalse(e.profileHeld)
        XCTAssertFalse(e.step(frame()).contains(.profileNext))
        var f = ControllerFrameEdges()
        XCTAssertFalse(f.step(frame(profile)).contains(.mute), "a press in the frame that brings the mode on is none of ours either")
        XCTAssertFalse(f.profileHeld)
    }

    func testTheModeGoingOffEndsTheHoldWithoutASwitch() {
        var e = ControllerFrameEdges()
        _ = e.step(frame()); _ = e.step(frame(profile))
        XCTAssertTrue(e.muteWanted)
        let off = e.step(frame(profile, software: false))
        XCTAssertTrue(off.contains(.mute))
        XCTAssertFalse(e.muteWanted)
        XCTAssertFalse(e.step(frame(software: false)).contains(.profileNext))
    }

    // MARK: The pad gets nothing from G1...G5 during the hold

    func testThePadGetsNoGKeyWhileProfileIsDown() {
        var e = ControllerFrameEdges()
        _ = e.step(frame())
        _ = e.step(frame(profile))
        _ = e.step(frame(profile | g2 | g5))
        let raw = frame(profile | g2 | g5 | 0b101)                                // buttons 1 and 3 are not the keys' business
        XCTAssertEqual(e.padFrame(raw).buttons, profile | 0b101, "G keys cleared, everything else kept")
        XCTAssertEqual(e.padFrame(raw).extra, raw.extra)
    }

    func testAGKeyDownBeforeTheProfilePressIsHiddenToo() {
        var e = ControllerFrameEdges()
        _ = e.step(frame(g4))
        _ = e.step(frame(profile | g4))
        XCTAssertEqual(e.padFrame(frame(profile | g4)).buttons, profile)
    }

    func testAKeyPressedDuringTheHoldStaysHiddenUntilItsOwnRelease() {
        var e = ControllerFrameEdges()
        _ = e.step(frame()); _ = e.step(frame(profile)); _ = e.step(frame(profile | g3))
        _ = e.step(frame(g3))                                                     // Profile let go first
        XCTAssertEqual(e.padFrame(frame(g3)).buttons, 0, "G3 is still hidden")
        _ = e.step(frame())
        XCTAssertEqual(e.padMask, 0)
        _ = e.step(frame(g3))                                                     // a new press, after the hold: the pad sees it
        XCTAssertEqual(e.padFrame(frame(g3)).buttons, g3)
    }

    func testTheFrameIsReturnedAsItWasWhenNothingIsHidden() {
        let e = ControllerFrameEdges()
        let f = frame(g1 | profile | 7)
        XCTAssertEqual(e.padFrame(f), f)
    }

    func testAStepWithNoChangeSaysNothing() {
        var e = ControllerFrameEdges()
        _ = e.step(frame()); _ = e.step(frame(profile)); _ = e.step(frame(profile | g2))
        for _ in 0..<2000 { XCTAssertEqual(e.step(frame(profile | g2)), []) }
    }

    // MARK: The silence of G2-G4's media keys: when it is wanted

    func testTheSilenceIsOnAtTheProfilePressAndOffAtItsRelease() {
        var e = ControllerFrameEdges()
        _ = e.step(frame())
        XCTAssertFalse(e.muteWanted)
        XCTAssertTrue(e.step(frame(profile)).contains(.mute)); XCTAssertTrue(e.muteWanted)
        XCTAssertTrue(e.step(frame()).contains(.mute)); XCTAssertFalse(e.muteWanted)
    }

    func testAGKeyPressedDuringTheHoldKeepsItOnUntilThatKeyIsUp() {
        var e = ControllerFrameEdges()
        _ = e.step(frame()); _ = e.step(frame(profile))
        XCTAssertFalse(e.step(frame(profile | g2)).contains(.mute), "already on")
        XCTAssertFalse(e.step(frame(g2)).contains(.mute), "Profile up, G2 still down: still on")
        XCTAssertTrue(e.muteWanted)
        XCTAssertTrue(e.step(frame()).contains(.mute)); XCTAssertFalse(e.muteWanted)
    }

    func testAG2ToG4KeyDownBeforeTheProfilePressKeepsItOffForTheWholeHold() {
        for g in [g2, g3, g4] {
            var e = ControllerFrameEdges()
            _ = e.step(frame(g))
            XCTAssertFalse(e.step(frame(profile | g)).contains(.mute))
            XCTAssertFalse(e.muteWanted)
            let all = run(&e, [frame(profile), frame(profile | g5), frame(profile), frame()])      // the rest of that hold
            XCTAssertFalse(all.contains { $0.contains(.mute) }, "never switched on or off during this hold")
            XCTAssertFalse(e.muteWanted)
        }
    }

    func testG1OrG5DownBeforeTheProfilePressDoesNotKeepItOff() {
        var e = ControllerFrameEdges()
        _ = e.step(frame(g1 | g5))
        XCTAssertTrue(e.step(frame(profile | g1 | g5)).contains(.mute))
        XCTAssertTrue(e.step(frame(g1 | g5)).contains(.mute), "G1 and G5 were not pressed during it: off at Profile's release")
        XCTAssertFalse(e.muteWanted)
    }

    func testProfilePressedAgainWithAG2KeyStillDownIsNotArmed() {
        var e = ControllerFrameEdges()
        _ = e.step(frame()); _ = e.step(frame(profile)); _ = e.step(frame(profile | g2)); _ = e.step(frame(g2))
        XCTAssertTrue(e.muteWanted)
        XCTAssertTrue(e.step(frame(profile | g2)).contains(.mute))               // Profile pressed again with G2 still down
        XCTAssertFalse(e.muteWanted, "a G2-G4 key is down at this press: not armed")
    }

    // MARK: The silence in time (the real `ConsumerKeyMute` over a fake service)

    func testTheSilenceInTimeCombinesWithTheMappingsSetAndUsesTheFastPath() {
        let access = FakeMuteAccess()
        let mute = ConsumerKeyMute(access: access, watcher: nil, linger: 0)
        var mapped = ControlMapping()
        mapped.setOutput(.pad(.rb), for: "g3")                                    // G3's volume is off by the mapping already
        mute.start(mapping: mapped)
        mute.waitUntilIdle()
        XCTAssertEqual(access.current(7), [ConsumerKeyMute.usageByControl["g3"]!])
        let lists = access.listCalls, reads = access.readCalls, fullSets = access.fullSets
        var e = ControllerFrameEdges()
        func feed(_ f: GamepadFrame) {
            let change = e.step(f)
            if change.contains(.mute) { mute.setTemporary(e.muteWanted ? ConsumerKeyMute.holdSilenced : []) }
            mute.waitUntilIdle()
        }
        feed(frame())
        feed(frame(profile))                                                      // Profile down: all three off
        XCTAssertEqual(access.current(7), ConsumerKeyMute.holdSilenced)
        feed(frame(profile | g2))
        XCTAssertEqual(access.current(7), ConsumerKeyMute.holdSilenced, "a G key during the hold changes nothing")
        feed(frame(g2))                                                           // Profile up, G2 down: stays silenced
        XCTAssertEqual(access.current(7), ConsumerKeyMute.holdSilenced)
        feed(frame())                                                             // everything up: back to the mapping's set
        XCTAssertEqual(access.current(7), [ConsumerKeyMute.usageByControl["g3"]!])
        XCTAssertEqual(access.fastSets, 2, "on and off, each one write on the known service")
        XCTAssertEqual(access.listCalls, lists, "no listing on the fast path")
        XCTAssertEqual(access.readCalls, reads, "no read-back on the fast path")
        XCTAssertEqual(access.fullSets, fullSets)
        mute.stop()
    }

    func testAG2KeyDownBeforeTheProfilePressIsNeverSilencedInTime() {
        let access = FakeMuteAccess()
        let mute = ConsumerKeyMute(access: access, watcher: nil, linger: 0)
        mute.start(mapping: ControlMapping()); mute.waitUntilIdle()
        var e = ControllerFrameEdges()
        for (i, f) in [frame(), frame(g2), frame(profile | g2), frame(profile), frame()].enumerated() {
            if i == 2 { TestClock.jump(ms: 300) }                                 // G2 was down well before Profile
            if e.step(f).contains(.mute) { mute.setTemporary(e.muteWanted ? ConsumerKeyMute.holdSilenced : []) }
            mute.waitUntilIdle()
            XCTAssertEqual(access.current(7), [], "volume stays as the controller sends it")
        }
        XCTAssertEqual(access.fastSets, 0)
        mute.stop()
    }

    func testTheFastPathFallsBackToTheFullApplyWhenTheServiceIsNotKnown() {
        let access = FakeMuteAccess()
        let mute = ConsumerKeyMute(access: access, watcher: nil, linger: 0)
        mute.start(mapping: ControlMapping()); mute.waitUntilIdle()
        access.knownServices = []                                                 // the fast path cannot find it
        let before = access.fullSets
        mute.setTemporary(ConsumerKeyMute.holdSilenced); mute.waitUntilIdle()
        XCTAssertEqual(access.current(7), ConsumerKeyMute.holdSilenced, "the full apply wrote it")
        XCTAssertGreaterThan(access.fullSets, before)
        mute.stop()
    }

    func testAnEngineThatCameBackCleansWhatTheDeadOneLeft() {
        let access = FakeMuteAccess()
        access.preset(ConsumerKeyMute.holdSilenced, on: 7)                        // the old engine died with the silence on
        let mute = ConsumerKeyMute(access: access, watcher: nil, linger: 0)                  // a new object: nothing applied
        mute.start(mapping: ControlMapping()); mute.waitUntilIdle()
        XCTAssertEqual(access.current(7), [], "the first apply clears it")
        mute.stop()
        let again = FakeMuteAccess()
        again.preset(ConsumerKeyMute.holdSilenced, on: 7)
        let withMapping = ConsumerKeyMute(access: again, watcher: nil)
        var m = ControlMapping(); m.setOutput(.nothing, for: "g2")
        withMapping.start(mapping: m); withMapping.waitUntilIdle()
        XCTAssertEqual(again.current(7), [ConsumerKeyMute.usageByControl["g2"]!], "and writes the mapping's own set over it")
        withMapping.stop()
    }

    func testTheSilenceEndsWithTheStopAndIsIgnoredBeforeTheStart() {
        let access = FakeMuteAccess()
        let mute = ConsumerKeyMute(access: access, watcher: nil, linger: 0)
        mute.setTemporary(ConsumerKeyMute.holdSilenced); mute.waitUntilIdle()
        XCTAssertEqual(access.current(7), [], "not started: nothing written")
        mute.start(mapping: ControlMapping()); mute.waitUntilIdle()
        mute.setTemporary(ConsumerKeyMute.holdSilenced); mute.waitUntilIdle()
        XCTAssertEqual(access.current(7), ConsumerKeyMute.holdSilenced)
        mute.stop()
        XCTAssertEqual(access.current(7), [], "stop clears what was set")
    }

    func testAMappingChangeDuringTheHoldKeepsTheSilence() {
        let access = FakeMuteAccess()
        let mute = ConsumerKeyMute(access: access, watcher: nil, linger: 0)
        mute.start(mapping: ControlMapping()); mute.waitUntilIdle()
        mute.setTemporary(ConsumerKeyMute.holdSilenced); mute.waitUntilIdle()
        var m = ControlMapping(); m.setOutput(.pad(.rb), for: "g3")               // a jump to a profile that remaps G3
        mute.update(m); mute.waitUntilIdle()
        XCTAssertEqual(access.current(7), ConsumerKeyMute.holdSilenced, "the union, still all three")
        mute.setTemporary([]); mute.waitUntilIdle()
        XCTAssertEqual(access.current(7), [ConsumerKeyMute.usageByControl["g3"]!], "the new profile's own set after the hold")
        mute.stop()
    }
}

/// A fake receiver consumer service that remembers the set of usages switched off and counts how it was reached.
private final class FakeMuteAccess: ConsumerServiceAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var props: [UInt64: [[String: NSNumber]]] = [:]
    private var _listCalls = 0, _readCalls = 0, _fullSets = 0, _fastSets = 0
    private var _known: Set<UInt64> = [7]

    var listCalls: Int { lock.withLock { _listCalls } }
    var readCalls: Int { lock.withLock { _readCalls } }
    var fullSets: Int { lock.withLock { _fullSets } }
    var fastSets: Int { lock.withLock { _fastSets } }
    var knownServices: Set<UInt64> { get { lock.withLock { _known } } set { lock.withLock { _known = newValue } } }

    func preset(_ usages: Set<UInt64>, on id: UInt64) { lock.withLock { props[id] = ConsumerKeyMute.pairs(for: usages) } }

    /// The usages switched off on the service now.
    func current(_ id: UInt64) -> Set<UInt64> {
        lock.withLock { Set((props[id] ?? []).compactMap { $0["HIDKeyboardModifierMappingSrc"]?.int64Value }.map { UInt64(bitPattern: $0) }) }
    }

    func matchingServiceIDs() -> [UInt64] { lock.withLock { _listCalls += 1; _known = [7]; return [7] } }
    func userKeyMapping(of id: UInt64) -> [[String: NSNumber]]? { lock.withLock { _readCalls += 1; return props[id] } }
    func setUserKeyMapping(_ pairs: [[String: NSNumber]], on id: UInt64) -> Bool {
        lock.withLock { _fullSets += 1; props[id] = pairs; return true }
    }
    func setUserKeyMappingKnown(_ pairs: [[String: NSNumber]], on id: UInt64) -> Bool {
        lock.withLock {
            guard _known.contains(id) else { return false }
            _fastSets += 1
            props[id] = pairs
            return true
        }
    }
}


/// A clock for tests that do not care about time: each `step(_:)` advances it by 1 ms. `jump(ms:)` moves it ahead.
enum TestClock {
    nonisolated(unsafe) static var now: UInt64 = 1_000_000_000
    static func tick() -> UInt64 { now += 1_000_000; return now }
    static func jump(ms: UInt64) { now += ms * 1_000_000 }
}

extension ControllerFrameEdges {
    /// `step` at the next tick of `TestClock`.
    mutating func step(_ frame: GamepadFrame) -> Change { step(frame, nowNs: TestClock.tick()) }
}
