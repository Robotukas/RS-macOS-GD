import XCTest
import GDHubDextCore
@testable import GDHub

/// K2a (docs/plans/omega-keys-driver-plan.md): the receiver-keys driver's DriverKit-free core (Dext/GDHubVirtualHID/Core/GDHubKeysCore.c), driven the way the
/// dext drives it: the gate, the touch dedupe, push packing (parsed by Swift's `KeysPush`), the snapshot (parsed by `KeysSnapshot`) and the read-error rule.
final class DextKeysCoreTests: XCTestCase {
    // MARK: The gate

    private let ms: UInt64 = 1_000_000
    private func armed(mask: UInt32 = 3, buffers: UInt32 = 2, lease: UInt32 = 10_000, bcd: UInt32 = 0, desc: UInt32 = 0, at now: UInt64 = 1_000 * 1_000_000) -> gkc_arm {
        var a = gkc_arm()
        gkc_arm_set(&a, mask, buffers, lease, bcd, desc, now)
        return a
    }
    private func gate(_ a: gkc_arm, slot: UInt32 = 0, now: UInt64 = 1_000 * 1_000_000, bcd: UInt32 = 0x0123, desc: UInt32 = 0x01C4,
                      terminating: Bool = false, declineBuild: Bool = false) -> UInt32 {
        var a = a
        return gkc_gate(&a, slot, now, bcd, desc, terminating ? 1 : 0, declineBuild ? 1 : 0)
    }

    func testAnArmThatWasNeverMadeDeclinesAsNotArmed() {
        XCTAssertEqual(gate(gkc_arm()), UInt32(GK_DECLINE_NOT_ARMED))
        var cleared = armed(); gkc_arm_clear(&cleared)
        XCTAssertEqual(gate(cleared), UInt32(GK_DECLINE_NOT_ARMED))
        XCTAssertEqual(cleared.mask, 0); XCTAssertEqual(cleared.deadlineNs, 0)
    }

    func testAnArmedLiveMatchingInterfaceClaims() {
        XCTAssertEqual(gate(armed()), UInt32(GK_DECLINE_NONE))
        XCTAssertEqual(gate(armed(), slot: 1), UInt32(GK_DECLINE_NONE))
        XCTAssertEqual(gate(armed(bcd: 0x0123, desc: 0x01C4)), UInt32(GK_DECLINE_NONE), "armed values that match what was observed")
    }

    func testEachDeclineReasonAlone() {
        XCTAssertEqual(gate(armed(), declineBuild: true), UInt32(GK_DECLINE_BUILD))
        XCTAssertEqual(gate(armed(), terminating: true), UInt32(GK_DECLINE_TERMINATING))
        XCTAssertEqual(gate(armed(mask: 1), slot: 1), UInt32(GK_DECLINE_NOT_LISTED), "only interface 1 is listed")
        XCTAssertEqual(gate(armed(mask: 2), slot: 0), UInt32(GK_DECLINE_NOT_LISTED))
        XCTAssertEqual(gate(armed(), slot: 7), UInt32(GK_DECLINE_NOT_LISTED), "no such slot")
        XCTAssertEqual(gate(armed(lease: 10_000, at: 1_000 * ms), now: 1_000 * ms + 10_001 * ms), UInt32(GK_DECLINE_LEASE))
        XCTAssertEqual(gate(armed(bcd: 0x0124)), UInt32(GK_DECLINE_FIRMWARE))
        XCTAssertEqual(gate(armed(desc: 0x0200)), UInt32(GK_DECLINE_DESCRIPTOR))
    }

    func testTheLeaseExactlyAtTheDeadlineIsExpiredAndOneNanosecondBeforeIsNot() {
        let a = armed(lease: 5_000, at: 2_000 * ms)
        XCTAssertEqual(a.deadlineNs, 7_000 * ms)
        XCTAssertEqual(gate(a, now: 7_000 * ms - 1), UInt32(GK_DECLINE_NONE))
        XCTAssertEqual(gate(a, now: 7_000 * ms), UInt32(GK_DECLINE_LEASE))
        XCTAssertEqual(gate(a, now: 7_000 * ms + 1), UInt32(GK_DECLINE_LEASE))
        var copy = a
        XCTAssertEqual(gkc_arm_live(&copy, 7_000 * ms - 1), 1)
        XCTAssertEqual(gkc_arm_live(&copy, 7_000 * ms), 0)
    }

