import SwiftUI
import AppKit

/// The arithmetic of Align and of snapping a dragged label, kept pure (values in, values out) so it can be tested without a view. It moved
/// out of `CalloutLayer` unchanged; `CalloutEditing.align` applies what `moves` returns.
enum CalloutAlign {
    typealias Placed = CalloutGeometry.Placed

    /// One label's move for an Align action: how far (in the shared "grid" space, which equals the layer's space: every view has one scale)
    /// and, for the edge actions, the edge kind the label is anchored by afterwards.
    struct Move: Equatable {
        let id: String
        let dx: CGFloat
        let dy: CGFloat
        let kind: ControlLayout.LabelAnchor?
    }

    /// The moves that carry out `action` for the labels of one view. `frames` is every label's frame in the shared grid space,
    /// `selection` the selected ids and `controlIDs` the ids of this view's controls; the targets come from every selected label that
    /// has a frame (so labels in different views line up) and the result holds only this view's own members, in the order they are applied.
    /// Nothing when too few labels are selected (`AlignAction.minimumSelection`) or none of them is in this view.
    static func moves(_ action: LayoutEditor.AlignAction, frames: [String: CGRect], selection: Set<String>,
                      controlIDs: [String]) -> [Move] {
        let all = selection.filter { frames[$0] != nil }
        guard all.count >= action.minimumSelection else { return [] }
        let mine = controlIDs.filter { all.contains($0) }
        guard !mine.isEmpty else { return [] }
        func f(_ id: String) -> CGRect { frames[id]! }
        var out: [Move] = []
        func move(_ id: String, dx: CGFloat, dy: CGFloat, kind: ControlLayout.LabelAnchor? = nil) {
            out.append(Move(id: id, dx: dx, dy: dy, kind: kind))
        }
        switch action {
        case .leftEdges:
            let target = all.map { f($0).minX }.min()!
            for id in mine { move(id, dx: target - f(id).minX, dy: 0, kind: .leading) }
        case .rightEdges:
            let target = all.map { f($0).maxX }.max()!
            for id in mine { move(id, dx: target - f(id).maxX, dy: 0, kind: .trailing) }
        case .centersHorizontal:
            let target = all.map { f($0).midX }.reduce(0, +) / CGFloat(all.count)
            for id in mine { move(id, dx: target - f(id).midX, dy: 0, kind: .center) }
        case .topEdges:
            let target = all.map { f($0).minY }.min()!
            for id in mine { move(id, dx: 0, dy: target - f(id).minY) }
        case .bottomEdges:
            let target = all.map { f($0).maxY }.max()!
            for id in mine { move(id, dx: 0, dy: target - f(id).maxY) }
        case .sameRow:
            let target = all.map { f($0).midY }.reduce(0, +) / CGFloat(all.count)
            for id in mine { move(id, dx: 0, dy: target - f(id).midY) }
        case .distributeVertically:
            let sorted = all.sorted { f($0).midY < f($1).midY }
            guard sorted.count > 2 else { return out }
            let top = f(sorted.first!).midY, bottom = f(sorted.last!).midY
            let step = (bottom - top) / CGFloat(sorted.count - 1)
            for (i, id) in sorted.enumerated() where mine.contains(id) {
                move(id, dx: 0, dy: (top + step * CGFloat(i)) - f(id).midY)
            }
        case .distributeHorizontally:
            let sorted = all.sorted { f($0).midX < f($1).midX }
            guard sorted.count > 2 else { return out }
            let left = f(sorted.first!).midX, right = f(sorted.last!).midX
            let step = (right - left) / CGFloat(sorted.count - 1)
            for (i, id) in sorted.enumerated() where mine.contains(id) {
                move(id, dx: (left + step * CGFloat(i)) - f(id).midX, dy: 0)
            }
        }
        return out
    }

    /// Snap to other labels' anchor x (same edge kind) or y when within a few points.
    static func snapped(_ p: CGPoint, kind: ControlLayout.LabelAnchor, excluding id: String, in placed: [String: Placed]) -> CGPoint {
        var out = p
        let tol: CGFloat = 6
        for (oid, o) in placed where oid != id {
            if o.kind == kind && abs(o.anchor.x - p.x) < tol { out.x = o.anchor.x }
            if abs(o.anchor.y - p.y) < tol { out.y = o.anchor.y }
        }
        return out
    }
}

