import XCTest
@testable import GDHub

/// K2c of docs/plans/omega-keys-driver-plan.md: the driver's pushes turned into the calls the shared reader makes. Open while the driver holds interface 1 and
/// there is a descriptor to decode with; a snapshot (a gap, a new nonce, a new connection) lets go of a key whose up was lost; a sleep lets go of every key.
final class DriverKeyboardFeedTests: XCTestCase {
    private final class Rig {
        let feed: DriverKeyboardFeed
        var events: [String] = []
        var touches: [TouchSample] = []
        var ticks: UInt64 = 5000
        init(descriptor: Bool = true) {
            feed = DriverKeyboardFeed(pin: KeysFixtures.pin, sources: KeysFixtures.sources, nowTicks: { 0 }, ticksToNs: { $0 })
            feed.onKeys = { [unowned self] id, bits, usages in events.append("keys \(id) \(bits) \(usages)") }
            feed.onTouch = { [unowned self] s in touches.append(s); events.append("touch \(s.first.down ? "down" : "up")\(s.click ? " click" : "")") }
            feed.onOpenChanged = { [unowned self] open in events.append(open ? "open exclusive=\(feed.isExclusive)" : "close") }
            if descriptor { feed.setDescriptor(KeysFixtures.descriptorData()) }
        }
        func take() -> [String] { defer { events = [] }; return events }
    }

    func testItIsOpenOnlyWhileTheDriverHoldsTheInterfaceAndThereIsADescriptor() {
        let r = Rig(descriptor: false)
        r.feed.setHeld(true)
        XCTAssertFalse(r.feed.isOpen); XCTAssertFalse(r.feed.layoutKnown)
        XCTAssertEqual(r.take(), [], "held, but nothing to decode with")
        r.feed.setDescriptor(KeysFixtures.descriptorData())
        XCTAssertEqual(r.take(), ["open exclusive=true"]); XCTAssertTrue(r.feed.layoutKnown)
        r.feed.setHeld(true)
        XCTAssertEqual(r.take(), [], "told again: no second open")
        r.feed.setHeld(false)
        XCTAssertEqual(r.take(), ["close"]); XCTAssertFalse(r.feed.isOpen); XCTAssertFalse(r.feed.isExclusive)
        r.feed.setHeld(false)
        XCTAssertEqual(r.take(), [], "one close per open")
    }

    func testAPushSaysTheDriverHoldsItAndOpensTheFeed() {
        let r = Rig()
        r.feed.receive(KeysFixtures.push(reportID: 1, KeysFixtures.keyReport([0x1E]), sequence: 1))
        XCTAssertEqual(r.take(), ["open exclusive=true", "keys 1 1 [30]"])
    }

    func testAnUndescribedFeedDecodesNothing() {
        let r = Rig(descriptor: false)
        r.feed.receive(KeysFixtures.push(reportID: 1, KeysFixtures.keyReport([0x1E]), sequence: 1))
        XCTAssertEqual(r.take(), [])
        var d = KeysFixtures.descriptorData(); d[10] ^= 1
        r.feed.setDescriptor(d)
        XCTAssertFalse(r.feed.layoutKnown, "not the pinned descriptor")
    }

    func testTheTouchIsToldOnlyWhenItChanged() {
        let r = Rig()
        r.feed.setHeld(true); _ = r.take()
        r.feed.receive(KeysFixtures.push(reportID: 2, KeysFixtures.touchReport(), sequence: 1))
        r.feed.receive(KeysFixtures.push(reportID: 2, KeysFixtures.touchReport(), sequence: 2))
        r.feed.receive(KeysFixtures.push(reportID: 2, KeysFixtures.touchReport((10, 20)), sequence: 3))
        r.feed.receive(KeysFixtures.push(reportID: 2, KeysFixtures.touchReport((10, 20)), sequence: 4))
        XCTAssertEqual(r.take(), ["touch up", "touch down"])
    }

    func testTheFirstPushOfANewClaimLetsGoOfWhatWasDownBefore() {
        let r = Rig()
        r.feed.receive(KeysFixtures.push(reportID: 1, KeysFixtures.keyReport([0x1E]), sequence: 1)); _ = r.take()
        r.feed.receive(KeysFixtures.push(reportID: 3, KeysFixtures.consumerReport(0), sequence: 1, first: true))
        XCTAssertEqual(r.take(), ["keys 1 0 []", "keys 3 0 []"], "the key list's key was down when the interface restarted; the new claim begins from nothing")
    }

    func testASnapshotLetsGoOfAKeyWhoseUpWasLost() {
        let r = Rig()
        r.feed.receive(KeysFixtures.push(reportID: 1, KeysFixtures.keyReport([0x1E, 0x68]), sequence: 1)); _ = r.take()
        r.feed.receive(snapshot: KeysFixtures.snapshot(sequence: 3, reports: [1: KeysFixtures.keyReport([0x68])]))
        XCTAssertEqual(r.take(), ["keys 1 0 [104]"], "G1's digit was let go while a push was lost")
        r.feed.receive(snapshot: KeysFixtures.snapshot(sequence: 4, reports: [1: KeysFixtures.keyReport()]))
        XCTAssertEqual(r.take(), ["keys 1 0 []"])
    }

    func testASnapshotThatHasNothingForAnIDLetsGoOfWhatWasDownInIt() {
        let r = Rig()
        r.feed.receive(KeysFixtures.push(reportID: 3, KeysFixtures.consumerReport(0x02), sequence: 1)); _ = r.take()
        r.feed.receive(snapshot: KeysFixtures.snapshot(sequence: 5, reports: [:]))
        XCTAssertEqual(r.take(), ["keys 3 0 []"], "the driver has no report of ID 3 since its start: nothing is down in it")
    }