    func testAZeroExpectationIsNotChecked() {
        XCTAssertEqual(gate(armed(bcd: 0, desc: 0), bcd: 0xFFFF, desc: 1), UInt32(GK_DECLINE_NONE))
    }

    func testTheDescriptorIsCheckedOnInterfaceOneOnly() {
        XCTAssertEqual(gate(armed(desc: 0x0200), slot: 1, desc: 0), UInt32(GK_DECLINE_NONE), "interface 5 has no HID report descriptor to compare")
        XCTAssertEqual(gate(armed(bcd: 0x0999), slot: 1), UInt32(GK_DECLINE_FIRMWARE), "the firmware is the device's, so it applies to both")
    }

    func testTheReasonsComeInPriorityOrder() {
        // everything wrong at once: the decline build first, then terminating, then each next reason as the one before is fixed
        let a = armed(mask: 1, lease: 1_000, bcd: 0x0999, desc: 0x0200, at: 0)
        XCTAssertEqual(gate(a, slot: 1, now: 5_000 * ms, declineBuild: true), UInt32(GK_DECLINE_BUILD))
        XCTAssertEqual(gate(a, slot: 1, now: 5_000 * ms, terminating: true), UInt32(GK_DECLINE_TERMINATING))
        XCTAssertEqual(gate(gkc_arm(), slot: 1, now: 5_000 * ms), UInt32(GK_DECLINE_NOT_ARMED), "not armed beats not listed")
        XCTAssertEqual(gate(a, slot: 1, now: 5_000 * ms), UInt32(GK_DECLINE_NOT_LISTED), "not listed beats the lease")
        XCTAssertEqual(gate(a, slot: 0, now: 5_000 * ms), UInt32(GK_DECLINE_LEASE), "the lease beats the firmware")
        XCTAssertEqual(gate(a, slot: 0, now: 500 * ms), UInt32(GK_DECLINE_FIRMWARE), "the firmware beats the descriptor")
        let b = armed(mask: 1, lease: 1_000, bcd: 0x0123, desc: 0x0200, at: 0)
        XCTAssertEqual(gate(b, slot: 0, now: 500 * ms), UInt32(GK_DECLINE_DESCRIPTOR))
    }

    func testTheArmValidator() {
        XCTAssertEqual(gkc_arm_validate(1, 1, 1, 0, 0), UInt32(GKC_OK))
        XCTAssertEqual(gkc_arm_validate(3, 4, 10_000, 0xFFFF, 0xFFFF), UInt32(GKC_OK))
        XCTAssertEqual(gkc_arm_validate(0, 2, 10_000, 0, 0), UInt32(GKC_E_MASK), "an empty mask arms nothing")
        XCTAssertEqual(gkc_arm_validate(4, 2, 10_000, 0, 0), UInt32(GKC_E_MASK), "a bit that is no slot")
        XCTAssertEqual(gkc_arm_validate(3 | 0x100, 2, 10_000, 0, 0), UInt32(GKC_E_MASK), "an unknown bit beside known ones")
        XCTAssertEqual(gkc_arm_validate(3, 0, 10_000, 0, 0), UInt32(GKC_E_BUFFERS))
        XCTAssertEqual(gkc_arm_validate(3, 5, 10_000, 0, 0), UInt32(GKC_E_BUFFERS))
        XCTAssertEqual(gkc_arm_validate(3, 2, 0, 0, 0), UInt32(GKC_E_LEASE))
        XCTAssertEqual(gkc_arm_validate(3, 2, 10_001, 0, 0), UInt32(GKC_E_LEASE))
        XCTAssertEqual(gkc_arm_validate(3, 2, 10_000, 0x10000, 0), UInt32(GKC_E_FIRMWARE))
        XCTAssertEqual(gkc_arm_validate(3, 2, 10_000, 0, 0x10000), UInt32(GKC_E_DESCRIPTOR))
        XCTAssertEqual(UInt32(GK_LEASE_MAX_MS), 10_000)
    }

    func testRenewingMovesTheDeadlineAndNothingElse() {
        var a = armed(lease: 10_000, at: 0)
        gkc_arm_set(&a, 3, 2, 10_000, 0, 0, 2_000 * ms)
        XCTAssertEqual(a.deadlineNs, 12_000 * ms)
        XCTAssertEqual(gate(a, now: 11_999 * ms), UInt32(GK_DECLINE_NONE))
    }

