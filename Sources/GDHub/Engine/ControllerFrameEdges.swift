import Foundation

/// The engine's edge reader for the controller-hold (docs/plans/app-profiles-plan.md, "P2: the hold in the engine"): it watches the
/// frames the pad reader already parses for the three things the hold and, later, the profile switching need, and says only when one
/// of them changes. It runs on `vhidQueue` in the frame path, so it costs two integer tests per frame and allocates nothing: the
/// masks are constants worked out at compile time (no mapping lookup, no dictionary), the answer is a small option set, and the
/// owner of the reader hops to `ControlActor` only when that set is not empty.
///
/// - **Software mode**: report 0x06 byte 15 bit 0x02 (`GamepadFrame.softwareModeBit`). A fall from set to clear is a lapse.
/// - **The keys**: Profile (button 17) and G1...G5 (buttons 12...16), as `GamepadFrame.buttons` carries them: bits 11...16. P5's
///   switching reads the mask; in P2 nothing listens, so a change in it costs nothing but the compare.
///
/// What the Profile button's release does for the slot read is `ProfileReleaseEdge`, which follows the owner's mapping; this
/// does not.
struct ControllerFrameEdges {
    struct Change: OptionSet, Equatable {
        let rawValue: UInt8
        /// Bit 0x02 of byte 15 went from clear to set.
        static let softwareModeOn = Change(rawValue: 1)
        /// Bit 0x02 of byte 15 went from set to clear.
        static let softwareModeOff = Change(rawValue: 2)
        /// A key of `keysMask` went down or up.
        static let keys = Change(rawValue: 4)
    }

    /// G1...G5 are buttons 12...16 and Profile is button 17 of report 0x06 (`ControlMapping.default`): bits 11...16 of `buttons`.
    static let keysMask: UInt32 = 0b1_1111_1000_0000_0000
    /// Profile alone (button 17).
    static let profileMask: UInt32 = 1 << 16
    /// G1...G5 (buttons 12...16).
    static let gKeysMask: UInt32 = keysMask & ~profileMask

    /// The state as of the last frame.
    private(set) var softwareMode = false
    private(set) var keys: UInt32 = 0

    /// A new reader has seen nothing: the controller is taken to be in its own mode with no key down.
    init() {}

    /// One valid frame. The result is empty for almost every frame.
    @inline(__always)
    mutating func step(_ frame: GamepadFrame) -> Change {
        var change: Change = []
        let mode = frame.extra & GamepadFrame.softwareModeExtraMask != 0
        if mode != softwareMode {
            softwareMode = mode
            change.insert(mode ? .softwareModeOn : .softwareModeOff)
        }
        let down = frame.buttons & Self.keysMask
        if down != keys {
            keys = down
            change.insert(.keys)
        }
        return change
    }

    /// Back to nothing seen (the receiver went away: the next frame is judged afresh).
    mutating func reset() { self = ControllerFrameEdges() }

    // Which key is down, for P5.
    var profileDown: Bool { keys & Self.profileMask != 0 }
    /// G1...G5 down, bit 0 = G1.
    var gKeysDown: UInt8 { UInt8((keys & Self.gKeysMask) >> 11) }
}
