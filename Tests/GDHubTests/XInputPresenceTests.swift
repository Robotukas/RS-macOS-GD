import XCTest
@testable import GDHub

/// The Omega's provisional presence (docs/plans/omega-plan.md §3; P3 will set the real rule): active while accepted packets arrive, asleep
/// after 250 ms of silence, disconnected without the interface, and the frozen-stream guard (identical packets for 5 s with input held:
/// treated as off, once; the first packet that differs brings it back).
final class XInputPresenceTests: XCTestCase {
    private final class Clock: @unchecked Sendable { var ns: UInt64 = 1_000_000_000 }
    private var clock = Clock()
    private var presence: XInputPresence!
    private var changes: [ControllerStatus] = []
    private var frozenCount = 0
    private var held = false

    override func setUp() {
        clock = Clock()
        changes = []
        frozenCount = 0
        held = false
        let c = clock
        presence = XInputPresence(queue: nil, clock: { c.ns })
        presence.onChange = { [unowned self] in changes.append($0) }
        presence.onFrozen = { [unowned self] in frozenCount += 1 }
        presence.heldNow = { [unowned self] in held }
    }

    /// `seconds` of packets at 100 per second; `fingerprint` per packet.
    private func stream(_ seconds: Double, fingerprint: (Int) -> UInt64) {
        let n = Int(seconds * 100)
        for i in 0..<n {
            clock.ns += 10_000_000
            presence.packet(atNs: clock.ns, fingerprint: fingerprint(i))
            if i % 10 == 0 { presence.tick() }
        }
    }

    func testPacketsMakeItActiveAndSilenceMakesItAsleepAfter250ms() {
        presence.interfaceUp()
        XCTAssertEqual(presence.status, .asleep)
        presence.packet(atNs: clock.ns, fingerprint: 1)
        XCTAssertEqual(presence.status, .active)
        clock.ns += 200_000_000; presence.tick(); XCTAssertEqual(presence.status, .active)
        clock.ns += 60_000_000; presence.tick(); XCTAssertEqual(presence.status, .asleep)
        XCTAssertEqual(changes, [.asleep, .active, .asleep])
        presence.packet(atNs: clock.ns, fingerprint: 2)
        XCTAssertEqual(presence.status, .active)
    }

    func testTheInterfaceGoingAwayIsDisconnectedAndWakeIsAsleep() {
        presence.interfaceUp(); presence.packet(atNs: clock.ns, fingerprint: 1)
        presence.didWake()
        XCTAssertEqual(presence.status, .asleep, "asleep until real packets arrive")
        presence.packet(atNs: clock.ns, fingerprint: 1)
        presence.interfaceDown()
        XCTAssertEqual(presence.status, .disconnected)
        XCTAssertEqual(changes, [.asleep, .active, .asleep, .active, .disconnected])
    }

    func testHeldAAndIdenticalPacketsForFiveSecondsIsTreatedAsOffOnceAndLoggedOnce() {
        presence.interfaceUp()
        held = true
        stream(4.9) { _ in 7 }
        XCTAssertEqual(presence.status, .active)
        stream(0.3) { _ in 7 }
        XCTAssertEqual(presence.status, .asleep, "the neutral follows through the arbiter: presence left active")
        XCTAssertTrue(presence.frozen)
        XCTAssertEqual(frozenCount, 1)
        stream(10) { _ in 7 }
        XCTAssertEqual(frozenCount, 1, "logged once")
        XCTAssertEqual(changes.filter { $0 == .asleep }.count, 2, "asleep from the open, and once for the freeze: no churn after it")
        XCTAssertEqual(presence.status, .asleep, "the same packet again does not bring it back")
    }

    func testADifferingPacketBringsItBack() {
        presence.interfaceUp()
        held = true
        stream(5.5) { _ in 7 }
        XCTAssertEqual(presence.status, .asleep)
        clock.ns += 10_000_000
        presence.packet(atNs: clock.ns, fingerprint: 8)
        XCTAssertEqual(presence.status, .active)
        XCTAssertFalse(presence.frozen)
        stream(1) { _ in 8 }
        XCTAssertEqual(presence.status, .active, "the five seconds count again from the new packet")
    }

    func testIdenticalPacketsWithNothingHeldChangeNothing() {
        presence.interfaceUp()
        held = false
        stream(30) { _ in 7 }
        XCTAssertEqual(presence.status, .active)
        XCTAssertEqual(frozenCount, 0)
        XCTAssertEqual(changes, [.asleep, .active])
    }

    func testAHeldButtonWithJitteringSticksStaysHeldForAMinute() {
        presence.interfaceUp()
        held = true
        stream(60) { UInt64($0 % 3) + 1 }
        XCTAssertEqual(presence.status, .active)
        XCTAssertEqual(frozenCount, 0)
        XCTAssertEqual(changes, [.asleep, .active])
    }

    func testTheFiveSecondsCountFromWhenSomethingBeganToBeHeld() {
        presence.interfaceUp()
        held = false
        stream(20) { _ in 7 }                         // identical for 20 s with nothing held
        held = true
        stream(0.5) { _ in 7 }                        // a G-key goes down: no packet changes
        XCTAssertEqual(presence.status, .active, "not frozen at once because the packets were already identical")
        stream(5.2) { _ in 7 }
        XCTAssertEqual(presence.status, .asleep)
    }

    func testTheFrozenConstantIsFiveSeconds() { XCTAssertEqual(XInputPresence.frozenAfterNs, 5_000_000_000) }

    func testWhatCountsAsHeld() {
        func held(_ edit: (inout GamepadFrame) -> Void) -> Bool { var f = GamepadFrame(); edit(&f); return OmegaPad.isHeld(f) }
        XCTAssertFalse(held { _ in })
        XCTAssertTrue(held { $0.buttons = 1 })
        XCTAssertTrue(held { $0.buttons = 1 << 12 })
        XCTAssertTrue(held { $0.hat = 0 })
        XCTAssertTrue(held { $0.lt = 1 })
        XCTAssertTrue(held { $0.x = 3500 })
        XCTAssertTrue(held { $0.rz = -3500 })
        XCTAssertFalse(held { $0.x = 2000; $0.y = -2999 }, "inside the small dead zone")
    }
}