    /// K2f: the driver records 0 when the interface has no `bcdDevice` property; a non-zero expected firmware then declines (and 0 expected is "not checked").
    func testAMissingFirmwareReadsAsZeroAndDeclinesAgainstANonZeroExpectation() {
        var arm = gkc_arm(); gkc_arm_set(&arm, 3, 2, 5000, 0x0123, 0, 1_000)
        XCTAssertEqual(gkc_gate(&arm, 0, 2_000, 0, 0, 0, 0), UInt32(GK_DECLINE_FIRMWARE))
        gkc_arm_set(&arm, 3, 2, 5000, 0, 0, 1_000)
        XCTAssertEqual(gkc_gate(&arm, 0, 2_000, 0, 0, 0, 0), UInt32(GK_DECLINE_NONE))
    }

    func testTheHidReportDescriptorLengthIsReadFromTheCachedConfiguration() {
        // configuration (9) | interface 0 (9) HID (9: 0x22 length 0x0033) endpoint (7) | interface 1 (9) HID (9: 0x22 length 0x01C4) endpoint (7)
        var cfg: [UInt8] = [9, 2, 0, 0, 6, 1, 0, 0xA0, 0xFA]
        cfg += [9, 4, 0, 0, 1, 3, 1, 1, 0] + [9, 0x21, 0x11, 0x01, 0, 1, 0x22, 0x33, 0x00] + [7, 5, 0x81, 3, 8, 0, 1]
        cfg += [9, 4, 1, 0, 1, 3, 1, 1, 0] + [9, 0x21, 0x11, 0x01, 0, 1, 0x22, 0xC4, 0x01] + [7, 5, 0x82, 3, 16, 0, 1]
        let total = UInt16(cfg.count); cfg[2] = UInt8(total & 0xFF); cfg[3] = UInt8(total >> 8)
        XCTAssertEqual(gkc_hid_report_desc_len(cfg, UInt32(cfg.count), 1), 0x01C4)
        XCTAssertEqual(gkc_hid_report_desc_len(cfg, UInt32(cfg.count), 0), 0x0033)
        XCTAssertEqual(gkc_hid_report_desc_len(cfg, UInt32(cfg.count), 5), 0, "no such interface")
        XCTAssertEqual(gkc_hid_report_desc_len(cfg, UInt32(cfg.count - 12), 1), 0, "bytes that stop inside a descriptor do not hold together")
        XCTAssertEqual(gkc_hid_report_desc_len(cfg, 0, 1), 0)
        // a class descriptor that lists a report and a physical descriptor: the 0x22 entry is found wherever it is
        var two = cfg
        two.replaceSubrange(18..<27, with: [12, 0x21, 0x11, 0x01, 0, 2, 0x23, 0x10, 0x00, 0x22, 0x77, 0x02])
        let t2 = UInt16(two.count); two[2] = UInt8(t2 & 0xFF); two[3] = UInt8(t2 >> 8)
        XCTAssertEqual(gkc_hid_report_desc_len(two, UInt32(two.count), 0), 0x0277)
    }

    // MARK: The touch dedupe

    /// Report 2 as the Omega sends it (15 bytes): byte 0 the ID, bytes 1...8 the fingers and the click, byte 9 the scan counter, the rest unused here.
    private func touch(fingers: UInt8 = 0, counter: UInt8 = 0) -> [UInt8] {
        var r = [UInt8](repeating: 0, count: 15)
        r[0] = 2; r[1] = fingers; r[9] = counter
        return r
    }
    private var touchMask: [UInt8] {
        var m = [UInt8](repeating: 0, count: 32)
        for i in 1...8 { m[i] = 0xFF }
        return m
    }
    private func decide(_ d: inout gkc_dedupe, _ r: [UInt8]) -> Bool { gkc_dedupe_decide(&d, r, UInt32(r.count)) == 1 }

    func testWithoutAMaskEveryReportOfThatIDIsPushed() {
        var d = gkc_dedupe(); gkc_dedupe_reset(&d)
        let keys = [UInt8](repeating: 1, count: 17)
        XCTAssertTrue(decide(&d, keys)); XCTAssertTrue(decide(&d, keys), "the same key list again is still pushed: keys only arrive on change")
        XCTAssertTrue(decide(&d, touch())); XCTAssertTrue(decide(&d, touch()), "no mask for ID 2 yet")
    }

