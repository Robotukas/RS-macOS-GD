import Foundation
import CoreGraphics
import AppKit

/// The Envision's layout editing: one-line forwarders to its `EditableLayout` (`layoutEdit`), where the state and the actions live, so every
/// caller of the device (views, menus, tests) keeps the names it always had. Only what is the device's own stays here: asking the `ModeGate`
/// before an edit session begins.
extension EnvisionProDevice {
    // MARK: State

    var layout: ControlLayout? {
        get { layoutEdit.layout }
        set { layoutEdit.layout = newValue }
    }
    var zoneGeometry: [String: ZoneGeometry] { layoutEdit.zoneGeometry }
    var editor: LayoutEditor { layoutEdit.editor }
    var zoneTooClose: [(String, String)] { layoutEdit.zoneTooClose }
    var mirrorLineHighWater: [String: Int] {
        get { layoutEdit.mirrorLineHighWater }
        set { layoutEdit.mirrorLineHighWater = newValue }
    }

    // MARK: The edit session

    /// Starts Edit layout, unless the mode gate refuses (Developer mode, Mapping, ...).
    func beginEditingLayout() {
        guard modeGate.canBeginEditing else { return }
        layoutEdit.begin()
    }
    func lockLayout() { layoutEdit.lock() }
    func cancelEditingLayout() { layoutEdit.cancel() }
    func restoreLayout(from url: URL) { layoutEdit.restore(from: url) }
    func recoverInterruptedEditIfNeeded() { layoutEdit.recoverInterruptedEditIfNeeded() }
    func resetLayout() { layoutEdit.reset() }
    func autosaveLayoutNow() { layoutEdit.autosaveNow() }

    // MARK: Labels

    func updateControl(_ id: String, _ change: (inout ControlLayout.Control) -> Void) { layoutEdit.updateControl(id, change) }
    @discardableResult
    func editLayout(_ body: (inout ControlLayout) -> Set<String>) -> Bool { layoutEdit.editLayout(body) }
    func setLeaderPreset(_ preset: String?, for ids: Set<String>) { layoutEdit.setLeaderPreset(preset, for: ids) }
    func setLeaderAttach(_ attach: String?, for ids: Set<String>) { layoutEdit.setLeaderAttach(attach, for: ids) }
    func setLeaderOrientation(_ orientation: String?, for ids: Set<String>) { layoutEdit.setLeaderOrientation(orientation, for: ids) }
    func flipLeaderOrientation(for ids: Set<String>) { layoutEdit.flipLeaderOrientation(for: ids) }
    func selectAllLabels() { layoutEdit.selectAllLabels() }
    func moveView(_ side: ControlLayout.Side, dx: Int, dy: Int) { layoutEdit.moveView(side, dx: dx, dy: dy) }
    func evenLabelSpace(_ side: ControlLayout.Side, need: Double) { layoutEdit.evenLabelSpace(side, need: need) }
    func setViewColumns(_ cols: [[ControlLayout.Side]]) { layoutEdit.setViewColumns(cols) }
    @discardableResult
    func setZone(_ zone: Zone?, for id: String) -> Bool { layoutEdit.setZone(zone, for: id) }

    // MARK: Zones: editing

