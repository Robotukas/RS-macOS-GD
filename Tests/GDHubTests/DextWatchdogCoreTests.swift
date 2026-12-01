import XCTest
import GDHubDextCore

/// D8: the user client's heartbeat watchdog, per slot (Core: gdh_wd_due). The rule is pure, so it is tested here exactly as the dext's
/// WatchdogFired uses it: one "last activity" time, one flag per slot, the pad skipped while the receiver tap drives it, the keyboard and
/// mouse never skipped.
final class DextWatchdogCoreTests: XCTestCase {
    private let timeout: UInt64 = 2_000
    private let pad: UInt32 = 0, kbd: UInt32 = 1, ptr: UInt32 = 2
    private let uc = UInt32(GDHR_SRC_UC), tap = UInt32(GDHR_SRC_TAP)

    private func due(_ w: inout gdh_watchdog, _ slot: UInt32, created: Bool = true, last: UInt64 = 1_000, now: UInt64,
                     source: UInt32? = nil) -> Bool {
        gdh_wd_due(&w, slot, created ? 1 : 0, last, now, timeout, source ?? uc) == 1
    }

    func testASlotIsDueOnlyAfterMoreThanTheTimeoutAndOnlyOnce() {
        var w = gdh_watchdog(); gdh_wd_reset(&w)
        for slot in [pad, kbd, ptr] {
            XCTAssertFalse(due(&w, slot, now: 1_000 + timeout), "exactly the timeout is not silence yet")
            XCTAssertFalse(due(&w, slot, now: 500), "a heartbeat that landed after `now` was read (now < last) is not silence")
            XCTAssertTrue(due(&w, slot, now: 1_000 + timeout + 1), "slot \(slot)")
            XCTAssertFalse(due(&w, slot, now: 1_000 + timeout + 250), "the same silence neutralises a slot once, not every period")
            XCTAssertFalse(due(&w, slot, now: 50_000))
        }
    }

    func testNothingIsDueForASlotThatIsNotCreatedOrHasSeenNoActivityOrIsOutOfRange() {
        var w = gdh_watchdog(); gdh_wd_reset(&w)
        for slot in [pad, kbd, ptr] {
            XCTAssertFalse(due(&w, slot, created: false, now: 99_999), "no device, no neutral")
            XCTAssertFalse(due(&w, slot, last: 0, now: 99_999), "no activity recorded yet (last == 0)")
            XCTAssertTrue(due(&w, slot, now: 99_999), "and the refusals above did not set the flag")
        }
        XCTAssertFalse(due(&w, 3, now: 99_999)); XCTAssertFalse(due(&w, 99, now: 99_999))
        XCTAssertEqual(gdh_wd_due(nil, kbd, 1, 1_000, 99_999, timeout, uc), 0)
    }

    /// The point of D8: with the pad driven by the receiver tap (LIVE) the engine may be silent and the pad is left alone, but a held
    /// key or button still goes up.
    func testKeyboardAndMouseGetTheirNeutralWhileTheTapDrivesThePad() {
        var w = gdh_watchdog(); gdh_wd_reset(&w)
        let now: UInt64 = 1_000 + timeout + 10
        XCTAssertFalse(due(&w, pad, now: now, source: tap), "the pad is the tap's: the engine's silence changes nothing")
        XCTAssertTrue(due(&w, kbd, now: now, source: tap), "the keyboard is neutralised whatever drives the pad")
        XCTAssertTrue(due(&w, ptr, now: now, source: tap), "and so is the mouse")
        XCTAssertFalse(due(&w, kbd, now: now + 250, source: tap)); XCTAssertFalse(due(&w, ptr, now: now + 250, source: tap))
        XCTAssertFalse(due(&w, pad, now: now + 250, source: tap), "the pad's flag was never set while the tap drove it")
        // the controller goes off, the pad is the engine's again: it is due at the next look (its silence is still the same silence)
        XCTAssertTrue(due(&w, pad, now: now + 500, source: uc))
        XCTAssertFalse(due(&w, kbd, now: now + 500, source: uc), "the keyboard is not neutralised twice")
    }

    func testThePadRuleIsUnchangedByD8() {
        var w = gdh_watchdog(); gdh_wd_reset(&w)
        // source NONE (no pad yet) is not the tap: the old rule was `!= TAP`
        XCTAssertTrue(due(&w, pad, now: 9_999, source: UInt32(GDHR_SRC_NONE)))
        XCTAssertFalse(due(&w, pad, now: 9_999 + 250, source: uc), "once per silence")
        gdh_wd_posted(&w, pad)
        XCTAssertTrue(due(&w, pad, now: 20_000, source: uc), "a post re-arms it")
    }

    func testASuccessfulPostClearsOnlyThatSlotsFlag() {
        var w = gdh_watchdog(); gdh_wd_reset(&w)
        let t: UInt64 = 5_000
        XCTAssertTrue(due(&w, kbd, now: t)); XCTAssertTrue(due(&w, ptr, now: t)); XCTAssertTrue(due(&w, pad, now: t))
        gdh_wd_posted(&w, kbd)                                  // a key goes down again
        XCTAssertFalse(due(&w, ptr, now: t + 1), "the mouse's flag is its own"); XCTAssertFalse(due(&w, pad, now: t + 1))
        XCTAssertTrue(due(&w, kbd, now: t + 1), "the keyboard is neutralised again after the next silence")
        gdh_wd_posted(&w, 7); gdh_wd_posted(&w, kbd); gdh_wd_posted(nil, kbd)      // out of range and nil are harmless
        XCTAssertTrue(due(&w, kbd, now: t + 2))
    }

    func testHelloResetsEveryFlag() {
        var w = gdh_watchdog(); gdh_wd_reset(&w)
        for slot in [pad, kbd, ptr] { XCTAssertTrue(due(&w, slot, now: 9_999)) }
        gdh_wd_reset(&w)
        for slot in [pad, kbd, ptr] { XCTAssertTrue(due(&w, slot, now: 9_999), "a new session starts with no neutral sent") }
        XCTAssertEqual(GDH_WD_SLOTS, 3)
    }

    /// The loop of WatchdogFired, run over a timeline: the engine stops at t = 1000 with a key held and the tap driving the pad; the key is
    /// let go once, within one watchdog period of the timeout.
    func testAHeldKeyIsLetGoOnceWithin2250MillisecondsWhileTheTapDrivesThePad() {
        var w = gdh_watchdog(); gdh_wd_reset(&w)
        let last: UInt64 = 1_000, period: UInt64 = 250                  // 1 tick = 1 ms
        var fired: [(slot: UInt32, at: UInt64)] = []
        var now = last
        while now < last + 6_000 {
            now += period
            for slot in [pad, kbd, ptr] where gdh_wd_due(&w, slot, 1, last, now, 2_000, tap) == 1 { fired.append((slot, now)) }
        }
        XCTAssertEqual(fired.map { $0.slot }.sorted(), [kbd, ptr], "the pad is skipped, each of the others fires once")
        XCTAssertTrue(fired.allSatisfy { $0.at - last > 2_000 && $0.at - last <= 2_250 }, "\(fired)")
    }
}