    func testWithAMaskOnlySignificantChangesPush() {
        var d = gkc_dedupe(); gkc_dedupe_reset(&d)
        var m = gkc_masks(); gkc_masks_set(&m, 2, touchMask); gkc_dedupe_set_masks(&d, &m)
        XCTAssertTrue(decide(&d, touch(fingers: 0, counter: 1)), "the first report of an ID pushes")
        XCTAssertFalse(decide(&d, touch(fingers: 0, counter: 2)), "only the scan counter moved")
        XCTAssertFalse(decide(&d, touch(fingers: 0, counter: 200)))
        XCTAssertTrue(decide(&d, touch(fingers: 1, counter: 201)), "a finger changed")
        XCTAssertFalse(decide(&d, touch(fingers: 1, counter: 202)))
        XCTAssertTrue(decide(&d, touch(fingers: 0, counter: 203)), "back to none")
        // the other IDs are not touched by ID 2's mask
        XCTAssertTrue(decide(&d, [UInt8](repeating: 1, count: 17)))
        XCTAssertTrue(decide(&d, [UInt8](repeating: 1, count: 17)))
    }

    func testTheMaskIsBitsNotBytes() {
        var d = gkc_dedupe(); gkc_dedupe_reset(&d)
        var mask = [UInt8](repeating: 0, count: 32); mask[1] = 0x01        // only bit 0 of byte 1 counts (a click)
        var m = gkc_masks(); gkc_masks_set(&m, 2, mask); gkc_dedupe_set_masks(&d, &m)
        XCTAssertTrue(decide(&d, touch(fingers: 0x00)))
        XCTAssertFalse(decide(&d, touch(fingers: 0xFE)), "bits that are not in the mask moved")
        XCTAssertTrue(decide(&d, touch(fingers: 0xFF)), "the click bit moved")
    }

    func testALengthChangePushesAndTheFirstReportAfterAResetPushes() {
        var d = gkc_dedupe(); gkc_dedupe_reset(&d)
        var m = gkc_masks(); gkc_masks_set(&m, 2, touchMask); gkc_dedupe_set_masks(&d, &m)
        XCTAssertTrue(decide(&d, touch()))
        XCTAssertFalse(decide(&d, touch()))
        XCTAssertTrue(decide(&d, Array(touch().prefix(14))), "another length is a change")
        XCTAssertFalse(decide(&d, Array(touch().prefix(14))))
        gkc_dedupe_reset(&d)
        XCTAssertTrue(decide(&d, Array(touch().prefix(14))), "a restart forgets the last pushed report")
        XCTAssertEqual(d.masks.has, 1 << 2, "a reset keeps the masks")
    }

    func testIDsFromEightUpAndEmptyReportsAreAlwaysPushed() {
        var d = gkc_dedupe(); gkc_dedupe_reset(&d)
        var m = gkc_masks()
        gkc_masks_set(&m, 9, touchMask)                                     // an ID that has no state: ignored
        XCTAssertEqual(m.has, 0)
        gkc_dedupe_set_masks(&d, &m)
        let r8 = [8] + [UInt8](repeating: 0, count: 10)
        for _ in 0..<3 { XCTAssertTrue(decide(&d, r8)); XCTAssertTrue(decide(&d, [200, 1, 2])) }
        XCTAssertEqual(gkc_dedupe_decide(&d, [], 0), 1)
    }

    func testAnAllZeroMaskRemovesTheMaskAndAChangedMaskForgetsTheLastReport() {
        var d = gkc_dedupe(); gkc_dedupe_reset(&d)
        var m = gkc_masks(); gkc_masks_set(&m, 2, touchMask); gkc_dedupe_set_masks(&d, &m)
        XCTAssertTrue(decide(&d, touch(fingers: 3))); XCTAssertFalse(decide(&d, touch(fingers: 3, counter: 9)))
        var narrower = touchMask; narrower[1] = 0x0F
        var m2 = m; gkc_masks_set(&m2, 2, narrower); gkc_dedupe_set_masks(&d, &m2)
        XCTAssertTrue(decide(&d, touch(fingers: 3, counter: 10)), "judged under another mask: pushes once")
        XCTAssertFalse(decide(&d, touch(fingers: 3, counter: 11)))
        var none = m2; gkc_masks_set(&none, 2, [UInt8](repeating: 0, count: 32)); gkc_dedupe_set_masks(&d, &none)
        XCTAssertEqual(none.has, 0)
        XCTAssertTrue(decide(&d, touch(fingers: 3, counter: 12))); XCTAssertTrue(decide(&d, touch(fingers: 3, counter: 13)), "no mask: everything pushes")
    }

    // MARK: Push packing

