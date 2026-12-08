import XCTest
@testable import GDHub

/// O7c of docs/plans/omega-plan.md: the Developer input monitor decodes the keyboard interface's report 0x02 as touch instead of raw usages: where a
/// finger touches (with the half), which way it moves (left, right, up, down; a line for a change of direction or at most a few a second, never a flood),
/// when it lifts, and the pad's click with its half. The raw line and every other report stay as they are. The reports are synthetic, in the layout of
/// docs/protocol/omega-receiver.md; the interface carries the real descriptor and its pinned hash. Nothing is read from a device.
final class DevInputMonitorTouchTests: XCTestCase {
    private typealias F = ListenFixtures
    private let t0: UInt64 = 10_000_000_000
    private func at(_ ms: Double) -> UInt64 { t0 + UInt64(ms * 1_000_000) }
    private let omega = DeviceRegistry.listed[0]

    private func profile() throws -> DevInputMonitorProfile {
        try XCTUnwrap(DevInputMonitorProfile(description: omega, layout: ControlLayout.loadBundled(forDevice: omega.id)))
    }

    /// The PC position's keyboard interface: the real descriptor and the hash the description pins.
    private func keys(src: Int = 2, pinned: Bool = true) -> DevDeviceInterface {
        DevDeviceInterface(src: src, vendorId: F.vendorId, productId: 0x3a2a, productString: F.productName, primaryUsagePage: 1, primaryUsage: 6,
                           usagePairs: [DevUsagePair(usagePage: 1, usage: 6), DevUsagePair(usagePage: 0x0c, usage: 1)],
                           maxInputReportSize: 64,
                           descriptorSha256: pinned ? omega.engineRead!.keyList.descriptorSHA256 : "00",
                           descriptor: F.descriptor("scuf-omega/captures/desc_pc_if1_keyboard.hex"))
    }

    private func ready(pinned: Bool = true) throws -> DevInputMonitorCore {
        var c = DevInputMonitorCore(profile: try profile())
        c.interface(.attached(keys(pinned: pinned)), tNs: t0)
        c.report(src: 2, id: 3, bytes: [3, 0], tNs: at(1500))
        c.report(src: 2, id: 2, bytes: TouchReportTests.report(scan: 1), tNs: at(1500))      // one report at rest, after the noise-learning second
        return c
    }

    private func lines(_ c: DevInputMonitorCore, at ms: Double = 9000) -> [String] { c.snapshot(nowNs: at(ms)).log.reversed().map(\.text) }

    private func feed(_ c: inout DevInputMonitorCore, _ ms: Double, _ f1: (x: Int, y: Int)? = nil, _ f2: (x: Int, y: Int)? = nil, click: Bool = false,
                      scan: UInt16 = 0) {
        c.report(src: 2, id: 2, bytes: TouchReportTests.report(f1, f2, click: click, scan: scan == 0 ? UInt16(truncatingIfNeeded: Int(ms)) : scan), tNs: at(ms))
    }

    func testAFingerTouchesAndLiftsInWords() throws {
        var c = try ready()
        feed(&c, 1600, (784, 540))
        feed(&c, 1700, (784, 540))
        feed(&c, 1800)
        XCTAssertEqual(lines(c), ["Finger 1 touches at 784, 540 (left half)", "Finger 1 lifts"])
        let s = c.snapshot(nowNs: at(1810))
        XCTAssertEqual(s.log.last?.source, "keys")
        XCTAssertEqual(s.log.last?.place, "bytes 1–5")
        feed(&c, 2000, (1500, 100))
        XCTAssertEqual(lines(c).last, "Finger 1 touches at 1500, 100 (right half)")
    }

    func testTheWordsForEveryDirection() throws {
        var c = try ready()
        feed(&c, 1600, (900, 500))
        feed(&c, 1800, (1100, 500))
        feed(&c, 2000, (900, 500))
        feed(&c, 2200, (900, 300))
        feed(&c, 2400, (900, 700))
        XCTAssertEqual(lines(c), ["Finger 1 touches at 900, 500 (left half)", "Finger 1 moves right to 1100, 500", "Finger 1 moves left to 900, 500",
                                  "Finger 1 moves up to 900, 300", "Finger 1 moves down to 900, 700"])
    }

    func testASlowDriftOrATinyMoveIsNoLineAndTheSameDirectionIsAtMostAFewASecond() throws {
        var c = try ready()
        feed(&c, 1600, (100, 500))
        for i in 1...30 { feed(&c, 1600 + Double(i) * 2, (100 + i, 500)) }            // 30 units in 60 ms: under the band
        XCTAssertEqual(lines(c).count, 1)
        // A long slide to the right, a report every 4 ms for a second (about 760 a second in life, here 250): a few lines, not a flood.
        for i in 1...250 { feed(&c, 1700 + Double(i) * 4, (130 + i * 6, 500)) }
        let moves = lines(c).filter { $0.contains("moves right") }
        XCTAssertGreaterThanOrEqual(moves.count, 2)
        XCTAssertLessThanOrEqual(moves.count, 4, "one line each \(Double(DevInputMonitorCore.sameDirectionGapNs) / 1e6) ms at most: \(moves.count) in a second")
    }

