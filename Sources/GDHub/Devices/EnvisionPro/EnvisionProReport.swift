import Foundation

/// One decoded input report 0x06 from the Envision Pro receiver.
/// Byte layout: docs/protocol/envision-pro-receiver.md
struct GamepadFrame: Equatable {
    var x: Int16 = 0
    var y: Int16 = 0
    var z: Int16 = 0
    var rz: Int16 = 0
    /// 0...1023
    var lt: UInt16 = 0
    /// 0...1023
    var rt: UInt16 = 0
    /// 0 = N, 1 = NE ... 7 = NW, 8 = centred
    var hat: UInt8 = 8
    /// 19 bits, bit 0 = button 1
    var buttons: UInt32 = 0
    /// 13 "vendor padding" bits that carry physical identity of some inputs
    var extra: UInt16 = 0
    /// The fingers on a touchpad (docs/plans/omega-plan.md, O7c): only a controller whose engine reader has a touchpad sets them (the Omega's);
    /// never part of report 0x06 (`parse` leaves them empty, `rawBytes` does not carry them), so the Envision's frames are what they were.
    var touch = PadTouch.none
    /// The pad outputs the zones of a held TrackPad Shifter press now (docs/plans/omega-plan.md, O7f), one bit for each `PadOutput` in `allCases` order
    /// (`PadOutput.zoneBit`): the engine's own, never part of report 0x06 (`parse` leaves it 0, `rawBytes` does not carry it), so the Envision's frames are
    /// what they were. The pad's mapper adds them to what the mapping sends, as the pad's own outputs (a zone is not a control the mapping can remap).
    var zonePad: UInt32 = 0

    static let idle = GamepadFrame()

    /// Report 0x06 byte 15 bit 0x02: set in every report while the controller is in software mode, clear in its own mode (H3,
    /// docs/plans/controller-tests-plan.md). Byte 15 is bits 24...31 of the button word and `extra` starts at bit 19, so it is
    /// extra bit 6 (the six paddle and SAX keys are bits 0...5).
    static let softwareModeExtraMask: UInt16 = 1 << 6

    /// The controller says it is in software mode (see `softwareModeExtraMask`).
    var softwareModeBit: Bool { extra & Self.softwareModeExtraMask != 0 }

    static let axisNames = ["x", "y", "z", "rz"]
    static let triggerNames = ["lt", "rt"]

    static func parse(_ bytes: [UInt8]) -> GamepadFrame? {
        bytes.withUnsafeBufferPointer { parse($0) }
    }

    /// Parses straight from the IOKit report buffer: no copy, and nothing is kept after it returns.
    static func parse(_ bytes: UnsafeBufferPointer<UInt8>) -> GamepadFrame? {
        guard bytes.count == 16, bytes[0] == 6 else { return nil }
        func s16(_ lo: UInt8, _ hi: UInt8) -> Int16 {
            Int16(bitPattern: UInt16(lo) | UInt16(hi) << 8)
        }
        var f = GamepadFrame()
        f.x = s16(bytes[1], bytes[2])
        f.y = s16(bytes[3], bytes[4])
        f.z = s16(bytes[5], bytes[6])
        f.rz = s16(bytes[7], bytes[8])
        let t = UInt32(bytes[9]) | UInt32(bytes[10]) << 8 | UInt32(bytes[11]) << 16
        f.lt = UInt16(t & 0x3ff)
        f.rt = UInt16((t >> 10) & 0x3ff)
        f.hat = UInt8((t >> 20) & 0xf)
        let btn = UInt32(bytes[12]) | UInt32(bytes[13]) << 8 | UInt32(bytes[14]) << 16 | UInt32(bytes[15]) << 24
        f.buttons = btn & 0x7ffff
        f.extra = UInt16(btn >> 19)
        return f
    }