    private func pack(slot: UInt32 = 0, id: UInt32, report: [UInt8], flags: UInt32 = 0, seq: UInt64, arrival: UInt64, nonce: UInt64) -> [UInt64] {
        var w = [UInt64](repeating: 0xDEAD, count: 8)
        gkc_push_pack(&w, slot, id, UInt32(report.count), flags, seq, arrival, nonce, report)
        return w
    }

    func testPushWordsGoldenForTheK1Lengths() throws {
        let r1 = (1...17).map { UInt8($0) }                                   // report 1: the key list, 17 bytes
        let w1 = pack(id: 1, report: r1, flags: 1, seq: 7, arrival: 0x1122_3344_5566, nonce: 0xAABB_CCDD)
        XCTAssertEqual(w1, [0x0000_0001_0011_0100, 7, 0x1122_3344_5566, 0xAABB_CCDD,
                            0x0807_0605_0403_0201, 0x100F_0E0D_0C0B_0A09, 0x11, 0])
        var r2: [UInt8] = [2]; r2 += (1...14).map { UInt8(0xA0 + $0) }          // report 2: touch, 15 bytes
        let w2 = pack(id: 2, report: r2, seq: 8, arrival: 99, nonce: 0xAABB_CCDD)
        XCTAssertEqual(w2, [0x0000_0000_000F_0200, 8, 99, 0xAABB_CCDD, 0xA7A6_A5A4_A3A2_A102, 0x00AE_ADAC_ABAA_A9A8, 0, 0])
        let p1 = try XCTUnwrap(KeysPush(words: w1))
        XCTAssertEqual(p1.slot, 0); XCTAssertEqual(p1.reportID, 1); XCTAssertEqual(p1.length, 17); XCTAssertTrue(p1.isFirstAfterStart)
        XCTAssertEqual(p1.sequence, 7); XCTAssertEqual(p1.arrivalTicks, 0x1122_3344_5566); XCTAssertEqual(p1.nonce, 0xAABB_CCDD)
        XCTAssertEqual(p1.payload, r1)
        let p2 = try XCTUnwrap(KeysPush(words: w2))
        XCTAssertEqual(p2.reportID, 2); XCTAssertEqual(p2.length, 15); XCTAssertFalse(p2.isFirstAfterStart); XCTAssertEqual(p2.payload, r2)
    }

    func testALongReportIsCutAtThirtyTwoBytesAndItsLengthIsKept() throws {
        let long = (0..<40).map { UInt8($0 + 1) }
        let p = try XCTUnwrap(KeysPush(words: pack(id: 1, report: long, seq: 1, arrival: 1, nonce: 1)))
        XCTAssertEqual(p.length, 40); XCTAssertEqual(p.payload, Array(long.prefix(32)))
        let none = try XCTUnwrap(KeysPush(words: pack(id: 0, report: [], seq: 1, arrival: 1, nonce: 1)))
        XCTAssertEqual(none.length, 0); XCTAssertEqual(none.payload, [])
        XCTAssertNil(KeysPush(words: [1, 2, 3]))
    }

    // MARK: The snapshot

    private func snapshot(_ snaps: [gkc_snap], nonce: UInt64 = 0x77) throws -> KeysSnapshot {
        var out = [UInt8](repeating: 0xFF, count: KeysProbeProtocol.Snap.headerSize + snaps.count * KeysProbeProtocol.Snap.slotSize)
        let torn = snaps.withUnsafeBufferPointer { gkc_snap_pack($0.baseAddress, UInt32(snaps.count), nonce, &out) }
        XCTAssertEqual(torn, 0)
        return try XCTUnwrap(KeysSnapshot(bytes: out))
    }

    func testTheLastPushedReportOfEachIDWinsAndTheSequenceIsPerSlot() throws {
        var snaps = [gkc_snap](repeating: gkc_snap(), count: 2)
        let a: [UInt8] = [1, 0x10, 0, 0], b: [UInt8] = [1, 0x20, 0, 0], t: [UInt8] = [2, 5, 6, 7, 8]
        XCTAssertEqual(gkc_snap_record(&snaps[0], 1, a, 4, 100), 1)
        XCTAssertEqual(gkc_snap_record(&snaps[0], 2, t, 5, 110), 2)
        XCTAssertEqual(gkc_snap_record(&snaps[0], 1, b, 4, 120), 3)
        let s = try snapshot(snaps)
        XCTAssertEqual(s.nonce, 0x77); XCTAssertEqual(s.slots.count, 2); XCTAssertEqual(s.torn, 0)
        XCTAssertEqual(s.slots[0].sequence, 3)
        XCTAssertEqual(s.slots[0].entries[1], KeysSnapshot.Entry(reportID: 1, length: 4, sequence: 3, arrivalTicks: 120, payload: b), "the later key list replaced the earlier")
        XCTAssertEqual(s.slots[0].entries[2], KeysSnapshot.Entry(reportID: 2, length: 5, sequence: 2, arrivalTicks: 110, payload: t))
        XCTAssertNil(s.slots[0].entries[0]); XCTAssertNil(s.slots[0].entries[3])
        XCTAssertEqual(s.slots[1].sequence, 0); XCTAssertTrue(s.slots[1].entries.allSatisfy { $0 == nil })
    }

