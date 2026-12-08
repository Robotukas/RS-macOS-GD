import XCTest
@testable import GDHub

/// The Xbox-protocol packet as GDHub's canonical frame (docs/plans/omega-plan.md V3.2): every bit of the table, the stick ends and the
/// negation of Y and RY, the triggers, the hat from four bits, packets that are refused, and that the bit table agrees with the listening
/// decoder's. The packets are synthetic, shaped like the owner's recorded runs (20 bytes, type 0, length 0x14; no identifiers).
final class XInputPadDecoderTests: XCTestCase {
    private func packet(_ edit: (inout [UInt8]) -> Void = { _ in }) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 20)
        b[1] = 0x14
        edit(&b)
        return b
    }

    private func le(_ v: Int16) -> (UInt8, UInt8) { let u = UInt16(bitPattern: v); return (UInt8(u & 0xff), UInt8(u >> 8)) }

    func testTheRestPacketIsTheNeutralFrame() throws {
        let f = try XCTUnwrap(XInputPadDecoder.decode(packet()))
        XCTAssertEqual(f, GamepadFrame.idle)
        XCTAssertEqual(f.hat, 8)
        XCTAssertEqual(f.buttons, 0)
    }

    func testEveryButtonBitLandsOnItsCanonicalButton() throws {
        // Canonical buttons 1-11 are ControlMapping.default's a, b, x, y, lb, rb, view, menu, l3, r3, start.
        let ids = ["a", "b", "x", "y", "lb", "rb", "view", "menu", "l3", "r3", "start"]
        XCTAssertEqual(XInputPadDecoder.buttonBits.count, 11)
        for e in XInputPadDecoder.buttonBits {
            let f = try XCTUnwrap(XInputPadDecoder.decode(packet { $0[e.byte] |= 1 << UInt8(e.bit) }), e.name)
            XCTAssertEqual(f.buttons, 1 << UInt32(e.button - 1), "\(e.name) is button \(e.button) and only that")
            XCTAssertEqual(f.hat, 8, e.name)
            XCTAssertEqual(ControlMapping.default.buttons[ids[e.button - 1]], .button(e.button), "button \(e.button) is \(ids[e.button - 1])'s")
        }
        XCTAssertEqual(Set(XInputPadDecoder.buttonBits.map(\.button)), Set(1...11))
    }

    func testTheBitTableAgreesWithTheListeningDecoder() {
        for e in XInputPadDecoder.buttonBits {
            let index = (e.byte - 2) * 8 + e.bit
            XCTAssertEqual(HIDReportDescriptor.xinputButtons[index], e.name, "byte \(e.byte) bit \(e.bit)")
        }
        let dpad = [XInputPadDecoder.dpadUp, XInputPadDecoder.dpadDown, XInputPadDecoder.dpadLeft, XInputPadDecoder.dpadRight]
        XCTAssertEqual(dpad.map { HIDReportDescriptor.xinputButtons[$0] }, ["D-pad up", "D-pad down", "D-pad left", "D-pad right"])
        // Nothing else of byte 2 and 3 is read: the unused bit and the D-pad bits are not buttons.
        XCTAssertEqual(HIDReportDescriptor.xinputButtons.count, 16)
    }

    func testTheUnusedBitAndTheBytesPastTheFixedPacketNeverMakeAButton() throws {
        let f = try XCTUnwrap(XInputPadDecoder.decode(packet { $0[3] |= 0x08; for i in 14..<20 { $0[i] = 0xff } }))
        XCTAssertEqual(f.buttons, 0)
        XCTAssertEqual(f.extra, 0)
        XCTAssertEqual(f.buttons & (0x1f << 11), 0, "G1-G5 are never in the packet")
        XCTAssertEqual(f.buttons & (1 << 16), 0, "nor Profile")
        XCTAssertEqual(f.buttons >> 17, 0)
    }

    func testSticksAreInt16WithYAndRYNegatedAndTheLowEndClamped() throws {
        var p = packet()
        (p[6], p[7]) = le(1000); (p[8], p[9]) = le(2000); (p[10], p[11]) = le(-3000); (p[12], p[13]) = le(-4000)
        var f = try XCTUnwrap(XInputPadDecoder.decode(p))
        XCTAssertEqual([f.x, f.y, f.z, f.rz], [1000, -2000, -3000, 4000], "Y and RY are negated: the frame is down-positive")
        (p[6], p[7]) = le(.max); (p[8], p[9]) = le(.max); (p[10], p[11]) = le(.max); (p[12], p[13]) = le(.max)
        f = try XCTUnwrap(XInputPadDecoder.decode(p))
        XCTAssertEqual([f.x, f.y, f.z, f.rz], [32767, -32767, 32767, -32767])
        (p[6], p[7]) = le(.min); (p[8], p[9]) = le(.min); (p[10], p[11]) = le(.min); (p[12], p[13]) = le(.min)
        f = try XCTUnwrap(XInputPadDecoder.decode(p))
        XCTAssertEqual([f.x, f.y, f.z, f.rz], [-32767, 32767, -32767, 32767], "-32768 is -32767 before the negation")
    }

    func testTriggersScaleTo1023() throws {
        for (v, expected): (UInt8, UInt16) in [(0, 0), (1, 4), (64, 257), (128, 514), (255, 1023)] {
            let f = try XCTUnwrap(XInputPadDecoder.decode(packet { $0[4] = v; $0[5] = v }))
            XCTAssertEqual([f.lt, f.rt], [expected, expected], "\(v)")
            XCTAssertEqual(expected, UInt16(v) << 2 | UInt16(v) >> 6)
        }
        let f = try XCTUnwrap(XInputPadDecoder.decode(packet { $0[4] = 255 }))
        XCTAssertEqual([f.lt, f.rt], [1023, 0], "each trigger on its own")
    }

    func testTheHatComesFromTheFourDpadBits() throws {
        func hat(_ bits: UInt8) throws -> UInt8 { try XCTUnwrap(XInputPadDecoder.decode(packet { $0[2] = bits })).hat }
        XCTAssertEqual(try hat(0), 8)
        XCTAssertEqual(try hat(0x01), 0, "up is N")
        XCTAssertEqual(try hat(0x09), 1, "up and right is NE")
        XCTAssertEqual(try hat(0x08), 2)
        XCTAssertEqual(try hat(0x0a), 3, "down and right is SE")
        XCTAssertEqual(try hat(0x02), 4)
        XCTAssertEqual(try hat(0x06), 5, "down and left is SW")
        XCTAssertEqual(try hat(0x04), 6)
        XCTAssertEqual(try hat(0x05), 7, "up and left is NW")
    }

    func testOppositeDpadBitsLeaveThatAxisAtNone() throws {
        func hat(_ bits: UInt8) throws -> UInt8 { try XCTUnwrap(XInputPadDecoder.decode(packet { $0[2] = bits })).hat }
        XCTAssertEqual(try hat(0x03), 8, "up and down: nothing")
        XCTAssertEqual(try hat(0x0c), 8, "left and right: nothing")
        XCTAssertEqual(try hat(0x0f), 8, "all four: nothing")
        XCTAssertEqual(try hat(0x07), 6, "up, down and left: left")
        XCTAssertEqual(try hat(0x0d), 0, "up, left and right: up")
        XCTAssertEqual(try hat(0x0b), 4 - 2, "up, down and right: right")
    }

    func testAnotherTypeOrLengthOrAShortPacketIsRefused() {
        XCTAssertNil(XInputPadDecoder.decode(packet { $0[0] = 0x01 }), "another message type")
        XCTAssertNil(XInputPadDecoder.decode(packet { $0[1] = 0x13 }), "another length byte")
        XCTAssertNil(XInputPadDecoder.decode(packet { $0[1] = 0x00 }))
        XCTAssertNil(XInputPadDecoder.decode(Array(packet().prefix(19))), "shorter than 20 bytes")
        XCTAssertNil(XInputPadDecoder.decode([]))
        XCTAssertNotNil(XInputPadDecoder.decode(packet() + [UInt8](repeating: 0, count: 12)), "the endpoint's 32-byte packets are read")
    }

    func testTheFingerprintTellsEqualPacketsAndAnyDifferingByte() {
        let a = packet(), b = packet()
        func fp(_ p: [UInt8]) -> UInt64 { p.withUnsafeBufferPointer { XInputPadDecoder.fingerprint($0) } }
        XCTAssertEqual(fp(a), fp(b))
        for i in 0..<20 {
            var c = packet(); c[i] ^= 0x01
            XCTAssertNotEqual(fp(a), fp(c), "byte \(i)")
        }
    }

    /// The hot path allocates nothing: the decoder works on the buffer it is given and builds a struct. A source scan keeps arrays and
    /// strings out of the buffer overload, the fingerprint and the helpers it calls.
    func testTheHotPathHasNoArrayOrStringInItsSource() throws {
        let url = ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Devices/Input/XInputPadDecoder.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        let from = try XCTUnwrap(text.range(of: "static func decode(_ p: UnsafeBufferPointer<UInt8>)"))
        let to = try XCTUnwrap(text.range(of: "static func decode(_ bytes: [UInt8])"))
        let hot = String(text[from.lowerBound..<to.lowerBound])
        for token in ["Array(", "[UInt8](", ".append(", "String(", "map {", "\"", "Data("] { XCTAssertFalse(hot.contains(token), token) }
        XCTAssertFalse(text.contains("import os"), "no logging in the decoder")
    }
}
