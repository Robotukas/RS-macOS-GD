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
///   - **either order**: people who press "both at once" often press the G key a few milliseconds before Profile (measured 2026-12-01: G2 first
///     24 times in 144, 1...61 ms ahead). A G key that went down at most `comboWindowNs` (100 ms) before the Profile press, in software mode with
///     Profile up, counts exactly as if it had been pressed during the hold: the jump (to the lowest such key's place) is said at the Profile
///     press and the release then says nothing. A G key down longer than that is just a key that was already down. Pressed in the same frame
///     as Profile counts too. Only a key change looks at the time (`nowNs`); a frame with no change returns before it;
///   - while it is held the pad gets nothing from G1...G5 (`padMask`): the keys down at the press and every one pressed during it stay hidden
///     until their own release (so a G key that came first is hidden from the Profile press on; the pad saw it for those few milliseconds);
///   - `muteWanted`: G2-G4's media (volume) keys are to be silenced. On at the press unless a G2-G4 was down from before the window (one that
///     counts as part of the combo does not stop it); off when Profile and every G key of the combo are up. A G key that was down before the
///     press, outside the window, does not hold it on.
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
    /// How long before the Profile press a G key may have gone down and still be part of the combo (100 ms; see the type's comment).
    static let comboWindowNs: UInt64 = 100_000_000

    /// When each of G1...G5 went down (the frame time in ns), 0 for a key that is up or whose press was not seen in software mode with Profile
    /// up. Five plain fields: no array, nothing allocated.
    private struct DownTimes {
        var t0: UInt64 = 0, t1: UInt64 = 0, t2: UInt64 = 0, t3: UInt64 = 0, t4: UInt64 = 0

        /// Keeps the time of each key still down, forgets the others, and stamps `fresh` (bit 0 = G1) with `now`.
        mutating func update(down: UInt8, fresh: UInt8, now: UInt64) {
            if down & 1 == 0 { t0 = 0 } else if fresh & 1 != 0 { t0 = now }
            if down & 2 == 0 { t1 = 0 } else if fresh & 2 != 0 { t1 = now }
            if down & 4 == 0 { t2 = 0 } else if fresh & 4 != 0 { t2 = now }
            if down & 8 == 0 { t3 = 0 } else if fresh & 8 != 0 { t3 = now }
            if down & 16 == 0 { t4 = 0 } else if fresh & 16 != 0 { t4 = now }
        }

        /// The keys (bit 0 = G1) whose recorded time is at most `window` before `now`.
        func recent(now: UInt64, window: UInt64) -> UInt8 {
            @inline(__always) func within(_ t: UInt64) -> Bool { t != 0 && now >= t && now - t <= window }
            var out: UInt8 = 0
            if within(t0) { out |= 1 }
            if within(t1) { out |= 2 }
            if within(t2) { out |= 4 }
            if within(t3) { out |= 8 }
            if within(t4) { out |= 16 }
            return out
        }

        mutating func clear() { self = DownTimes() }
    }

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
    /// When each G key went down, while no Profile hold was going (see `DownTimes`).
    private var downAt = DownTimes()

    /// A new reader has seen nothing: the controller is taken to be in its own mode with no key down.
    init() {}

    /// One valid frame, `nowNs` its time in nanoseconds (any steady clock; only differences matter, and 0 is taken to mean "no time"). The result
    /// is empty for almost every frame; `nowNs` is looked at only when a key or the mode changed.
    @inline(__always)
    mutating func step(_ frame: GamepadFrame, nowNs: UInt64) -> Change {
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
        advance(down: down, mode: mode, modeJustOn: modeMoved, nowNs: nowNs, change: &change)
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
    private mutating func advance(down: UInt32, mode: Bool, modeJustOn: Bool, nowNs: UInt64, change: inout Change) {
        guard mode else {                                    // the controller's own mode: no combo, nothing hidden, nothing silenced
            profileHeld = false; latched = 0; during = 0; muteArmed = false
            downAt.clear()
            return
        }
        let profileNow = down & Self.profileMask != 0
        let gDown = down & Self.gKeysMask
        // The G keys' down times, kept only while the next Profile press could still be one of ours: software mode already on before this frame,
        // Profile up and not held. A key down when the mode came on has no known time (it stays 0: never recent).
        let canBeFirst = !modeJustOn && !profileHeld && keys & Self.profileMask == 0
        downAt.update(down: UInt8(truncatingIfNeeded: gDown >> Self.firstGBit),
                      fresh: canBeFirst ? UInt8(truncatingIfNeeded: (gDown & ~keys) >> Self.firstGBit) : 0, now: nowNs)
        if profileNow {
            if !profileHeld {
                // A press seen in software mode (one already down when the mode came on, or that came with it, is none of ours).
                if keys & Self.profileMask == 0 && !modeJustOn {
                    profileHeld = true
                    usedG = false
                    latched = gDown
                    during = 0
                    // G keys that went down just before Profile are part of the combo, as if pressed during the hold.
                    let recent = UInt32(downAt.recent(now: nowNs, window: Self.comboWindowNs)) << Self.firstGBit & gDown
                    if recent != 0 {
                        during = recent
                        usedG = true
                        jumpPosition = recent.trailingZeroBitCount - Self.firstGBit + 1
                        change.insert(.profileJump)
                    }
                    muteArmed = gDown & Self.g2to4Mask & ~recent == 0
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