    func testASkippedReportNeverEntersTheSnapshotAndAGapStillGivesTheLatestState() throws {
        var snaps = [gkc_snap](repeating: gkc_snap(), count: 2)
        var d = gkc_dedupe(); gkc_dedupe_reset(&d)
        var m = gkc_masks(); gkc_masks_set(&m, 2, touchMask); gkc_dedupe_set_masks(&d, &m)
        var pushedSeqs: [UInt64] = []
        // the driver's order: dedupe, then snapshot, then push
        func feed(_ r: [UInt8]) {
            if gkc_dedupe_decide(&d, r, UInt32(r.count)) == 1 { pushedSeqs.append(gkc_snap_record(&snaps[0], UInt32(r[0]), r, UInt32(r.count), UInt64(pushedSeqs.count) * 10)) }
        }
        feed(touch(fingers: 1, counter: 1))                  // pushed, seq 1
        feed(touch(fingers: 1, counter: 2))                  // skipped: not in the snapshot, no sequence used
        feed([1, 0x04] + [UInt8](repeating: 0, count: 15))   // key list, pushed, seq 2
        feed(touch(fingers: 2, counter: 3))                  // pushed, seq 3
        feed(touch(fingers: 2, counter: 4))                  // skipped
        feed(touch(fingers: 0, counter: 5))                  // pushed, seq 4
        XCTAssertEqual(pushedSeqs, [1, 2, 3, 4], "a skipped report takes no sequence number")
        // an engine that only saw seq 1 and then 4 has a gap; the snapshot gives it every ID's latest state
        let s = try snapshot(snaps)
        XCTAssertEqual(s.slots[0].sequence, 4)
        XCTAssertEqual(s.slots[0].entries[2]?.sequence, 4); XCTAssertEqual(s.slots[0].entries[2]?.payload, Array(touch(fingers: 0, counter: 5)))
        XCTAssertEqual(s.slots[0].entries[1]?.sequence, 2); XCTAssertEqual(s.slots[0].entries[1]?.payload.first, 1)
        XCTAssertNotEqual(s.slots[0].entries[2]?.payload, Array(touch(fingers: 2, counter: 4)), "the skipped report is not what the snapshot holds")
    }

    func testAReportIDFromEightUpTakesASequenceButHasNoEntry() throws {
        var snaps = [gkc_snap()]
        XCTAssertEqual(gkc_snap_record(&snaps[0], 9, [9, 1, 2], 3, 5), 1)
        let s = try snapshot(snaps)
        XCTAssertEqual(s.slots[0].sequence, 1); XCTAssertTrue(s.slots[0].entries.allSatisfy { $0 == nil })
    }

    func testClearingForgetsTheEntriesButKeepsTheSequence() throws {
        var snaps = [gkc_snap()]
        _ = gkc_snap_record(&snaps[0], 1, [1, 2], 2, 5); _ = gkc_snap_record(&snaps[0], 3, [3, 4], 2, 6)
        gkc_snap_clear(&snaps[0])
        let s = try snapshot(snaps)
        XCTAssertEqual(s.slots[0].sequence, 2, "never reset while the process lives"); XCTAssertTrue(s.slots[0].entries.allSatisfy { $0 == nil })
        XCTAssertEqual(gkc_snap_record(&snaps[0], 1, [1, 9], 2, 7), 3)
    }

