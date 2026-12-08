import Foundation
import Combine

/// The zone editor of a TrackPad Shifter (docs/plans/omega-plan.md, O7f; mockup E v2, section 5 "Making shifters and zones"): the touchpad drawn large with
/// the shifter's zones; Start from 2 / 3 / 4 / 6 / 8 / 9 (a grid), ＋ Add zone (drag on the pad where no zone is), Delete zone, drag a zone's edge to
/// resize it, click a zone for its pick menu (the shared `RemapMenuPresenter` menu, through this model's `RemapHosting`). Zones may not overlap; a refusal is
/// said in words. Every change is saved at once, into the active profile (`save`), as a pick is.
///
/// The model works in the pad's normalised space (x from the left, y from the top, each 0...1); the view turns a pointer position into it.
@MainActor
final class TrackpadZoneEditor: ObservableObject {
    enum Tool: Equatable { case pick, add, delete }

    /// The shifter's control id ("sax_left"), its label ("Side button left"), and the profile the zones are saved in.
    let control: String
    let controlLabel: String
    let profileName: String
    let names: PadButtonNames

    @Published private(set) var zoneSet: TrackpadZoneSet
    @Published private(set) var tool: Tool = .pick
    /// The zone last clicked (0-based), outlined.
    @Published private(set) var selected: Int?
    /// The zone being drawn by a drag of ＋ Add zone, before it is let go.
    @Published private(set) var draft: TrackpadZone?
    /// The words under the pad: what to do, what was done, or why not.
    @Published private(set) var message = TrackpadZoneEditor.idleMessage
    /// The zone whose menu is open (the presenter says so), outlined like a selection.
    @Published private(set) var menuZone: Int?

    static let idleMessage = "Click a zone to choose what it sends. Drag a zone's edge to resize it. Zones may not overlap."

    private let save: (TrackpadZoneSet) -> Void
    /// Whether macOS lets GDHub type and click (a key pick warns while not): the page says.
    var keysNeedNoPermission = true

    // A resize in progress.
    private var resizing: (zone: Int, edge: TrackpadZoneRules.Edge, base: [TrackpadZone])?

    init(control: String, controlLabel: String, profileName: String, zoneSet: TrackpadZoneSet, names: PadButtonNames,
         save: @escaping (TrackpadZoneSet) -> Void) {
        self.control = control
        self.controlLabel = controlLabel
        self.profileName = profileName
        self.zoneSet = zoneSet
        self.names = names
        self.save = save
        if zoneSet.isEmpty { message = "No zones yet. Start from a grid (2 to 9), or add a zone by dragging on the pad." }
    }

    /// "Zone editor · Side button left · profile WoW": the name the editor shows at the top.
    var title: String { "Zone editor · \(controlLabel) · profile \(profileName)" }

    var zones: [TrackpadZone] { zoneSet.zones }

    // MARK: Following the profile

    /// The profile's zones changed (another copy of the app, a restored file): the editor shows them. What the editor itself saved comes back equal.
    func adopt(_ next: TrackpadZoneSet) {
        guard next != zoneSet, resizing == nil, draft == nil else { return }
        zoneSet = next
        if let s = selected, !next.zones.indices.contains(s) { selected = nil }
    }

    // MARK: Tools

    /// Start from a grid of 2, 3, 4, 6, 8 or 9 zones: the picks of the zones that were there are kept, by place.
    func startFrom(zones count: Int) {
        guard let grid = TrackpadZoneRules.preset(zones: count, keeping: zoneSet.zones) else { return }
        change(zones: grid)
        selected = nil
        tool = .pick
        message = "\(count) zones, in a grid. Click one to choose what it sends."
    }

    /// ＋ Add zone: the next drag on the pad draws one.
    func beginAdd() {
        guard zoneSet.zones.count < TrackpadZoneRules.maxZones else { message = TrackpadZoneRefusal.tooMany.words; return }
        tool = .add
        message = "Drag on the pad to draw a new zone (where no zone is)."
    }