/// What Edit layout → Labels does to the labels of one drawn view: the marquee, dragging labels (one or the selection, snapped on release),
/// the leader hit strips, the corner / end / target handles, the label's context menu, Align and Make even. It moved out of `CalloutLayer`
/// (`ControllerView.swift`) without being rewritten, so that every controller's page can edit its labels the same way: it reads and
/// writes only the `EditableLayout` it is given (the layout, the editor state), never a device. `CalloutLayer` keeps how a label looks.
@MainActor
struct CalloutEditing {
    typealias Placed = CalloutGeometry.Placed

    let edit: EditableLayout
    let controls: [ControlLayout.Control]
    let side: ControlLayout.Side
    let layout: ControlLayout
    /// Where the controller image sits inside the framed area, and its drawn size.
    let view: ViewGeometry
    let fontSize: CGFloat

    var editor: LayoutEditor { edit.editor }
    private var viewKey: String { side.rawValue }
    private var size: CGSize { view.size }
    private var origin: CGPoint { view.origin }

    /// Edit layout with Labels showing: the handles, the marquee and the leader hit strips are there. With Zones showing the
    /// labels are only drawn (dimmed, the selected zone's label in blue).
    var labelsEditing: Bool { editor.isEditing && editor.editTarget == .labels }
    var zonesEditing: Bool { editor.isEditing && editor.editTarget == .zones }

    /// The pure part (placements, leaders, pill rectangles), built from what the editor holds now (measured pill sizes, live drag anchors).
    var geo: CalloutGeometry {
        CalloutGeometry(controls: controls, side: side, layout: layout, view: view, fontSize: fontSize,
                        cache: edit.zoneGeometry, pillSizes: editor.pillSizes, liveAnchors: editor.liveAnchors)
    }

    private func anchor(_ c: ControlLayout.Control) -> (x: Double, y: Double) { geo.anchor(c) }
    private func toFraction(_ p: CGPoint) -> (Double, Double) { view.toFraction(p) }
    /// Placements as stored in the layout, ignoring an in-progress drag.
    private var basePlacements: [String: Placed] { geo.basePlacements }
    /// User positions win; then column labels (stacked and pushed apart); then per-control offsets.
    private var placements: [String: Placed] { geo.placements }
    private func corners(_ c: ControlLayout.Control, _ p: Placed) -> [CGPoint] { geo.corners(c, p) }
    private func leaderPoints(_ c: ControlLayout.Control, _ p: Placed) -> [CGPoint] { geo.leaderPoints(c, p) }
    /// Rendered rectangle of a label pill (frame coordinates).
    private func pillRect(_ id: String, _ p: Placed) -> CGRect { geo.pillRect(id, p) }

    // MARK: Leaders

    /// Turn a preset into explicit corners so they can be edited individually.
    private func materializeCorners(_ c: ControlLayout.Control, _ p: Placed) {
        guard c.leader == nil else { return }
        let cs = corners(c, p).map { pt -> [Double] in let (fx, fy) = toFraction(pt); return [fx, fy] }
        edit.updateControl(c.id) { $0.leader = cs.isEmpty ? [] : cs; $0.leaderPreset = nil }
    }

    /// Drag the point where the leader meets the label; stored relative to the pill so it survives resizes.
    private func moveEnd(_ c: ControlLayout.Control, _ p: Placed, to pt: CGPoint) {
        let rect = pillRect(c.id, p)
        let dx = max(-0.5, min(0.5, (pt.x - rect.midX) / max(rect.width, 1)))
        let dy = max(-0.5, min(0.5, (pt.y - rect.midY) / max(rect.height, 1)))
        edit.updateControl(c.id) { $0.leaderEndDx = dx; $0.leaderEndDy = dy }
    }

    /// Drag the point where the leader meets the control.
    private func moveTarget(_ c: ControlLayout.Control, to pt: CGPoint) {
        let (fx, fy) = toFraction(pt)
        let a = anchor(c)
        edit.updateControl(c.id) { $0.leaderTargetDx = fx - a.x; $0.leaderTargetDy = fy - a.y }
    }

