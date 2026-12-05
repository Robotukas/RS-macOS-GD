import XCTest
@testable import GDHub

/// The recording side of a listening run (docs/plans/omega-plan.md §8) without the run core: the noise mask, the press and motion
/// classes, what a step keeps (presses whole, motion every Nth, the cap and the dropped count), the byte summary, and the interface and
/// USB events with their times. Synthetic 64-byte reports built from the descriptor's own idle report; nothing is read from a device.
final class DevListenRunTests: XCTestCase {
    private let ms: UInt64 = 1_000_000

    private func makeRun(attach: Bool = true, descriptor: HIDReportDescriptor? = ListenFixtures.gamepad) -> DevListenRun {
        var r = DevListenRun()
        if attach { r.apply(.attached(ListenFixtures.interface(src: 0, descriptor: descriptor)), tNs: 0) }
        return r
    }

    /// Feeds `count` reports 4 ms apart from `start`, each made by `make(index)`; returns the next time.
    @discardableResult
    private func feed(_ r: inout DevListenRun, from start: UInt64, count: Int, src: Int = 0, step: UInt64 = 4, _ make: (Int) -> [UInt8]) -> UInt64 {
        var t = start
        for i in 0..<count {
            r.report(src: src, id: 1, bytes: make(i), tNs: t)
            t += step * ms
        }
        return t
    }

    // MARK: Presses and motion

    func testAPressIsKeptWholeAndMotionOnlyEveryNth() throws {
        var r = makeRun()
        r.beginStep(learning: false)
        // 1000 reports at 250 a second; bytes 28-31 count up in every one; Button 2 goes down at 100 and up at 300; the hat leaves "none" at 500.
        let made: (Int) -> [UInt8] = { i in
            ListenFixtures.moving(i) { b in
                if (100..<300).contains(i) { b[8] |= 0x20 }
                if i >= 500 { b[8] = (b[8] & 0xF0) | 0x02 }
            }
        }
        feed(&r, from: 4 * ms, count: 1000, made)
        let rec = r.endStep(base: 4 * ms, endNs: 1004 * ms)
        XCTAssertEqual(rec.reportCount, 1000)
        XCTAssertEqual(rec.presses, 2, "Button 2 down, and the hat leaving none (the releases are not presses)")
        XCTAssertEqual(rec.pressed.map(\.name), ["Button 2", "Hat"])
        XCTAssertEqual(rec.pressed[0].down, 1)
        XCTAssertEqual(rec.pressed[0].up, 1)
        // The three press-class reports are in the file whole, exactly as they came.
        let wholes: [Int] = [100, 300, 500]
        for i in wholes {
            let hex = DevRawReport.hex(made(i))
            XCTAssertTrue(rec.reports.contains { $0.hex == hex && $0.id == 1 && $0.src == 0 }, "report \(i) kept whole")
        }
        // The rest is motion: about 25 a second over 4 s = 100, plus the three presses and the first report.
        XCTAssertTrue((95...115).contains(rec.reports.count), "kept \(rec.reports.count)")
        XCTAssertEqual(rec.dropped, 0)
        // Times are ms from the base; the press at report 100 came 400 ms after the first report.
        let press = try XCTUnwrap(rec.reports.first { $0.hex == DevRawReport.hex(made(100)) })
        XCTAssertEqual(press.t, 400, accuracy: 0.001)
        XCTAssertEqual(rec.reports.map(\.n), rec.reports.map(\.n).sorted(), "in the order they came")
    }

    func testTheFirstReportOfAStepIsKeptAndAnIdenticalRepeatIsNot() {
        var r = makeRun()
        r.beginStep(learning: false)
        feed(&r, from: 0, count: 500) { _ in ListenFixtures.idle }
        let rec = r.endStep(base: 0, endNs: 2_000 * ms)
        XCTAssertEqual(rec.reports.count, 1, "the receiver repeating one report: only the first is kept")
        XCTAssertEqual(rec.reportCount, 500)
        XCTAssertEqual(rec.presses, 0)
        XCTAssertEqual(rec.summary.first?.bytes.allSatisfy { $0.changes == 0 }, true)
    }

    func testMotionEveryNthFollowsTheMeasuredRate() {
        var r = makeRun()
        XCTAssertEqual(r.sampleEvery(src: 0), 10, "250 a second assumed until a second has been seen")
        feed(&r, from: 0, count: 1200, step: 1) { _ in ListenFixtures.idle }    // 1000 a second
        XCTAssertEqual(r.sampleEvery(src: 0), 40)
        r = makeRun()
        feed(&r, from: 0, count: 6, step: 200) { _ in ListenFixtures.idle }      // 5 a second
        XCTAssertEqual(r.sampleEvery(src: 0), 1)
        XCTAssertEqual(DevListenRun.analogKeptPerSecond, 25)
    }

