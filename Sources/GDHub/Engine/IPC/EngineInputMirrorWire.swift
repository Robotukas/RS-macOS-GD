import Foundation

// What the engine's input mirror says over the link (docs/plans/omega-plan.md V3-Q5, O3c). Foundation only: the engine and the app both compile it.
//
// A game pad that only the engine can read (the Omega's Xbox-protocol interface) is shown to the app by a subscription: `subscribeInput(device:)`,
// answered at once; from then on the engine sends `EngineEvent.inputChanges(device:entries:)` to that connection, and nothing before and nothing
// after (`unsubscribeInput`, or the connection ending). Every entry names a control of the device's description (its layout's ids: "a", "dpad_up",
// "lt", "left_stick", "g1") and carries the engine's own time on `CLOCK_UPTIME_RAW` (the clock `LatencyMeter.nowNs` reads, the same in every
// process), so the app can place it on a run's timeline.
//
// - A button, a D-pad direction, a G-key (from the key list) or a trigger crossing half is an **edge**: its own entry, never dropped and never
//   late for a cap, in the order the engine saw it.
// - A stick moving, or a trigger moving without crossing half, is an **analog** entry: capped at `analogPerSecond` a second in all, and the last
//   position always arrives (the cap holds a change back, it never loses the position the stick rests at).
// - A key of the controller's keyboard interface that no control owns (a key "Learn its key…" waits for, a modifier) is an edge with `usage` set and no
//   control: it is for the app's Learn only and never reaches the pad.
// - A finger on the touchpad (docs/plans/omega-plan.md, O7c) is an entry with `finger` set (1 or 2) and no control: putting it down (`down` true, with
//   its position) and lifting it (`down` false) are edges, never dropped; sliding it is an analog entry (`down` nil, the position), capped with the
//   sticks, and its last position always arrives. The positions are the DualSense's own units (x 0...1919, y 0...1079, y downward). The pad's click
//   is the two halves' own buttons (`touchpad_left`, `touchpad_right`): ordinary edges.
// - A TrackPad Shifter (docs/plans/omega-plan.md, O7f) is an entry with `zoneShifter` set (the control id of the shifter) and no control: `zone` 0 says it
//   decides now (`down` true: it is held and is the one pressed last; false: none does, the touchpad is the pointer again), `zone` n >= 1 says zone n of
//   that shifter is pressed (`down` true) or let go. All edges, never dropped. An app that does not know them sees an entry with no control and no finger.
//   The entry that says a shifter decides (`zone` 0, `down` true) also carries what the strip on the Mac's screen shows for it, in the profile in force:
//   its zones (`zoneSet`: the rectangles, their picks as the profile files spell them, and whether the strip is on) and the label of the shifter's control
//   (`zoneLabel`), so that a client that only draws the strip never reads the owner's files. A profile switch or an edit of the zones while the shifter is
//   held sends that entry again with the new set.
// - A client that only draws the strip subscribes to the zones alone (`EngineCommand.subscribeZones`): it gets the entries of TrackPad Shifters (and the snapshot of
//   them when it subscribes) and nothing else, and while it is the only subscriber the pad's hot path does nothing for the mirror but its nil check.
// - When a client subscribes while something is held, its first event says so (the same entries, stamped with the time of the subscription).