    private func addCorner(_ c: ControlLayout.Control, segment: Int, at p: CGPoint) {
        if let pl = placements[c.id] { materializeCorners(c, pl) }
        let (fx, fy) = toFraction(p)
        edit.updateControl(c.id) {
            var l = $0.leader ?? []
            l.insert([fx, fy], at: min(segment, l.count))
            $0.leader = l
        }
    }

    private func removeCorner(_ c: ControlLayout.Control, index: Int) {
        edit.updateControl(c.id) {
            guard var l = $0.leader, l.indices.contains(index) else { return }
            l.remove(at: index)
            $0.leader = l.isEmpty ? nil : l
        }
    }

    private func moveCorner(_ c: ControlLayout.Control, index: Int, to raw: CGPoint) {
        guard let pl = placements[c.id] else { return }
        materializeCorners(c, pl)
        var p = raw
        if editor.orthogonal {
            // Snap to the neighbouring points so the adjacent segments become horizontal / vertical.
            let pts = leaderPoints(c, pl)          // [start] + corners + [end]
            let prev = pts[index], next = pts[index + 2]
            let tol: CGFloat = 10
            if abs(p.x - prev.x) < tol { p.x = prev.x } else if abs(p.x - next.x) < tol { p.x = next.x }
            if abs(p.y - prev.y) < tol { p.y = prev.y } else if abs(p.y - next.y) < tol { p.y = next.y }
        }
        let (fx, fy) = toFraction(p)
        edit.updateControl(c.id) {
            guard var l = $0.leader, l.indices.contains(index) else { return }
            l[index] = [fx, fy]
            $0.leader = l
        }
    }

    // MARK: Labels

    /// "Make even": every label of this view as drawn (left and right edge as fractions of the picture's width), so the
    /// even space is never narrower than the labels need.
    func makeEven() {
        let placed = basePlacements
        let spans = controls.compactMap { c -> (left: Double, right: Double)? in
            guard let p = placed[c.id], size.width > 0 else { return nil }
            let r = pillRect(c.id, p)
            return (Double((r.minX - origin.x) / size.width), Double((r.maxX - origin.x) / size.width))
        }
        edit.evenLabelSpace(side, need: LabelSpace.need(labelSpans: spans))
    }

    /// Store a label position. When `oldCenter` (the pill centre before the move) is given, hand-placed
    /// leader corners are carried along by the same offset so the leader keeps its shape.
    private func setLabel(_ id: String, anchor: CGPoint, kind: ControlLayout.LabelAnchor, oldCenter: CGPoint? = nil) {
        let (fx, fy) = toFraction(anchor)
        var shift: (Double, Double)? = nil
        if let old = oldCenter {
            let newRect = pillRect(id, Placed(anchor: anchor, kind: kind))
            shift = (Double(newRect.midX - old.x) / Double(size.width), Double(newRect.midY - old.y) / Double(size.height))
        }
        edit.updateControl(id) {
            $0.labelX = fx; $0.labelY = fy; $0.labelAnchor = kind
            if let (dx, dy) = shift, let l = $0.leader {
                $0.leader = l.map { $0.count == 2 ? [$0[0] + dx, $0[1] + dy] : $0 }
            }
        }
    }

    private func pillCenter(_ id: String, _ placed: [String: Placed]) -> CGPoint? {
        placed[id].map { let r = pillRect(id, $0); return CGPoint(x: r.midX, y: r.midY) }
    }

    /// Align the selected labels. Targets are computed from every selected label's frame in the shared
    /// grid space (so labels in different views line up; `CalloutAlign.moves`); this layer then moves only its own members.
    /// All views share one scale, so a grid-space offset equals a layer-space offset.
    func align(_ action: LayoutEditor.AlignAction) {
        let placed = placements
        let moves = CalloutAlign.moves(action, frames: editor.pillFrames, selection: editor.selection, controlIDs: controls.map(\.id))
        for m in moves {
            guard let p = placed[m.id] else { continue }
            let k = m.kind ?? p.kind
            let r = pillRect(m.id, p)
            // Anchor x for the (possibly new) edge kind, shifted by dx.
            let x: CGFloat
            switch k { case .leading: x = r.minX + m.dx; case .trailing: x = r.maxX + m.dx; case .center: x = r.midX + m.dx }
            setLabel(m.id, anchor: CGPoint(x: x, y: p.anchor.y + m.dy), kind: k, oldCenter: pillCenter(m.id, placed))
        }
    }

