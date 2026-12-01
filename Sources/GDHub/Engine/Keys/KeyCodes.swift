import Foundation

/// USB HID usage -> what macOS wants in a posted event (docs/plans/output-layer-plan.md 3.2, `KeyCodes`). Pure tables, no framework.
enum KeyCodes {
    /// The macOS virtual key code of a keyboard-page (7) usage, for the British ISO Mac keyboard this app is written for, or nil for a
    /// usage with no key. The two keys that ISO keyboards swap against ANSI:
    /// - HID 53 (Grave, the key left of 1, labelled § on a British keyboard) is `kVK_ISO_Section` (0x0A);
    /// - HID 100 (Non-US Backslash, the extra ISO key next to the left Shift, labelled `) is `kVK_ANSI_Grave` (0x32).
    /// The # key next to Return (HID 50) and the ANSI backslash (HID 49) are both `kVK_ANSI_Backslash` (0x2A). Insert has no Mac key: it
    /// is Help (0x72), what a Mac keyboard sends for that position.
    static func virtualKeyCode(usage: UInt16) -> UInt16? { keyboard[usage] }

    private static let keyboard: [UInt16: UInt16] = {
        var t: [UInt16: UInt16] = [:]
        // A...Z (usages 4...29) by macOS virtual key code, which follows the physical QWERTY positions.
        let letters: [UInt16] = [0x00, 0x0B, 0x08, 0x02, 0x0E, 0x03, 0x05, 0x04, 0x22, 0x26, 0x28, 0x25, 0x2E,
                                 0x2D, 0x1F, 0x23, 0x0C, 0x0F, 0x01, 0x11, 0x20, 0x09, 0x0D, 0x07, 0x10, 0x06]
        for (i, code) in letters.enumerated() { t[UInt16(4 + i)] = code }
        // 1...9, 0 (usages 30...39)
        let digits: [UInt16] = [0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19, 0x1D]
        for (i, code) in digits.enumerated() { t[UInt16(30 + i)] = code }
        let others: [(UInt16, UInt16)] = [
            (40, 0x24), (41, 0x35), (42, 0x33), (43, 0x30), (44, 0x31),      // Return, Esc, Delete, Tab, Space
            (45, 0x1B), (46, 0x18), (47, 0x21), (48, 0x1E), (49, 0x2A), (50, 0x2A),      // - = [ ] \ #
            (51, 0x29), (52, 0x27), (53, 0x0A), (54, 0x2B), (55, 0x2F), (56, 0x2C),      // ; ' § , . /
            (73, 0x72), (74, 0x73), (75, 0x74), (76, 0x75), (77, 0x77), (78, 0x79),      // Insert Home PgUp FwdDel End PgDn
            (79, 0x7C), (80, 0x7B), (81, 0x7D), (82, 0x7E),                              // Right Left Down Up
            (100, 0x32),                                                                 // the ISO extra key
        ]
        for (u, code) in others { t[u] = code }
        let f: [UInt16] = [0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F]      // F1...F12
        for (i, code) in f.enumerated() { t[UInt16(58 + i)] = code }
        let f13: [UInt16] = [0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50]                                  // F13...F19
        for (i, code) in f13.enumerated() { t[UInt16(104 + i)] = code }
        return t
    }()

    /// The key code of the left-hand key of one modifier (a modifier alone is posted as the left one: left and right are not told apart).
    static func modifierKeyCode(_ modifier: KeyModifiers) -> UInt16 {
        switch modifier {
        case .shift: return 0x38
        case .control: return 0x3B
        case .option: return 0x3A
        case .command: return 0x37
        default: return 0
        }
    }

    /// `NX_KEYTYPE_*` of a consumer-page (12) usage: what a keyboard's media key puts in a system-defined event.
    static func mediaKeyType(usage: UInt16) -> Int? {
        switch usage {
        case 0xE9: return 0         // NX_KEYTYPE_SOUND_UP
        case 0xEA: return 1         // NX_KEYTYPE_SOUND_DOWN
        case 0xE2: return 7         // NX_KEYTYPE_MUTE
        case 0xCD: return 16        // NX_KEYTYPE_PLAY
        case 0xB5: return 17        // NX_KEYTYPE_NEXT
        case 0xB6: return 18        // NX_KEYTYPE_PREVIOUS
        default: return nil
        }
    }

    /// The pieces of a media key's system-defined event (NX_SYSDEFINED, subtype `NX_SUBTYPE_AUX_CONTROL_BUTTONS`): what
    /// `NSEvent.otherEvent(with: .systemDefined, ...)` is given by every media-key tap.
    enum Media {
        static let eventType: UInt32 = 14           // NX_SYSDEFINED
        static let subtype: Int64 = 8
        /// `data1 = (key type << 16) | (state << 8)`, state 0xA down, 0xB up.
        static func data1(keyType: Int, down: Bool) -> Int64 { Int64((keyType << 16) | ((down ? 0xA : 0xB) << 8)) }
        static let data2: Int64 = -1
        /// The modifier-flags word the same events carry (0xA00 down, 0xB00 up): the key state again.
        static func flags(down: Bool) -> UInt64 { down ? 0xA00 : 0xB00 }
        /// The `CGEventField` numbers these live in. They are not public constants: found by reading the events `NSEvent` makes
        /// (`MediaKeyEventTests` repeats that on every run, so a macOS that moves them fails a test).
        static let subtypeField: UInt32 = 83
        static let data1Field: UInt32 = 149
        static let data2Field: UInt32 = 150
    }
}
