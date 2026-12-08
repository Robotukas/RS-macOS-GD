import Foundation
import CoreGraphics

enum Binding: Codable, Equatable, Hashable {
    /// 1-based button index into `GamepadFrame.buttons`.
    case button(Int)
    /// Hat value 0...7.
    case hat(UInt8)
    /// "lt" or "rt".
    case trigger(String)
    /// "x", "y", "z" or "rz"; `sign` is +1 or -1 so that sign * value grows in the learned direction
    /// (right for horizontal, down for vertical).
    case axis(String, sign: Int)

    var summary: String {
        switch self {
        case .button(let n): return "button \(n)"
        case .hat(let h): return "hat \(h)"
        case .trigger(let f): return "trigger \(f)"
        case .axis(let f, let s): return "axis \(s < 0 ? "-" : "+")\(f)"
        }
    }
}

/// Observed extremes of one axis while the stick was rotated through a full circle.
struct AxisRange: Codable, Equatable {
    var min: Int
    var max: Int
}

struct StickBinding: Codable, Equatable {
    var horizontal: Binding?
    var vertical: Binding?
    /// Per-axis extremes ("x", "y", ...) from the circle capture; used to scale the position to -1...1.
    var ranges: [String: AxisRange]?

    var isEmpty: Bool { horizontal == nil && vertical == nil }
}

/// Which part of a control a learned binding applies to.
enum LearnTarget: Equatable {
    case whole
    case stickHorizontal
    case stickVertical
    /// One full rotation of a stick: both axes and their extremes in one step.
    case stickCircle
}

/// Result of one learn step.
struct LearnAssignment {
    var controlId: String
    var target: LearnTarget
    var binding: Binding?
    var physicalBits: UInt16
    /// Set for `.stickCircle`: the complete stick binding including axis ranges.
    var stick: StickBinding? = nil
}

/// One output item of the virtual pad, named by its control id ("guide" for Guide). Everything but the triggers maps
/// onto the existing `PadItem` (the GDX-numbered item), so there is no second hand-numbered table.
enum PadOutput: String, CaseIterable {
    case a, b, x, y, lb, rb, lt, rt, view, menu, l3, r3, guide
    case dpad_up, dpad_right, dpad_down, dpad_left
    /// The touchpad's click (docs/plans/omega-plan.md, O7c). Identity-neutral, like every output id: a pad with a touchpad (the DualSense) sends
    /// its click, one without (Xbox) sends View. Offered only where the pad's names have it (`PadButtonNames.offers`), never in the Envision's menu.
    case touchpad

    /// The bit of this output in a frame's `zonePad` (the output's place in `allCases`).
    var zoneBit: UInt32 { UInt32(1) << UInt32(Self.allCases.firstIndex(of: self) ?? 0) }

    /// The outputs only some pads have (a menu offers them where `PadButtonNames.offers` says the pad has them), after the common ones in a menu.
    static let padSpecific: [PadOutput] = [.touchpad]

    var padItem: PadItem? {
        switch self {
        case .a: return .a
        case .b: return .b
        case .x: return .x
        case .y: return .y
        case .lb: return .lb
        case .rb: return .rb
        case .view: return .view
        case .menu: return .menu
        case .l3: return .ls
        case .r3: return .rs
        case .guide: return .guide
        case .dpad_up: return .dpadUp
        case .dpad_right: return .dpadRight
        case .dpad_down: return .dpadDown
        case .dpad_left: return .dpadLeft
        case .lt, .rt, .touchpad: return nil
        }
    }

    /// Reverse of `padItem`.
    init(_ item: PadItem) {
        // Total over PadItem; a new PadItem case without a PadOutput fails the build here.
        switch item {
        case .a: self = .a
        case .b: self = .b
        case .x: self = .x
        case .y: self = .y
        case .lb: self = .lb
        case .rb: self = .rb
        case .view: self = .view
        case .menu: self = .menu
        case .ls: self = .l3
        case .rs: self = .r3
        case .guide: self = .guide
        case .dpadUp: self = .dpad_up
        case .dpadRight: self = .dpad_right
        case .dpadDown: self = .dpad_down
        case .dpadLeft: self = .dpad_left
        }
    }

    var isTrigger: Bool { self == .lt || self == .rt }
}