    /// Move the dragged label (snapped) and carry every other selected label in this view by the same delta.
    func dragLabels(_ c: ControlLayout.Control, _ pl: Placed, _ placed: [String: Placed], translation: CGSize) {
        let origin = editor.dragOrigin[c.id] ?? pl.anchor
        editor.dragOrigin[c.id] = origin
        // No snapping while the pointer moves (it reads as jitter); the release snaps instead.
        let raw = CGPoint(x: origin.x + translation.width, y: origin.y + translation.height)
        DragLog.record("drag \(c.id) origin=\(Int(origin.x)),\(Int(origin.y)) t=\(Int(translation.width)),\(Int(translation.height)) -> \(Int(raw.x)),\(Int(raw.y)) plAnchor=\(Int(pl.anchor.x)),\(Int(pl.anchor.y))")
        let group = editor.selection.contains(c.id) && editor.selection.count > 1
        var live = editor.liveAnchors
        live[c.id] = raw
        if group {
            let delta = CGSize(width: raw.x - origin.x, height: raw.y - origin.y)
            for other in controls where other.id != c.id && editor.selection.contains(other.id) {
                guard let op = placed[other.id] else { continue }
                let o = editor.dragOrigin[other.id] ?? op.anchor
                editor.dragOrigin[other.id] = o
                live[other.id] = CGPoint(x: o.x + delta.width, y: o.y + delta.height)
            }
        }
        editor.liveAnchors = live
    }

    /// Write the dragged positions into the layout (one change, one autosave) and clear the live state.
    /// A single dragged label is stored by its centre: an edge anchor keeps that edge fixed, so with a
    /// fixed-size font the pill's centre (and a Below / Above leader) would drift as the view zooms.
    /// Group drags keep their anchors so aligned edges stay aligned.
    func commitDrag(_ placed: [String: Placed]) {
        var live = editor.liveAnchors
        let origins = editor.dragOrigin
        editor.liveAnchors = [:]
        editor.dragOrigin = [:]
        let single = live.count == 1
        let before = basePlacements
        // Snap once on release: the primary dragged label snaps to neighbours, the rest follow its shift.
        if let primary = live.keys.sorted().first(where: { origins[$0] != nil }) ?? live.keys.first,
           let p = live[primary], let kind = placed[primary]?.kind {
            let others = placed.filter { !live.keys.contains($0.key) }
            let snappedPoint = CalloutAlign.snapped(p, kind: kind, excluding: primary, in: others)
            let shift = CGSize(width: snappedPoint.x - p.x, height: snappedPoint.y - p.y)
            for (id, a) in live { live[id] = CGPoint(x: a.x + shift.width, y: a.y + shift.height) }
        }
        for (id, anchor) in live {
            guard let kind = placed[id]?.kind else { continue }
            let old = pillCenter(id, before)
            if single && kind != .center {
                let rect = pillRect(id, Placed(anchor: anchor, kind: kind))
                setLabel(id, anchor: CGPoint(x: rect.midX, y: rect.midY), kind: .center, oldCenter: old)
            } else {
                setLabel(id, anchor: anchor, kind: kind, oldCenter: old)
            }
        }
    }

    // MARK: Views and gestures

