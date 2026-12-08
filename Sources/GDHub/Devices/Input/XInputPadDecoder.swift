import Foundation

// The Xbox-protocol ("XInput") input packet of a game pad whose receiver is in its PC position, as GDHub's canonical frame
// (docs/plans/omega-plan.md V3.2). Pure and engine-safe: it allocates nothing and logs nothing, so the engine's reader can decode in place
// from the USB buffer. It names no device: the packet is the Xbox 360 controller protocol's, as published.
//
//   byte 0   message type, 0x00 = input          byte 1   length of the message, 0x14 (20)
//   byte 2   bit 0 D-pad up, 1 down, 2 left, 3 right, 4 Start, 5 Back, 6 left stick click, 7 right stick click
//   byte 3   bit 0 LB, 1 RB, 2 Guide, 3 (unused), 4 A, 5 B, 6 X, 7 Y
//   byte 4   left trigger, byte 5 right trigger (0...255)
//   bytes 6-13   left stick X, Y and right stick X, Y: int16 little-endian, up is positive
//
// A packet whose type or length byte differs, or that is shorter than 20 bytes, is refused (the caller counts it, and it never feeds
// presence). Buttons 12-16 (G1-G5) are not in this packet: they come from the receiver's keyboard interface (`KeyListReader`).

/// What the decoder makes of one packet.
enum XInputPadDecoder {
    static let messageType: UInt8 = 0x00
    static let messageLength: UInt8 = 0x14
    static let minimumPacketBytes = 20

    /// One of the packet's button bits and the canonical button (1...19) it becomes.
    struct ButtonBit: Equatable {
        /// Byte of the packet (2 or 3) and bit within it.
        let byte: Int
        let bit: Int
        /// The protocol's own word for the bit (the same words as `HIDReportDescriptor.xinputButtons`).
        let name: String
        /// The canonical frame's button number, 1-based.
        let button: Int
    }

    /// Canonical buttons 1-11 (`ControlMapping.default`'s a, b, x, y, lb, rb, view, menu, l3, r3, start): A B X Y, LB RB, Back Start,
    /// LS RS, Guide.
    static let buttonBits: [ButtonBit] = [
        ButtonBit(byte: 3, bit: 4, name: "A", button: 1),
        ButtonBit(byte: 3, bit: 5, name: "B", button: 2),
        ButtonBit(byte: 3, bit: 6, name: "X", button: 3),
        ButtonBit(byte: 3, bit: 7, name: "Y", button: 4),
        ButtonBit(byte: 3, bit: 0, name: "LB", button: 5),
        ButtonBit(byte: 3, bit: 1, name: "RB", button: 6),
        ButtonBit(byte: 2, bit: 5, name: "Back", button: 7),
        ButtonBit(byte: 2, bit: 4, name: "Start", button: 8),
        ButtonBit(byte: 2, bit: 6, name: "LS", button: 9),
        ButtonBit(byte: 2, bit: 7, name: "RS", button: 10),
        ButtonBit(byte: 3, bit: 2, name: "Guide", button: 11),
    ]

    /// The four D-pad bits of byte 2.
    static let dpadUp = 0, dpadDown = 1, dpadLeft = 2, dpadRight = 3

    /// The packet as a canonical frame (buttons 1-11, hat, triggers, sticks; G-keys, Profile and the extra bits clear), or nil when it is
    /// not one this decoder reads.
    static func decode(_ p: UnsafeBufferPointer<UInt8>) -> GamepadFrame? {
        guard p.count >= minimumPacketBytes, p[0] == messageType, p[1] == messageLength else { return nil }
        var f = GamepadFrame()
        let b2 = p[2], b3 = p[3]
        var buttons: UInt32 = 0
        for e in buttonBits {
            let v = e.byte == 2 ? b2 : b3
            if v & (1 << UInt8(e.bit)) != 0 { buttons |= 1 << UInt32(e.button - 1) }
        }
        f.buttons = buttons
        f.hat = hat(up: b2 & 0x01 != 0, down: b2 & 0x02 != 0, left: b2 & 0x04 != 0, right: b2 & 0x08 != 0)
        f.lt = trigger(p[4])
        f.rt = trigger(p[5])
        f.x = axis(p[6], p[7], negated: false)
        f.y = axis(p[8], p[9], negated: true)           // XInput is up-positive; the frame is down-positive
        f.z = axis(p[10], p[11], negated: false)
        f.rz = axis(p[12], p[13], negated: true)
        return f
    }

    /// A 64-bit FNV-1a of the packet's 20 bytes: two packets with the same bytes have the same fingerprint (and a differing byte
    /// changes it), so a stream that repeats is told without keeping the bytes. Allocation-free. The caller has checked the length.
    @inline(__always)
    static func fingerprint(_ p: UnsafeBufferPointer<UInt8>) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for i in 0..<minimumPacketBytes { h = (h ^ UInt64(p[i])) &* 0x100000001b3 }
        return h
    }

    static func decode(_ bytes: [UInt8]) -> GamepadFrame? {
        bytes.withUnsafeBufferPointer { decode($0) }
    }

    /// 0...255 to 0...1023: `(v << 2) | (v >> 6)`, so 255 reaches 1023.
    @inline(__always)
    static func trigger(_ v: UInt8) -> UInt16 { UInt16(v) << 2 | UInt16(v) >> 6 }

    /// An int16 little-endian axis; -32768 becomes -32767 (before a negation, so the result never overflows).
    @inline(__always)
    static func axis(_ lo: UInt8, _ hi: UInt8, negated: Bool) -> Int16 {
        let v = Int16(bitPattern: UInt16(lo) | UInt16(hi) << 8)
        let clamped = v == Int16.min ? Int16.min + 1 : v
        return negated ? -clamped : clamped
    }

    /// 0 N, 1 NE ... 7 NW, 8 none, from the four D-pad bits. Opposite bits together (up and down, or left and right) leave that axis at none.
    @inline(__always)
    static func hat(up: Bool, down: Bool, left: Bool, right: Bool) -> UInt8 {
        let v = (up ? 1 : 0) - (down ? 1 : 0)
        let h = (right ? 1 : 0) - (left ? 1 : 0)
        switch (v, h) {
        case (1, 0): return 0
        case (1, 1): return 1
        case (0, 1): return 2
        case (-1, 1): return 3
        case (-1, 0): return 4
        case (-1, -1): return 5
        case (0, -1): return 6
        case (1, -1): return 7
        default: return 8
        }
    }
}