/// What a remappable control sends: a button of the virtual pad, nothing, its own built-in function, or (docs/plans/app-profiles-plan.md,
/// "K") a key, a mouse button or a wheel step, which GDHub itself sends as keyboard and mouse events. The two sticks take a choice of their
/// own, `.pointer` and `.stickKeys`, and nothing else; a button takes everything but those. `ControlMapping.accepts` is the one rule.
enum ControlOutput: Hashable, Sendable {
    case pad(PadOutput)
    case nothing
    /// The controller's own function (the volume keys on G2-G4); valid only there.
    case builtIn
    /// A key with modifiers, or a media key. The control's press holds it down.
    case key(KeyChord)
    /// A mouse button, held while the control is held (so a drag works).
    case mouse(MouseButton)
    /// One notch of the wheel on the press, repeated while the control is held.
    case wheel(WheelStep)
    /// Stick only: the stick moves the mouse pointer.
    case pointer(PointerSpeed)
    /// Stick only: the stick presses W A S D or the arrow keys (8 ways).
    case stickKeys(StickKeySet)
    /// Button Shifter n (1...8; docs/plans/omega-plan.md, O7e): the control sends nothing itself, and while it is held every other control sends its
    /// pick from layer n (`Profile.layers`). Buttons only, one control per n in a profile; identity-neutral like every output id.
    case shifter(Int)
    /// A TrackPad Shifter (docs/plans/omega-plan.md, O7f; mockup E v2): the control sends nothing itself, and while it is held the touchpad's touch is the
    /// control's own zones (`Profile.zones`) instead of the pointer. Buttons only, any number of them in a profile; stored as `shifter:pad`.
    case trackpadShifter

    /// The on-disk word of a TrackPad Shifter. An older build does not know it and drops the pick (the button sends what the controller sends).
    static let trackpadShifterString = "shifter:pad"

    /// The Button Shifters a controller can have at most (a description says how many it has: `DeviceCapabilities.buttonShifters`).
    static let maxShifters = 8

    /// True for the outputs GDHub sends as keyboard and mouse events, which the driver cannot post and the pad never sees.
    var isKeyboardOrMouse: Bool {
        switch self {
        case .key, .mouse, .wheel, .pointer, .stickKeys: return true
        case .pad, .nothing, .builtIn, .shifter, .trackpadShifter: return false
        }
    }

    /// The number n of Button Shifter n, or nil.
    var shifterNumber: Int? {
        if case .shifter(let n) = self { return n }
        return nil
    }

    /// True for the two choices only a stick can take.
    var isStickOnly: Bool {
        switch self {
        case .pointer, .stickKeys: return true
        default: return false
        }
    }

    /// The output in the owner's words: "⇧ W", "Left click", "Wheel up", "Mouse pointer (slow)", "W A S D keys". The pad's
    /// outputs, Nothing and the built-in function have their own wording where they are shown (the layout's labels).
    var inputName: String? {
        switch self {
        case .key(let c): return c.name
        case .mouse(let b): return b.name
        case .wheel(let w): return w.name
        case .pointer(let s): return s.name
        case .stickKeys(let k): return k.name
        case .pad, .nothing, .builtIn, .shifter, .trackpadShifter: return nil
        }
    }

    /// On-disk form: the pad control id ("y"), "nothing", "built_in", `key:7:26+shift`, `mouse:left`, `wheel:up`, `pointer:slow`,
    /// `keys:wasd`, `shifter:3`.
    var string: String {
        switch self {
        case .pad(let p): return p.rawValue
        case .nothing: return "nothing"
        case .builtIn: return "built_in"
        case .key(let c): return "key:" + c.string
        case .mouse(let b): return "mouse:" + b.rawValue
        case .wheel(let w): return "wheel:" + w.rawValue
        case .pointer(let s): return "pointer:" + s.rawValue
        case .stickKeys(let k): return "keys:" + k.rawValue
        case .shifter(let n): return "shifter:\(n)"
        case .trackpadShifter: return Self.trackpadShifterString
        }
    }

    init?(string: String) {
        switch string {
        case "nothing": self = .nothing
        case "built_in": self = .builtIn
        default:
            if let colon = string.firstIndex(of: ":") {
                let kind = string[..<colon], rest = String(string[string.index(after: colon)...])
                switch kind {
                case "key": guard let c = KeyChord(string: rest) else { return nil }; self = .key(c)
                case "mouse": guard let b = MouseButton(rawValue: rest) else { return nil }; self = .mouse(b)
                case "wheel": guard let w = WheelStep(rawValue: rest) else { return nil }; self = .wheel(w)
                case "pointer": guard let s = PointerSpeed(rawValue: rest) else { return nil }; self = .pointer(s)
                case "keys": guard let k = StickKeySet(rawValue: rest) else { return nil }; self = .stickKeys(k)
                case "shifter":
                    if rest == "pad" { self = .trackpadShifter; return }
                    guard let n = Int(rest), (1...Self.maxShifters).contains(n), rest == String(n) else { return nil }
                    self = .shifter(n)
                default: return nil
                }
                return
            }
            guard let p = PadOutput(rawValue: string) else { return nil }
            self = .pad(p)
        }
    }
}