    /// Empty-space gestures: drag draws a selection box (Shift adds to the selection), click clears it.
    func marqueeBackground(_ placed: [String: Placed]) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { if !NSEvent.modifierFlags.contains(.shift) { editor.selection = [] } }
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("callouts"))
                .onChanged { v in
                    let start = editor.marqueeStart ?? v.startLocation
                    editor.marqueeStart = start
                    let rect = CGRect(x: min(start.x, v.location.x), y: min(start.y, v.location.y),
                                      width: abs(v.location.x - start.x), height: abs(v.location.y - start.y))
                    editor.marquee = (viewKey, rect)
                }
                .onEnded { _ in
                    defer { editor.marquee = nil; editor.marqueeStart = nil }
                    guard let m = editor.marquee, m.view == viewKey else { return }
                    let hit = Set(controls.compactMap { c -> String? in
                        guard let p = placed[c.id] else { return nil }
                        return pillRect(c.id, p).intersects(m.rect) ? c.id : nil
                    })
                    if NSEvent.modifierFlags.contains(.shift) { editor.selection.formUnion(hit) } else { editor.selection = hit }
                })
    }

    /// The selection box while it is dragged in this view.
    @ViewBuilder
    var marqueeBox: some View {
        if let m = editor.marquee, m.view == viewKey {
            Rectangle()
                .fill(Color.blue.opacity(0.12))
                .overlay(Rectangle().stroke(Color.blue, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .frame(width: m.rect.width, height: m.rect.height)
                .position(x: m.rect.midX, y: m.rect.midY)
                .allowsHitTesting(false)
        }
    }

    /// One wide invisible hit strip per leader segment: double-click adds a corner there.
    @ViewBuilder
    func leaderHitStrips(_ c: ControlLayout.Control, _ pts: [CGPoint]) -> some View {
        ForEach(0..<(pts.count - 1), id: \.self) { i in
            let seg = Path { $0.move(to: pts[i]); $0.addLine(to: pts[i + 1]) }
            let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2)
            seg.stroke(Color.clear, lineWidth: 12)
                .contentShape(seg.strokedPath(StrokeStyle(lineWidth: 12)))
                .onTapGesture(count: 2, coordinateSpace: .local) { loc in addCorner(c, segment: i, at: loc) }
                .contextMenu {
                    Button("Add corner here") { addCorner(c, segment: i, at: editor.hoverPoint[viewKey] ?? mid) }
                }
        }
    }

    @ViewBuilder
    func cornerHandles(_ c: ControlLayout.Control, _ pts: [CGPoint]) -> some View {
        // Target handle (green) where the line meets the control, end handle (yellow square) at the label.
        if let pl = placements[c.id] {
            Circle()
                .fill(Color.green)
                .overlay(Circle().stroke(Color.white, lineWidth: 1))
                .frame(width: 9, height: 9)
                .position(pts[0])
                .contextMenu { Button("Reset leader target") { edit.updateControl(c.id) { $0.leaderTargetDx = nil; $0.leaderTargetDy = nil } } }
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("callouts"))
                    .onChanged { v in
                        let key = "\(c.id)#target"
                        let o = editor.dragOrigin[key] ?? pts[0]
                        editor.dragOrigin[key] = o
                        moveTarget(c, to: CGPoint(x: o.x + v.translation.width, y: o.y + v.translation.height))
                    }
                    .onEnded { _ in editor.dragOrigin["\(c.id)#target"] = nil })
            Rectangle()
                .fill(Color.yellow)
                .overlay(Rectangle().stroke(Color.black.opacity(0.6), lineWidth: 1))
                .frame(width: 8, height: 8)
                .position(pts[pts.count - 1])
                .contextMenu { Button("Reset leader end") { edit.updateControl(c.id) { $0.leaderEndDx = nil; $0.leaderEndDy = nil } } }
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("callouts"))
                    .onChanged { v in
                        let key = "\(c.id)#end"
                        let o = editor.dragOrigin[key] ?? pts[pts.count - 1]
                        editor.dragOrigin[key] = o
                        moveEnd(c, pl, to: CGPoint(x: o.x + v.translation.width, y: o.y + v.translation.height))
                    }
                    .onEnded { _ in editor.dragOrigin["\(c.id)#end"] = nil })
        }
        // pts = [start] + corners + [end]
        let n = max(pts.count - 2, 0)
        ForEach(0..<n, id: \.self) { i in
            let key = "\(c.id)#\(i)"
            Circle()
                .fill(Color.blue)
                .overlay(Circle().stroke(Color.white, lineWidth: 1))
                .frame(width: 9, height: 9)
                .position(pts[i + 1])
                .onTapGesture(count: 2) { removeCorner(c, index: i) }
                .contextMenu { Button("Remove corner") { removeCorner(c, index: i) } }
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("callouts"))
                    .onChanged { v in
                        let o = editor.dragOrigin[key] ?? pts[i + 1]
                        editor.dragOrigin[key] = o
                        moveCorner(c, index: i, to: CGPoint(x: o.x + v.translation.width, y: o.y + v.translation.height))
                    }
                    .onEnded { _ in editor.dragOrigin[key] = nil })
        }
    }

    /// The label's right-click menu while editing: Align (this label joins the selection), Leader and Reset label position.
    @ViewBuilder
    func labelContextMenu(_ c: ControlLayout.Control) -> some View {
        if editor.isEditing {
            Menu("Align") {
                ForEach(LayoutEditor.AlignAction.allCases, id: \.self) { action in
                    Button(action.title) { editor.perform(action, including: c.id) }
                        .disabled(editor.selection.union([c.id]).count < action.minimumSelection)
                }
            }
            Menu("Leader") {
                Button("Straight") { edit.setLeaderPreset(nil, for: [c.id]) }
                Button("L shape (one corner)") { edit.setLeaderPreset("oneCorner", for: [c.id]) }
                Button("Z shape (two corners)") { edit.setLeaderPreset("twoCorners", for: [c.id]) }
                Button("Flip corner direction") { edit.flipLeaderOrientation(for: [c.id]) }
                Divider()
                Button("Leaves label: automatic") { edit.setLeaderAttach(nil, for: [c.id]) }
                Button("Leaves label: side") { edit.setLeaderAttach("side", for: [c.id]) }
                Button("Leaves label: below") { edit.setLeaderAttach("below", for: [c.id]) }
                Button("Leaves label: above") { edit.setLeaderAttach("above", for: [c.id]) }
                Divider()
                Button("Reset leader end and target") {
                    edit.updateControl(c.id) { $0.leaderEndDx = nil; $0.leaderEndDy = nil; $0.leaderTargetDx = nil; $0.leaderTargetDy = nil }
                }
            }
            Button("Reset label position") {
                edit.updateControl(c.id) { $0.labelX = nil; $0.labelY = nil; $0.labelAnchor = nil }
            }
        }
    }

    /// Dragging a label moves it (and the other selected labels of the view); the release writes the layout.
    func labelDragGesture(_ c: ControlLayout.Control, _ pl: Placed, _ placed: [String: Placed]) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("callouts"))
            .onChanged { v in
                guard editor.isEditing else { return }
                dragLabels(c, pl, placed, translation: v.translation)
            }
            .onEnded { _ in if editor.isEditing { commitDrag(placed) } }
    }

    /// The hover, pill-measuring, Align and Make even handlers of the label layer. The two requests are read by the caller (which observes
    /// the editor), so a new request reaches `onChange` as a new value.
    func handlers(alignRequest: LayoutEditor.AlignRequest?, evenSpaceRequest: LayoutEditor.EvenSpaceRequest?) -> CalloutEditHandlers {
        CalloutEditHandlers(editing: self, alignRequest: alignRequest, evenSpaceRequest: evenSpaceRequest)
    }
}

struct CalloutEditHandlers: ViewModifier {
    let editing: CalloutEditing
    let alignRequest: LayoutEditor.AlignRequest?
    let evenSpaceRequest: LayoutEditor.EvenSpaceRequest?

    func body(content: Content) -> some View {
        let editor = editing.editor
        let viewKey = editing.side.rawValue
        content
            .onContinuousHover { phase in
                if editor.isEditing, case .active(let loc) = phase { editor.hoverPoint[viewKey] = loc }
            }
            .onPreferenceChange(PillSizeKey.self) { frames in
                editor.pillFrames.merge(frames) { $1 }
                let changed = frames.filter { editor.pillSizes[$0.key] != $0.value.size }
                if !changed.isEmpty { editor.pillSizes.merge(changed.mapValues(\.size)) { $1 } }
            }
            .onChange(of: alignRequest) { _, request in
                // With Zones showing the Align commands move zones (`EditableLayout.performAlign`), never labels.
                if let request, !editing.zonesEditing { editing.align(request.action) }
            }
            .onChange(of: evenSpaceRequest) { _, request in
                if let request, request.side == editing.side { editing.makeEven() }
            }
    }
}
