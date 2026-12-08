import XCTest
@testable import GDHub

/// Where the G-keys come from (docs/plans/omega-plan.md V3.2): numbers derived once from the description's `signals` rows, pinned to page 7
/// usages 0x1E to 0x22, and a decoder built from the real descriptor of the receiver's keyboard interface (report 1 the key list, report 3
/// the factory Consumer keys, report 2 the touch pad).
final class GKeySourcesTests: XCTestCase {
    private let keyboardHex = "scuf-omega/captures/desc_pc_if1_keyboard.hex"
    private var omega: DeviceDescription { DeviceRegistry.all.first { $0.id == "omega" }! }

    func testG1ToG5ArePinnedToKeyboardUsages0x1EToTheFive0x22() {
        let sources = GKeySources.derive(from: omega)
        for g in 1...5 {
            XCTAssertEqual(sources.filter { $0.gKey == g && $0.page == 0x07 }.map(\.usage), [0x1E + g - 1], "g\(g) is the top-row digit \(g)")
        }
    }

    func testG2AndG4AlsoListTheirFactoryConsumerUsages() {
        let sources = GKeySources.derive(from: omega)
        XCTAssertEqual(sources.filter { $0.page == 0x0C }.map { [$0.gKey, $0.usage] }.sorted { $0[0] < $1[0] }, [[2, 0xEA], [4, 0xE9]])
        XCTAssertEqual(sources.count, 7)
    }

    func testTheSourcesAndTheRowNamesNeverDisagree() throws {
        let rows = omega.signalRows(forRole: try XCTUnwrap(omega.engineRead).role)
        for s in GKeySources.derive(from: omega) {
            let name = HIDReportDescriptor.name(ofUsage: s.usage, page: s.page)
            XCTAssertEqual(rows[name]?.control, "g\(s.gKey)", "\(name)")
        }
        XCTAssertEqual(GKeySources.usage(ofRowName: "key 1")?.usage, 0x1E)
        XCTAssertEqual(GKeySources.usage(ofRowName: "key 5")?.usage, 0x22)
        XCTAssertEqual(GKeySources.usage(ofRowName: "consumer 0xea")?.page, 0x0C)
        XCTAssertNil(GKeySources.usage(ofRowName: "A"))
        XCTAssertNil(GKeySources.usage(ofRowName: "Button 1"))
    }

    func testADescriptionWithoutEngineReadHasNoSources() {
        XCTAssertEqual(GKeySources.derive(from: DeviceRegistry.envision), [])
    }

    func testTheGKeyBitsSitOnTheEnvisionsGKeyPlaces() {
        XCTAssertEqual(GKeySources.firstButton, 12)
        for g in 1...5 { XCTAssertEqual(ControlMapping.default.buttons["g\(g)"], .button(11 + g)) }
        XCTAssertEqual(GKeySources.gBit(ofButton: 12), 0)
        XCTAssertEqual(GKeySources.gBit(ofButton: 16), 4)
        XCTAssertNil(GKeySources.gBit(ofButton: 17))
        XCTAssertNil(GKeySources.gBit(ofButton: 11))
    }

    func testTheDescriptionsHashIsTheCapturedDescriptors() throws {
        let hex = ListenFixtures.descriptorHex(keyboardHex)
        var data = Data()
        var i = hex.startIndex
        while i < hex.endIndex { let j = hex.index(i, offsetBy: 2); data.append(UInt8(hex[i..<j], radix: 16)!); i = j }
        XCTAssertEqual(KeyListReader.sha256Hex(data), try XCTUnwrap(omega.engineRead).keyList.descriptorSHA256)
        XCTAssertTrue(KeyListReader.sha256Hex(data).hasPrefix("025aa60f"))
    }

    // MARK: The decoder on the real descriptor

    private func decoder() throws -> KeyListDecoder {
        try XCTUnwrap(KeyListDecoder(descriptor: ListenFixtures.descriptor(keyboardHex), sources: GKeySources.derive(from: omega),
                                     keyListReportID: try XCTUnwrap(omega.engineRead).keyList.reportID))
    }

    private func keyReport(_ keys: [UInt8] = [], modifiers: UInt8 = 0) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 17)
        b[0] = 1; b[1] = modifiers
        for (i, k) in keys.enumerated() { b[2 + i] = k }
        return b
    }

    func testOnlyTheKeyListAndTheConsumerReportCanCarryAGKey() throws {
        let d = try decoder()
        XCTAssertEqual(d.watchedReportIDs, [1, 3], "the touch pad's report 2 is not watched")
        XCTAssertTrue(d.watches(reportID: 1)); XCTAssertTrue(d.watches(reportID: 3))
        XCTAssertFalse(d.watches(reportID: 2)); XCTAssertFalse(d.watches(reportID: 0)); XCTAssertFalse(d.watches(reportID: 200))
    }

    func testEachGKeyIsItsDigitInTheKeyList() throws {
        let d = try decoder()
        XCTAssertEqual(d.gBits(reportID: 1, bytes: keyReport()), 0)
        for g in 0..<5 { XCTAssertEqual(d.gBits(reportID: 1, bytes: keyReport([UInt8(0x1E + g)])), 1 << UInt8(g), "G\(g + 1)") }
        XCTAssertEqual(d.gBits(reportID: 1, bytes: keyReport([0x1F, 0x21])), 0b01010, "two at once, in any slot")
        XCTAssertEqual(d.gBits(reportID: 1, bytes: keyReport([0, 0, 0x22])), 0b10000)
        XCTAssertEqual(d.gBits(reportID: 1, bytes: keyReport([0x04])), 0, "another key is no G-key")
        XCTAssertEqual(d.gBits(reportID: 1, bytes: keyReport([0x1E], modifiers: 0x02)), 1, "a modifier changes nothing")
    }

    func testARolloverReportSaysNothingAboutTheKeys() throws {
        XCTAssertNil(try decoder().gBits(reportID: 1, bytes: keyReport([0x01, 0x01, 0x01])))
    }

    func testTheFactoryConsumerKeysAreG2AndG4() throws {
        let d = try decoder()
        XCTAssertEqual(d.gBits(reportID: 3, bytes: [3, 0x01, 0]), 0b01000, "usage 0xE9 (bit 0) is G4")
        XCTAssertEqual(d.gBits(reportID: 3, bytes: [3, 0x02, 0]), 0b00010, "usage 0xEA (bit 1) is G2")
        XCTAssertEqual(d.gBits(reportID: 3, bytes: [3, 0x03, 0]), 0b01010)
        XCTAssertEqual(d.gBits(reportID: 3, bytes: [3, 0x00, 0]), 0)
    }

    func testAnUnwatchedReportOrALayoutWithoutTheKeyListGivesNoDecoder() throws {
        XCTAssertNil(try decoder().gBits(reportID: 2, bytes: [UInt8](repeating: 0, count: 14)))
        XCTAssertNil(KeyListDecoder(descriptor: ListenFixtures.gamepad, sources: GKeySources.derive(from: omega), keyListReportID: 1),
                     "a descriptor that carries none of the usages is not the keyboard interface")
        XCTAssertNil(KeyListDecoder(descriptor: ListenFixtures.descriptor(keyboardHex), sources: GKeySources.derive(from: omega), keyListReportID: 2))
    }
}