struct ControlMapping: Equatable {
    var buttons: [String: Binding] = [:]
    var sticks: [String: StickBinding] = [:]
    /// "Extra" bit (13-bit field) that identifies the physical paddle / SAX button. When present it
    /// takes precedence over `buttons`, because the standard field only carries the function the
    /// on-controller profile maps the paddle to (D-pad, A, B ...).
    var physicalBits: [String: UInt16] = [:]
    /// Remaps: control id -> what it sends to the pad. Absent = the control's default output. Never holds an entry
    /// equal to the default (see `setOutput`).
    var outputs: [String: ControlOutput] = [:]
    /// Controls that have a frame button of their own, id -> 1-based button (docs/plans/omega-plan.md, O7b): a control whose keyboard key was
    /// learned (`LearnedKeyPlan`) is a button of the canonical frame as a G-key is, and `isActive` reads that button before anything else (a
    /// paddle's identity bits are the Envision's own way of telling it, and the Omega's frame has none). Never stored in a file: the composer
    /// sets it from the controller's learned keys. Empty for the Envision.
    var ownButtons: [String: Int] = [:]
    /// Control ids beyond `remappableIDs` that this controller's profiles may map (the touchpad's halves): set by the composer from the
    /// description, never stored. Empty for the Envision.
    var extraControlIDs: [String] = []
    /// What a control of the controller sends until a profile maps it, when that is a pad output rather than nothing (docs/plans/omega-plan.md, O7c:
    /// the touchpad's halves send the pad's touchpad click): id -> output. A pick equal to it is no remap (`setOutput` drops it), "As the controller
    /// sends it" is the absence of a pick. Never stored in a file: the composer sets it from the controller's description. Empty for the Envision.
    var ownDefaults: [String: ControlOutput] = [:]
    /// What the controller's touchpad does under the profile in force (docs/plans/omega-plan.md, O7d); nil for a controller without a touchpad (the
    /// Envision). Never stored in a file: the composer sets it from the profile.
    var touch: TouchSettings?
    /// The picks of the Button Shifter layers of the profile in force (docs/plans/omega-plan.md, O7e): layer n (1...8) -> control id -> what it sends
    /// while Button Shifter n is the layer on. A control with no entry in a layer sends what it sends in Base ("As in Base"). Entries are raw picks,
    /// not stripped of defaults: a layer's pick equal to the control's default is still a pick (Base may have overridden it). Never stored in the
    /// mapping file: the composer sets it from the profile. Empty for the Envision. A layer with no Button Shifter in `outputs` can never be on and
    /// is ignored everywhere (`activeLayers`).
    var layers: [Int: [String: ControlOutput]] = [:]
    /// The zones of the TrackPad Shifters of the profile in force (docs/plans/omega-plan.md, O7f): control id -> its zones. A set whose control is not a
    /// TrackPad Shifter in `outputs` does nothing (`trackpadShifterZones`). Never stored in the mapping file: the composer sets it from the profile. Empty
    /// for the Envision.
    var zones: [String: TrackpadZoneSet] = [:]

    /// The touchpad half `id` is a trackpad's click now: Trackpad mode, and the half has no pick of its own ("As the controller sends it" is then a
    /// left click, or a right click with two fingers on the pad). A half with a pick does that pick, in any mode.
    func isTrackpadClick(_ id: String) -> Bool {
        touch?.mode == .trackpad && ownDefaults[id] != nil && outputs[id] == nil
    }

    /// Factory layout of the SCUF Envision Pro as learned on real hardware (docs/protocol).
    static var `default`: ControlMapping {
        var m = ControlMapping()
        let buttons: [(String, Int)] = [
            ("a", 1), ("b", 2), ("x", 3), ("y", 4), ("lb", 5), ("rb", 6), ("view", 7), ("menu", 8),
            ("l3", 9), ("r3", 10), ("start", 11), ("g1", 12), ("g2", 13), ("g3", 14), ("g4", 15), ("g5", 16),
            ("profile", 17),
        ]
        for (id, n) in buttons { m.buttons[id] = .button(n) }
        m.buttons["lt"] = .trigger("lt")
        m.buttons["rt"] = .trigger("rt")
        m.buttons["dpad_up"] = .hat(0)
        m.buttons["dpad_right"] = .hat(2)
        m.buttons["dpad_down"] = .hat(4)
        m.buttons["dpad_left"] = .hat(6)
        m.sticks["left_stick"] = StickBinding(horizontal: .axis("x", sign: 1), vertical: .axis("y", sign: 1))
        m.sticks["right_stick"] = StickBinding(horizontal: .axis("z", sign: 1), vertical: .axis("rz", sign: 1))
        // Factory profile: paddles act as the D-pad, SAX buttons as A / B.
        m.buttons["paddle_outer_right"] = .hat(2)
        m.buttons["paddle_inner_right"] = .hat(4)
        m.buttons["paddle_inner_left"] = .hat(0)
        m.buttons["paddle_outer_left"] = .hat(6)
        m.buttons["sax_left"] = .button(1)
        m.buttons["sax_right"] = .button(2)
        m.physicalBits = ["paddle_outer_right": 1, "paddle_inner_right": 2, "paddle_inner_left": 4,
                          "paddle_outer_left": 8, "sax_left": 16, "sax_right": 32]
        return m
    }

    // MARK: Queries

    func isMapped(_ controlId: String) -> Bool {
        if buttons[controlId] != nil { return true }
        if let s = sticks[controlId], !s.isEmpty { return true }
        if let p = physicalBits[controlId], p != 0 { return true }
        return false
    }

