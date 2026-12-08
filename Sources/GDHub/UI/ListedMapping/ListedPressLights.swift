import SwiftUI

/// What the drawing of a listed controller lights for a press (docs/plans/omega-plan.md O3c): the Envision's own result (`RemapLighting.Level` for every
/// control that lights, a stick's position, a trigger's fill) for a frame the engine's mirror told the app of. Plain values: the drawing is handed
/// one, and redraws when the one it is handed differs.
struct PressLighting: Equatable {
    var levels: [String: RemapLighting.Level] = [:]
    var sticks: [String: CGPoint] = [:]
    var triggers: [String: Double] = [:]
    /// The fingers on the touchpad (docs/plans/omega-plan.md, O7c): finger 1 or 2 -> where it is on the pad, each axis 0...1 (x from the left, y from
    /// the top). Drawn as a dot over the pad, the area the controls named in `fingerPad` (the touchpad's halves) cover together.
    var fingers: [Int: CGPoint] = [:]
    var fingerPad: [String] = []
    /// The zones of the TrackPad Shifter that is held (docs/plans/omega-plan.md, O7f), over the same area as the fingers; the ones pressed are lit.
    var zones: [ZoneMark] = []

    /// One zone as the drawing shows it: its rectangle over the pad (each 0...1), whether it is pressed, and its pick's symbol.
    struct ZoneMark: Equatable {
        var x: Double
        var y: Double
        var w: Double
        var h: Double
        var pressed: Bool
        var label: String
    }

    static let none = PressLighting()
    var isEmpty: Bool { levels.isEmpty && sticks.isEmpty && triggers.isEmpty && fingers.isEmpty && zones.isEmpty }

    /// The lighting of `live` under `mapping` (the page's own: with its remaps, so a control sent to another item lights that control too, as
    /// on the Envision's page).
    /// - Parameter alone: Developer mode is on, which keeps its own overlay and draws no linked (`ControllerView.lightLevels`).
    /// - Parameter shown: the mirror is up: a stick's dot is drawn (at rest in the middle) as the Envision draws it; without the mirror nothing is.
    /// - Parameter touch: the controller's touchpad (its description's layout), which says where a finger's position goes on the pad's drawing.
    static func make(live: EngineInputLive, shown: Bool, mapping: ControlMapping, controls: [ControlLayout.Control], alone: Bool,
                     sources: [PadOutput: [String]]? = nil, touch: TouchLayout? = nil, names: PadButtonNames = .xbox) -> PressLighting {
        guard shown else { return .none }
        let frame = live.frame(ownButtons: mapping.ownButtons)          // a learned control is the frame button it is in the page's own mapping
        var all = RemapLighting.levels(frame: frame, mapping: mapping, controls: controls, sources: sources)
        if alone { all = all.filter { $0.value == .pressed } }
        var out = PressLighting(levels: all)
        for c in controls {
            if c.kind == .stick, let p = mapping.stickPosition(c.id, frame) { out.sticks[c.id] = p }
            if c.kind == .trigger, let v = mapping.triggerValue(c.id, frame) { out.triggers[c.id] = v }
        }
        if let touch {
            out.fingerPad = touch.halfControls
            for (n, p) in live.fingers {
                out.fingers[n] = CGPoint(x: max(0, min(1, Double(p.x) / Double(touch.maxX))), y: max(0, min(1, Double(p.y) / Double(touch.maxY))))
            }
            // A TrackPad Shifter is held (O7f): its zones are drawn over the pad, the pressed ones lit.
            if let id = live.zoneShifter, let set = mapping.zoneSet(of: id) {
                out.zones = set.zones.enumerated().map { k, z in
                    ZoneMark(x: z.x, y: z.y, w: z.w, h: z.h, pressed: live.zonesPressed.contains(k), label: TrackpadZoneLabels.text(z.pick, names: names))
                }
            }
        }
        return out
    }
}

/// What the app has of a controller's input through the engine's mirror (the page of a controller the app cannot read itself). One per listed device.
/// The page observes it (`ListedMappedDrawing`), so what is lit follows the mirror without any change of tab.
@MainActor
final class ListedPressLights: ObservableObject {
    /// The entries applied so far, in the order they came.
    @Published private(set) var live = EngineInputLive()
    /// The engine said yes to the subscription: the mirror is up.
    @Published private(set) var isUp = false

    func apply(_ entries: [EngineInputEntry]) {
        var next = live
        next.apply(entries)
        if next != live { live = next }
    }

    func setUp(_ on: Bool) {
        if on != isUp { isUp = on }
        if !on { reset() }
    }

    /// Nothing is held (the subscription ended, the link went, the page went away).
    func reset() {
        if !live.isNeutral { live = EngineInputLive() }
    }

    func lighting(mapping: ControlMapping, controls: [ControlLayout.Control], developerRun: Bool, touch: TouchLayout? = nil,
                  names: PadButtonNames = .xbox) -> PressLighting {
        PressLighting.make(live: live, shown: isUp, mapping: mapping, controls: controls, alone: developerRun, touch: touch, names: names)
    }
}
