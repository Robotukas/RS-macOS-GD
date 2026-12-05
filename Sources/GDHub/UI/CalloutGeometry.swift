import SwiftUI

/// Where the callout labels of one drawn view go and where their leader lines run: the pure part of the Envision page's
/// `CalloutLayer`, moved here unchanged so that the page of a listed device draws its labels and leaders with the same code.
///
/// Everything it needs is a value: the controls of the view, the layout, the view's geometry, the label font size, the device's
/// zone-geometry cache, the measured pill sizes (40 by 16 until a pill has been measured) and, while a label is dragged in Edit
/// layout, the live anchors. Nothing here reads a device, a mapping or an editor.
struct CalloutGeometry {
    /// Where a label's anchor point is (frame coordinates) and which pill edge the anchor refers to.
    struct Placed {
        var anchor: CGPoint
        var kind: ControlLayout.LabelAnchor
    }

    let controls: [ControlLayout.Control]
    let side: ControlLayout.Side
    let layout: ControlLayout
    let view: ViewGeometry
    let fontSize: CGFloat
    let cache: [String: ZoneGeometry]
    let pillSizes: [String: CGSize]
    var liveAnchors: [String: CGPoint] = [:]

    private var viewKey: String { side.rawValue }
    private var size: CGSize { view.size }
    private var origin: CGPoint { view.origin }

    /// The control's zone from the device's cache, and its centre (the anchor everything that read x, y now reads).
    func zone(_ c: ControlLayout.Control) -> ZoneGeometry { ZoneDrawing.geometry(of: c, layout: layout, cache: cache) }
    func anchor(_ c: ControlLayout.Control) -> (x: Double, y: Double) { ZoneDrawing.anchor(of: c, layout: layout, cache: cache) }

    func point(_ c: ControlLayout.Control) -> CGPoint {
        let a = anchor(c)
        return view.toFrame(a.x, a.y)
    }

    func toFrame(_ fx: Double, _ fy: Double) -> CGPoint { view.toFrame(fx, fy) }

    func toFraction(_ p: CGPoint) -> (Double, Double) { view.toFraction(p) }

    func freePoint(_ c: ControlLayout.Control) -> CGPoint {
        ZoneDrawing.freePoint(c, anchor: anchor(c), geometry: zone(c), view: view)
    }

    /// Placements as stored in the layout, ignoring an in-progress drag.
    var basePlacements: [String: Placed] { computePlacements(includeLive: false) }

    /// User positions win; then column labels (stacked and pushed apart); then per-control offsets.
    var placements: [String: Placed] { computePlacements(includeLive: true) }

    func computePlacements(includeLive: Bool) -> [String: Placed] {
        var out: [String: Placed] = [:]
        for c in controls {
            if let lx = c.labelX, let ly = c.labelY {
                out[c.id] = Placed(anchor: toFrame(lx, ly), kind: c.labelAnchor ?? .center)
            }
        }
        let gap: CGFloat = fontSize * 2
        let cols = layout.labelColumns?[viewKey]
        for side in ["left", "right"] {
            let members = controls.filter { $0.labelSide == side && out[$0.id] == nil }
            guard !members.isEmpty, let cols else { continue }
            let x = origin.x + (side == "left" ? cols.left : cols.right) * size.width
            for m in ZoneDrawing.columnYs(members.map { (id: $0.id, anchorY: anchor($0).y) }, view: view, gap: gap) {
                out[m.id] = Placed(anchor: CGPoint(x: x, y: m.y), kind: side == "left" ? .trailing : .leading)
            }
        }
        for c in controls where out[c.id] == nil { out[c.id] = Placed(anchor: freePoint(c), kind: .center) }
        if includeLive {
            for (id, live) in liveAnchors where out[id] != nil { out[id]!.anchor = live }
        }
        return out
    }