    /// The control went from pressed to not pressed between two reports (by the learned binding, not a fixed bit).
    func wasReleased(_ controlId: String, from previous: GamepadFrame, to new: GamepadFrame) -> Bool {
        isActive(controlId, previous) && !isActive(controlId, new)
    }

    func isActive(_ controlId: String, _ frame: GamepadFrame) -> Bool {
        // A control with a frame button of its own (a learned key): that button, whatever else is known of the control.
        if !ownButtons.isEmpty, let n = ownButtons[controlId] { return frame.isButtonDown(n) }
        // Physical identity wins: a paddle lights only when that paddle is pressed, not when the
        // button it is mapped to is pressed on the face. The six paddle and SAX keys are known by the fixed table
        // (`identityBits`), never by what a learn stored; every other control by its stored bits, if any.
        let fixed = Self.identityBits(controlId)
        if fixed != 0 { return frame.extra & fixed == fixed }
        if let bits = physicalBits[controlId], bits != 0 {
            return frame.extra & bits == bits
        }
        if let b = buttons[controlId] {
            switch b {
            case .button(let n):
                return frame.isButtonDown(n)
            case .hat(let d):
                let h = Int(frame.hat)
                guard h < 8 else { return false }
                if h == Int(d) { return true }
                // A cardinal direction is also active on the two adjacent diagonals.
                if d % 2 == 0 { return (h + 1) % 8 == Int(d) || (h + 7) % 8 == Int(d) }
                return false
            case .trigger(let f):
                return (frame.trigger(f) ?? 0) > 100
            case .axis(let f, let sign):
                return sign * (frame.axis(f) ?? 0) > 16000
            }
        }
        if let s = sticks[controlId] {
            if let p = stickPosition(controlId, frame, binding: s) { return abs(p.x) > 0.5 || abs(p.y) > 0.5 }
            return false
        }
        return false
    }

    /// Stick position in -1...1; x grows to the right, y grows downward. Nil if the stick has no axis bound.
    func stickPosition(_ controlId: String, _ frame: GamepadFrame) -> CGPoint? {
        guard let s = sticks[controlId] else { return nil }
        return stickPosition(controlId, frame, binding: s)
    }

    private func stickPosition(_ controlId: String, _ frame: GamepadFrame, binding s: StickBinding) -> CGPoint? {
        func norm(_ b: Binding?) -> Double? {
            guard case .axis(let f, let sign)? = b, let v = frame.axis(f) else { return nil }
            // Scale by the learned extremes when we have them, so the dot reaches the ring edge
            // exactly where the stick physically stops; otherwise assume the full int16 range.
            var scaled: Double
            if let r = s.ranges?[f] {
                scaled = v >= 0 ? Double(v) / Double(Swift.max(r.max, 1)) : Double(v) / Double(Swift.max(-r.min, 1))
            } else {
                scaled = Double(v) / 32767.0
            }
            scaled *= Double(sign)
            return Swift.max(-1, Swift.min(1, scaled))
        }
        let h = norm(s.horizontal)
        let v = norm(s.vertical)
        if h == nil && v == nil { return nil }
        return CGPoint(x: h ?? 0, y: v ?? 0)
    }

    /// Trigger fill in 0...1, or nil if the control is not bound to a trigger field.
    func triggerValue(_ controlId: String, _ frame: GamepadFrame) -> Double? {
        guard case .trigger(let f)? = buttons[controlId], let v = frame.trigger(f) else { return nil }
        return max(0, min(1, Double(v) / 1023.0))
    }

    // MARK: Mutation

    mutating func apply(_ a: LearnAssignment) {
        if a.target == .stickCircle {
            if let s = a.stick { sticks[a.controlId] = s }
            return
        }
        if let binding = a.binding {
            switch a.target {
            case .whole:
                buttons[a.controlId] = binding
            case .stickCircle:
                break
            case .stickHorizontal:
                var s = sticks[a.controlId] ?? StickBinding()
                s.horizontal = binding
                sticks[a.controlId] = s
            case .stickVertical:
                var s = sticks[a.controlId] ?? StickBinding()
                s.vertical = binding
                sticks[a.controlId] = s
            }
        }
        // Replace rather than merge so re-learning clears a stale bit.
        if a.physicalBits != 0 {
            physicalBits[a.controlId] = a.physicalBits
        } else if a.target == .whole {
            physicalBits[a.controlId] = nil
        }
    }
}

// MARK: Remaps

extension ControlMapping {
    /// The paddle and SAX keys, in the order of their extra bits (bit 0 paddle outer right … bit 5 SAX right).
    static let echoKeyIDs: [String] = ["paddle_outer_right", "paddle_inner_right", "paddle_inner_left", "paddle_outer_left",
                                       "sax_left", "sax_right"]