    /// The 16 bytes of report 0x06 this frame was parsed from (`parse` read back: every bit of the report is a field).
    var rawBytes: [UInt8] {
        var b = [UInt8](repeating: 0, count: 16)
        b[0] = 6
        for (i, v) in [x, y, z, rz].enumerated() {
            let u = UInt16(bitPattern: v)
            b[1 + 2 * i] = UInt8(u & 0xff)
            b[2 + 2 * i] = UInt8(u >> 8)
        }
        let t = UInt32(lt & 0x3ff) | UInt32(rt & 0x3ff) << 10 | UInt32(hat & 0xf) << 20
        b[9] = UInt8(t & 0xff); b[10] = UInt8((t >> 8) & 0xff); b[11] = UInt8((t >> 16) & 0xff)
        let btn = (buttons & 0x7ffff) | UInt32(extra & 0x1fff) << 19
        b[12] = UInt8(btn & 0xff); b[13] = UInt8((btn >> 8) & 0xff); b[14] = UInt8((btn >> 16) & 0xff); b[15] = UInt8(btn >> 24)
        return b
    }

    /// Bytes 9 to 15 of `rawBytes`: triggers, hat, buttons and the extra bits, everything but the sticks.
    var nonStickBytes: [UInt8] { Array(rawBytes[9...]) }

    /// Value of a named int16 axis ("x", "y", "z", "rz").
    func axis(_ name: String) -> Int? {
        switch name {
        case "x": return Int(x)
        case "y": return Int(y)
        case "z": return Int(z)
        case "rz": return Int(rz)
        default: return nil
        }
    }

    /// Value of a named trigger ("lt", "rt"), 0...1023.
    func trigger(_ name: String) -> Int? {
        switch name {
        case "lt": return Int(lt)
        case "rt": return Int(rt)
        default: return nil
        }
    }

    /// Buttons 1...19 are the receiver report's; 20...32 are never in a report (`parse` masks them): a controller the engine reads itself gives its
    /// learned-key controls those (`LearnedKeyPlan.firstButton`).
    func isButtonDown(_ n: Int) -> Bool {
        n >= 1 && n <= 32 && (buttons >> UInt32(n - 1)) & 1 == 1
    }

    /// Events describing what changed from `previous` to `self`.
    func diff(from previous: GamepadFrame) -> [InputEvent] {
        if self == previous { return [] }       // ≈1 kHz of identical reports at rest: no work, no allocation
        var events: [InputEvent] = []
        let changed = buttons ^ previous.buttons
        if changed != 0 {
            for bit in 0..<32 where (changed >> UInt32(bit)) & 1 == 1 {
                if (buttons >> UInt32(bit)) & 1 == 1 {
                    events.append(.buttonDown(bit + 1))
                } else {
                    events.append(.buttonUp(bit + 1))
                }
            }
        }
        if hat != previous.hat { events.append(.hat(hat)) }
        if extra != previous.extra { events.append(.extraBits(extra)) }
        for name in GamepadFrame.axisNames {
            guard let new = axis(name), let old = previous.axis(name) else { continue }
            if abs(new - old) > 2000 { events.append(.axis(name: name, value: new)) }
        }
        for name in GamepadFrame.triggerNames {
            guard let new = trigger(name), let old = previous.trigger(name) else { continue }
            if new - old > 40 { events.append(.trigger(name: name, value: new)) }
        }
        return events
    }
}

enum InputEvent: Equatable {
    case buttonDown(Int)
    case buttonUp(Int)
    case hat(UInt8)
    case extraBits(UInt16)
    case axis(name: String, value: Int)
    case trigger(name: String, value: Int)

    static let hatNames = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]

    var text: String {
        switch self {
        case .buttonDown(let n): return "button \(n) down"
        case .buttonUp(let n): return "button \(n) up"
        case .hat(let h):
            let name = Int(h) < InputEvent.hatNames.count ? InputEvent.hatNames[Int(h)] : "centre"
            return "hat \(h) (\(name))"
        case .extraBits(let e):
            let bits = (0..<13).filter { (e >> UInt16($0)) & 1 == 1 }.map { "\($0)" }.joined(separator: ",")
            return "extra bits \(String(e, radix: 2).leftPadded(to: 13)) [\(bits.isEmpty ? "-" : bits)]"
        case .axis(let name, let value): return "axis \(name) \(value)"
        case .trigger(let name, let value): return "trigger \(name) \(value)"
        }
    }
}

extension String {
    func leftPadded(to width: Int, with pad: Character = "0") -> String {
        count >= width ? self : String(repeating: pad, count: width - count) + self
    }
}
