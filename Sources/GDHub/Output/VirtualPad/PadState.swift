import Foundation

/// Gamepad buttons in XInput terms (design §5.4). The Xbox "Menu" button is Start, "View" is Back.
struct PadButtons: OptionSet, Equatable {
    let rawValue: UInt32
    static let a = PadButtons(rawValue: 1 << 0)
    static let b = PadButtons(rawValue: 1 << 1)
    static let x = PadButtons(rawValue: 1 << 2)
    static let y = PadButtons(rawValue: 1 << 3)
    static let lb = PadButtons(rawValue: 1 << 4)
    static let rb = PadButtons(rawValue: 1 << 5)
    static let view = PadButtons(rawValue: 1 << 6)
    static let menu = PadButtons(rawValue: 1 << 7)
    static let ls = PadButtons(rawValue: 1 << 8)
    static let rs = PadButtons(rawValue: 1 << 9)
    static let guide = PadButtons(rawValue: 1 << 10)
    static let share = PadButtons(rawValue: 1 << 11)
    static let dpadUp = PadButtons(rawValue: 1 << 12)
    static let dpadDown = PadButtons(rawValue: 1 << 13)
    static let dpadLeft = PadButtons(rawValue: 1 << 14)
    static let dpadRight = PadButtons(rawValue: 1 << 15)
    /// The touchpad's click (docs/plans/omega-plan.md, O7c). Only a PlayStation pad has one (`PadReportBuilders.dualSenseUSB`); the Xbox report
    /// shows it as View, the nearest button it has. Not an item of the driver's GDHM table (`XlateCore.itemBits` leaves it out).
    static let touchpad = PadButtons(rawValue: 1 << 16)
}

/// One finger on a pad's touchpad: the contact counter the pad reports (7 bits), and the position in the DualSense's own units (x 0...1919,
/// y 0...1079).
struct PadTouchPoint: Equatable, Sendable {
    var id: UInt8 = 0
    var x: UInt16 = 0
    var y: UInt16 = 0
}

/// The fingers on a pad's touchpad: the two slots a DualSense reports. nil: no finger in the slot.
struct PadTouch: Equatable, Sendable {
    var first: PadTouchPoint?
    var second: PadTouchPoint?

    static let none = PadTouch()
    var isEmpty: Bool { first == nil && second == nil }
}

/// Device-independent pad state. Sticks -1...1 with y up = +1, triggers 0...1.
struct PadState: Equatable {
    var buttons: PadButtons = []
    var lx = 0.0, ly = 0.0, rx = 0.0, ry = 0.0
    var lt = 0.0, rt = 0.0
    /// The fingers on the touchpad (O7c): sent only by an identity that has one (`PadIdentity.supportsTouch`), dropped by the others.
    var touch = PadTouch.none
    static let neutral = PadState()
}