/// One change of one control.
struct EngineInputEntry: Codable, Equatable, Sendable {
    /// A control id of the device's description.
    var control: String
    /// The engine's time (ns, `CLOCK_UPTIME_RAW`) of the packet or key report that showed the change.
    var tNs: UInt64
    /// A button, a D-pad direction, a G-key: pressed (true) or let go (false). A trigger: past half (true) or not.
    var down: Bool? = nil
    /// A stick: its position in the frame's axis units (-32767...32767), x to the right and y downward, after the binding's own sign.
    var x: Int? = nil
    var y: Int? = nil
    /// A trigger: 0...1023.
    var value: Int? = nil
    /// A key of the controller's keyboard interface that no control owns (docs/plans/omega-plan.md, O7b): the HID usage on the keyboard page (7).
    /// Sent so that "Learn its key…" can see which key arrives; the entry's `control` is empty and `down` says pressed or let go. A G-key's key, and
    /// a learned control's, are those controls' own edges, never this.
    var usage: Int? = nil
    /// A finger on the touchpad (1 or 2); `control` is then empty. `down` says it touched (true, with `x` and `y`) or lifted (false); with `down` nil it
    /// slid to `x`, `y` (DualSense units).
    var finger: Int? = nil
    /// A TrackPad Shifter (O7f): the control id of the shifter this entry speaks of; `control` is then empty. `zone` 0: the shifter decides (`down`) or
    /// none does; `zone` n >= 1 (1-based): zone n is pressed (`down` true) or let go.
    var zoneShifter: String? = nil
    var zone: Int? = nil
    /// With `zone` 0 and `down` true: the zones of the shifter that decides, and the label of its control (O7h). Absent from an older engine's entries.
    var zoneSet: EngineZoneSet? = nil
    var zoneLabel: String? = nil

    static func zone(_ shifter: String, _ zone: Int, down: Bool, tNs: UInt64) -> EngineInputEntry {
        EngineInputEntry(control: "", tNs: tNs, down: down, zoneShifter: shifter, zone: zone)
    }

    /// The entry that says `shifter` decides, with what its strip shows.
    static func engaged(_ shifter: String, set: EngineZoneSet?, label: String?, tNs: UInt64) -> EngineInputEntry {
        EngineInputEntry(control: "", tNs: tNs, down: true, zoneShifter: shifter, zone: 0, zoneSet: set, zoneLabel: label)
    }

    static func edge(_ control: String, down: Bool, tNs: UInt64) -> EngineInputEntry {
        EngineInputEntry(control: control, tNs: tNs, down: down)
    }

    static func usage(_ usage: Int, down: Bool, tNs: UInt64) -> EngineInputEntry {
        EngineInputEntry(control: "", tNs: tNs, down: down, usage: usage)
    }

    static func finger(_ n: Int, down: Bool, x: Int? = nil, y: Int? = nil, tNs: UInt64) -> EngineInputEntry {
        EngineInputEntry(control: "", tNs: tNs, down: down, x: x, y: y, finger: n)
    }

    static func finger(_ n: Int, slidTo x: Int, _ y: Int, tNs: UInt64) -> EngineInputEntry {
        EngineInputEntry(control: "", tNs: tNs, x: x, y: y, finger: n)
    }

    static func trigger(_ control: String, down: Bool?, value: Int, tNs: UInt64) -> EngineInputEntry {
        EngineInputEntry(control: control, tNs: tNs, down: down, value: value)
    }

    static func stick(_ control: String, x: Int, y: Int, tNs: UInt64) -> EngineInputEntry {
        EngineInputEntry(control: control, tNs: tNs, x: x, y: y)
    }

    /// True for the entries the cap never touches: everything but a stick position and a trigger moving short of its half.
    var isEdge: Bool { finger != nil ? down != nil : x == nil && (value == nil || down != nil) }

    /// A key no control owns (`usage`), not a control's change.
    var isUnownedKey: Bool { usage != nil }

    /// A TrackPad Shifter's entry (`zoneShifter`), not a control's change.
    var isZone: Bool { zoneShifter != nil }
}

/// The zones of a TrackPad Shifter as they travel (O7h): what a profile file holds of them, so that picks keep the files' own spelling
/// (`ControlOutput.string`) and the one reader of them (`ControlOutput(string:)`) is the files' own.
struct EngineZoneSet: Codable, Equatable, Sendable {
    struct Zone: Codable, Equatable, Sendable {
        var x: Double
        var y: Double
        var w: Double
        var h: Double
        var out: String
    }

    var zones: [Zone]
    /// "Show zones on screen".
    var show: Bool

    init(zones: [Zone], show: Bool) {
        self.zones = zones
        self.show = show
    }

    init(_ set: TrackpadZoneSet) {
        zones = set.zones.map { Zone(x: $0.x, y: $0.y, w: $0.w, h: $0.h, out: $0.pick.string) }
        show = set.showOnScreen
    }