    func testAMaskedPressBitIsMotionAndAnUnmaskedOneIsAPress() {
        var r = makeRun()
        r.beginStep(learning: true)
        // Hands still: bytes 28-31 count, and one button bit (Button 5, byte 9 bit 0) flickers by itself.
        feed(&r, from: 0, count: 100) { i in ListenFixtures.moving(i) { b in if i % 3 == 0 { b[9] |= 0x01 } } }
        let learned = r.endStep(base: 0, endNs: 400 * ms)
        XCTAssertEqual(learned.presses, 0, "nothing is a press while the noise is being learned")
        XCTAssertEqual(learned.noise.count, 1)
        let mask = r.noiseMask(src: 0, id: 1)
        XCTAssertEqual(mask?[9], 0x01)
        XCTAssertTrue((16...28).allSatisfy { (mask?[$0] ?? 0) != 0 }, "the counter's low byte and the wobble moved")
        XCTAssertEqual(mask?[29], 0, "the counter's other bytes did not")
        XCTAssertEqual(mask?[8], 0, "Button 2 never moved")
        XCTAssertEqual(r.noiseText(), "bytes 9, 16–28")
        // Later: the flicker is motion; a real press is a press.
        r.beginStep(learning: false)
        var base = ListenFixtures.moving(1)
        r.report(src: 0, id: 1, bytes: base, tNs: 500 * ms)
        base[9] ^= 0x01
        let flicker = r.report(src: 0, id: 1, bytes: base, tNs: 504 * ms)
        XCTAssertEqual(flicker.presses, [])
        XCTAssertTrue(flicker.motion)
        base[8] |= 0x20
        let real = r.report(src: 0, id: 1, bytes: base, tNs: 508 * ms)
        XCTAssertEqual(real.presses.map(\.name), ["Button 2"])
    }

    func testWhatMovedNamesTheLastPressChange() {
        var r = makeRun()
        XCTAssertNil(r.lastMoved)
        r.beginStep(learning: false)
        r.report(src: 0, id: 1, bytes: ListenFixtures.idle, tNs: 0)
        r.report(src: 0, id: 1, bytes: ListenFixtures.report(ListenFixtures.button2), tNs: 4 * ms)
        XCTAssertEqual(r.lastMoved, "byte 8 bit 5 (Button 2) off → on")
        r.report(src: 0, id: 1, bytes: ListenFixtures.idle, tNs: 8 * ms)
        XCTAssertEqual(r.lastMoved, "byte 8 bit 5 (Button 2) on → off")
        r.report(src: 0, id: 1, bytes: ListenFixtures.moving(5), tNs: 12 * ms)
        XCTAssertEqual(r.lastMoved, "byte 8 bit 5 (Button 2) on → off", "motion does not replace it")
    }

    func testWithoutADescriptorEveryChangeIsMotion() {
        var r = makeRun(descriptor: nil)
        r.beginStep(learning: false)
        r.report(src: 0, id: 1, bytes: ListenFixtures.idle, tNs: 0)
        let got = r.report(src: 0, id: 1, bytes: ListenFixtures.report(ListenFixtures.button2), tNs: 4 * ms)
        XCTAssertEqual(got.presses, [])
        XCTAssertTrue(got.motion)
        XCTAssertTrue(got.changed)
    }

    // MARK: The cap

    func testPressReportsStopAtTheCapAndTheRestAreCounted() {
        var r = makeRun()
        r.beginStep(learning: false)
        // 5000 reports, each flipping Button 2: the first is the baseline, the other 4999 are press changes.
        feed(&r, from: 0, count: 5000) { i in ListenFixtures.report { if i % 2 == 1 { $0[8] |= 0x20 } } }
        let rec = r.endStep(base: 0, endNs: 20_000 * ms)
        XCTAssertEqual(rec.reports.count, DevRecorder.maxFramesPerStep)
        XCTAssertEqual(rec.dropped, 5000 - DevRecorder.maxFramesPerStep, "the first report and the 4999 changes were all to be kept")
        XCTAssertEqual(rec.reports.first?.n, 1)
    }