    /// The controls whose output can be changed, in the order the UI and `sources(of:)` use. The six paddle and SAX
    /// keys come last, so the source order and rule order of every older remap stay where they were.
    static let remappableIDs: [String] = [
        "a", "b", "x", "y", "lb", "rb", "lt", "rt", "view", "menu", "l3", "r3",
        "dpad_up", "dpad_right", "dpad_down", "dpad_left", "start", "profile", "g1", "g2", "g3", "g4", "g5",
    ] + echoKeyIDs

    private static let remappableSet = Set(remappableIDs)

    /// The two sticks. They are remappable for the stick choices only (`.pointer`, `.stickKeys`; `.nothing` is their default, the pad's
    /// stick), so they are not in `remappableIDs`: that list, its order and its count stay what the GDHM v1 pin and the menus count.
    static let stickIDs: [String] = ["left_stick", "right_stick"]
    private static let stickSet = Set(stickIDs)

    /// May control `id` hold `output`? The one validation rule, shared by `setOutput`, the file decoder and the profiles:
    /// - a stick takes `.pointer` or `.stickKeys`, and `.nothing` (its default: the pad's stick); nothing else;
    /// - every other remappable control takes the pad's outputs, `.nothing`, keys, mouse buttons and wheel steps, `.builtIn` only where
    ///   `builtInIDs` says, and never a stick choice;
    /// - anything else (Guide, an unknown id) takes nothing.
    static func accepts(_ output: ControlOutput, for id: String) -> Bool {
        if stickSet.contains(id) {
            switch output {
            case .pointer, .stickKeys, .nothing: return true
            default: return false
            }
        }
        guard remappableSet.contains(id) else { return false }
        switch output {
        case .pointer, .stickKeys: return false
        case .builtIn: return builtInIDs.contains(id)
        default: return true
        }
    }

    /// Every control that may be set (`remappableIDs` and the two sticks).
    static func isSettable(_ id: String) -> Bool { remappableSet.contains(id) || stickSet.contains(id) }

    /// True when any control sends a key, a mouse button, a wheel step or a stick choice: what GDHub posts as events (the driver cannot).
    var sendsKeyboardOrMouse: Bool {
        outputs.values.contains { $0.isKeyboardOrMouse } || activeLayers.contains { layers[$0]?.values.contains { $0.isKeyboardOrMouse } ?? false }
            || trackpadShifterZones.values.contains { $0.zones.contains { $0.pick.isKeyboardOrMouse } }
    }

    /// The stick choice of `id` (`.pointer` or `.stickKeys`), or nil while the stick drives the pad.
    func stickOutput(_ id: String) -> ControlOutput? {
        guard !outputs.isEmpty, Self.stickSet.contains(id), let o = outputs[id], o.isStickOnly else { return nil }
        return o
    }

    /// Controls on which `ControlOutput.builtIn` is valid: the volume function on G2-G4, and on the paddle and SAX keys
    /// "what the controller's own profile sends" (their default).
    static let builtInIDs: Set<String> = Set(["g2", "g3", "g4"] + echoKeyIDs)

    /// The physical identity of the six paddle and SAX keys: always the fixed table (paddle outer right 1, inner right 2,
    /// inner left 4, outer left 8, SAX left 16, SAX right 32; hardware positions, measured). 0 for every other control.
    /// What a learn stored in `physicalBits` for these keys is never used for identity: a stored value that differs from
    /// the table is a mis-learn.
    static func identityBits(_ id: String) -> UInt16 { identityTable[id] ?? 0 }

    private static let identityTable: [String: UInt16] = {
        var t: [String: UInt16] = [:]
        for (k, id) in echoKeyIDs.enumerated() { t[id] = UInt16(1) << UInt16(k) }
        return t
    }()

    func identityBits(_ id: String) -> UInt16 { Self.identityBits(id) }

    /// The paddle or SAX key whose table bit is `bits` exactly, or nil.
    static func keyWithIdentity(_ bits: UInt16) -> String? { echoKeyIDs.first { identityBits($0) == bits } }

    func defaultOutput(_ id: String) -> ControlOutput {
        if !ownDefaults.isEmpty, let own = ownDefaults[id] { return own }
        switch id {
        case "start": return .pad(.guide)
        case "g2", "g3", "g4": return .builtIn
        // On a paddle or SAX key `.builtIn` is what the controller's profile sends, and follows that button's remap.
        case _ where Self.identityBits(id) != 0: return .builtIn
        case "guide": return .nothing
        default:
            if Self.remappableSet.contains(id), let p = PadOutput(rawValue: id) { return .pad(p) }
            return .nothing
        }
    }

    func effectiveOutput(_ id: String) -> ControlOutput {
        if let o = outputs[id] {
            if Self.remappableSet.contains(id) || extraControlIDs.contains(id) { if !o.isStickOnly { return o } }
            else if Self.stickSet.contains(id), Self.accepts(o, for: id) { return o }
        }
        return defaultOutput(id)
    }

    func isRemapped(_ id: String) -> Bool { outputs[id] != nil }