    func testAnEntryTheWriterIsInsideOfIsLeftEmptyAndCounted() throws {
        var snaps = [gkc_snap()]
        _ = gkc_snap_record(&snaps[0], 1, [1, 2, 3], 3, 5)
        snaps[0].e.1.lock |= 1                                            // the writer is inside entry 1 (a seqlock count that is odd)
        var out = [UInt8](repeating: 0, count: KeysProbeProtocol.Snap.size - KeysProbeProtocol.Snap.slotSize)
        let torn = snaps.withUnsafeBufferPointer { gkc_snap_pack($0.baseAddress, 1, 1, &out) }
        XCTAssertEqual(torn, 1)
        XCTAssertEqual(KeysSnapshot(bytes: out)?.torn, 1)
        XCTAssertNil(KeysSnapshot(bytes: out)?.slots[0].entries[1])
    }

    // MARK: The read-error rule (D4)

    private func outcome(_ status: UInt32, own: Bool = false, powered: Bool = true, run: UInt32 = 0) -> (action: UInt32, run: UInt32) {
        var next: UInt32 = 99
        let a = gkc_read_outcome(Int32(bitPattern: status), own ? 1 : 0, powered ? 1 : 0, run, &next)
        return (a, next)
    }

    func testTheIOReturnNumbersAreIOReturnH() throws {
        XCTAssertEqual(UInt32(GKC_IORETURN_NO_DEVICE), 0xE000_02C0); XCTAssertEqual(UInt32(GKC_IORETURN_OFFLINE), 0xE000_02D7)
        XCTAssertEqual(UInt32(GKC_IORETURN_NOT_READY), 0xE000_02D8); XCTAssertEqual(UInt32(GKC_IORETURN_ABORTED), 0xE000_02EB)
        XCTAssertEqual(UInt32(GKC_IORETURN_NOT_RESPONDING), 0xE000_02ED)
        // and against the DriverKit SDK's own header when this Mac has it (sys_iokit | sub_iokit_common | code)
        let sdk = "/Applications/Xcode.app/Contents/Developer/Platforms/DriverKit.platform/Developer/SDKs/DriverKit.sdk/System/DriverKit/System/Library/Frameworks/DriverKit.framework/Headers/IOReturn.h"
        guard let text = try? String(contentsOfFile: sdk, encoding: .utf8) else { return }
        for (name, want) in [("kIOReturnNoDevice", 0x2c0), ("kIOReturnOffline", 0x2d7), ("kIOReturnNotReady", 0x2d8), ("kIOReturnAborted", 0x2eb), ("kIOReturnNotResponding", 0x2ed)] {
            let line = try XCTUnwrap(text.split(separator: "\n").first { $0.hasPrefix("#define \(name) ") }, name)
            XCTAssertTrue(line.contains("iokit_common_err(0x\(String(want, radix: 16)))"), String(line))
        }
        XCTAssertEqual(KeysProbeProtocol.ioReturnWords(Int32(bitPattern: 0xE000_02EB)), "aborted")
        XCTAssertEqual(KeysProbeProtocol.ioReturnWords(Int32(bitPattern: 0xE000_02D8)), "not ready")
    }

    func testSuccessResubmitsAndEndsTheRun() {
        XCTAssertEqual(outcome(0, run: 5).action, UInt32(GKC_READ_RESUBMIT)); XCTAssertEqual(outcome(0, run: 5).run, 0)
        XCTAssertEqual(outcome(0, powered: false, run: 3).action, UInt32(GKC_READ_RESUBMIT), "a good read is a good read")
    }

    func testAReadTheDriversOwnStopEndedDoesNothing() {
        for status in [0, UInt32(GKC_IORETURN_ABORTED), 0xE000_02BC] {
            let r = outcome(status, own: true, run: 4)
            XCTAssertEqual(r.action, UInt32(GKC_READ_NONE)); XCTAssertEqual(r.run, 4, "the run is left as it was")
        }
    }

    func testTheLinkOrThePowerGoingAwayCutsTheReadAndIsNeverAFault() {
        for status in [GKC_IORETURN_ABORTED, GKC_IORETURN_NOT_RESPONDING, GKC_IORETURN_NO_DEVICE, GKC_IORETURN_NOT_READY, GKC_IORETURN_OFFLINE] {
            let r = outcome(UInt32(status), run: 2)
            XCTAssertEqual(r.action, UInt32(GKC_READ_CUT), String(status, radix: 16)); XCTAssertEqual(r.run, 2, "a cut read does not count toward a stall")
            XCTAssertEqual(gkc_status_is_link_gone(Int32(bitPattern: UInt32(status))), 1)
        }
        // any error while not powered is cut, even one that would otherwise be retried
        XCTAssertEqual(outcome(0xE000_02BC, powered: false, run: 7).action, UInt32(GKC_READ_CUT))
        XCTAssertEqual(outcome(0xE000_02BC, powered: false, run: 7).run, 7)
        XCTAssertEqual(gkc_status_is_link_gone(Int32(bitPattern: 0xE000_02BC)), 0)
    }

