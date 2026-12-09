import Foundation
import Combine
import os

/// One controller's layout while it is being edited (Edit layout): the layout itself, the zone geometry worked out from it, the editor state,
/// the undo steps, the autosave and the edit session with its snapshot. It reads and writes only its own `LayoutStore`, so one controller's
/// edit can never touch another's files (the 2026-11-10 incident). It moved out of `EnvisionProDevice` unchanged so that every controller's page
/// can edit its drawing with the same code; the Envision keeps one (`EnvisionProDevice.layoutEdit`) and forwards to it.
@MainActor
final class EditableLayout: ObservableObject {
    /// While editing, every change is written to the user layout file shortly after it happens, so a
    /// crash or relaunch never loses work; Done only locks, Cancel restores the snapshot taken at start.
    @Published var layout: ControlLayout? {
        didSet {
            zoneGeometry = ZoneGeometry.cache(for: layout, reusing: zoneGeometry)
            tooCloseMemo = nil
            if editor.isEditing {
                // Undo: a layout that is about to be replaced is one step unless a burst of edits is already open.
                if !editor.isUndoing, !editor.undoBurstOpen, let old = oldValue, old != layout { editor.recordUndo(old) }
                scheduleLayoutAutosave()
                // Zones: a selection never holds a zone that left the view or a mirror line that is gone.
                pruneZoneSelection()
            }
            onChange?()
        }
    }
    /// Every control's zone in image pixels (outline, box, centre, area), by control id: rebuilt when the layout changes,
    /// never per frame, and a control whose zone, x, y, radius and image did not change keeps its geometry. Views and the
    /// overlap rule read this instead of working shapes out again.
    private(set) var zoneGeometry: [String: ZoneGeometry] = [:]
    let editor = LayoutEditor()
    /// This controller's layout files.
    let store: LayoutStore
    /// The arrangement of the views in the window, shared by every controller (`WindowLayout`): moving a view changes it, not this
    /// controller's own file, and shows at once on every controller's page.
    let windowLayout: WindowLayout
    /// The shared arrangement as it was when this edit session began, for Cancel.
    private var arrangementBeforeEdit: [[ControlLayout.Side]]?
    private var windowForward: AnyCancellable?
    /// Where the controller's event log gets what happened (the Envision passes its own).
    var log: (String) -> Void = { _ in }
    /// Called after every change of `layout` (the Envision refreshes its remap conflict from it).
    var onChange: (() -> Void)?

    /// The zones that overlap without one holding the other (`ZoneOverlap.tooClose`), worked out when the Zones editor asks
    /// and kept until the layout changes.
    private var tooCloseMemo: [(String, String)]?
    var zoneTooClose: [(String, String)] {
        if let m = tooCloseMemo { return m }
        guard let l = layout else { return [] }
        let found = ZoneOverlap.tooClose(l, geometry: zoneGeometry)
        tooCloseMemo = found
        return found
    }
    private var autosaveWork: DispatchWorkItem?
    /// True once this edit session has written its one backup (the layout as it was before the edit).
    private var editSessionBackedUp = false
    private var layoutBeforeEdit: ControlLayout?
    private static let layoutLog = Logger(subsystem: GDHubID.subsystem, category: "layout")
    private var editorForward: AnyCancellable?

    init(layout: ControlLayout?, store: LayoutStore, windowLayout: WindowLayout? = nil) {
        self.store = store
        let windowLayout = windowLayout ?? WindowLayout.shared
        self.windowLayout = windowLayout
        self.layout = layout
        self.zoneGeometry = ZoneGeometry.cache(for: layout)
        // The views that observe this object (the zone bars, the strip, the label layer) redraw for the editor state that changes what
        // they show: edit mode, zoom, Labels / Zones, and a zone drag starting or ending (the dragged control's own hotspot is hidden
        // meanwhile). Not for every selection or drag update: those views observe the editor itself for those. (This was the Envision
        // device's `editorForward`; the device now hears it through this object.)
        editorForward = editor.$isEditing.map { _ in () }
            .merge(with: editor.$zoom.map { _ in () },
                   editor.$editTarget.map { _ in () },
                   editor.$liveZone.map { $0?.id }.removeDuplicates().map { _ in () },
                   editor.$liveZones.map { Set($0.keys) }.removeDuplicates().map { _ in () })
            .dropFirst(5)
            .sink { [weak self] _ in self?.objectWillChange.send() }
        // A move on another controller's page redraws this one's.
        windowForward = windowLayout.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    /// The columns of views this controller's page draws: the shared arrangement, with the views it has no picture for skipped.
    var viewColumns: [[ControlLayout.Side]] { windowLayout.columns(for: layout) }

    private func scheduleLayoutAutosave() {
        autosaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.autosaveNow() }
        }
        autosaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// The autosave while editing. Only the first write of a session keeps a backup (the file as it was before the edit);
    /// the later ones would just fill the 40 slots with the session's own intermediate states.
    func autosaveNow() {
        editor.closeUndoBurst()
        guard let l = layout else { return }
        if case .written = store.write(l, backup: !editSessionBackedUp) { editSessionBackedUp = true }
    }

