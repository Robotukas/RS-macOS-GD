import Foundation
import Combine

/// What the on-screen strip of a held TrackPad Shifter shows (docs/plans/omega-plan.md, O7f; mockup E v2 question 3): the zones of the shifter that decides,
/// in rows, each with its pick's symbol, the ones pressed lit. Pure; `ZoneStripController` decides when it is shown and `ZoneStripPanel` draws it.
struct ZoneStripState: Equatable {
    struct Cell: Equatable {
        /// The zone's rectangle over the pad (each 0...1): the strip keeps the order and the proportions across.
        var x: Double
        var y: Double
        var w: Double
        var h: Double
        var label: String
        var pressed: Bool
    }

    /// The label of the control that is the TrackPad Shifter ("Side button left").
    var shifter: String
    /// The zones, in reading order, in rows (zones that start at the same height, to within a few percent, are one row).
    var rows: [[Cell]]

    var cellCount: Int { rows.reduce(0) { $0 + $1.count } }
}

enum ZoneStrip {
    /// The strip for what the engine's mirror says: nil (nothing shown) while no TrackPad Shifter decides, when the control is not one in the profile in
    /// force, when its "Show zones on screen" is off, or when it has no zone.
    static func state(live: EngineInputLive, mapping: ControlMapping, names: PadButtonNames, controlLabel: (String) -> String) -> ZoneStripState? {
        guard let id = live.zoneShifter, let set = mapping.zoneSet(of: id) else { return nil }
        return state(shifter: controlLabel(id), set: set, pressed: live.zonesPressed, names: names)
    }

    /// The strip of a shifter labelled `shifter` whose zones are `set` and of which `pressed` (0-based) are down: nil when the owner turned "Show zones on
    /// screen" off or the shifter has no zone. The one place the cells are made, for the app (from the profile it reads) and the helper (from what the engine says).
    static func state(shifter: String, set: TrackpadZoneSet, pressed: Set<Int>, names: PadButtonNames) -> ZoneStripState? {
        guard set.showOnScreen, !set.zones.isEmpty else { return nil }
        let cells = set.zones.enumerated().map { k, z in
            ZoneStripState.Cell(x: z.x, y: z.y, w: z.w, h: z.h, label: TrackpadZoneLabels.text(z.pick, names: names), pressed: pressed.contains(k))
        }
        let sorted = cells.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        var rows: [[ZoneStripState.Cell]] = []
        for c in sorted {
            if let last = rows.last?.first, abs(last.y - c.y) < 0.04 { rows[rows.count - 1].append(c) } else { rows.append([c]) }
        }
        return ZoneStripState(shifter: shifter, rows: rows.map { $0.sorted { $0.x < $1.x } })
    }
}

/// The window of the strip, behind a protocol so that the tests open none: shown with a state, updated, hidden.
@MainActor
protocol ZoneStripPresenting: AnyObject {
    func show(_ state: ZoneStripState)
    func hide()
}

/// Shows the strip while a TrackPad Shifter is held and the owner has not turned it off, hides it on release, and updates it as the zones are pressed. In
/// engine mode the helper process (`GDHub --strip`, `ZoneStripFeed`) drives it from the engine's zones-only feed, so it works with the app quit; in-app
/// mode (no engine agent) the app follows the page's mirror (`ListedPressLights`) and mapping. The engine has no AppKit.
@MainActor
final class ZoneStripController {
    private let presenter: ZoneStripPresenting
    private(set) var current: ZoneStripState?
    private var subscription: AnyCancellable?

    init(presenter: ZoneStripPresenting) { self.presenter = presenter }

    /// Whether the strip is on screen now.
    var isShown: Bool { current != nil }

    /// The state to show, or nil to hide it. Equal states are not shown again.
    func update(_ state: ZoneStripState?) {
        guard state != current else { return }
        current = state
        if let state { presenter.show(state) } else { presenter.hide() }
    }

    /// Follows `lights` (what the mirror says is held) and `mapping` (what the zones are): every change of either updates the strip.
    func follow(lights: ListedPressLights, mapping: ListedMappingModel) {
        subscription = Publishers.CombineLatest(lights.$live, mapping.$mapping)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak mapping] live, composed in
                guard let self, let mapping else { return }
                let state = ZoneStrip.state(live: live, mapping: composed, names: mapping.names,
                                            controlLabel: { mapping.layout.control(id: $0)?.label ?? $0 })
                self.update(state)
            }
    }

    func stop() {
        subscription = nil
        update(nil)
    }
}