    var isEditingZones: Bool { layoutEdit.isEditingZones }
    var selectedZoneControl: ControlLayout.Control? { layoutEdit.selectedZoneControl }
    var selectedZoneGeometry: ZoneGeometry? { layoutEdit.selectedZoneGeometry }
    func zoneImageSize(of control: ControlLayout.Control) -> CGSize { layoutEdit.zoneImageSize(of: control) }
    func discreteEdit(_ body: () -> Void) { layoutEdit.discreteEdit(body) }
    func commitZone(_ zone: Zone?, for id: String) { layoutEdit.commitZone(zone, for: id) }
    func selectZone(_ id: String?) { layoutEdit.selectZone(id) }
    func setZoneShape(_ shape: Zone.Shape) { layoutEdit.setZoneShape(shape) }
    func resetSelectedZone() { layoutEdit.resetSelectedZone() }
    var unplacedControls: [ControlLayout.Control] { layoutEdit.unplacedControls }
    var unplacedLights: [ControlLayout.Control] { layoutEdit.unplacedLights }
    func sendSelectedZoneBackToList() { layoutEdit.sendSelectedZoneBackToList() }
    var canAcceptZoneDrop: Bool { layoutEdit.canAcceptZoneDrop }
    func acceptZoneDrop(providers: [NSItemProvider], side: ControlLayout.Side, at location: CGPoint, view: ViewGeometry) -> Bool {
        layoutEdit.acceptZoneDrop(providers: providers, side: side, at: location, view: view)
    }
    @discardableResult
    func dropZone(payload: String?, side: ControlLayout.Side, at location: CGPoint, view: ViewGeometry) -> Bool {
        layoutEdit.dropZone(payload: payload, side: side, at: location, view: view)
    }
    var canRemoveSelectedPoint: Bool { layoutEdit.canRemoveSelectedPoint }
    @discardableResult
    func removeSelectedPoint() -> Bool { layoutEdit.removeSelectedPoint() }
    @discardableResult
    func insertPoint(after i: Int) -> Bool { layoutEdit.insertPoint(after: i) }
    func selectPoint(_ i: Int?) { layoutEdit.selectPoint(i) }
    func beginRedraw() { layoutEdit.beginRedraw() }
    func redrawClick(atPixel pixel: CGPoint, scale: CGFloat) { layoutEdit.redrawClick(atPixel: pixel, scale: scale) }
    var canCloseRedraw: Bool { layoutEdit.canCloseRedraw }
    @discardableResult
    func closeRedraw() -> Bool { layoutEdit.closeRedraw() }
    func cancelRedraw() { layoutEdit.cancelRedraw() }
    func lineTags(side: ControlLayout.Side, view: ViewGeometry, frameSize: CGSize) -> [ZoneEditModel.LineTag] {
        layoutEdit.lineTags(side: side, view: view, frameSize: frameSize)
    }
    func zonePress(at p: CGPoint, side: ControlLayout.Side, view: ViewGeometry, frameSize: CGSize? = nil,
                   shift: Bool = NSEvent.modifierFlags.contains(.shift)) {
        layoutEdit.zonePress(at: p, side: side, view: view, frameSize: frameSize, shift: shift)
    }
    func zoneDragged(to p: CGPoint, side: ControlLayout.Side, view: ViewGeometry) { layoutEdit.zoneDragged(to: p, side: side, view: view) }
    func zonesTouching(_ rect: CGRect, side: ControlLayout.Side, view: ViewGeometry) -> [String] {
        layoutEdit.zonesTouching(rect, side: side, view: view)
    }
    func zoneReleased(at p: CGPoint, side: ControlLayout.Side, view: ViewGeometry) { layoutEdit.zoneReleased(at: p, side: side, view: view) }
    var canUndoEdit: Bool { layoutEdit.canUndoEdit }
    func undoEdit() { layoutEdit.undoEdit() }

    // MARK: Zones: follow, mirror lines, Align