    func testAChangeOfDirectionIsALineButNotMoreOftenThanTheShortGap() throws {
        var c = try ready()
        feed(&c, 1600, (900, 500))
        // A zigzag with a report every 10 ms: every 5 reports (50 units) it turns, but the lines come at most every 150 ms.
        var x = 900, dir = 1
        for i in 1...100 {
            x += dir * 10
            if i % 5 == 0 { dir = -dir }
            feed(&c, 1600 + Double(i) * 10, (x, 500))
        }
        let moves = lines(c).filter { $0.contains(" moves ") }
        XCTAssertGreaterThanOrEqual(moves.count, 3)
        XCTAssertLessThanOrEqual(moves.count, 7, "a second of zigzag is at most about 1000/150 lines: \(moves.count)")
    }

    func testTwoFingersAreToldSeparately() throws {
        var c = try ready()
        feed(&c, 1600, (400, 300), (1500, 900))
        feed(&c, 1800, (400, 300))
        XCTAssertEqual(lines(c), ["Finger 1 touches at 400, 300 (left half)", "Finger 2 touches at 1500, 900 (right half)", "Finger 2 lifts"])
    }

    func testTheClickIsToldWithItsHalfAndLightsItAndTheReleaseLetsGoOfThatHalf() throws {
        var c = try ready()
        feed(&c, 1600, (300, 500))
        feed(&c, 1700, (300, 500), click: true)
        var s = c.snapshot(nowNs: at(1710))
        XCTAssertEqual(lines(c).last, "Touchpad click down (left half)")
        XCTAssertEqual(s.log.first?.place, "byte 14 bit 0")
        XCTAssertEqual(s.lit, ["touchpad_left": .pressed], "the half is filled on the drawing")
        XCTAssertEqual(s.held.map(\.text), ["Touchpad click (left half) = Touchpad left"])
        feed(&c, 1800, (1700, 500), click: true)                    // slid across while pressed
        feed(&c, 1900, (1700, 500))
        s = c.snapshot(nowNs: at(1910))
        XCTAssertTrue(lines(c).contains("Touchpad click up (left half)"), "the left half is let go of")
        XCTAssertTrue(s.lit.isEmpty); XCTAssertTrue(s.held.isEmpty)
        feed(&c, 2000, (1700, 500), click: true)
        XCTAssertEqual(lines(c).last, "Touchpad click down (right half)")
        XCTAssertEqual(c.snapshot(nowNs: at(2010)).lit, ["touchpad_right": .pressed])
    }

    func testTheScanTimeAloneSaysNothingAndTheRawLineIsAsItWas() throws {
        var c = try ready()
        let before = lines(c).count
        for i in 0..<200 { c.report(src: 2, id: 2, bytes: TouchReportTests.report(scan: UInt16(i + 10)), tNs: at(1600 + Double(i))) }
        XCTAssertEqual(lines(c).count, before, "a counter that changes by itself is no touch")
        // The raw line still follows the stream that changed last, as for any report.
        feed(&c, 3000, (50, 50))
        let raw = try XCTUnwrap(c.snapshot(nowNs: at(3010)).raw)
        XCTAssertEqual(raw.label, "report 02")
        XCTAssertEqual(raw.bytes.first, 2)
        XCTAssertTrue(raw.changed.contains(true))
    }

    func testOtherReportsAndInterfacesAreDecodedAsBefore() throws {
        var c = try ready()
        // The keyboard's key list (report 1) still says its usages.
        var key = [UInt8](repeating: 0, count: 17); key[0] = 1; key[2] = 0x1E
        c.report(src: 2, id: 1, bytes: [1] + [UInt8](repeating: 0, count: 16), tNs: at(1600))
        c.report(src: 2, id: 1, bytes: key, tNs: at(1700))
        XCTAssertEqual(lines(c).last, "key 1 = G1 down")
        // An interface whose descriptor is not the pinned one decodes no touch: report 2 stays the raw usages it was.
        var other = try ready(pinned: false)
        other.report(src: 2, id: 2, bytes: TouchReportTests.report((784, 540), scan: 5), tNs: at(1600))
        XCTAssertFalse(lines(other).contains { $0.hasPrefix("Finger") })
    }

    func testTheProfileCarriesTheLayoutAndTheDevicesWithoutOneAreAsTheyWere() throws {
        let p = try profile()
        XCTAssertEqual(p.touch, omega.touchLayout)
        XCTAssertEqual(p.touchSignificant, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 14])
        XCTAssertEqual(p.touchDescriptorSHA256, omega.engineRead?.keyList.descriptorSHA256)
        var plain = omega
        var read = plain.engineRead!
        read.keyList.touch = nil
        plain.engineRead = read
        let q = try XCTUnwrap(DevInputMonitorProfile(description: plain, layout: nil))
        XCTAssertNil(q.touch); XCTAssertNil(q.touchDescriptorSHA256)
    }

    func testEveryNameTheMonitorSaysForTheClickIsARowOfTheDescription() throws {
        let rows = omega.signalRows(forRole: "pcMode")
        for half in try XCTUnwrap(omega.touchLayout).click.halves {
            XCTAssertEqual(rows["Touchpad click (\(half.word) half)"]?.control, half.control)
        }
    }
}
