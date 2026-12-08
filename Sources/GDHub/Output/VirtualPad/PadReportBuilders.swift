import Foundation

/// One input report: its ID and the bytes to post (ID byte first when the descriptor uses IDs).
struct PadReport: Equatable {
    var id: UInt8
    var bytes: [UInt8]
}

/// Pure builders from `PadState` to input reports (design §4.3). D3 has the compact 16-byte Xbox report only.
enum PadReportBuilders {
    private static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(max(v, lo), hi) }

    /// Stick axis → u16, centre 0x8000: `u16(v) = ((clamp(v, -1, 1) + 1) * 32767.5)` rounded half away from zero.
    static func axis16(_ v: Double) -> UInt16 {
        UInt16(((clamp(v, -1, 1) + 1) * 32767.5).rounded(.toNearestOrAwayFromZero))
    }

    /// Trigger 0...1 → 10 bits.
    static func trigger10(_ t: Double) -> UInt16 {
        UInt16((clamp(t, 0, 1) * 1023).rounded(.toNearestOrAwayFromZero))
    }

    /// 0 none, 1 N, 2 NE, 3 E, 4 SE, 5 S, 6 SW, 7 W, 8 NW; opposite directions cancel.
    static func hat(_ b: PadButtons) -> UInt8 {
        var dx = 0, dy = 0
        if b.contains(.dpadRight) { dx += 1 }
        if b.contains(.dpadLeft) { dx -= 1 }
        if b.contains(.dpadUp) { dy += 1 }
        if b.contains(.dpadDown) { dy -= 1 }
        switch (dx, dy) {
        case (0, 1): return 1
        case (1, 1): return 2
        case (1, 0): return 3
        case (1, -1): return 4
        case (0, -1): return 5
        case (-1, -1): return 6
        case (-1, 0): return 7
        case (-1, 1): return 8
        default: return 0
        }
    }

    /// `xbox-bt16` / `xbox-bt16-02e0`: report 0x01 (16 B) and report 0x02 (2 B, Guide).
    static func xboxBT16(_ s: PadState) -> [PadReport] {
        var r = [UInt8](repeating: 0, count: 16)
        r[0] = 0x01
        func put(_ at: Int, _ v: UInt16) { r[at] = UInt8(v & 0xFF); r[at + 1] = UInt8(v >> 8) }
        put(1, axis16(s.lx)); put(3, axis16(-s.ly))
        put(5, axis16(s.rx)); put(7, axis16(-s.ry))
        put(9, trigger10(s.lt)); put(11, trigger10(s.rt))
        r[13] = hat(s.buttons)
        let b = s.buttons
        var b14: UInt8 = 0
        if b.contains(.a) { b14 |= 0x01 }
        if b.contains(.b) { b14 |= 0x02 }
        if b.contains(.x) { b14 |= 0x04 }
        if b.contains(.y) { b14 |= 0x08 }
        if b.contains(.lb) { b14 |= 0x10 }
        if b.contains(.rb) { b14 |= 0x20 }
        // The Xbox pad has no touchpad: its click is View, the nearest button (the receiver itself showed it as Back before "Mobile Settings").
        if b.contains(.view) || b.contains(.touchpad) { b14 |= 0x40 }
        if b.contains(.menu) { b14 |= 0x80 }
        r[14] = b14
        var b15: UInt8 = 0
        if b.contains(.ls) { b15 |= 0x01 }
        if b.contains(.rs) { b15 |= 0x02 }
        r[15] = b15
        return [PadReport(id: 0x01, bytes: r), PadReport(id: 0x02, bytes: [0x02, b.contains(.guide) ? 0x01 : 0x00])]
    }

    /// Stick axis → u8, centre 0x80: 0 → 128, -1 → 0, 1 → 255.
    static func axis8(_ v: Double) -> UInt8 {
        UInt8(((clamp(v, -1, 1) + 1) * 127.5).rounded(.toNearestOrAwayFromZero))
    }

    /// Trigger 0...1 → 8 bits.
    static func trigger8(_ t: Double) -> UInt8 {
        UInt8((clamp(t, 0, 1) * 255).rounded(.toNearestOrAwayFromZero))
    }

    /// The Sony hat: 0 N, 1 NE … 7 NW, 8 none (`hat` counts 0 none, 1 N … 8 NW).
    static func sonyHat(_ b: PadButtons) -> UInt8 {
        let h = hat(b)
        return h == 0 ? 8 : h - 1
    }

    /// One DualSense touch point at byte `at` of a report: `contact` (counter in bits 0...6, bit 7 set while nothing touches), x 12 bits, y 12 bits.
    private static func putTouch(_ r: inout [UInt8], at: Int, _ p: PadTouchPoint?) {
        guard let p else { r[at] = 0x80; return }
        let x = UInt16(min(p.x, 0x0FFF)), y = UInt16(min(p.y, 0x0FFF))
        r[at] = p.id & 0x7F
        r[at + 1] = UInt8(x & 0xFF)
        r[at + 2] = UInt8((x >> 8) & 0x0F) | UInt8((y & 0x0F) << 4)
        r[at + 3] = UInt8(y >> 4)
    }

    /// `dualsense-usb` (docs/plans/ps-pad-identity-plan.md, D2): report 0x01, 64 bytes, as a wired DualSense sends it. The sequence byte (7) and
    /// the timestamps (12-15, 28-31) are left 0: the sink stamps them when it posts. Touch bytes 33 and 37 read "no finger"; 53 and 54 say
    /// battery full on USB power; motion is 0.
    static func dualSenseUSB(_ s: PadState) -> [PadReport] {
        var r = [UInt8](repeating: 0, count: 64)
        let b = s.buttons
        r[0] = 0x01
        r[1] = axis8(s.lx); r[2] = axis8(-s.ly)
        r[3] = axis8(s.rx); r[4] = axis8(-s.ry)
        r[5] = trigger8(s.lt); r[6] = trigger8(s.rt)
        var b8 = sonyHat(b)
        if b.contains(.x) { b8 |= 0x10 }                  // square
        if b.contains(.a) { b8 |= 0x20 }                  // cross
        if b.contains(.b) { b8 |= 0x40 }                  // circle
        if b.contains(.y) { b8 |= 0x80 }                  // triangle
        r[8] = b8
        var b9: UInt8 = 0
        if b.contains(.lb) { b9 |= 0x01 }
        if b.contains(.rb) { b9 |= 0x02 }
        if r[5] > 0 { b9 |= 0x04 }                        // L2 digital
        if r[6] > 0 { b9 |= 0x08 }                        // R2 digital
        if b.contains(.view) { b9 |= 0x10 }               // Create
        if b.contains(.menu) { b9 |= 0x20 }               // Options
        if b.contains(.ls) { b9 |= 0x40 }                 // L3
        if b.contains(.rs) { b9 |= 0x80 }                 // R3
        r[9] = b9
        var b10: UInt8 = b.contains(.guide) ? 0x01 : 0x00 // PS
        if b.contains(.touchpad) { b10 |= 0x02 }          // the touchpad's click; mute (bit 2) stays 0
        r[10] = b10
        // The touchpad (O7c): two touch points of four bytes. Byte 0 is the contact counter (bit 7 set: no finger), then x and y as 12 bits each
        // (x low byte, x high nibble with y's low nibble above it, y high byte). Without a finger a slot reads 0x80 and zeros, as it always did.
        putTouch(&r, at: 33, s.touch.first)
        putTouch(&r, at: 37, s.touch.second)
        r[53] = 0x2A; r[54] = 0x08
        return [PadReport(id: 0x01, bytes: r)]
    }
}
