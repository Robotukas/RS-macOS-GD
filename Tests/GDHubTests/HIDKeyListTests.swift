import XCTest
@testable import GDHub

/// A list of usages (an HID array item: the key slots of a keyboard report) is press-class: what is down is the set of usages in the
/// slots, a key that moves to another slot is no change, and an error code (rollover) says nothing. Decoded on the real descriptor of the
/// Omega receiver's keyboard interface in the PC position (`scuf-omega/captures/desc_pc_if1_keyboard.hex`: report id 1, a modifier byte,
/// fifteen key slots). The reports are synthetic.
final class HIDKeyListTests: XCTestCase {
    private typealias F = ListenFixtures
    private let keyboard = F.descriptor("scuf-omega/captures/desc_pc_if1_keyboard.hex")

    /// Report id 1: the id, the modifier byte, then fifteen key slots (`slots` fills from the first).
    private func report(modifiers: UInt8 = 0, _ slots: [UInt8] = []) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 17)
        b[0] = 1
        b[1] = modifiers
        for (i, v) in slots.enumerated() { b[2 + i] = v }
        return b
    }

    private func texts(_ old: [UInt8], _ new: [UInt8], noise: [UInt8]? = nil) -> [String] {
        keyboard.pressChanges(reportID: 1, old: old, new: new, noise: noise).map(\.text)
    }

    func testTheKeySlotsAreAListAndPressClass() throws {
        let l = try XCTUnwrap(keyboard.layout(forReport: 1))
        let list = try XCTUnwrap(l.fields.first { $0.isList })
        XCTAssertEqual(list.bitOffset, 16)
        XCTAssertEqual(list.bitSize, 8)
        XCTAssertEqual(list.count, 15)
        XCTAssertEqual(list.bitClass, .press)
        XCTAssertEqual(list.listBytesText, "bytes 2–16")
        XCTAssertEqual(Array(l.pressMask[2...16]), [UInt8](repeating: 0xFF, count: 15), "the key slots join the press mask")
        XCTAssertEqual(l.pressMask[1], 0xFF, "and so do the modifiers")
        XCTAssertEqual(l.analogMask, [UInt8](repeating: 0, count: 17), "nothing of the report is analogue")
        XCTAssertFalse(l.fields.filter { !$0.isList }.contains { $0.isList })
    }

    func testAKeyGoingDownAndUpIsOneChangeEach() throws {
        let zero = report()
        let down = report([0x1E])
        XCTAssertEqual(texts(zero, down), ["key list bytes 2–16 (key 1) off → on"])
        XCTAssertEqual(texts(down, zero), ["key list bytes 2–16 (key 1) on → off"])
        let c = try XCTUnwrap(keyboard.pressChanges(reportID: 1, old: zero, new: down).first)
        XCTAssertEqual([c.byte, c.bit, c.width], [2, 0, 8])
        XCTAssertEqual(c.name, "key 1")
        XCTAssertTrue(c.down)
        XCTAssertFalse(try XCTUnwrap(keyboard.pressChanges(reportID: 1, old: down, new: zero).first).down)
    }

    func testAKeyThatMovesToAnotherSlotIsNoChange() {
        XCTAssertEqual(texts(report([0x1E, 0x1F]), report([0x1F])), ["key list bytes 2–16 (key 1) on → off"])
        XCTAssertEqual(texts(report([0x1F, 0x1E]), report([0x1E, 0x1F])), [], "the same set in another order")
        XCTAssertEqual(texts(report([0x1E]), report([0, 0x1E])), [])
    }

    func testTwoKeysAtOnceAreTwoChangesAndAReleaseComesBeforeAPress() {
        XCTAssertEqual(texts(report(), report([0x1E, 0x27])),
                       ["key list bytes 2–16 (key 1) off → on", "key list bytes 2–16 (key 0) off → on"])
        XCTAssertEqual(texts(report([0x1E]), report([0x1F])),
                       ["key list bytes 2–16 (key 1) on → off", "key list bytes 2–16 (key 2) off → on"])
    }

    func testARolloverReportSaysNothing() {
        XCTAssertEqual(texts(report(), report([0x01, 0x01, 0x01])), [])
        XCTAssertEqual(texts(report([0x1E]), report([0x01, 0x01])), [])
        XCTAssertEqual(texts(report([0x01]), report([0x1E])), [], "nor does the report after it compare with one")
        XCTAssertFalse(keyboard.holdsPress(reportID: 1, bytes: report([0x01, 0x01])))
    }

    func testAModifierIsNamedInWords() {
        XCTAssertEqual(keyboard.pressChanges(reportID: 1, old: report(), new: report(modifiers: 0x02)).map(\.name), ["key Left Shift"])
        XCTAssertEqual(keyboard.pressChanges(reportID: 1, old: report(), new: report(modifiers: 0x80)).map(\.name), ["key Right Command"])
        XCTAssertEqual(texts(report(), report(modifiers: 0x01)), ["byte 1 bit 0 (key Left Control) off → on"])
    }

    func testAKeyDownHoldsAPress() {
        XCTAssertFalse(keyboard.holdsPress(reportID: 1, bytes: report()))
        XCTAssertTrue(keyboard.holdsPress(reportID: 1, bytes: report([0x1E])))
        XCTAssertTrue(keyboard.holdsPress(reportID: 1, bytes: report([0, 0, 0x22])), "in any slot")
        XCTAssertTrue(keyboard.holdsPress(reportID: 1, bytes: report(modifiers: 0x02)))
    }

    func testASlotWhoseBitsAreAllNoiseIsIgnored() {
        var noise = [UInt8](repeating: 0, count: 17)
        noise[2] = 0x1E
        XCTAssertEqual(texts(report(), report([0x1E]), noise: noise), [])
        XCTAssertFalse(keyboard.holdsPress(reportID: 1, bytes: report([0x1E]), noise: noise))
        XCTAssertEqual(texts(report(), report([0x1F]), noise: noise), ["key list bytes 2–16 (key 2) off → on"], "a value with a live bit still counts")
    }

    func testTheLayoutValuesOutsideTheRangeAreEmpty() throws {
        let list = try XCTUnwrap(keyboard.layout(forReport: 1)?.fields.first { $0.isList })
        XCTAssertEqual(list.listUsage(ofValue: 0x1E), 0x1E)
        XCTAssertNil(list.listUsage(ofValue: 0))
        XCTAssertNil(list.listUsage(ofValue: 0x8C), "past the last usage")
        XCTAssertNil(list.listUsage(ofValue: 0xFF))
        XCTAssertNil(list.listUsage(ofValue: -1))
    }

    func testTheKeyboardPageWords() {
        let n = HIDReportDescriptor.keyboardName
        XCTAssertEqual([n(0x04), n(0x1D)], ["key A", "key Z"])
        XCTAssertEqual([n(0x1E), n(0x26), n(0x27)], ["key 1", "key 9", "key 0"])
        XCTAssertEqual([n(0x28), n(0x29), n(0x2A), n(0x2B), n(0x2C)], ["key Return", "key Escape", "key Delete", "key Tab", "key Space"])
        XCTAssertEqual([n(0x3A), n(0x45), n(0x68), n(0x73)], ["key F1", "key F12", "key F13", "key F24"])
        XCTAssertEqual([n(0x59), n(0x61), n(0x62)], ["keypad 1", "keypad 9", "keypad 0"])
        XCTAssertEqual((0xE0...0xE7).map(n), ["key Left Control", "key Left Shift", "key Left Option", "key Left Command",
                                              "key Right Control", "key Right Shift", "key Right Option", "key Right Command"])
        XCTAssertEqual([n(0x1F + 0x100 - 0x100 + 0x00), n(0x8B)], ["key 2", "keyboard 0x8b"])
        XCTAssertEqual(n(0x01), "keyboard 0x1")
        XCTAssertEqual(HIDReportDescriptor.name(ofUsage: 0xEA, page: 0x0C), "consumer 0xea")
    }

    func testAConsumerListIsNamedLikeAConsumerBitmap() throws {
        // A consumer page array: report id 4, two one-byte slots, usages 0x00...0xFF in order.
        let d = HIDReportDescriptor.parse([0x05, 0x0C, 0x09, 0x01, 0xA1, 0x01, 0x85, 0x04, 0x19, 0x00, 0x2A, 0xFF, 0x00, 0x15, 0x00,
                                           0x26, 0xFF, 0x00, 0x75, 0x08, 0x95, 0x02, 0x81, 0x00, 0xC0])
        let list = try XCTUnwrap(d.layout(forReport: 4)?.fields.first)
        XCTAssertTrue(list.isList)
        let c = d.pressChanges(reportID: 4, old: [4, 0, 0], new: [4, 0xE9, 0])
        XCTAssertEqual(c.map(\.name), ["consumer 0xe9"])
        XCTAssertEqual(c.map(\.text), ["consumer list bytes 1–2 (consumer 0xe9) off → on"])
    }

    func testAOneBitArrayAndAVariableFieldAreNotLists() {
        let f = HIDField(reportID: 0, bitOffset: 0, bitSize: 1, count: 8, usagePage: 9, usages: Array(1...8), logicalMin: 0, logicalMax: 1, flags: 0x00)
        XCTAssertFalse(f.isList)
        let v = HIDField(reportID: 0, bitOffset: 0, bitSize: 8, count: 2, usagePage: 1, usages: [0x30], logicalMin: 0, logicalMax: 255, flags: 0x02)
        XCTAssertFalse(v.isList)
        XCTAssertEqual(v.bitClass, .analog)
    }
}