    /// Where the leader meets the label: a side edge, or the bottom / top centre of the pill.
    func leaderEnd(_ c: ControlLayout.Control, _ p: Placed) -> CGPoint {
        let rect = pillRect(c.id, p)
        if let dx = c.leaderEndDx, let dy = c.leaderEndDy {
            return CGPoint(x: rect.midX + dx * rect.width, y: rect.midY + dy * rect.height)
        }
        let ctr = point(c)
        var attach = c.leaderAttach ?? "auto"
        if attach == "auto" {
            let dx = ctr.x - rect.midX, dy = ctr.y - rect.midY
            attach = abs(dy) > abs(dx) ? (dy > 0 ? "below" : "above") : "side"
        }
        switch attach {
        case "below": return CGPoint(x: rect.midX, y: rect.maxY + 2)
        case "above": return CGPoint(x: rect.midX, y: rect.minY - 2)
        default:
            return ctr.x < rect.midX ? CGPoint(x: rect.minX - 2, y: rect.midY) : CGPoint(x: rect.maxX + 2, y: rect.midY)
        }
    }

    /// Where the leader meets the control: the hand-set target, or the control centre (trimmed to the
    /// hotspot edge in `leaderPoints`).
    func targetPoint(_ c: ControlLayout.Control) -> CGPoint? {
        guard let dx = c.leaderTargetDx, let dy = c.leaderTargetDy else { return nil }
        let a = anchor(c)
        return toFrame(a.x + dx, a.y + dy)
    }

    func corners(_ c: ControlLayout.Control, _ p: Placed) -> [CGPoint] {
        if let l = c.leader { return l.compactMap { $0.count == 2 ? toFrame($0[0], $0[1]) : nil } }
        return presetCorners(c, p)
    }

    /// Orthogonal presets: horizontal from the label, vertical into the control (or the other way round
    /// when the label is mostly above / below the control). Two corners put a vertical middle segment in.
    func presetCorners(_ c: ControlLayout.Control, _ p: Placed) -> [CGPoint] {
        guard let preset = c.leaderPreset else { return [] }
        let e = leaderEnd(c, p), ctr = targetPoint(c) ?? point(c)
        let byGeometry = abs(e.x - ctr.x) >= abs(e.y - ctr.y)
        let horizontal: Bool
        switch c.leaderOrientation {
        case "hFirst": horizontal = true
        case "vFirst": horizontal = false
        case "flip": horizontal = !byGeometry
        default: horizontal = byGeometry
        }
        switch preset {
        case "oneCorner":
            return [horizontal ? CGPoint(x: ctr.x, y: e.y) : CGPoint(x: e.x, y: ctr.y)]
        case "twoCorners":
            if horizontal {
                let m = (e.x + ctr.x) / 2
                return [CGPoint(x: m, y: e.y), CGPoint(x: m, y: ctr.y)]
            } else {
                let m = (e.y + ctr.y) / 2
                return [CGPoint(x: e.x, y: m), CGPoint(x: ctr.x, y: m)]
            }
        default:
            return []
        }
    }

    /// Points of the leader polyline: control edge, corners, label.
    func leaderPoints(_ c: ControlLayout.Control, _ p: Placed) -> [CGPoint] {
        let cs = corners(c, p)
        let end = leaderEnd(c, p)
        if let t = targetPoint(c) { return [t] + cs + [end] }
        let start = ZoneDrawing.leaderStart(geometry: zone(c), view: view, centre: point(c), toward: cs.first ?? end,
                                            legacyRadius: layout.radius(of: c))
        return [start] + cs + [end]
    }

    /// Rendered rectangle of a label pill (frame coordinates).
    func pillRect(_ id: String, _ p: Placed) -> CGRect {
        let sz = pillSizes[id] ?? CGSize(width: 40, height: 16)
        let x: CGFloat
        switch p.kind { case .center: x = p.anchor.x - sz.width / 2; case .leading: x = p.anchor.x; case .trailing: x = p.anchor.x - sz.width }
        return CGRect(x: x, y: p.anchor.y - sz.height / 2, width: sz.width, height: sz.height)
    }
}