    func testASnapshotBeforeTheFeedIsOpenIsReplayedWhenItOpens() {
        let r = Rig()
        r.feed.receive(snapshot: KeysFixtures.snapshot(sequence: 7, reports: [1: KeysFixtures.keyReport([0x1E]), 2: KeysFixtures.touchReport((5, 6))]))
        XCTAssertEqual(r.take(), [], "not held yet")
        r.feed.setHeld(true)
        XCTAssertEqual(r.take(), ["open exclusive=true", "keys 1 1 [30]", "touch down"])
    }

    func testASnapshotWithoutAFingerLiftsOneThatWasDown() {
        let r = Rig()
        r.feed.receive(KeysFixtures.push(reportID: 2, KeysFixtures.touchReport((5, 6), click: true), sequence: 1)); _ = r.take()
        r.feed.receive(snapshot: KeysFixtures.snapshot(sequence: 9, reports: [:]))
        XCTAssertEqual(r.take(), ["touch up"])
    }

    func testLettingGoBeforeSleepLiftsEveryKeyAndFinger() {
        let r = Rig()
        r.feed.receive(KeysFixtures.push(reportID: 1, KeysFixtures.keyReport([0x1E]), sequence: 1))
        r.feed.receive(KeysFixtures.push(reportID: 3, KeysFixtures.consumerReport(0x01), sequence: 2))
        r.feed.receive(KeysFixtures.push(reportID: 2, KeysFixtures.touchReport((5, 6)), sequence: 3)); _ = r.take()
        r.feed.letGoAll()
        XCTAssertEqual(r.take(), ["keys 1 0 []", "keys 3 0 []", "touch up"])
        r.feed.letGoAll()
        XCTAssertEqual(r.take(), [], "nothing left to let go of")
    }

    func testClosingLetsTheOwnerKnowOnceAndForgetsWhatWasDown() {
        let r = Rig()
        r.feed.receive(KeysFixtures.push(reportID: 1, KeysFixtures.keyReport([0x1E]), sequence: 1)); _ = r.take()
        r.feed.setHeld(false)
        XCTAssertEqual(r.take(), ["close"], "the pad lets go of every key on the close: the feed adds nothing")
        r.feed.setHeld(true)
        XCTAssertEqual(r.take(), ["open exclusive=true"])
    }

    func testAReportLongerThanAPushCarriesIsDropped() {
        let r = Rig()
        r.feed.setHeld(true); _ = r.take()
        let words = KeysFixtures.pushWords(reportID: 1, length: 40, sequence: 1, payload: KeysFixtures.keyReport([0x1E]))
        r.feed.receive(KeysPush(words: words)!)
        XCTAssertEqual(r.take(), []); XCTAssertEqual(r.feed.oversize, 1)
    }

    func testThePushDelayIsNowMinusTheArrivalInNanoseconds() throws {
        var now: UInt64 = 0
        let feed = DriverKeyboardFeed(pin: KeysFixtures.pin, sources: KeysFixtures.sources, nowTicks: { now }, ticksToNs: { $0 * 1_000_000 })
        feed.setDescriptor(KeysFixtures.descriptorData())
        for (i, delay) in [2, 3, 4, 100].enumerated() {                       // ticks of 1 ms
            now = 10_000 + UInt64(delay)
            feed.receive(KeysFixtures.push(reportID: 1, KeysFixtures.keyReport(), sequence: UInt64(i + 1), arrival: 10_000))
        }
        let s = try XCTUnwrap(feed.collectDelays())
        XCTAssertEqual(s.n, 4); XCTAssertEqual(s.maxMs, 100.0, accuracy: 0.001); XCTAssertEqual(s.p50Ms, 4.0, accuracy: 0.001)
        XCTAssertTrue(s.logText.hasPrefix("keys-push n=4 p50/p99/max "), s.logText)
        XCTAssertNil(feed.collectDelays(), "the window starts empty")
    }

    /// K2f finding 6: a snapshot that came before the claim (the connect found nothing held) is never replayed at a later claim.
    func testAStaleSnapshotWaitingForAClaimIsDroppedWhenAStatusSaysNotHeld() {
        let r = Rig()
        r.feed.receive(snapshot: KeysFixtures.snapshot(sequence: 3, reports: [1: KeysFixtures.keyReport([0x68])]))
        XCTAssertEqual(r.take(), [], "not open: kept")
        r.feed.setHeld(false)                                                       // the status says slot 0 is not held (the feed was never held)
        r.feed.setHeld(true)
        XCTAssertEqual(r.take(), ["open exclusive=true"], "the old snapshot's key is not replayed at the new claim")
    }

    func testAPendingSnapshotIsKeptForTheClaimThatComesAfterwardsWhenNothingSaidNotHeld() {
        let r = Rig()
        r.feed.receive(snapshot: KeysFixtures.snapshot(sequence: 3, reports: [1: KeysFixtures.keyReport([0x68])]))
        r.feed.setHeld(true)
        let events = r.take()
        XCTAssertEqual(events.first, "open exclusive=true"); XCTAssertGreaterThan(events.count, 1, "the waiting snapshot is replayed at the claim")
    }

    /// K2f finding 8: the feed closing lets go of every key through the pad's open(false), at the status, not at the next push.
    func testNotHeldLetsGoOfEveryKeyAtOnce() {
        let r = Rig()
        r.feed.receive(KeysFixtures.push(reportID: 1, KeysFixtures.keyReport([0x1E]), sequence: 1)); _ = r.take()
        r.feed.setHeld(false)
        XCTAssertEqual(r.take(), ["close"], "the close is what the mux hands the pad as open(false): every key up")
    }
}