    // MARK: Layout editing

    /// Changes one control and writes the layout once. When what the change touched is something zones are made from (its
    /// zone, x / y / radius / shape, picture, placement or link) the followers of that control are brought up to date in the
    /// same write (`ControlLayout.applyingFollows`, with the control as the one explicit change); a label edit costs nothing
    /// extra. This and `editLayout` are the only callers of the propagation: `didSet`, undo, Cancel, restore, reset and
    /// recovery put back a layout that is already consistent and never propagate.
    func updateControl(_ id: String, _ change: (inout ControlLayout.Control) -> Void) {
        // The id may name a button or a light (a zone item).
        guard let old = layout, let before = old.zoneItem(id: id) else { return }
        var l = old
        l.updateZoneItem(id, change)
        if let after = l.zoneItem(id: id), after.followInputsDiffer(from: before) { l = l.applyingFollows(old: old, explicit: [id]) }
        layout = l
    }

    /// An action on several controls (Align, Follow / Unlink, Follow the first selected, mirror lines): `body` changes a copy
    /// of the layout and returns the ids it changed itself (the explicit ones, which are not re-placed); the followers are
    /// propagated once on that copy and `layout` is assigned once, so the action is one undo step and one autosave. Nothing is
    /// assigned when the result equals the layout. Returns whether the layout changed. Callers that are discrete editing
    /// actions wrap this in `discreteEdit` so a still-open burst of an earlier edit cannot swallow them.
    @discardableResult
    func editLayout(_ body: (inout ControlLayout) -> Set<String>) -> Bool {
        guard let old = layout else { return false }
        var l = old
        let explicit = body(&l)
        let result = l.applyingFollows(old: old, explicit: explicit)
        guard result != old else { return false }
        layout = result
        return true
    }

    /// The highest mirror line number given out per picture in this run, so a removed line's id is not given out again
    /// (`ControlLayout.addMirrorLine(minimumNumber:)`).
    var mirrorLineHighWater: [String: Int] = [:]

    /// Apply a leader preset ("oneCorner", "twoCorners" or nil for straight) to controls, discarding hand-placed corners.
    func setLeaderPreset(_ preset: String?, for ids: Set<String>) {
        for id in ids { updateControl(id) { $0.leaderPreset = preset; $0.leader = nil } }
    }

    /// Starts an edit session: the layout as it is now is kept as this controller's snapshot. The caller decides whether the controller may edit
    /// now (the Envision asks its `ModeGate` first).
    func begin() {
        layoutBeforeEdit = layout
        arrangementBeforeEdit = windowLayout.arrangement
        windowLayout.beginSession()
        if let layout { store.writePreEditSnapshot(layout) }
        editSessionBackedUp = false
        editor.endEditSession()
        editor.isEditing = true
    }

    /// If the app was quit (or relaunched) while editing, autosave has already written the
    /// in-progress state. Offer the layout from before that session instead and keep the autosaved
    /// one as a backup. Called once at startup.
    func recoverInterruptedEditIfNeeded() {
        guard let snapshot = store.recoverInterruptedEdit(current: layout) else { return }      // this device's own snapshot only
        layout = snapshot
        editor.endEditSession()
        log("recovered the layout from before an interrupted edit session (the in-progress one is in layout-backups)")
    }

    func restore(from url: URL) {
        guard let l = store.load(from: url) else { return }
        adopt(restored: l)
        log("layout restored from \(url.lastPathComponent)")
    }

    /// "Restore layout from backup ▸ Built-in layout" of a controller that is not the Envision: the drawing the app bundles for it, saved as its layout.
    func restoreBuiltIn() {
        guard let l = store.loadFromBundle() else { return }
        adopt(restored: l)
        log("layout restored to the built-in drawing")
    }

    /// A restore ends any edit session as Done does: the pending autosave is cancelled (it would write the edited layout over the restored one), and
    /// the before-edit snapshot is deleted once the file really holds the restored layout — left behind, the next start would take it for an
    /// interrupted edit and put the old layout back over the restored one. A failed write keeps the snapshot, as Done does.
    private func adopt(restored l: ControlLayout) {
        autosaveWork?.cancel()
        arrangementBeforeEdit = nil
        editor.isEditing = false
        editor.selection = []
        editor.endEditSession()
        layout = l
        guard store.save(l) else {
            Self.layoutLog.error("Restored layout could not be saved; the before-edit snapshot is kept")
            log("Layout could not be saved")
            return
        }
        store.clearPreEditSnapshot()
    }

