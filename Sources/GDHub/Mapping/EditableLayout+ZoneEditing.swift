import Foundation
import CoreGraphics
import AppKit

/// The Zones editor's actions (Edit layout, Zones). Each discrete action writes the layout at once and is one undo step; a
/// drag writes once, on release (`commitZone`). The arithmetic is `ZoneEditModel`'s; the selection state is the editor's.
extension EditableLayout {
    /// True while the Zones part of Edit layout is showing.
    var isEditingZones: Bool { editor.isEditing && editor.editTarget == .zones }

    /// The selected control, when exactly one zone is selected and it is on a view (an unplaced control has no zone to edit;
    /// with several selected there is no single control, only `selectedZoneIDs`).
    var selectedZoneControl: ControlLayout.Control? {
        let ids = selectedZoneIDs
        guard ids.count == 1, let c = layout?.zoneItem(id: ids[0]) else { return nil }
        return c
    }

    /// The selected control's zone as it is drawn now (the cache's), or nil when nothing is selected.
    var selectedZoneGeometry: ZoneGeometry? {
        guard let c = selectedZoneControl, let l = layout else { return nil }
        return zoneGeometry[c.id] ?? l.geometry(of: c)
    }

    /// The pixels of the view image a control sits on.
    func zoneImageSize(of control: ControlLayout.Control) -> CGSize {
        let info = layout?.images.info(for: control.view)
        return CGSize(width: info?.width ?? 0, height: info?.height ?? 0)
    }

    // MARK: Writing

    /// One discrete editing action is one undo step: the burst open before it is closed, and closed again after it, so the
    /// next edit (within the autosave's 0.4 s) is a step of its own.
    func discreteEdit(_ body: () -> Void) {
        editor.closeUndoBurst()
        body()
        editor.closeUndoBurst()
    }

    /// Writes a zone (nil resets it to the control's own x, y and radius) as one undo step, through `setZone`'s sanitizing.
    func commitZone(_ zone: Zone?, for id: String) {
        guard editor.isEditing else { return }
        discreteEdit { setZone(zone, for: id) }
    }

    // MARK: Selection and shape

    /// Selects the control's zone alone (nil: nothing, a selected line too). Ignored while an outline is being redrawn.
    func selectZone(_ id: String?) {
        guard editor.isEditing, editor.redraw == nil else { return }
        let ids = id.map { [$0] } ?? []
        if editor.zoneSelection != ids { editor.zoneSelection = ids }
        editor.selectedPoint = nil
        editor.selectedLine = nil
        editor.zoneNote = nil
    }

    /// Circle / Pill / Rectangle / Polygon: the zone refitted to its own box (`Zone.converted`); the current shape is a no-op.
    func setZoneShape(_ shape: Zone.Shape) {
        guard let c = selectedZoneControl, c.follow == nil, editor.redraw == nil, let g = selectedZoneGeometry, g.zone.shape != shape else { return }
        editor.selectedPoint = nil
        commitZone(Zone.converted(to: shape, from: g), for: c.id)
    }

    /// Reset zone: a button's own x, y and radius again; a light's default pill at its x, y (`ZoneListModel.resetZone`).
    func resetSelectedZone() {
        guard let c = selectedZoneControl, c.follow == nil, editor.redraw == nil, ZoneListModel.canReset(c) else { return }
        editor.selectedPoint = nil
        commitZone(ZoneListModel.resetZone(for: c), for: c.id)
    }

    // MARK: The list of zones not placed yet

    /// The controls waiting in the list, in layout order. Buttons only (Mapping shares it); lights wait in `unplacedLights`.
    var unplacedControls: [ControlLayout.Control] { layout.map(ZoneListModel.unplaced) ?? [] }

    /// The lights waiting in the list (the Zones strip's second group), in the description's order.
    var unplacedLights: [ControlLayout.Control] { layout.map(ZoneListModel.unplacedLights) ?? [] }