    func testMotionStopsAtThreeQuartersOfTheCapSoPressesAlwaysHaveRoom() {
        var r = makeRun()
        r.beginStep(learning: false)
        // Reports 1.5 s apart: the measured rate is below one a second, so every motion report is kept, until the motion share is full.
        feed(&r, from: 0, count: 3500, step: 1500) { ListenFixtures.moving($0) }
        let rec = r.endStep(base: 0, endNs: 6_000_000 * ms)
        XCTAssertEqual(rec.reports.count, DevListenRun.analogCap)
        XCTAssertEqual(rec.dropped, 3500 - DevListenRun.analogCap)
        // A press still fits after that.
        r.beginStep(learning: false)
        var b = ListenFixtures.moving(1); r.report(src: 0, id: 1, bytes: b, tNs: 9_000_000 * ms)
        b[8] |= 0x20
        r.report(src: 0, id: 1, bytes: b, tNs: 9_000_004 * ms)
        XCTAssertEqual(r.endStep(base: 9_000_000 * ms, endNs: 9_000_010 * ms).reports.count, 2)
    }

    // MARK: The byte summary

    func testTheSummaryHasChangesMinMaxFirstAndLastPerByteFromOne() throws {
        var r = makeRun()
        r.beginStep(learning: false)
        let seq: [(UInt8, UInt8)] = [(5, 0x10), (9, 0x10), (3, 0x10), (3, 0x20)]       // byte 7 and byte 8's high nibble
        for (i, v) in seq.enumerated() {
            r.report(src: 0, id: 1, bytes: ListenFixtures.report { $0[7] = v.0; $0[8] = v.1 | 0x08 }, tNs: UInt64(i) * 4 * ms)
        }
        let rec = r.endStep(base: 0, endNs: 20 * ms)
        let s = try XCTUnwrap(rec.summary.first)
        XCTAssertEqual(s.src, 0)
        XCTAssertEqual(s.id, 1)
        XCTAssertEqual(s.reports, 4)
        XCTAssertEqual(s.bytes.first?.byte, 1, "byte 0 is the id: the summary starts at 1")
        XCTAssertEqual(s.bytes.count, 63)
        let b7 = try XCTUnwrap(s.bytes.first { $0.byte == 7 })
        XCTAssertEqual([b7.changes, b7.min, b7.max, b7.first, b7.last], [2, 3, 9, 5, 3])
        let b8 = try XCTUnwrap(s.bytes.first { $0.byte == 8 })
        XCTAssertEqual([b8.changes, b8.min, b8.max, b8.first, b8.last], [1, 0x18, 0x28, 0x18, 0x28])
        XCTAssertEqual(s.firstReports.count, 4)
        XCTAssertEqual(s.lastReports.count, 4)
    }

    func testTheFirstAndLast50ReportsAreKeptWhole() throws {
        var r = makeRun()
        r.beginStep(learning: false)
        feed(&r, from: 0, count: 130) { ListenFixtures.moving($0) }
        let s = try XCTUnwrap(r.endStep(base: 0, endNs: 600 * ms).summary.first)
        XCTAssertEqual(s.reports, 130)
        XCTAssertEqual(s.firstReports.count, 50)
        XCTAssertEqual(s.lastReports.count, 50)
        XCTAssertEqual(s.firstReports[0], DevRawReport.hex(ListenFixtures.moving(0)))
        XCTAssertEqual(s.lastReports[49], DevRawReport.hex(ListenFixtures.moving(129)))
        XCTAssertEqual(s.lastReports[0], DevRawReport.hex(ListenFixtures.moving(80)))
    }

    func testAnInterfaceWithNoIdsIsSummarisedFromByteZero() throws {
        var r = DevListenRun()
        r.apply(.attached(ListenFixtures.interface(src: 3, descriptor: ListenFixtures.vendorChannel, usagePage: 0xff42, usage: 1)), tNs: 0)
        r.beginStep(learning: false)
        r.report(src: 3, id: 0, bytes: [UInt8](repeating: 1, count: 64), tNs: 0)
        r.report(src: 3, id: 0, bytes: [UInt8](repeating: 2, count: 64), tNs: 4 * ms)
        let s = try XCTUnwrap(r.endStep(base: 0, endNs: 10 * ms).summary.first)
        XCTAssertEqual(s.src, 3)
        XCTAssertEqual(s.bytes.first?.byte, 0)
        XCTAssertEqual(s.bytes.count, 64)
    }

    // MARK: Events