    /// The set again. A pick this build does not know is Nothing, so the zones keep their places and numbers (a pressed zone is named by its number).
    var trackpadZoneSet: TrackpadZoneSet {
        TrackpadZoneSet(zones: zones.map { TrackpadZone(x: $0.x, y: $0.y, w: $0.w, h: $0.h, pick: ControlOutput(string: $0.out) ?? .nothing) }, showOnScreen: show)
    }
}

/// The numbers of the mirror, in one place so that the engine and the tests say the same.
enum EngineInputMirrorLimits {
    /// Stick and trigger movement only: at most this many sends a second (the interval is the inverse).
    static let analogPerSecond: UInt64 = 100
    static let analogIntervalNs: UInt64 = 1_000_000_000 / analogPerSecond
    /// A trigger is "down" past half of its 0...1023 range.
    static let triggerHalf = 512
    /// A stick axis (of 32767) or a trigger (of 1023) has to move this much from what was last sent to be worth a message; the rest position
    /// and the ends of a trigger always are.
    static let stickBand = 256
    /// A finger has to slide this far (of 1919 by 1079) from where it was last sent to be worth a message.
    static let fingerBand = 6
    static let triggerBand = 8
}

/// Which controls of a description the mirror reports, read from a mapping's bindings (the factory mapping of the device: the bindings are what
/// its decoder's canonical frame means). Pure. The engine reads a frame through it; the app puts the entries back into a frame through the same
/// bindings (`EngineInputLive.frame`), so what the page lights is what `ControlMapping.isActive` says of the frame, as on the Envision's page.
struct InputMirrorMap: Equatable {
    struct Trigger: Equatable { let id: String; let field: String }
    struct Axis: Equatable { let field: String; let sign: Int }
    struct Stick: Equatable { let id: String; let horizontal: Axis; let vertical: Axis }

    let mapping: ControlMapping
    /// Buttons, D-pad directions and G-keys, in `ControlMapping.remappableIDs` order.
    let digitals: [String]
    let triggers: [Trigger]
    let sticks: [Stick]

    init(mapping: ControlMapping = .default) {
        self.mapping = mapping
        var digitals: [String] = [], triggers: [Trigger] = []
        for id in ControlMapping.remappableIDs + mapping.extraControlIDs {
            // A control with a frame button of its own (a learned key) is a button like a G-key.
            if mapping.ownButtons[id] != nil { digitals.append(id); continue }
            // The paddles and SAX keys are told by the extra bits of the Envision's report; the Xbox-protocol packet has none.
            guard ControlMapping.identityBits(id) == 0, let binding = mapping.buttons[id] else { continue }
            switch binding {
            case .button, .hat: digitals.append(id)
            case .trigger(let field): triggers.append(Trigger(id: id, field: field))
            case .axis: break
            }
        }
        var sticks: [Stick] = []
        for id in ControlMapping.stickIDs {
            guard case .axis(let h, let hs)? = mapping.sticks[id]?.horizontal, case .axis(let v, let vs)? = mapping.sticks[id]?.vertical else { continue }
            sticks.append(Stick(id: id, horizontal: Axis(field: h, sign: hs), vertical: Axis(field: v, sign: vs)))
        }
        self.digitals = digitals
        self.triggers = triggers
        self.sticks = sticks
    }

    func isDown(_ index: Int, _ frame: GamepadFrame) -> Bool { mapping.isActive(digitals[index], frame) }
    func value(_ trigger: Trigger, _ frame: GamepadFrame) -> Int { frame.trigger(trigger.field) ?? 0 }
    func position(_ stick: Stick, _ frame: GamepadFrame) -> (x: Int, y: Int) {
        (stick.horizontal.sign * (frame.axis(stick.horizontal.field) ?? 0), stick.vertical.sign * (frame.axis(stick.vertical.field) ?? 0))
    }
}