    /// Leave edit mode and throw away everything changed since it was entered.
    func cancel() {
        editor.isEditing = false
        autosaveWork?.cancel()
        if let l = layoutBeforeEdit { layout = l; store.save(l) }
        // The shared arrangement is put back too, if this session changed it.
        if let a = arrangementBeforeEdit { windowLayout.restore(a) }
        arrangementBeforeEdit = nil
        store.clearPreEditSnapshot()
        editor.selection = []
        editor.zoom = 1
        editor.endEditSession()
        log("layout edits discarded")
    }

    /// Where leaders leave the selected labels: "side", "below", "above" or nil for automatic.
    func setLeaderAttach(_ attach: String?, for ids: Set<String>) {
        for id in ids { updateControl(id) { $0.leaderAttach = attach } }
    }

    func setLeaderOrientation(_ orientation: String?, for ids: Set<String>) {
        for id in ids { updateControl(id) { $0.leaderOrientation = orientation } }
    }

    /// Swap horizontal-first / vertical-first for each control (relative to what it currently shows).
    func flipLeaderOrientation(for ids: Set<String>) {
        for id in ids {
            updateControl(id) {
                let current = $0.leaderOrientation ?? "auto"
                $0.leaderOrientation = current == "vFirst" ? "hFirst" : (current == "hFirst" ? "vFirst" : "flip")
            }
        }
    }

    func selectAllLabels() {
        editor.selection = Set((layout?.controls ?? []).map(\.id))
    }

    /// Moves a view one step in the window layout shared by every controller (not in this controller's file).
    func moveView(_ side: ControlLayout.Side, dx: Int, dy: Int) {
        setViewColumns(ControlLayout.moving(side, dx: dx, dy: dy, in: viewColumns))
    }

    /// "Make even" under a view: both label spaces the same (`LabelSpace.even`), never less than the labels `need`. One undo
    /// step of its own. Nothing happens when the space is already that.
    func evenLabelSpace(_ side: ControlLayout.Side, need: Double) {
        guard var l = layout else { return }
        let now = l.gutters(for: side)
        let even = LabelSpace.even(now, need: need)
        guard even != now else { return }
        editor.closeUndoBurst()
        l.setGutters(even, for: side)
        layout = l
        editor.closeUndoBurst()
    }

    /// Sets the arrangement of the views for every controller. While editing it is one undo step of its own (Undo puts the arrangement
    /// back); the views this controller has no picture for keep their places in the saved arrangement.
    func setViewColumns(_ cols: [[ControlLayout.Side]]) {
        guard layout != nil, cols != viewColumns else { return }
        let before = windowLayout.arrangement
        if editor.isEditing, let l = layout {
            editor.closeUndoBurst()
            editor.recordUndo(l, arrangement: before)
            editor.closeUndoBurst()
        }
        windowLayout.setColumns(cols)
    }

    /// Lock the layout: leave edit mode and persist it.
    func lock() {
        arrangementBeforeEdit = nil
        editor.isEditing = false
        autosaveWork?.cancel()
        editor.selection = []
        editor.zoom = 1
        editor.endEditSession()
        // Done keeps one more backup (the state the last autosave wrote). The before-edit snapshot is deleted only once
        // the file really holds the layout; otherwise it stays, so the next start can offer the layout from before.
        if let l = layout, !store.save(l, backup: true) {
            Self.layoutLog.error("Layout could not be saved; the before-edit snapshot is kept")
            log("Layout could not be saved")
            return
        }
        store.clearPreEditSnapshot()
        log("layout saved")
    }

    /// Sets (or, with nil, resets) a control's zone through `Zone.sanitized`: a zone with a number that is not finite
    /// keeps the previous one, sizes never reach zero. Returns false when the control is unknown.
    @discardableResult
    func setZone(_ zone: Zone?, for id: String) -> Bool {
        guard layout?.zoneItem(id: id) != nil else { return false }
        updateControl(id) { $0.zone = zone?.sanitized(previous: $0.zone) }
        return true
    }

    func reset() {
        editor.closeUndoBurst()          // while editing the reset is a step of its own (Undo puts the layout back)
        store.deleteUserLayout()
        layout = store.loadFromBundle()
        editor.selection = []
        editor.switchTarget(editor.editTarget)      // drops a selected point, an outline being redrawn and a drag
        log("layout reset to built-in")
    }

    /// The font toolbar's change (`FontToolbar`): `change` edits a copy of the label font; the lock range is kept in order.
    func setFont(_ change: (inout ControlLayout.LabelFont) -> Void) {
        guard var l = layout else { return }
        var f = l.font
        change(&f)
        if f.minSize > f.maxSize { f.minSize = f.maxSize }
        l.labelFont = f
        layout = l
    }

    /// The gutter sliders' change (`GutterSliders`): the side's left and / or right label space.
    func setGutters(for side: ControlLayout.Side, left: Double? = nil, right: Double? = nil) {
        guard var l = layout else { return }
        var g = l.gutters(for: side)
        if let left { g.left = left }
        if let right { g.right = right }
        l.setGutters(g, for: side)
        layout = l
    }
}