    @discardableResult
    func follow(_ id: String, leader: String, mirrorV: String? = nil, mirrorH: String? = nil,
                position: ZoneFollow.Position = .off) -> Bool {
        layoutEdit.follow(id, leader: leader, mirrorV: mirrorV, mirrorH: mirrorH, position: position)
    }
    func unlink(_ id: String) { layoutEdit.unlink(id) }
    @discardableResult
    func followFirst(_ ids: [String], mirrorV: String? = nil, mirrorH: String? = nil,
                     position: ZoneFollow.Position = .off) -> [String] {
        layoutEdit.followFirst(ids, mirrorV: mirrorV, mirrorH: mirrorH, position: position)
    }
    func followCandidates(for id: String) -> [ControlLayout.Control] { layoutEdit.followCandidates(for: id) }
    @discardableResult
    func alignZones(_ ids: [String], _ action: ZoneAlignAction) -> [String] { layoutEdit.alignZones(ids, action) }
    @discardableResult
    func addMirrorLine(side: ControlLayout.Side, axis: MirrorLine.Axis) -> String? { layoutEdit.addMirrorLine(side: side, axis: axis) }
    func mirrorLinePreview(id: String, at: Double) -> (layout: ControlLayout, zones: [String: Zone])? {
        layoutEdit.mirrorLinePreview(id: id, at: at)
    }
    func moveMirrorLine(id: String, at: Double) { layoutEdit.moveMirrorLine(id: id, at: at) }
    func removeMirrorLine(id: String) { layoutEdit.removeMirrorLine(id: id) }
    func liveFollowers(for draggedId: String, zone: Zone) -> [String: Zone] { layoutEdit.liveFollowers(for: draggedId, zone: zone) }

    // MARK: Zones: selection

    var selectedZoneIDs: [String] { layoutEdit.selectedZoneIDs }
    var selectedZoneControls: [ControlLayout.Control] { layoutEdit.selectedZoneControls }
    var selectedLineInfo: (side: ControlLayout.Side, line: MirrorLine)? { layoutEdit.selectedLineInfo }
    func toggleZoneSelection(_ id: String) { layoutEdit.toggleZoneSelection(id) }
    func addToZoneSelection(_ id: String) { layoutEdit.addToZoneSelection(id) }
    func setZoneSelection(_ ids: [String]) { layoutEdit.setZoneSelection(ids) }
    func selectLine(_ id: String?) { layoutEdit.selectLine(id) }
    func pruneZoneSelection() { layoutEdit.pruneZoneSelection() }
    func performAlign(_ action: LayoutEditor.AlignAction) { layoutEdit.performAlign(action) }
    func canPerformAlign(_ action: LayoutEditor.AlignAction) -> Bool { layoutEdit.canPerformAlign(action) }
    func canAlignZones(_ action: ZoneAlignAction) -> Bool { layoutEdit.canAlignZones(action) }
    @discardableResult
    func alignSelectedZones(_ action: ZoneAlignAction) -> String? { layoutEdit.alignSelectedZones(action) }
    func followLeaderChoices(for id: String) -> [(id: String, label: String)] { layoutEdit.followLeaderChoices(for: id) }
    func mirrorChoices(for id: String, axis: MirrorLine.Axis) -> [(id: String?, title: String)] {
        layoutEdit.mirrorChoices(for: id, axis: axis)
    }
    func followSummary(for id: String) -> String? { layoutEdit.followSummary(for: id) }
    func followedByText(for id: String) -> String? { layoutEdit.followedByText(for: id) }
    func changeLeader(of id: String, to leader: String?) { layoutEdit.changeLeader(of: id, to: leader) }
    func changeMirror(of id: String, axis: MirrorLine.Axis, to line: String?) { layoutEdit.changeMirror(of: id, axis: axis, to: line) }
    func changePosition(of id: String, to position: ZoneFollow.Position) { layoutEdit.changePosition(of: id, to: position) }
    @discardableResult
    func followFirstSelected(mirrorV: String? = nil, mirrorH: String? = nil, position: ZoneFollow.Position = .off) -> [String] {
        layoutEdit.followFirstSelected(mirrorV: mirrorV, mirrorH: mirrorH, position: position)
    }
    var newLineSide: ControlLayout.Side? { layoutEdit.newLineSide }
    @discardableResult
    func addLine(axis: MirrorLine.Axis) -> String? { layoutEdit.addLine(axis: axis) }
    func removeSelectedLine() { layoutEdit.removeSelectedLine() }
    var usedLineIDs: Set<String> { layoutEdit.usedLineIDs }
    func setLive(_ id: String, _ zone: Zone) { layoutEdit.setLive(id, zone) }
    func clearLive() { layoutEdit.clearLive() }
}
