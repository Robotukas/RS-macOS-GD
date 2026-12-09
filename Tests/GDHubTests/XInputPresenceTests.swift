import XCTest
@testable import GDHub

/// The Omega's presence (docs/plans/omega-plan.md §3; O7g): active while accepted packets arrive, asleep after 250 ms of silence, disconnected
/// when the interface goes away. Identical packets, however long, are never "off": the PC-position receiver sends all zeros at rest and a held
/// side button or learned key changes no Xbox packet at all (measured 2026-12-08/09: off = the interface goes away).
final class XInputPresenceTests: XCTestCase {
    private final class Clock: @unchecked Sendable { var ns: UInt64 = 1_000_000_000 }
    private var clock = Clock()
    private var presence: XInputPresence!
    private var changes: [ControllerStatus] = []

    override func setUp() {
        clock = Clock()
        changes = []
        let c = clock
        presence = XInputPresence(queue: nil, clock: { c.ns })
        presence.onChange = { [unowned self] in changes.append($0) }
    }

    /// `seconds` of packets at 100 per second (all identical, as a receiver at rest sends them), the timer's tick every tenth.
    private func stream(_ seconds: Double) {
        let n = Int(seconds * 100)
        for i in 0..<n {
            clock.ns += 10_000_000
            presence.packet(atNs: clock.ns)
            if i % 10 == 0 { presence.tick() }
        }
    }

    func testPacketsMakeItActiveAndSilenceMakesItAsleepAfter250ms() {
        presence.interfaceUp()
        XCTAssertEqual(presence.status, .asleep)
        presence.packet(atNs: clock.ns)
        XCTAssertEqual(presence.status, .active)
        clock.ns += 200_000_000; presence.tick(); XCTAssertEqual(presence.status, .active)
        clock.ns += 60_000_000; presence.tick(); XCTAssertEqual(presence.status, .asleep)
        XCTAssertEqual(changes, [.asleep, .active, .asleep])
        presence.packet(atNs: clock.ns)
        XCTAssertEqual(presence.status, .active)
    }

    func testTheInterfaceGoingAwayIsDisconnectedAndWakeIsAsleep() {
        presence.interfaceUp(); presence.packet(atNs: clock.ns)
        presence.didWake()
        XCTAssertEqual(presence.status, .asleep, "asleep until real packets arrive")
        presence.packet(atNs: clock.ns)
        presence.interfaceDown()
        XCTAssertEqual(presence.status, .disconnected)
        XCTAssertEqual(changes, [.asleep, .active, .asleep, .active, .disconnected])
    }

    func testTheInterfaceGoingAwayWhileActiveIsDisconnectedAtOnceWithoutWaitingForSilence() {
        presence.interfaceUp(); stream(1)
        presence.interfaceDown()
        XCTAssertEqual(presence.status, .disconnected)
        XCTAssertNil(presence.lastPacketAt)
        clock.ns += 10_000_000_000; presence.tick()
        XCTAssertEqual(presence.status, .disconnected, "a tick after it changes nothing")
    }

    func testIdenticalPacketsStayActiveForTenMinutes() {
        presence.interfaceUp()
        stream(600)
        XCTAssertEqual(presence.status, .active)
        XCTAssertEqual(changes, [.asleep, .active], "no churn: the receiver at rest repeats the same zeros and that is a live controller")
    }

    func testSilenceStillGivesAsleepAfterALongStream() {
        presence.interfaceUp()
        stream(60)
        clock.ns += 300_000_000; presence.tick()
        XCTAssertEqual(presence.status, .asleep)
        presence.packet(atNs: clock.ns)
        XCTAssertEqual(presence.status, .active)
    }

    func testThePresenceFileHasNoPacketFingerprintOrFrozenRuleAnyMore() throws {
        let url = ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Engine/Omega/XInputPresence.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        for token in ["frozenAfterNs", "heldNow", "onFrozen", "fingerprint", "identicalSince"] { XCTAssertFalse(text.contains(token), token) }
    }
}
