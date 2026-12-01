import Foundation

/// The two devices the driver publishes next to the pad (docs/plans/driver-keyboard-mouse-plan.md; driverkit-dext-design §4.7): a keyboard in
/// slot 1 and a mouse in slot 2. Data only. The names, the descriptors and the country code travel in the spec, so changing one needs no new
/// driver build.
enum DriverHIDIdentities {
    /// The keyboard's country code (HID: 32 is UK/ISO). The one place it is named: D8c measures which code makes the keys land where they do
    /// today (ISO or ANSI), and changing it is this line only (an app-only change).
    static let keyboardCountryCode: UInt32 = 32

    static let keyboardSerial = "GDHub-K1"
    static let mouseSerial = "GDHub-P1"
    static let keyboardName = "GDHub Virtual Keyboard"
    static let mouseName = "GDHub Virtual Mouse"

    /// The keyboard (90 bytes): input 0x01 = 31 B (modifier byte, a reserved byte, a 28-byte bitmap of the usages 0x00-0xDF), input 0x02 = 3 B
    /// (one consumer usage), output 0x01 = 2 B (the LEDs, accepted and ignored).
    static let keyboardDescriptor: [UInt8] = [UInt8](hex: """
        05 01 09 06 A1 01 85 01 05 07 19 E0 29 E7 15 00 25 01 75 01 95 08 81 02 95 01 75 08 81 01
        05 07 19 00 29 DF 15 00 25 01 75 01 95 E0 81 02 05 08 19 01 29 05 95 05 75 01 91 02 95 01 75 03 91 01 C0
        05 0C 09 01 A1 01 85 02 15 00 26 FF 03 19 00 2A FF 03 75 10 95 01 81 00 C0
        """)

    /// The mouse (75 bytes): input 0x01 = 8 B (8 buttons, X and Y as relative 16-bit values, the wheel and the horizontal wheel as 8-bit).
    static let mouseDescriptor: [UInt8] = [UInt8](hex: """
        05 01 09 02 A1 01 85 01 09 01 A1 00 05 09 19 01 29 08 15 00 25 01 75 01 95 08 81 02
        05 01 09 30 09 31 16 01 80 26 FF 7F 75 10 95 02 81 06 09 38 15 81 25 7F 75 08 95 01 81 06
        05 0C 0A 38 02 15 81 25 7F 75 08 95 01 81 06 C0 C0
        """)

    /// The keyboard's DeviceSpec (slot 1): `HIDDefaultBehavior`, so macOS treats it as a keyboard.
    static func keyboardSpec(countryCode: UInt32 = keyboardCountryCode) throws -> DeviceSpec {
        let inputs = try HIDReportSizer.inputs(keyboardDescriptor)
        var neutral: [UInt8: [UInt8]] = [:]
        for r in inputs { neutral[r.id] = [r.id] + [UInt8](repeating: 0, count: r.length - 1) }
        var spec = DeviceSpec(slot: .keyboard, flags: DextProtocol.Spec.flagHIDDefaultBehavior,
                              vendorID: 0x1209, productID: 0x4744, versionNumber: 0x0100,
                              transport: "USB", manufacturer: "GDHub", product: keyboardName, serialNumber: keyboardSerial,
                              descriptor: keyboardDescriptor, neutralReports: inputs.map { neutral[$0.id] ?? [] })
        spec.countryCode = countryCode
        spec.primaryUsagePage = 1
        spec.primaryUsage = 6
        return spec
    }

    /// The mouse's DeviceSpec (slot 2).
    static func mouseSpec() throws -> DeviceSpec {
        let inputs = try HIDReportSizer.inputs(mouseDescriptor)
        var neutral: [UInt8: [UInt8]] = [:]
        for r in inputs { neutral[r.id] = [r.id] + [UInt8](repeating: 0, count: r.length - 1) }
        var spec = DeviceSpec(slot: .pointer, flags: DextProtocol.Spec.flagHIDDefaultBehavior,
                              vendorID: 0x1209, productID: 0x4745, versionNumber: 0x0100,
                              transport: "USB", manufacturer: "GDHub", product: mouseName, serialNumber: mouseSerial,
                              descriptor: mouseDescriptor, neutralReports: inputs.map { neutral[$0.id] ?? [] })
        spec.primaryUsagePage = 1
        spec.primaryUsage = 2
        return spec
    }
}

/// The reports of those two devices, built whole (pure functions).
enum DriverHIDReports {
    static let keyboardID: UInt8 = 0x01
    static let mediaID: UInt8 = 0x02
    static let mouseID: UInt8 = 0x01
    static let keyboardLength = 31
    static let mediaLength = 3
    static let mouseLength = 8
    /// The bitmap covers the usages 0x00-0xDF (28 bytes); a usage above it is not sent.
    static let maxUsage: UInt16 = 0xDF
    static let bitmapOffset = 3

    /// The keyboard's modifier byte for the app's modifiers: HID E0 (left control) bit 0, E1 (shift) bit 1, E2 (option) bit 2, E3 (command) bit 3.
    static func modifierBits(_ m: KeyModifiers) -> UInt8 {
        var b: UInt8 = 0
        if m.contains(.control) { b |= 1 << 0 }
        if m.contains(.shift) { b |= 1 << 1 }
        if m.contains(.option) { b |= 1 << 2 }
        if m.contains(.command) { b |= 1 << 3 }
        return b
    }

    /// Input report 0x01 (31 B): the ID, the modifier byte, a reserved byte of 0, the bitmap. Usage 0 and the usages above 0xDF set no bit.
    static func keyboard(modifierBits: UInt8, usages: Set<UInt16>) -> [UInt8] {
        var r = [UInt8](repeating: 0, count: keyboardLength)
        r[0] = keyboardID
        r[1] = modifierBits
        for u in usages where u != 0 && u <= maxUsage {
            r[bitmapOffset + Int(u) / 8] |= UInt8(1 << (u % 8))
        }
        return r
    }

    /// Input report 0x02 (3 B): the ID and one consumer usage, 16 bits little-endian; 0 is none.
    static func media(usage: UInt16) -> [UInt8] {
        [mediaID, UInt8(usage & 0xFF), UInt8(usage >> 8)]
    }

    /// The mouse button's bit (the app's buttons 0-4: left, right, middle, back, forward).
    static func buttonBit(_ b: MouseButton) -> UInt8 { UInt8(1) << UInt8(b.number) }

    /// Input report 0x01 of the mouse (8 B): the ID, the buttons, X and Y (int16 little-endian), the wheel and the horizontal wheel (int8).
    static func mouse(buttons: UInt8, dx: Int16 = 0, dy: Int16 = 0, wheel: Int8 = 0, pan: Int8 = 0) -> [UInt8] {
        let x = UInt16(bitPattern: dx), y = UInt16(bitPattern: dy)
        return [mouseID, buttons, UInt8(x & 0xFF), UInt8(x >> 8), UInt8(y & 0xFF), UInt8(y >> 8),
                UInt8(bitPattern: wheel), UInt8(bitPattern: pan)]
    }
}
