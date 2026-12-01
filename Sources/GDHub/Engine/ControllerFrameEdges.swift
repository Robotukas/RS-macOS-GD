import Foundation

/// The engine's edge reader for the controller-hold and the profile switching (docs/plans/app-profiles-plan.md, "P2: the hold in the engine" and
/// "P5: switching in the engine"): it watches the frames the pad reader already parses and says only when something it cares about changes. It
/// runs on `vhidQueue` in the frame path, so it costs two integer tests per frame at rest and allocates nothing: the masks are constants worked
/// out at compile time (no mapping lookup, no dictionary), the answer is a small option set, and the owner of the reader hops to another queue
/// only when that set is not empty.
///
/// - **Software mode**: report 0x06 byte 15 bit 0x02 (`GamepadFrame.softwareModeBit`). A fall from set to clear is a lapse.
/// - **The keys**: Profile (button 17) and G1...G5 (buttons 12...16), as `GamepadFrame.buttons` carries them: bits 11...16.
/// - **The Profile combos**, only while bit 0x02 is set in the same report (never in the controller's own mode, where Profile steps the onboard
///   profile). A Profile press that this reader saw start in software mode is "held" until its release:
///   - release with no G key pressed during it: `profileNext` (a short press steps to the next profile);
///   - a G key pressed during it: `profileJump`, `jumpPosition` 1...5; the release then says nothing;
///   - while it is held the pad gets nothing from G1...G5 (`padMask`): the keys down at the press and every one pressed during it stay hidden
///     until their own release;
///   - `muteWanted`: G2-G4's media (volume) keys are to be silenced. On at the press only when no G2-G4 was down; off when Profile and every G key
///     pressed during it are up. A G key that was down before the press does not hold it on.
///
/// What the Profile button's release does for the slot read is `ProfileReleaseEdge`, which follows the owner's mapping; this does not.
struct ControllerFrameEdges {
    struct Change: OptionSet, Equatable {
        let rawValue: UInt8
        /// Bit 0x02 of byte 15 went from clear to set.
        static let softwareModeOn = Change(rawValue: 1)
        /// Bit 0x02 of byte 15 went from set to clear.
        static let softwareModeOff = Change(rawValue: 2)
        /// A key of `keysMask` went down or up.
        static let keys = Change(rawValue: 4)
        /// `muteWanted` changed.
        static let mute = Change(rawValue: 8)
        /// Profile was pressed and let go with no G key between: step to the next profile.
        static let profileNext = Change(rawValue: 16)
        /// A G key went down while Profile was held: jump to `jumpPosition`.
        static let profileJump = Change(rawValue: 32)
    }

    /// G1...G5 are buttons 12...16 and Profile is button 17 of report 0x06 (`ControlMapping.default`): bits 11...16 of `buttons`.
    static let keysMask: UInt32 = 0b1_1111_1000_0000_0000
    /// Profile alone (button 17).
    static let profileMask: UInt32 = 1 << 16
    /// G1...G5 (buttons 12...16).
    static let gKeysMask: UInt32 = keysMask & ~profileMask
    /// G2, G3 and G4 (buttons 13...15): the keys whose media function the hold silences.
    static let g2to4Mask: UInt32 = 0b111 << 12
    /// Bit 11 is G1, so the lowest set bit's index minus this is its position.
    private static let firstGBit = 11

    /// The state as of the last frame.
    private(set) var softwareMode = false
    private(set) var keys: UInt32 = 0
    /// Profile is held and its press was seen in software mode.
    private(set) var profileHeld = false
    /// 1...5: the place a `profileJump` asks for (valid right after a step that returned `.profileJump`).
    private(set) var jumpPosition = 0
    private var usedG = false
    /// G keys the pad must not see: down at the Profile press or pressed during it, until their release.
    private var latched: UInt32 = 0
    /// G keys pressed during the hold (a subset of `latched`): the mute waits for them.
    private var during: UInt32 = 0
    private var muteArmed = false

    /// A new reader has seen nothing: the controller is taken to be in its own mode with no key down.
    init() {}

    /// One valid frame. The result is empty for almost every frame.
    @inline(__always)
    mutating func step(_ frame: GamepadFrame) -> Change {
        var change: Change = []
        let mode = frame.extra & GamepadFrame.softwareModeExtraMask != 0
        let modeMoved = mode != softwareMode
        if modeMoved {
            softwareMode = mode
            change.insert(mode ? .softwareModeOn : .softwareModeOff)
        }
        let down = frame.buttons & Self.keysMask
        if down == keys && !modeMoved { return change }
        let before = muteWanted
        if down != keys { change.insert(.keys) }
        advance(down: down, mode: mode, modeJustOn: modeMoved, change: &change)
        keys = down
        if muteWanted != before { change.insert(.mute) }
        return change
    }

    /// Back to nothing seen (the receiver went away: the next frame is judged afresh). A caller that had `muteWanted` set must undo it itself.
    mutating func reset() { self = ControllerFrameEdges() }

    // Which key is down.
    var profileDown: Bool { keys & Self.profileMask != 0 }
    /// G1...G5 down, bit 0 = G1.
    var gKeysDown: UInt8 { UInt8((keys & Self.gKeysMask) >> 11) }

    /// G2-G4's media keys are to be silenced now (see the type's comment).
    var muteWanted: Bool { muteArmed && (profileHeld || during != 0) }

    /// The G keys (as bits of `GamepadFrame.buttons`) the pad must not see in this frame; 0 for almost every frame.
    var padMask: UInt32 { latched }

    /// `frame` as the pad gets it: with the hidden G keys cleared.
    @inline(__always)
    func padFrame(_ frame: GamepadFrame) -> GamepadFrame {
        guard latched != 0 else { return frame }
        var f = frame
        f.buttons &= ~latched
        return f
    }

    /// The work of a frame in which a key or the mode changed. Only here is any combo state touched.
    private mutating func advance(down: UInt32, mode: Bool, modeJustOn: Bool, change: inout Change) {
        guard mode else {                                    // the controller's own mode: no combo, nothing hidden, nothing silenced
            profileHeld = false; latched = 0; during = 0; muteArmed = false
            return
        }
        let profileNow = down & Self.profileMask != 0
        let gDown = down & Self.gKeysMask
        if profileNow {
            if !profileHeld {
                // A press seen in software mode (one already down when the mode came on, or that came with it, is none of ours).
                if keys & Self.profileMask == 0 && !modeJustOn {
                    profileHeld = true
                    usedG = false
                    latched = gDown
                    during = 0
                    muteArmed = gDown & Self.g2to4Mask == 0
                }
            } else {
                let fresh = gDown & ~latched
                if fresh != 0 {
                    latched |= fresh
                    during |= fresh
                    usedG = true
                    jumpPosition = fresh.trailingZeroBitCount - Self.firstGBit + 1
                    change.insert(.profileJump)
                }
            }
        } else if profileHeld {
            profileHeld = false
            if !usedG { change.insert(.profileNext) }
        }
        latched &= gDown
        during &= gDown
        if !profileHeld && during == 0 { muteArmed = false }
    }
}