    mutating func setOutput(_ output: ControlOutput, for id: String) {
        // A control with a default of its own (a touchpad half) is not one of the Envision's lists: it takes what any button does, never a stick
        // choice or the built-in function.
        if ownDefaults[id] != nil {
            guard ControlSet.acceptsOnOwnDefaultControl(output) else { return }
            outputs[id] = output == defaultOutput(id) ? nil : output
            return
        }
        guard Self.accepts(output, for: id) else { return }
        outputs[id] = output == defaultOutput(id) ? nil : output
    }

    mutating func resetAllOutputs() { outputs = [:] }

    /// Controls that currently send `item`: the default owner first (for Guide that is "start"), then the rest in
    /// `remappableIDs` order. The single source of truth for the mapper, the encoder, the menu and the lighting.
    func sources(of item: PadOutput) -> [String] { sourcesByOutput()[item] ?? [] }

    /// `sources(of:)` for every pad output in one pass (the mapper needs all of them for every frame). Outputs nobody
    /// sends are absent.
    func sourcesByOutput() -> [PadOutput: [String]] {
        // No remaps (the common case): the default owners alone.
        if outputs.isEmpty && ownDefaults.isEmpty { return Self.defaultSources }
        var all: [PadOutput: [String]] = [:]
        for id in Self.remappableIDs + extraControlIDs {
            guard case .pad(let p) = effectiveOutput(id) else { continue }
            if defaultOutput(id) == .pad(p) { all[p, default: []].insert(id, at: 0) }     // the default owner goes first
            else { all[p, default: []].append(id) }
        }
        return all
    }

    /// Each pad output with the control whose default output it is, derived from `defaultOutput` (not a second table).
    private static let defaultSources: [PadOutput: [String]] = {
        let m = ControlMapping()
        var owners: [PadOutput: [String]] = [:]
        for id in remappableIDs {
            if case .pad(let p) = m.defaultOutput(id), owners[p] == nil { owners[p] = [id] }
        }
        return owners
    }()

    /// What one source adds to a trigger output (`lt` / `rt`). The single rule the mapper, the encoder and the menu share.
    enum TriggerFeed: Equatable {
        /// Adds nothing: the default owner of this trigger while its learned binding is not a trigger field (an
        /// un-remapped `lt` learned as a button sends nothing, as before remaps existed).
        case nothing
        /// Adds the analog value of this physical trigger field ("lt" or "rt"): the source's learned binding is a trigger.
        case analog(String)
        /// Adds full scale while the source is held (`isActive`): an explicitly remapped button.
        case fullScale
    }

    /// How `source` feeds the pad trigger `trigger` (`.lt` or `.rt`). Judged by the learned binding, not by the control id.
    /// The default owner contributes exactly what it did before remaps (`triggerValue ?? 0`).
    func triggerFeed(from source: String, into trigger: PadOutput) -> TriggerFeed {
        // A paddle or SAX key sent to LT / RT feeds full scale by its identity bits, before its stored binding is looked at
        // (a binding is only its echo).
        if Self.identityBits(source) != 0, case .pad(let p) = effectiveOutput(source), p.isTrigger { return .fullScale }
        if case .trigger(let field)? = buttons[source] { return .analog(field) }
        return defaultOutput(source) == .pad(trigger) ? .nothing : .fullScale
    }

    /// Learn guard (remap plan): in a single-control learn, an assignment of a whole control with a binding and no
    /// physical bits is refused when another control already has that binding and no physical bits of its own
    /// (paddles and SAX carry bits, so they never count as owners). Returns the lowest such control id.
    /// The six paddle and SAX keys are never owners of a binding at all, whatever is stored for them: they never feed
    /// the pad through it (their binding is only the button the controller adds for them, their "echo").
    /// Guided "Learn all" simply does not call this.
    func learnConflict(_ a: LearnAssignment) -> String? {
        guard a.target == .whole, let binding = a.binding, a.physicalBits == 0 else { return nil }
        // Only a control with no pad button of its own (G keys, Profile, a paddle or SAX key learned without its bits) is
        // refused: two ordinary buttons learned crosswise (A as B, B as A) must stay repairable one at a time.
        if case .pad = defaultOutput(a.controlId) { return nil }
        return buttons.filter { id, b in
            id != a.controlId && Self.identityBits(id) == 0 && b == binding && (physicalBits[id] ?? 0) == 0
        }.keys.min()
    }

    /// The paddle or SAX key `assignment` takes the signal of, when it learns one of the six with another key's table
    /// bit (the bit that rose is not its own). Nil for every other assignment, including one with no extra bit.
    func learnSignalOwner(_ a: LearnAssignment) -> String? {
        guard a.target == .whole, Self.identityBits(a.controlId) != 0, a.physicalBits != 0,
              a.physicalBits != Self.identityBits(a.controlId) else { return nil }
        return Self.keyWithIdentity(a.physicalBits)
    }

    // MARK: Hiding the controller's own button (remap step 2)

    /// OR of `identityBits` over the paddle and SAX keys whose effective output is not `.builtIn` (Nothing included): the
    /// keys whose own button the controller adds and GDHub hides.
    var echoHideMask: UInt8 {
        var mask: UInt8 = 0
        for (k, id) in Self.echoKeyIDs.enumerated() where effectiveOutput(id) != .builtIn { mask |= 1 << UInt8(k) }
        return mask
    }

