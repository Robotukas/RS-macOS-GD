import XCTest
@testable import GDHub

/// The report-descriptor parser of the listening tool (docs/plans/omega-plan.md §8), checked on three real descriptors from the repository's
/// capture folders and on a few hand-made ones. Pure: nothing is read from a device.
final class HIDReportDescriptorTests: XCTestCase {
    private let pad = ListenFixtures.gamepad

    private func classes(_ l: HIDReportLayout, bits: Range<Int>) -> Set<HIDBitClass> { Set(bits.map { l.bitClass($0) }) }

    // MARK: The game pad interface (report 0x01)

    func testTheGamePadDescriptorHasOneInputReportOf64BytesWithAnIdByte() throws {
        XCTAssertTrue(pad.usesReportIDs)
        XCTAssertEqual(pad.reportIDs, [1])
        let l = try XCTUnwrap(pad.layout(forReport: 1))
        XCTAssertEqual(l.byteCount, 64, "the id byte and 63 bytes of data, as hiddesc.py says")
        XCTAssertEqual(pad.firstDataByte, 1)
        XCTAssertEqual(pad.outputBits[2], 47 * 8)
        XCTAssertEqual(pad.featureBits[3], 47 * 8)
        XCTAssertEqual(pad.featureBits[0xF0], 63 * 8)
        XCTAssertNil(pad.layout(forReport: 9), "a descriptor with ids knows its ids")
    }

    func testTheFieldsOfReport1AreWhereHiddescPyPutsThem() throws {
        let f = try XCTUnwrap(pad.layout(forReport: 1)).fields
        XCTAssertEqual(f.map(\.bitOffset), [8, 56, 64, 68, 82, 96], "six axes, the vendor byte, the hat, the buttons, the vendor bits, the vendor bytes")
        XCTAssertEqual(f.map(\.bitSize), [8, 8, 4, 1, 1, 8])
        XCTAssertEqual(f.map(\.count), [6, 1, 1, 14, 14, 52])
        XCTAssertEqual(f.map(\.usagePage), [0x01, 0xFF00, 0x01, 0x09, 0xFF00, 0xFF00])
        XCTAssertEqual(f[0].usages, [0x30, 0x31, 0x32, 0x35, 0x33, 0x34], "X Y Z Rz Rx Ry")
        XCTAssertEqual(f[3].usages, Array(1...14), "Buttons 1 to 14")
        XCTAssertEqual(f[2].logicalMax, 7)
        XCTAssertTrue(f[2].hasNullState)
        XCTAssertTrue(f[2].isHat)
    }

    func testTheHatIsByte8LowNibbleAndTheButtonsAndVendorBitsFollow() throws {
        let l = try XCTUnwrap(pad.layout(forReport: 1))
        // The hat: byte 8, low nibble.
        XCTAssertEqual(classes(l, bits: 64..<68), [.press])
        // Buttons 1-14: byte 8 bit 4 onward (bits 68...81).
        XCTAssertEqual(classes(l, bits: 68..<82), [.press])
        XCTAssertEqual(l.field(ofBit: 68)?.usagePage, 0x09)
        XCTAssertEqual(l.field(ofBit: 81)?.usagePage, 0x09)
        // The 0x21 bits right after (bits 82...95: byte 10 bit 2 to byte 11 bit 7).
        XCTAssertEqual(classes(l, bits: 82..<96), [.press])
        XCTAssertEqual(l.field(ofBit: 82)?.usagePage, 0xFF00)
        XCTAssertEqual(l.field(ofBit: 82)?.usages.first, 0x21)
        // Bytes 1-7 (sticks, triggers, the vendor byte) and 12-63 are analogue.
        XCTAssertEqual(classes(l, bits: 8..<64), [.analog])
        XCTAssertEqual(classes(l, bits: 96..<512), [.analog])
        // The id byte is not data.
        XCTAssertEqual(classes(l, bits: 0..<8), [.none])
    }

