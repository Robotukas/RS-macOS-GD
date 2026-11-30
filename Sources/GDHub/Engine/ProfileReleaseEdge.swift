import Foundation

/// Sees the controller's Profile button go from pressed to released in the stream of report 0x06, for the engine (controller-in-engine
/// plan, C3a, item 6): the control reads the slot soon after such a release, because the controller changes it a moment after the
/// press. The app did this on the main actor from `EnvisionProDevice.ingest`; the engine does it on `vhidQueue`, in the gamepad
/// reader's frame path, so it has to cost next to nothing: no allocation, no dictionary lookup per frame for the usual binding.
///
/// How the button is bound (a button number, or the extra bits of a paddle) is worked out once per mapping revision; `step` then
/// compares two bits. A binding of any other kind (a hat, a trigger, a stick) falls back to the mapping's own `isActive`, which is
/// what the app used, so the answer is the same in every case.
struct ProfileReleaseEdge {
    private enum Source {
        case none
        case button(UInt32)             // mask in `frame.buttons`
        case extra(UInt16)              // mask in `frame.extra`, all bits needed
        case mapping                    // ask the mapping
    }

    private let controlId: String?
    private var source = Source.none
    private var down = false
    private var boundRevision = -1
    private var mapping: ControlMapping?

    /// - Parameter controlId: the lights description's profile button (the layout's control id), nil when it has none.
    init(controlId: String?) { self.controlId = controlId }

    /// True when there is a button to watch at all.
    var isArmed: Bool { controlId != nil }

    /// The revision of the mapping the binding was worked out for.
    var revision: Int { boundRevision }

    /// Works out how the button is bound in `mapping`. Call when the revision changed (a rare event); a release that is in the
    /// middle of happening is not lost: the pressed state carries over.
    mutating func bind(_ mapping: ControlMapping, revision: Int) {
        boundRevision = revision
        guard let id = controlId else { source = .none; return }
        let fixed = ControlMapping.identityBits(id)
        if fixed != 0 { source = .extra(fixed); self.mapping = nil; return }
        if let bits = mapping.physicalBits[id], bits != 0 { source = .extra(bits); self.mapping = nil; return }
        if case .button(let n)? = mapping.buttons[id], n >= 1, n <= 19 {
            source = .button(UInt32(1) << UInt32(n - 1)); self.mapping = nil; return
        }
        if mapping.buttons[id] != nil || mapping.sticks[id] != nil {
            source = .mapping; self.mapping = mapping; return
        }
        source = .none; self.mapping = nil
    }

    /// One valid frame. True when the button was pressed in the frame before and is not now.
    @inline(__always)
    mutating func step(_ frame: GamepadFrame) -> Bool {
        let now: Bool
        switch source {
        case .none: return false
        case .button(let mask): now = frame.buttons & mask != 0
        case .extra(let mask): now = frame.extra & mask == mask
        case .mapping:
            guard let controlId, let mapping else { return false }
            now = mapping.isActive(controlId, frame)
        }
        let released = down && !now
        down = now
        return released
    }
}