    /// The stored echo of one of the six, as an item code (1...10 receiver buttons A...R3, 11 D-pad up, 12 right, 13 down,
    /// 14 left), read from its binding: `.button(1...10)` and `.hat(0/2/4/6)` give that item, anything else (no binding, a
    /// diagonal, a trigger, an axis, buttons 11...19) gives the key's factory item, never none. 0 for every other control.
    func echoItem(_ id: String) -> UInt8 {
        guard let k = Self.echoKeyIDs.firstIndex(of: id) else { return 0 }
        switch buttons[id] {
        case .button(let n)? where (1...10).contains(n): return UInt8(n)
        case .hat(let h)? where h == 0 || h == 2 || h == 4 || h == 6: return 11 + h / 2
        default: return EchoParams.factoryItems[k]
        }
    }

    /// The pad output an echo item code stands for: 1...10 are the receiver buttons A B X Y LB RB View Menu L3 R3, 11...14 the D-pad
    /// up, right, down, left. Nil for 0 and anything above 14.
    static func padOutput(forEchoItem item: UInt8) -> PadOutput? {
        let table: [PadOutput] = [.a, .b, .x, .y, .lb, .rb, .view, .menu, .l3, .r3, .dpad_up, .dpad_right, .dpad_down, .dpad_left]
        return (1...14).contains(item) ? table[Int(item) - 1] : nil
    }

    /// The mapping the engine drives while the controller-hold is on (docs/plans/app-profiles-plan.md, "Paddles and SAX under the
    /// hold"). In software mode the controller adds no echo for the six paddle and SAX keys, so a key left on "Controller's profile"
    /// (`.builtIn`) would reach the pad through nothing. Here each such key sends what its echo would have been (`echoItem`), by its
    /// own table bit. That is a remap the driver's GDHM v1 cannot say (no echo entry: `MapBlobEncoder.limit` refuses it), so the
    /// engine's Swift mapper drives the pad while the hold is on, and the driver takes over again when the hold ends. The stored
    /// mapping is never changed: this is a copy, made in memory.
    func composedForHold() -> ControlMapping {
        var m = self
        for id in Self.echoKeyIDs where effectiveOutput(id) == .builtIn {
            if let p = Self.padOutput(forEchoItem: echoItem(id)) { m.outputs[id] = .pad(p) }
        }
        return m
    }

    /// The only input of every echo filter and of the encoder's echo entry: `echoHideMask` and the stored item of each key
    /// in it (0 for a key outside it).
    var echoParams: EchoParams {
        EchoParams(hideMask: echoHideMask, items: Self.echoKeyIDs.map { echoItem($0) })
    }

    /// A remapped paddle or SAX key whose table bit is also stored in the `physicalBits` of a control outside the six (an
    /// old learn): "<Other> was learned with <Paddle>'s signal: re-learn <Other>." Nil when there is none. The same on every
    /// driver build; a note and a hint line, never a driver limit (App and driver do the same thing with it). `label` gives
    /// a control's layout label ("G1", "Paddle outer right"); pass it, the default is the raw id.
    func signalConflict(label: (String) -> String = { $0 }) -> String? {
        for key in Self.echoKeyIDs { if let text = signalConflict(forKey: key, label: label) { return text } }
        return nil
    }

    /// The same for one key: the note in that key's own menu. Nil when the key is not remapped or no other control carries
    /// its table bit.
    func signalConflict(forKey key: String, label: (String) -> String = { $0 }) -> String? {
        guard let k = Self.echoKeyIDs.firstIndex(of: key), (echoHideMask >> UInt8(k)) & 1 == 1 else { return nil }
        let bit = Self.identityBits(key)
        let others = physicalBits.filter { id, bits in Self.identityBits(id) == 0 && bits == bit }.keys.sorted()
        guard let other = others.first else { return nil }
        return "\(label(other)) was learned with \(label(key))'s signal: re-learn \(label(other))."
    }
}

// MARK: Codable