    func testAnyOtherErrorIsRetriedEightInARowThenStalls() {
        var run: UInt32 = 0
        var actions: [UInt32] = []
        for _ in 0..<8 { let r = outcome(0xE000_02BC, run: run); actions.append(r.action); run = r.run }
        XCTAssertEqual(actions, Array(repeating: UInt32(GKC_READ_RETRY), count: 7) + [UInt32(GKC_READ_STALL)], "the 8th error in a row stalls")
        XCTAssertEqual(run, 8); XCTAssertEqual(UInt32(GK_MAX_CONSECUTIVE_ERRORS), 8)
    }

    func testASuccessResetsTheRunAndCutReadsDoNotAddToIt() {
        var run: UInt32 = 0
        for _ in 0..<7 { run = outcome(0xE000_02BC, run: run).run }
        XCTAssertEqual(run, 7)
        run = outcome(0xE000_02EB, run: run).run                                // a cut read between: the run stays
        XCTAssertEqual(run, 7)
        run = outcome(0, run: run).run
        XCTAssertEqual(run, 0)
        XCTAssertEqual(outcome(0xE000_02BC, run: run).action, UInt32(GKC_READ_RETRY), "seven more would be needed")
    }

    /// K2f: the driver judges a submit that failed (AsyncIO refused) with the same rule as a read that failed, so a failed resubmit goes into the same run.
    func testAFailedSubmitIsJudgedLikeAFailedReadAndStallsAfterEightInARowAcrossBoth() {
        let noMemory: UInt32 = 0xE000_02BD, busy: UInt32 = 0xE000_02D5     // submit refusals that are not "the link went away"
        XCTAssertEqual(gkc_status_is_link_gone(Int32(bitPattern: noMemory)), 0); XCTAssertEqual(gkc_status_is_link_gone(Int32(bitPattern: busy)), 0)
        var run: UInt32 = 0
        var last: UInt32 = 0
        // reads that failed and submits that failed share one run
        for i in 0..<8 {
            let r = outcome(i % 2 == 0 ? 0xE000_02BC : noMemory, run: run); last = r.action; run = r.run
        }
        XCTAssertEqual(run, 8); XCTAssertEqual(last, UInt32(GKC_READ_STALL))
        // a submit refused because the link or the power went away is cut (never a fault); one refused during the driver's own Stop is nothing
        XCTAssertEqual(outcome(UInt32(GKC_IORETURN_NO_DEVICE), run: 3).action, UInt32(GKC_READ_CUT))
        XCTAssertEqual(outcome(UInt32(GKC_IORETURN_NOT_READY), run: 3).run, 3)
        XCTAssertEqual(outcome(noMemory, powered: false, run: 3).action, UInt32(GKC_READ_CUT))
        XCTAssertEqual(outcome(noMemory, own: true, run: 3).action, UInt32(GKC_READ_NONE))
        // a good read after a stall is a success: the run goes to 0 (the driver clears `stalled` on it)
        XCTAssertEqual(outcome(0, run: 8).action, UInt32(GKC_READ_RESUBMIT)); XCTAssertEqual(outcome(0, run: 8).run, 0)
    }

    // MARK: The files

    func testTheCoreIsPlainCAndCompiledIntoTheDextAndTheTests() throws {
        let root = ListenFixtures.repoRoot
        let c = try String(contentsOf: root.appendingPathComponent("Dext/GDHubVirtualHID/Core/GDHubKeysCore.c"), encoding: .utf8)
        for line in c.split(separator: "\n") where line.hasPrefix("#include") { XCTAssertEqual(line, "#include \"GDHubKeysCore.h\"", "no libc header in the core") }
        for banned in ["memcpy", "memset", "malloc", "free(", "printf", "os_log", "IOLock", "mach_absolute_time", "clock_gettime", "getrusage"] {
            XCTAssertFalse(c.contains(banned), banned)
        }
        let h = try String(contentsOf: root.appendingPathComponent("Dext/GDHubVirtualHID/Core/GDHubDextCore.h"), encoding: .utf8)
        XCTAssertTrue(h.contains("#include \"GDHubKeysCore.h\""), "the umbrella header SwiftPM exposes to the tests")
    }
}