/// What the app has of a mirrored controller: the entries applied in order. It turns back into the canonical frame (`frame`) that
/// `RemapLighting` reads, so the Omega's page lights with the Envision's own rules.
struct EngineInputLive: Equatable {
    var down: Set<String> = []
    var triggers: [String: Int] = [:]
    var sticks: [String: Position] = [:]
    /// The fingers on the touchpad (1 or 2) and where they are, in the pad's units.
    var fingers: [Int: Position] = [:]
    struct Position: Equatable { var x: Int; var y: Int }
    /// The TrackPad Shifter that decides now (O7f), and its zones that are pressed (0-based).
    var zoneShifter: String?
    var zonesPressed: Set<Int> = []

    var isNeutral: Bool { down.isEmpty && triggers.isEmpty && sticks.isEmpty && fingers.isEmpty && zoneShifter == nil && zonesPressed.isEmpty }

    mutating func apply(_ entries: [EngineInputEntry]) {
        for e in entries {
            if e.isUnownedKey { continue }                       // a key no control owns lights nothing (Learn reads it)
            if let shifter = e.zoneShifter, let zone = e.zone {
                if zone == 0 {
                    if e.down == true { zoneShifter = shifter } else { zoneShifter = nil; zonesPressed = [] }
                } else if zoneShifter == nil || zoneShifter == shifter {
                    if e.down == true { zonesPressed.insert(zone - 1) } else { zonesPressed.remove(zone - 1) }
                }
                continue
            }
            if let n = e.finger {
                if e.down == false { fingers[n] = nil } else if let x = e.x, let y = e.y { fingers[n] = Position(x: x, y: y) }
                continue
            }
            if let d = e.down {
                if d { down.insert(e.control) } else { down.remove(e.control) }
            }
            if let v = e.value { triggers[e.control] = v > 0 ? v : nil }
            if let x = e.x, let y = e.y { sticks[e.control] = (x == 0 && y == 0) ? nil : Position(x: x, y: y) }
        }
    }

    /// The canonical frame these entries describe, through the bindings of `bindings` (the factory ones: the frame's own meaning).
    func frame(bindings: ControlMapping = .default, ownButtons: [String: Int] = [:]) -> GamepadFrame {
        var f = GamepadFrame()
        var cardinals = Set<UInt8>()
        for id in down {
            if let n = ownButtons[id] ?? bindings.ownButtons[id] {           // a learned control's own frame button
                if n >= 1 && n <= 32 { f.buttons |= 1 << UInt32(n - 1) }
                continue
            }
            guard let binding = bindings.buttons[id] else { continue }
            switch binding {
            case .button(let n) where n >= 1 && n <= 19: f.buttons |= 1 << UInt32(n - 1)
            case .button: break
            case .hat(let d): cardinals.insert(d)
            case .trigger(let field): setTrigger(&f, field, max(triggers[id] ?? 0, EngineInputMirrorLimits.triggerHalf))
            case .axis: break
            }
        }
        f.hat = Self.hat(from: cardinals)
        for (id, value) in triggers {
            guard case .trigger(let field)? = bindings.buttons[id] else { continue }
            setTrigger(&f, field, value)
        }
        for (id, p) in sticks {
            guard let s = bindings.sticks[id] else { continue }
            if case .axis(let field, let sign)? = s.horizontal { setAxis(&f, field, sign * p.x) }
            if case .axis(let field, let sign)? = s.vertical { setAxis(&f, field, sign * p.y) }
        }
        return f
    }

    private func setTrigger(_ f: inout GamepadFrame, _ field: String, _ value: Int) {
        let v = UInt16(max(0, min(1023, value)))
        if field == "lt" { f.lt = v } else if field == "rt" { f.rt = v }
    }

    private func setAxis(_ f: inout GamepadFrame, _ field: String, _ value: Int) {
        let v = Int16(max(-32767, min(32767, value)))
        switch field {
        case "x": f.x = v
        case "y": f.y = v
        case "z": f.z = v
        case "rz": f.rz = v
        default: break
        }
    }

    /// 0 N ... 7 NW, 8 none, from the directions held (a cardinal is 0, 2, 4, 6; opposite ones cancel, as the decoder does).
    private static func hat(from d: Set<UInt8>) -> UInt8 {
        XInputPadDecoder.hat(up: d.contains(0), down: d.contains(4), left: d.contains(6), right: d.contains(2))
    }
}