    /// Back to the list: the selected control is taken off its view (`placed = false`; its zone and label fields stay for
    /// when it is dropped again) and nothing is selected. One undo step.
    func sendSelectedZoneBackToList() {
        guard let c = selectedZoneControl, editor.redraw == nil else { return }
        editor.selectedPoint = nil
        selectZone(nil)
        discreteEdit { updateControl(c.id) { $0.placed = false } }
    }

    /// True while a chip of the list may be dropped on a view: Zones is showing, no outline is being redrawn, and a chip is
    /// being dragged whose control is still waiting.
    var canAcceptZoneDrop: Bool {
        guard isEditingZones, editor.redraw == nil, let id = editor.draggingZoneID, let c = layout?.zoneItem(id: id) else { return false }
        return !c.isPlaced
    }

    /// What a view's `onDrop` calls. The text is read asynchronously, so the decision made here is only whether a chip of the
    /// list is being dragged (anything else returns false); the payload is checked against the layout when it has arrived
    /// (`dropZone`), and a foreign text that got this far changes nothing.
    func acceptZoneDrop(providers: [NSItemProvider], side: ControlLayout.Side, at location: CGPoint, view: ViewGeometry) -> Bool {
        defer { editor.draggingZoneID = nil; if editor.dropTarget != nil { editor.dropTarget = nil } }
        guard canAcceptZoneDrop, let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return false }
        _ = provider.loadObject(ofClass: NSString.self) { [weak self] object, _ in
            let text = object as? NSString
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    _ = self?.dropZone(payload: text.map { $0 as String }, side: side, at: location, view: view)
                }
            }
        }
        return true
    }

    /// Places the control named by `payload` on `side` where it was dropped (`location` in the view's own space, the one
    /// `view` describes), selects it, and writes it as one undo step. False (nothing changes) for a payload that is not a
    /// chip of the list, a control that is placed already or is not in the layout, or when Zones is not showing.
    @discardableResult
    func dropZone(payload: String?, side: ControlLayout.Side, at location: CGPoint, view: ViewGeometry) -> Bool {
        editor.draggingZoneID = nil
        if editor.dropTarget != nil { editor.dropTarget = nil }
        guard isEditingZones, editor.redraw == nil, let l = layout, view.imgW > 0, view.imgH > 0,
              let payload, let id = ZoneListModel.controlID(fromPayload: payload),
              let placed = ZoneListModel.dropped(id, onto: side, atFraction: view.toFraction(location), in: l) else { return false }
        discreteEdit { updateControl(id) { $0 = placed } }
        selectZone(id)
        return true
    }

    // MARK: Polygon points

    /// True when Remove point (the button, the ⌫ command and the red ×) would do something: a polygon with a selected point
    /// and more than three points, not while an outline is being redrawn.
    var canRemoveSelectedPoint: Bool {
        guard editor.redraw == nil, selectedZoneControl?.follow == nil, let g = selectedZoneGeometry, let i = editor.selectedPoint else { return false }
        return ZoneEditModel.removed(from: g.zone, point: i) != nil
    }

    @discardableResult
    func removeSelectedPoint() -> Bool {
        guard canRemoveSelectedPoint, let c = selectedZoneControl, let g = selectedZoneGeometry, let i = editor.selectedPoint,
              let r = ZoneEditModel.removed(from: g.zone, point: i) else { return false }
        editor.selectedPoint = r.selection
        commitZone(r.zone, for: c.id)
        return true
    }

    /// Inserts a point after point `i` (at the midpoint of that edge) and selects it. The Zones layer does this on a press
    /// of a +, then goes on dragging the new point; this is the same action for the accessibility press.
    @discardableResult
    func insertPoint(after i: Int) -> Bool {
        guard editor.redraw == nil, let c = selectedZoneControl, c.follow == nil, let g = selectedZoneGeometry,
              let r = ZoneEditModel.inserted(into: g.zone, after: i) else { return false }
        editor.selectedPoint = r.index
        commitZone(r.zone, for: c.id)
        return true
    }

    func selectPoint(_ i: Int?) {
        guard editor.redraw == nil else { return }
        guard let i else { editor.selectedPoint = nil; return }
        guard let g = selectedZoneGeometry, g.zone.shape == .polygon, g.zone.pts.indices.contains(i) else { return }
        editor.selectedPoint = i
    }

    // MARK: Redraw outline

    /// Redraw outline of the selected zone: the next clicks on its view are the corners.
    func beginRedraw() {
        guard let c = selectedZoneControl, c.follow == nil, editor.redraw == nil else { return }
        editor.selectedPoint = nil
        editor.redraw = (c.id, [])
    }

    /// A click while redrawing (`pixel` in the view image's pixels, `scale` screen points per pixel): adds a corner, or
    /// closes the outline when it is a click on the first one with three or more there.
    func redrawClick(atPixel pixel: CGPoint, scale: CGFloat) {
        guard isEditingZones, var r = editor.redraw else { return }
        switch ZoneEditModel.redrawClick(points: r.points, click: pixel, scale: scale) {
        case .add:
            r.points.append(pixel)
            editor.redraw = r
        case .close:
            closeRedraw()
        case .ignore:
            break
        }
    }

    var canCloseRedraw: Bool { isEditingZones && (editor.redraw?.points.count ?? 0) >= Zone.minPolygonPoints }

    /// Closes the outline into a polygon (three or more points) and writes it.
    @discardableResult
    func closeRedraw() -> Bool {
        guard canCloseRedraw, let r = editor.redraw, let c = layout?.zoneItem(id: r.id),
              let z = ZoneEditModel.polygon(from: r.points, imageSize: zoneImageSize(of: c)) else { return false }
        editor.redraw = nil
        editor.selectedPoint = nil
        commitZone(z, for: r.id)
        return true
    }

    func cancelRedraw() {
        if editor.redraw != nil { editor.redraw = nil }
    }

    // MARK: Pointer (the Zones layer's one gesture)

    /// The mirror line tags of a picture as the layer draws them now (the line being dragged at its live place), for the hit
    /// test and the drawing alike.
    func lineTags(side: ControlLayout.Side, view: ViewGeometry, frameSize: CGSize) -> [ZoneEditModel.LineTag] {
        guard isEditingZones, let l = layout else { return [] }
        return ZoneEditModel.lineTags(lines: l.lines(on: side), view: view, frameSize: frameSize, used: usedLineIDs, live: editor.liveLine)
    }

    /// A press at `p` (screen points in the side view's frame). In Redraw it is a corner (or the closing click). Otherwise
    /// it lands on, in this order: the red × beside the selected point (removes it), a handle, a polygon point, a + (inserts
    /// a point and goes on dragging it) of the selected zone, then a mirror line's tag (selects the line; a drag moves it),
    /// then the smallest zone under it (selected first, then moved by the drag; with Shift it is added to or taken out of the
    /// selection and nothing is dragged), then empty space (released as a click it deselects, dragged it draws a box).
    /// `shift` is read once here from the keyboard by default; tests pass it.
    func zonePress(at p: CGPoint, side: ControlLayout.Side, view: ViewGeometry, frameSize: CGSize? = nil,
                   shift: Bool = NSEvent.modifierFlags.contains(.shift)) {
        guard isEditingZones, let l = layout else { return }
        let info = l.images.info(for: side)
        let scale = view.imageScale(info)
        let px = CGPoint(x: (p.x - view.originX) / max(scale, 1e-9), y: (p.y - view.originY) / max(scale, 1e-9))
        editor.zoneDrag = nil
        editor.zoneEmptyPress = nil
        editor.lineDrag = nil
        editor.zoneMarquee = nil
        editor.zonePressShift = shift
        if let r = editor.redraw {
            // Only the view the control is on takes the corners.
            if l.zoneItem(id: r.id)?.view == side { redrawClick(atPixel: px, scale: scale) }
            return
        }
        var selected: (id: String, geometry: ZoneGeometry)?
        // A follower can only be moved (its shape is its leader's): it offers no handles, points or + marks.
        if let c = selectedZoneControl, c.view == side, c.follow == nil, let g = selectedZoneGeometry { selected = (c.id, g) }
        let tags = lineTags(side: side, view: view, frameSize: frameSize ?? CGSize(width: view.originX + view.imgW, height: view.originY + view.imgH))
        let hit = ZoneEditModel.hit(at: p, view: view, info: info, side: side, layout: l, cache: zoneGeometry,
                                    selected: selected, selectedPoint: editor.selectedPoint, lines: tags)
        func start(_ id: String, _ target: ZoneEditModel.Target, _ zone: Zone, inserted: Bool = false) {
            editor.zoneDrag = ZoneDrag(controlID: id, target: target, startZone: zone, startPixel: px, startPoint: p, inserted: inserted)
        }
        switch hit {
        case .removeButton:
            removeSelectedPoint()                        // inert at three points
        case .handle(let h):
            if let s = selected { start(s.id, .handle(h), s.geometry.zone) }
        case .point(let i):
            if let s = selected {
                editor.selectedPoint = i
                start(s.id, .point(i), s.geometry.zone)
            }
        case .insert(let i):
            if let s = selected, let r = ZoneEditModel.inserted(into: s.geometry.zone, after: i) {
                editor.selectedPoint = r.index
                start(s.id, .point(r.index), r.zone, inserted: true)
                setLive(s.id, r.zone)
            }
        case .line(let id):
            if let found = l.mirrorLine(id: id) {
                selectLine(id)
                editor.lineDrag = LineDrag(lineID: id, side: side, startAt: found.line.at, startPoint: p)
            }
        case .zone(let id):
            if shift {
                toggleZoneSelection(id)                  // Shift-click: add or take out; no drag
            } else {
                if editor.zoneSelection != [id] { selectZone(id) }
                if let c = l.zoneItem(id: id) { start(id, .move, (zoneGeometry[id] ?? l.geometry(of: c)).zone) }
            }
        case .none:
            editor.zoneEmptyPress = p
        }
    }

    /// The zone a drag has made by pointer position `p`, always one the layout may hold.
    private func draggedZone(_ d: ZoneDrag, to p: CGPoint, side: ControlLayout.Side, view: ViewGeometry) -> Zone {
        guard let info = layout?.images.info(for: side) else { return d.startZone }
        let scale = max(view.imageScale(info), 1e-9)
        let px = CGPoint(x: (p.x - view.originX) / scale, y: (p.y - view.originY) / scale)
        let size = CGSize(width: info.width, height: info.height)
        let z = ZoneEditModel.apply(d.target, to: d.startZone, imageSize: size,
                                    start: d.startPixel, now: px).sanitized(previous: d.startZone) ?? d.startZone
        // A follower's axes that are reflected across a line are locked; its delta and free axes move with the hand.
        if d.target == .move, let c = layout?.zoneItem(id: d.controlID), let l = layout {
            let lock = l.reflectedAxes(of: c)
            return ZoneFollowModel.lockingMove(z, from: d.startZone, size: size, lockX: lock.x, lockY: lock.y)
        }
        return z
    }

    /// Where a mirror line is when the pointer is at `p` (a fraction of its picture, kept inside the picture): the line's
    /// place at the press plus the pointer's travel along its axis.
    private func draggedLine(_ d: LineDrag, to p: CGPoint, view: ViewGeometry) -> Double {
        guard let line = layout?.mirrorLine(id: d.lineID)?.line else { return d.startAt }
        let at = line.axis == .vertical ? d.startAt + Double(p.x - d.startPoint.x) / Double(max(view.imgW, 1e-9))
                                        : d.startAt + Double(p.y - d.startPoint.y) / Double(max(view.imgH, 1e-9))
        return min(max(at, 0), 1)
    }

    /// The box dragged on empty space of `side`, in frame points.
    private func marqueeRect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// The pointer moved. A drag of a zone: once it is `Metrics.dragSlop` points from the press the zone follows it, as
    /// `liveZone` (and its followers as `liveZones`) only. A drag of a mirror line's tag: `liveLine` and the followers it
    /// moves. A drag from empty space: the selection box.
    func zoneDragged(to p: CGPoint, side: ControlLayout.Side, view: ViewGeometry) {
        guard isEditingZones else { return }
        if var d = editor.zoneDrag {
            if !d.moved {
                guard hypot(p.x - d.startPoint.x, p.y - d.startPoint.y) >= ZoneEditModel.Metrics.dragSlop else { return }
                d.moved = true
                editor.zoneDrag = d
            }
            setLive(d.controlID, draggedZone(d, to: p, side: side, view: view))
        } else if var d = editor.lineDrag {
            if !d.moved {
                guard hypot(p.x - d.startPoint.x, p.y - d.startPoint.y) >= ZoneEditModel.Metrics.dragSlop else { return }
                d.moved = true
                editor.lineDrag = d
            }
            let at = draggedLine(d, to: p, view: view)
            editor.liveLine = (d.lineID, at)
            let zones = mirrorLinePreview(id: d.lineID, at: at)?.zones ?? [:]
            if editor.liveZones != zones { editor.liveZones = zones }
        } else if let s = editor.zoneEmptyPress, editor.redraw == nil {
            guard editor.zoneMarquee != nil || hypot(p.x - s.x, p.y - s.y) >= ZoneEditModel.Metrics.dragSlop else { return }
            editor.zoneMarquee = (side, marqueeRect(from: s, to: p))
        }
    }

    /// The zones of `side` whose box touches `rect` (frame points), in layout order.
    func zonesTouching(_ rect: CGRect, side: ControlLayout.Side, view: ViewGeometry) -> [String] {
        guard let l = layout else { return [] }
        return l.zoneItems.filter { c in
            c.view == side && c.isPlaced
                && ZoneDrawing.hotspotFrame(ZoneDrawing.geometry(of: c, layout: l, cache: zoneGeometry), in: view).intersects(rect)
        }.map(\.id)
    }

    /// The pointer went up. A drag that moved is written once (one undo step); a click on a handle or a zone writes
    /// nothing; a press on a + writes its new point; a mirror line's tag that moved is written once; a box selects the zones
    /// it touches (Shift adds them); a click on empty space deselects (not with Shift).
    func zoneReleased(at p: CGPoint, side: ControlLayout.Side, view: ViewGeometry) {
        let d = editor.zoneDrag, empty = editor.zoneEmptyPress, line = editor.lineDrag, box = editor.zoneMarquee
        let shift = editor.zonePressShift
        editor.zoneDrag = nil
        editor.zoneEmptyPress = nil
        editor.lineDrag = nil
        editor.zoneMarquee = nil
        editor.zonePressShift = false
        if let d {
            if d.moved || d.inserted { commitZone(d.moved ? draggedZone(d, to: p, side: side, view: view) : d.startZone, for: d.controlID) }
            clearLive()
        } else if let line {
            if line.moved { moveMirrorLine(id: line.lineID, at: draggedLine(line, to: p, view: view)) }
            clearLive()
        } else if let s = empty, editor.redraw == nil {
            if box != nil || hypot(p.x - s.x, p.y - s.y) >= ZoneEditModel.Metrics.dragSlop {
                let hit = zonesTouching(marqueeRect(from: s, to: p), side: side, view: view)
                // A box that touches no zone changes nothing (as before: an empty press that turned into a drag never deselected).
                if shift { setZoneSelection(selectedZoneIDs + hit.filter { !selectedZoneIDs.contains($0) }) }
                else if !hit.isEmpty { setZoneSelection(hit) }
            } else if !shift {
                selectZone(nil)
            }
        }
    }

    // MARK: Undo

    var canUndoEdit: Bool { editor.isEditing && !editor.undoStack.isEmpty }

    /// Puts the layout back as it was before the last step (a drag, an align, a zone action, Reset layout, ...).
    func undoEdit() {
        guard editor.isEditing, let previous = editor.popUndo() else { return }
        editor.isUndoing = true
        layout = previous.layout
        if let arrangement = previous.arrangement { windowLayout.restore(arrangement) }
        editor.isUndoing = false
        editor.closeUndoBurst()
        editor.selectedPoint = nil
        clearLive()
        editor.zoneDrag = nil
        editor.lineDrag = nil
        editor.zoneMarquee = nil
        editor.selectedLine = nil
        editor.zoneNote = nil
        pruneZoneSelection()
    }
}