    /// Delete zone: the zone that is selected goes at once; with none selected, the next click on a zone deletes it.
    func beginDelete() {
        if let s = selected, zoneSet.zones.indices.contains(s) { delete(zone: s); return }
        guard !zoneSet.zones.isEmpty else { message = "There are no zones to delete."; return }
        tool = .delete
        message = "Click the zone to delete."
    }

    /// Back to picking (Escape, or a tool that was changed its mind).
    func cancelTool() {
        guard tool != .pick || draft != nil else { return }
        tool = .pick
        draft = nil
        message = Self.idleMessage
    }

    func delete(zone k: Int) {
        guard zoneSet.zones.indices.contains(k) else { return }
        var zones = zoneSet.zones
        zones.remove(at: k)
        change(zones: zones)
        selected = nil
        tool = .pick
        message = "\(TrackpadZoneLabels.name(zone: k)) deleted."
    }

    // MARK: The pad

    /// A click on the pad at (x, y): with the pick tool the zone under it is selected (and returned, for its menu to open); with the delete tool it is
    /// deleted. A click where there is no zone selects nothing.
    @discardableResult
    func click(atX x: Double, y: Double) -> Int? {
        let k = zoneSet.zone(atX: x, y: y)
        switch tool {
        case .pick:
            selected = k
            return k
        case .delete:
            if let k { delete(zone: k) } else { message = "Click the zone to delete." }
            return nil
        case .add:
            return nil
        }
    }

    /// ＋ Add zone, the drag's start: refused where a zone is.
    func beginDraft(atX x: Double, y: Double) {
        guard tool == .add else { return }
        if zoneSet.zone(atX: x, y: y) != nil { message = "There is a zone there already: start where no zone is."; draft = nil; return }
        draft = TrackpadZoneRules.rect(from: (x, y), to: (x, y))
        dragStart = (x, y)
    }

    private var dragStart: (x: Double, y: Double)?

    func updateDraft(toX x: Double, y: Double) {
        guard tool == .add, let start = dragStart, draft != nil else { return }
        draft = TrackpadZoneRules.rect(from: start, to: (x, y))
    }

    /// The drag is let go: the zone is added if the rules allow it, else the words say why.
    func endDraft() {
        defer { draft = nil; dragStart = nil }
        guard tool == .add, let zone = draft else { return }
        switch TrackpadZoneRules.adding(zone, to: zoneSet.zones) {
        case .success(let zones):
            change(zones: zones)
            selected = zones.count - 1
            tool = .pick
            message = "\(TrackpadZoneLabels.name(zone: zones.count - 1)) added. Click it to choose what it sends."
        case .failure(let why):
            message = why.words
        }
    }

    // MARK: Resizing

    /// The edge of a zone near (x, y), if any: within `tolX` / `tolY` (normalised) of it and along it. The nearest wins.
    func hitEdge(atX x: Double, y: Double, tolX: Double, tolY: Double) -> (zone: Int, edge: TrackpadZoneRules.Edge)? {
        var best: (zone: Int, edge: TrackpadZoneRules.Edge, d: Double)?
        func consider(_ k: Int, _ edge: TrackpadZoneRules.Edge, _ d: Double, _ limit: Double) {
            guard d <= limit, best == nil || d < best!.d else { return }
            best = (k, edge, d)
        }
        for (k, z) in zoneSet.zones.enumerated() {
            let inY = y >= z.y - tolY && y <= z.bottom + tolY, inX = x >= z.x - tolX && x <= z.right + tolX
            if inY { consider(k, .left, abs(x - z.x), tolX); consider(k, .right, abs(x - z.right), tolX) }
            if inX { consider(k, .top, abs(y - z.y), tolY); consider(k, .bottom, abs(y - z.bottom), tolY) }
        }
        return best.map { ($0.zone, $0.edge) }
    }

    func beginResize(zone: Int, edge: TrackpadZoneRules.Edge) {
        guard zoneSet.zones.indices.contains(zone) else { return }
        resizing = (zone, edge, zoneSet.zones)
        selected = zone
    }