extension ControlMapping: Codable {
    private enum CodingKeys: String, CodingKey { case buttons, sticks, physicalBits, outputs }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // `buttons` is required, as it always was: a file without it (`{}`, a truncated edit) is unreadable, not an
        // empty mapping that would leave the pad dead.
        buttons = try c.decode([String: Binding].self, forKey: .buttons)
        sticks = try c.decodeIfPresent([String: StickBinding].self, forKey: .sticks) ?? [:]
        physicalBits = try c.decodeIfPresent([String: UInt16].self, forKey: .physicalBits) ?? [:]
        guard c.contains(.outputs), (try? c.decodeNil(forKey: .outputs)) == false else { return }
        guard let o = try? c.nestedContainer(keyedBy: AnyKey.self, forKey: .outputs) else {
            print("ControlMapping: \"outputs\" is not an object; ignoring it.")
            return
        }
        for key in o.allKeys {
            guard Self.isSettable(key.stringValue) else {
                print("ControlMapping: dropped output for unknown control \"\(key.stringValue)\".")
                continue
            }
            guard let text = try? o.decode(String.self, forKey: key), let value = ControlOutput(string: text) else {
                print("ControlMapping: dropped output for \"\(key.stringValue)\": not a known value.")
                continue
            }
            if value == .builtIn && !Self.builtInIDs.contains(key.stringValue) {
                print("ControlMapping: dropped built_in for \"\(key.stringValue)\": only valid on g2, g3, g4 and the paddle and SAX keys.")
                continue
            }
            if !Self.accepts(value, for: key.stringValue) {
                print("ControlMapping: dropped \"\(value.string)\" for \"\(key.stringValue)\": a stick takes only the pointer or keys, a button no stick choice.")
                continue
            }
            setOutput(value, for: key.stringValue)   // also drops entries equal to the default
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(buttons, forKey: .buttons)
        try c.encode(sticks, forKey: .sticks)
        try c.encode(physicalBits, forKey: .physicalBits)
        if !outputs.isEmpty {
            try c.encode(outputs.mapValues(\.string), forKey: .outputs)
        }
    }
}


// MARK: Button Shifter layers (docs/plans/omega-plan.md, O7e)

extension ControlMapping {
    /// The control that is Button Shifter `n` (a pick of `.shifter(n)`), or nil. With two (a hand-made file) the smaller id wins, so the answer never
    /// depends on the dictionary's order.
    func shifterControl(_ n: Int) -> String? {
        outputs.filter { $0.value == .shifter(n) }.keys.min()
    }

    /// Button Shifter number of control `id`, or nil when it is not one.
    func shifterNumber(of id: String) -> Int? { outputs[id]?.shifterNumber }

    /// Every Button Shifter: n -> its control.
    var shifterControls: [Int: String] {
        var out: [Int: String] = [:]
        for (id, o) in outputs.sorted(by: { $0.key < $1.key }) {
            if let n = o.shifterNumber, out[n] == nil { out[n] = id }
        }
        return out
    }

    var hasShifters: Bool { outputs.values.contains { $0.shifterNumber != nil } }

    /// The layers that can be on: those that have a Button Shifter, in order.
    var activeLayers: [Int] { shifterControls.keys.sorted() }

    /// What layer `n` says: its picks, for a layer that has a shifter (else none).
    func layerPicks(_ n: Int) -> [String: ControlOutput] {
        guard shifterControls[n] != nil else { return [:] }
        return (layers[n] ?? [:]).filter { outputs[$0.key] != .trackpadShifter }               // a TrackPad Shifter sends nothing in any layer
    }

    /// The control has a pick in Base or in any layer that has a shifter: the controller's own function of it (a G-key's digit) is switched off, and the
    /// engine types it itself where the layer on says "as the controller sends it".
    func isBound(_ id: String) -> Bool {
        if outputs[id] != nil { return true }
        return activeLayers.contains { layers[$0]?[id] != nil }
    }

    /// The mapping while layer `n` is on and nothing is held back: Base with layer n's picks over it (a Button Shifter stays one in every layer, and
    /// sends nothing). Layer 0 is Base itself. `layers` is empty in the result: it is a view of one layer, not a mapping with layers.
    func resolved(layer n: Int) -> ControlMapping {
        var m = self
        m.layers = [:]
        guard n != 0 else { return m }
        for (id, pick) in layerPicks(n) where shifterNumber(of: id) == nil { m.outputs[id] = pick }
        return m
    }

    // MARK: TrackPad Shifters (docs/plans/omega-plan.md, O7f)

    /// Control `id` is a TrackPad Shifter: while it is held, the touchpad is its zones.
    func isTrackpadShifter(_ id: String) -> Bool { outputs[id] == .trackpadShifter }

    /// The TrackPad Shifters, by control id (sorted, so the answer never depends on the dictionary's order).
    var trackpadShifters: [String] { outputs.filter { $0.value == .trackpadShifter }.keys.sorted() }

    /// The zone set of every TrackPad Shifter (a control with none has an empty set).
    var trackpadShifterZones: [String: TrackpadZoneSet] {
        var out: [String: TrackpadZoneSet] = [:]
        for id in trackpadShifters { out[id] = zones[id] ?? TrackpadZoneSet() }
        return out
    }

    /// The zones of TrackPad Shifter `id`, or nil when the control is not one.
    func zoneSet(of id: String) -> TrackpadZoneSet? { isTrackpadShifter(id) ? (zones[id] ?? TrackpadZoneSet()) : nil }

    /// What `id` sends while layer `n` is on, and whether that is a pick (of the layer or of Base) rather than what the controller sends by itself.
    func output(of id: String, inLayer n: Int) -> (output: ControlOutput, isPick: Bool) {
        let m = n == 0 ? self : resolved(layer: n)
        return (m.effectiveOutput(id), m.outputs[id] != nil)
    }
}
