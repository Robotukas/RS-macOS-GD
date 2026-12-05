import XCTest
@testable import GDHub

/// `match.usbInterfaces` of a listening template (docs/protocol/developer-mode-files.md, "USB interfaces"): the file format, and which rows carry it.
@MainActor
final class DevUSBInterfaceMatchTests: XCTestCase {
    private func decode(_ json: String) throws -> DevMatch {
        try JSONDecoder().decode(DevMatch.self, from: Data(json.utf8))
    }

    func testDecimalAndHexNumbersAreBothRead() throws {
        let m = try decode(#"{"vendorId":"0x1b1c","productIds":["0x3a2a"],"usbInterfaces":[{"class":255,"subclass":"0x5d","protocol":"1"},{"class":"0xff","subclass":93,"protocol":1}]}"#)
        XCTAssertEqual(m.usbInterfaces, [DevUSBInterfaceMatch(interfaceClass: 255, subClass: 93, interfaceProtocol: 1),
                                         DevUSBInterfaceMatch(interfaceClass: 255, subClass: 93, interfaceProtocol: 1)])
    }

    func testItIsWrittenAsHexAndLeftOutWhenNil() throws {
        let with = DevMatch(vendorId: 0x1b1c, productIds: [0x3a2a], usbInterfaces: [DevUSBInterfaceMatch(interfaceClass: 255, subClass: 93, interfaceProtocol: 1)])
        let text = String(decoding: try JSONEncoder().encode(with), as: UTF8.self)
        XCTAssertTrue(text.contains(#""class":"0xff""#), text)
        XCTAssertTrue(text.contains(#""subclass":"0x5d""#), text)
        XCTAssertTrue(text.contains(#""protocol":"0x01""#), text)
        XCTAssertEqual(try decode(text), with)
        let without = String(decoding: try JSONEncoder().encode(DevMatch(vendorId: 0x1b1c, productIds: [0x3a2a], usagePages: [1])), as: UTF8.self)
        XCTAssertFalse(without.contains("usbInterfaces"), without)
        XCTAssertNil(try decode(without).usbInterfaces)
    }

    func testABadNumberIsRefused() {
        XCTAssertThrowsError(try decode(#"{"vendorId":1,"productIds":[2],"usbInterfaces":[{"class":"zz","subclass":1,"protocol":1}]}"#))
        XCTAssertThrowsError(try decode(#"{"vendorId":1,"productIds":[2],"usbInterfaces":[{"class":255,"subclass":1}]}"#))
    }

    func testEveryOmegaRowListensToTheXboxProtocolInterfaceAndTheEnvisionsRowsAreUntouched() throws {
        let layout = try XCTUnwrap(ControlLayout.loadFromBundle())
        let omega = DevBuiltins.generate(device: DevBuiltins.omegaID, layout: layout)
        XCTAssertEqual(omega.count, 8)
        for t in omega {
            XCTAssertEqual(t.match?.usbInterfaces, [DevUSBInterfaceMatch(interfaceClass: 255, subClass: 93, interfaceProtocol: 1)], t.id)
        }
        let envision = DevBuiltins.generate(layout: layout)
        XCTAssertEqual(envision.count, 24)
        for t in envision { XCTAssertNil(t.match, t.id) }
    }

    func testTheBundledOmegaFilesCarryItAsHex() throws {
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GDHub/Resources")
        let files = try FileManager.default.contentsOfDirectory(atPath: resources.path).filter { $0.hasPrefix("dev-script-omega-") }
        XCTAssertEqual(files.count, 8)
        for f in files {
            let text = try String(contentsOf: resources.appendingPathComponent(f), encoding: .utf8)
            XCTAssertTrue(text.contains("\"usbInterfaces\""), f)
            XCTAssertTrue(text.contains("\"0xff\"") && text.contains("\"0x5d\"") && text.contains("\"0x01\""), f)
        }
    }
}