    /// The edge follows the pointer to `position` (an x for a left or right edge, a y for a top or bottom one); it stops at the pad, the least size and
    /// the next zone, and the words say which.
    func resize(to position: Double) {
        guard let r = resizing else { return }
        let result = TrackpadZoneRules.resizing(r.base, index: r.zone, edge: r.edge, to: position)
        zoneSet.zones = result.zones
        switch result.stoppedBy {
        case .overlaps?: message = "Stopped at the next zone: zones may not overlap."
        case .tooSmall?: message = "That is the smallest a zone can be."
        case .outside?: message = "A zone has to be on the pad."
        default: message = "Release to keep the size."
        }
    }

    func endResize() {
        guard let r = resizing else { return }
        resizing = nil
        if zoneSet.zones != r.base { change(zones: zoneSet.zones) }
        message = Self.idleMessage
    }

    // MARK: Picks

    func pick(of zone: Int) -> ControlOutput { zoneSet.zones.indices.contains(zone) ? zoneSet.zones[zone].pick : .nothing }

    /// Zone `zone` sends `output` from now on (the pick menu's choice).
    func setPick(_ output: ControlOutput, forZone zone: Int) {
        guard zoneSet.zones.indices.contains(zone), ControlSet.acceptsOnZone(output), zoneSet.zones[zone].pick != output else { return }
        var zones = zoneSet.zones
        zones[zone].pick = output
        change(zones: zones)
        message = "\(TrackpadZoneLabels.name(zone: zone)) sends \(TrackpadZoneLabels.words(output, names: names))."
    }

    private func change(zones: [TrackpadZone]) {
        var next = zoneSet
        next.zones = zones
        next = TrackpadZoneRules.normalised(next)
        zoneSet = next
        save(next)
    }
}

// MARK: The pick menu of a zone

/// A zone's pick menu is the shared presenter's (`RemapMenuPresenter`): the editor is the host of a pseudo control for each zone ("zone3").
extension TrackpadZoneEditor: RemapHosting {
    var isRemapping: Bool { true }
    var clickOpensMenu: Bool { true }
    var remapLayout: ControlLayout? { nil }

    /// The picks of the zones as a mapping of pseudo controls, which is what the key window and the presenter read.
    var mapping: ControlMapping {
        var m = ControlMapping()
        m.extraControlIDs = zoneSet.zones.indices.map { TrackpadZoneLabels.controlID(zone: $0) }
        for (k, z) in zoneSet.zones.enumerated() { m.outputs[TrackpadZoneLabels.controlID(zone: k)] = z.pick }
        return m
    }

    func setRemapMenuControl(_ id: String?) { menuZone = id.flatMap(TrackpadZoneLabels.zone(ofControlID:)) }

    func setOutput(_ output: ControlOutput, for id: String) {
        guard let k = TrackpadZoneLabels.zone(ofControlID: id) else { return }
        setPick(output, forZone: k)
    }

    /// A zone has no "as the controller sends it": its reset is Nothing.
    func resetOutput(for id: String) { setOutput(.nothing, for: id) }

    func pseudoControl(id: String) -> ControlLayout.Control? {
        guard let k = TrackpadZoneLabels.zone(ofControlID: id), zoneSet.zones.indices.contains(k) else { return nil }
        return ControlLayout.Control(id: id, label: TrackpadZoneLabels.name(zone: k), kind: .button, order: k, view: .front, x: 0, y: 0)
    }

    func menuSpecs(for control: ControlLayout.Control, recentKeys: [KeyChord]) -> [RemapMenuItemSpec]? {
        guard let k = TrackpadZoneLabels.zone(ofControlID: control.id), zoneSet.zones.indices.contains(k) else { return nil }
        return TrackpadZoneMenuModel(zone: k, pick: zoneSet.zones[k].pick, names: names, keysAllowed: keysNeedNoPermission, recentKeys: recentKeys).itemSpecs()
    }
}