    func testInterfaceAndUSBEventsCarryTheirTimesFromTheBase() throws {
        var r = makeRun()
        r.beginStep(learning: false)
        r.apply(.detached(src: 0), tNs: 100 * ms)
        r.apply(.attached(ListenFixtures.interface(src: 1, product: ListenFixtures.otherProductId)), tNs: 1_300 * ms)
        r.note(usb: DevUSBObservation(arrived: true, vendorId: ListenFixtures.vendorId, productId: ListenFixtures.otherProductId,
                                      productString: "X", bcdDevice: 0x0100,
                                      interfaces: [DevUSBInterfaceClass(number: 0, interfaceClass: 3, subClass: 0, interfaceProtocol: 0)]),
               listed: true, tNs: 1_250 * ms)
        let rec = r.endStep(base: 1_000 * ms, endNs: 2_000 * ms)
        XCTAssertEqual(rec.interfaceEvents.map(\.event), ["detached", "attached"])
        XCTAssertEqual(rec.interfaceEvents.map(\.t), [-900, 300])
        XCTAssertEqual(rec.interfaceEvents[1].productId, "0x3a2a")
        let usb = try XCTUnwrap(rec.usbEvents.first)
        XCTAssertEqual(usb.event, "arrived")
        XCTAssertEqual(usb.t, 250)
        XCTAssertEqual(usb.productId, "0x3a2a")
        XCTAssertEqual(usb.bcdDevice, "0x0100")
        XCTAssertTrue(usb.listed)
        XCTAssertEqual(usb.interfaces.first?.interfaceClass, 3)
        XCTAssertEqual(r.attached, [1])
    }

    func testReportsFlowOnlyWithAnInterfaceAndARecentReport() {
        var r = DevListenRun()
        XCTAssertFalse(r.reportsFlowing(now: 100 * ms, within: 250 * ms))
        r.apply(.attached(ListenFixtures.interface(src: 0)), tNs: 0)
        XCTAssertFalse(r.reportsFlowing(now: 100 * ms, within: 250 * ms), "attached but silent")
        r.report(src: 0, id: 1, bytes: ListenFixtures.idle, tNs: 100 * ms)
        XCTAssertTrue(r.reportsFlowing(now: 300 * ms, within: 250 * ms))
        XCTAssertFalse(r.reportsFlowing(now: 400 * ms, within: 250 * ms))
        r.apply(.detached(src: 0), tNs: 410 * ms)
        XCTAssertFalse(r.reportsFlowing(now: 410 * ms, within: 250 * ms))
    }

    func testTheOtherProgramsAreCountedOnce() {
        var r = DevListenRun()
        r.apply(.attached(ListenFixtures.interface(src: 0, programs: ["A", "B"])), tNs: 0)
        r.apply(.attached(ListenFixtures.interface(src: 1, descriptor: nil, programs: ["B", "C"])), tNs: 0)
        XCTAssertEqual(r.holders, ["A", "B", "C"])
    }

    // MARK: Words

    func testTheVerdictWordsAreShortAndPlural() {
        var rec = DevListenRecord()
        rec.presses = 12; rec.reportCount = 2500; rec.reportsPerSecond = 249.6; rec.seconds = 10; rec.movingBytes = [0: [28, 29]]
        XCTAssertEqual(DevListenText.summary(rec, learning: true), "12 presses, 2 bytes moving by themselves, 250 reports/s")
        XCTAssertEqual(DevListenText.summary(rec, learning: false), "12 presses, 2 bytes changed besides presses, 250 reports/s")
        rec.presses = 1; rec.movingBytes = [0: [28]]
        XCTAssertEqual(DevListenText.summary(rec, learning: true), "1 press, 1 byte moving by themselves, 250 reports/s")
        XCTAssertEqual(DevListenText.noPress(seconds: 10), "No press seen in 10 s")
        XCTAssertEqual(DevListenText.noPress(seconds: 2.5), "No press seen in 2.5 s")
    }

    func testTheSeenListNamesPressesThenMovingBytesThenSaysNothing() {
        var rec = DevListenRecord()
        XCTAssertEqual(DevListenText.seen(rec), ["Nothing moved yet."])
        rec.pressed = [.init(name: "Button 2", down: 3, up: 3)]
        rec.movingBytes = [0: [16, 17, 18, 40]]
        XCTAssertEqual(DevListenText.seen(rec), ["Button 2: went on 3 times, off 3", "Moving: bytes 16–18, 40"])
        rec.pressed = (1...7).map { .init(name: "P\($0)", down: 1, up: 1) }
        XCTAssertEqual(DevListenText.seen(rec).count, 5 + 1 + 1, "five presses, 'and 2 more', the moving bytes")
        XCTAssertTrue(DevListenText.seen(rec).contains("and 2 more"))
    }
}