    func testMasksOfAReportMatchTheClasses() throws {
        let l = try XCTUnwrap(pad.layout(forReport: 1))
        XCTAssertEqual(l.pressMask.count, 64)
        XCTAssertEqual(l.pressMask[8], 0xFF, "the hat and the first four buttons")
        XCTAssertEqual(l.pressMask[9], 0xFF)
        XCTAssertEqual(l.pressMask[10], 0xFF, "buttons 13 and 14 (bits 0-1) and the first vendor bits (2-7)")
        XCTAssertEqual(l.pressMask[11], 0xFF)
        XCTAssertEqual(l.pressMask[7], 0, "the vendor byte is analogue")
        XCTAssertEqual(l.pressMask[12], 0)
        XCTAssertEqual(l.analogMask[1...7], [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        XCTAssertEqual(l.analogMask[12...63].allSatisfy { $0 == 0xFF }, true)
        XCTAssertEqual(l.analogMask[8], 0)
    }

    // MARK: The vendor channel (interface 1)

    func testTheVendorChannelIsOneReportWithNoIdOf64BytesAndAllAnalogue() throws {
        let d = ListenFixtures.vendorChannel
        XCTAssertFalse(d.usesReportIDs)
        XCTAssertEqual(d.reportIDs, [0])
        let l = try XCTUnwrap(d.layout(forReport: 0))
        XCTAssertEqual(l.byteCount, 64)
        XCTAssertEqual(d.firstDataByte, 0)
        XCTAssertEqual(classes(l, bits: 0..<512), [.analog])
        XCTAssertEqual(l.fields.count, 1)
        XCTAssertEqual(l.fields[0].usagePage, 0xFF42)
        XCTAssertNotNil(d.layout(forReport: 7), "with no ids the one report answers to any id the callback gives")
        XCTAssertEqual(d.outputBits[0], 512)
    }

    // MARK: The Envision's interface 3

    func testTheEnvisionsInterfaceHasAVendorReportAndAGamePadReport() throws {
        let d = ListenFixtures.envisionInterface3
        XCTAssertEqual(d.reportIDs, [0x06, 0x58])
        let vendor = try XCTUnwrap(d.layout(forReport: 0x58))
        XCTAssertEqual(vendor.byteCount, 64)
        XCTAssertEqual(classes(vendor, bits: 8..<512), [.analog])
        let padReport = try XCTUnwrap(d.layout(forReport: 0x06))
        // 4 x 16-bit axes, 2 x 10-bit triggers, the 4-bit hat (bit 92), 19 buttons, one 13-bit vendor field.
        XCTAssertEqual(padReport.fields.map(\.bitOffset), [8, 72, 92, 96, 115])
        XCTAssertEqual(classes(padReport, bits: 8..<92), [.analog])
        XCTAssertEqual(classes(padReport, bits: 92..<96), [.press], "the hat")
        XCTAssertEqual(classes(padReport, bits: 96..<115), [.press], "19 buttons")
        XCTAssertEqual(classes(padReport, bits: 115..<128), [.analog], "a 13-bit field is multi-bit data")
        XCTAssertEqual(padReport.byteCount, 16, "the report GDHub reads today: 16 bytes with its id")
    }

    // MARK: Naming a change

    func testAPressedButtonIsNamedByByteBitAndDescriptorName() {
        let old = ListenFixtures.idle
        let new = ListenFixtures.report(ListenFixtures.button2)
        let changes = pad.pressChanges(reportID: 1, old: old, new: new)
        XCTAssertEqual(changes.map(\.text), ["byte 8 bit 5 (Button 2) off → on"])
        XCTAssertTrue(changes[0].down)
        XCTAssertEqual(pad.pressChanges(reportID: 1, old: new, new: old).map(\.text), ["byte 8 bit 5 (Button 2) on → off"])
        XCTAssertFalse(pad.pressChanges(reportID: 1, old: new, new: old)[0].down)
    }

    func testTheHatAndAVendorBitAreNamedToo() {
        var hat = ListenFixtures.idle; hat[8] = 0x00
        XCTAssertEqual(pad.pressChanges(reportID: 1, old: ListenFixtures.idle, new: hat).map(\.text), ["byte 8 low nibble (Hat) none → N"])
        hat[8] = 0x03
        XCTAssertEqual(pad.pressChanges(reportID: 1, old: ListenFixtures.idle, new: hat).map(\.text), ["byte 8 low nibble (Hat) none → SE"])
        var vendor = ListenFixtures.idle; vendor[10] |= 0x04          // the first 0x21 bit
        XCTAssertEqual(pad.pressChanges(reportID: 1, old: ListenFixtures.idle, new: vendor).map(\.text), ["byte 10 bit 2 (vendor 0x21 bit 0) off → on"])
        var vendor2 = ListenFixtures.idle; vendor2[11] |= 0x80         // the last one
        XCTAssertEqual(pad.pressChanges(reportID: 1, old: ListenFixtures.idle, new: vendor2).map(\.text), ["byte 11 bit 7 (vendor 0x21 bit 13) off → on"])
    }

    func testMotionBytesAreNotPressChanges() {
        var moved = ListenFixtures.idle
        moved[1] = 0x10; moved[7] = 5; moved[16] = 9; moved[40] = 0xFF
        XCTAssertEqual(pad.pressChanges(reportID: 1, old: ListenFixtures.idle, new: moved), [])
    }

    func testAMaskedBitIsLeftOutAndAnUnmaskedOneStays() {
        var both = ListenFixtures.idle; both[8] |= 0x20; both[9] |= 0x01      // Button 2 and Button 5
        var noise = [UInt8](repeating: 0, count: 64); noise[8] = 0x20
        XCTAssertEqual(pad.pressChanges(reportID: 1, old: ListenFixtures.idle, new: both, noise: noise).map(\.name), ["Button 5"])
        noise[9] = 0x01
        XCTAssertEqual(pad.pressChanges(reportID: 1, old: ListenFixtures.idle, new: both, noise: noise), [])
    }

    func testByteRangesAreWrittenAsRuns() {
        var m = [UInt8](repeating: 0, count: 64)
        for i in 28...31 { m[i] = 1 }
        m[33] = 0x80; m[7] = 1
        XCTAssertEqual(HIDReportDescriptor.byteRangesText(m), "bytes 7, 28–31, 33")
        XCTAssertEqual(HIDReportDescriptor.byteRangesText([0, 0, 1]), "byte 2")
        XCTAssertEqual(HIDReportDescriptor.byteRangesText([0, 0]), "")
    }

    // MARK: Parsing itself

    func testAHandMadeDescriptorWithSomeEverythingParses() throws {
        // Page 1, usage 5, ids; id 7: two 8-bit axes (X, Y), 3 padding bits (constant) and 5 one-bit buttons; output and feature items.
        let hex = "05010905a101850709300931150026ff0075089502810205091901290515002501750195058102950381039502750891029501b102c0"
        let d = try XCTUnwrap(HIDReportDescriptor.parse(hex: hex))
        let l = try XCTUnwrap(d.layout(forReport: 7))
        XCTAssertEqual(l.fields.map(\.bitOffset), [8, 24, 29])
        XCTAssertEqual(classes(l, bits: 8..<24), [.analog])
        XCTAssertEqual(classes(l, bits: 24..<29), [.press])
        XCTAssertEqual(classes(l, bits: 29..<32), [.none], "constant padding is ignored")
        XCTAssertEqual(l.byteCount, 4)
        XCTAssertEqual(d.outputBits[7], 16)
        XCTAssertEqual(d.featureBits[7], 8)
    }

    func testGarbageAndTruncationDoNotCrash() {
        XCTAssertNil(HIDReportDescriptor.parse(hex: ""))
        XCTAssertNil(HIDReportDescriptor.parse(hex: "zz"))
        XCTAssertNil(HIDReportDescriptor.parse(hex: "abc"))
        XCTAssertEqual(HIDReportDescriptor.parse([]).reportIDs, [])
        let digits = ListenFixtures.hexFile("scuf-omega/captures/desc_if0_gamepad.hex").filter { !$0.isWhitespace }
        XCTAssertFalse(digits.isEmpty)
        var raw: [UInt8] = []
        var i = digits.startIndex
        while i < digits.endIndex {
            let j = digits.index(i, offsetBy: 2)
            raw.append(UInt8(digits[i..<j], radix: 16) ?? 0)
            i = j
        }
        for n in 0..<raw.count { _ = HIDReportDescriptor.parse(Array(raw.prefix(n))) }
        _ = HIDReportDescriptor.parse([0xFE, 0x05, 0x01])                 // a long item that runs past the end
        _ = HIDReportDescriptor.parse([0x95])                             // an item cut off after its prefix
    }

    func testValueReadsLeastSignificantBitFirstAndPastTheEndAsZero() {
        XCTAssertEqual(HIDReportDescriptor.value(of: [0b1010_0000, 0b0000_0001], bitOffset: 5, bitSize: 4), 0b1101)
        XCTAssertEqual(HIDReportDescriptor.value(of: [0xFF], bitOffset: 4, bitSize: 8), 0x0F)
    }
}
