import Foundation
import CoreGraphics

/// Align for zones (Edit layout, Zones): what the menu and the Align button do to several selected zones. Pure functions in
/// the pixels of the first selected zone's picture; the device writes the result as one step (`editLayout`).
enum ZoneAlignAction: CaseIterable, Equatable {
    case leftEdges, rightEdges, centresVertical, topEdges, bottomEdges, centresRow, distributeHorizontally, distributeVertically
    /// Two zones: the second goes to the exact mirror place of the first across the picture's first vertical line (and onto
    /// its row). One-time, not a link.
    case mirrorPositions
    /// One-time copy of the first zone's shape, size and turn to the others (they keep their centres).
    case sameSize

    /// The zone version of a label Align command (Layout menu, Cmd-Option-1 ... 8).
    init(_ a: LayoutEditor.AlignAction) {
        switch a {
        case .leftEdges: self = .leftEdges
        case .rightEdges: self = .rightEdges
        case .centersHorizontal: self = .centresVertical
        case .topEdges: self = .topEdges
        case .bottomEdges: self = .bottomEdges
        case .sameRow: self = .centresRow
        case .distributeVertically: self = .distributeVertically
        case .distributeHorizontally: self = .distributeHorizontally
        }
    }

    var title: String {
        switch self {
        case .leftEdges: return "Left edges"
        case .rightEdges: return "Right edges"
        case .centresVertical: return "Centres (vertical line)"
        case .topEdges: return "Top edges"
        case .bottomEdges: return "Bottom edges"
        case .centresRow: return "Centres (same row)"
        case .distributeHorizontally: return "Distribute horizontally"
        case .distributeVertically: return "Distribute vertically"
        case .mirrorPositions: return "Mirror positions across the first \u{2194} line (two zones)"
        case .sameSize: return "Same size as the first"
        }
    }

    /// How many zones (on the first one's picture, followers that stay out of an axis not counted) the action needs.
    var minimumSelection: Int {
        switch self {
        case .distributeHorizontally, .distributeVertically: return 3
        default: return 2
        }
    }
}

struct ZoneAlignResult {
    /// The layout with the zones moved or resized (followers not yet propagated: `editLayout` does that).
    var layout: ControlLayout
    /// The controls the action changed itself (they win over propagation).
    var explicit: Set<String> = []
    /// Followers left out because they follow an axis the action works on ("N followers kept: they follow X"), in the order
    /// they were selected.
    var keptFollowers: [String] = []
    /// Why nothing was done, when the action refused ("the second zone follows the first").
    var refusal: String?

    var changed: Bool { !explicit.isEmpty }
}

enum ZoneAlign {
    /// Aligns the zones named by `ids` (the first is the reference). Only zones that are on a view and on the first zone's
    /// picture take part. Edges and centres use each zone's axis-aligned box in pixels. On an axis a follower follows, the
    /// follower is left out (no reference, not moved) and reported in `keptFollowers`; on an axis it does not follow it is
    /// moved like any other zone. "Same size" skips followers. "Mirror positions" is refused when the second zone follows
    /// the first.
    static func apply(_ action: ZoneAlignAction, ids: [String], to layout: ControlLayout) -> ZoneAlignResult {
        var result = ZoneAlignResult(layout: layout)
        var seen = Set<String>()
        let chosen = ids.compactMap { layout.control(id: $0) }.filter { $0.isPlaced && seen.insert($0.id).inserted }
        guard let first = chosen.first else { return result }
        let list = chosen.filter { $0.view == first.view }
        let size = layout.pixelSize(of: first.view)
        let W = Double(size.width), H = Double(size.height)
        guard W > 0, H > 0 else { return result }
        let boxes = Dictionary(uniqueKeysWithValues: list.map { ($0.id, layout.geometry(of: $0).box) })

        func follows(_ c: ControlLayout.Control, x: Bool) -> Bool {
            let a = layout.followedAxes(of: c)
            return x ? a.x : a.y
        }
        /// The zones that take part on an axis; the followers left out of it are noted once.
        func eligible(x: Bool) -> [ControlLayout.Control] {
            list.filter { c in
                if follows(c, x: x) {
                    if !result.keptFollowers.contains(c.id) { result.keptFollowers.append(c.id) }
                    return false
                }
                return true
            }
        }
        func shift(_ c: ControlLayout.Control, dxPx: Double, dyPx: Double) {
            guard dxPx != 0 || dyPx != 0 else { return }
            guard let i = result.layout.controls.firstIndex(where: { $0.id == c.id }) else { return }
            let z = layout.zone(for: c)
            result.layout.controls[i].zone = ZoneFollowModel.shifted(z, dx: dxPx / W, dy: dyPx / H)
            result.explicit.insert(c.id)
        }
        func box(_ c: ControlLayout.Control) -> CGRect { boxes[c.id] ?? .zero }

        switch action {
        case .leftEdges, .rightEdges, .centresVertical, .distributeHorizontally:
            let zs = eligible(x: true)
            guard zs.count >= action.minimumSelection else { return result }
            switch action {
            case .leftEdges:
                let t = zs.map { Double(box($0).minX) }.min() ?? 0
                for c in zs { shift(c, dxPx: t - Double(box(c).minX), dyPx: 0) }
            case .rightEdges:
                let t = zs.map { Double(box($0).maxX) }.max() ?? 0
                for c in zs { shift(c, dxPx: t - Double(box(c).maxX), dyPx: 0) }
            case .centresVertical:
                let t = Double(box(zs[0]).midX)
                for c in zs.dropFirst() { shift(c, dxPx: t - Double(box(c).midX), dyPx: 0) }
            default:
                let sorted = zs.sorted { box($0).midX < box($1).midX }
                let a0 = Double(box(sorted[0]).midX), a1 = Double(box(sorted[sorted.count - 1]).midX)
                for (k, c) in sorted.enumerated() {
                    shift(c, dxPx: a0 + (a1 - a0) * Double(k) / Double(sorted.count - 1) - Double(box(c).midX), dyPx: 0)
                }
            }
        case .topEdges, .bottomEdges, .centresRow, .distributeVertically:
            let zs = eligible(x: false)
            guard zs.count >= action.minimumSelection else { return result }
            switch action {
            case .topEdges:
                let t = zs.map { Double(box($0).minY) }.min() ?? 0
                for c in zs { shift(c, dxPx: 0, dyPx: t - Double(box(c).minY)) }
            case .bottomEdges:
                let t = zs.map { Double(box($0).maxY) }.max() ?? 0
                for c in zs { shift(c, dxPx: 0, dyPx: t - Double(box(c).maxY)) }
            case .centresRow:
                let t = Double(box(zs[0]).midY)
                for c in zs.dropFirst() { shift(c, dxPx: 0, dyPx: t - Double(box(c).midY)) }
            default:
                let sorted = zs.sorted { box($0).midY < box($1).midY }
                let a0 = Double(box(sorted[0]).midY), a1 = Double(box(sorted[sorted.count - 1]).midY)
                for (k, c) in sorted.enumerated() {
                    shift(c, dxPx: 0, dyPx: a0 + (a1 - a0) * Double(k) / Double(sorted.count - 1) - Double(box(c).midY))
                }
            }
        case .mirrorPositions:
            guard list.count == 2 else { return result }
            let second = list[1]
            if second.follow?.of == first.id {
                result.refusal = "The second zone follows the first; unlink it first."
                return result
            }
            guard let line = layout.lines(on: first.view).first(where: { $0.axis == .vertical }) else {
                result.refusal = "This picture has no left \u{2194} right line."
                return result
            }
            let c0 = layout.anchor(of: first), c1 = layout.anchor(of: second)
            let moveX = !follows(second, x: true), moveY = !follows(second, x: false)
            if !moveX || !moveY { result.keptFollowers.append(second.id) }
            let dx = moveX ? (2 * line.at - c0.x) - c1.x : 0, dy = moveY ? c0.y - c1.y : 0
            shift(second, dxPx: dx * W, dyPx: dy * H)
        case .sameSize:
            let reference = layout.zone(for: first)
            for c in list.dropFirst() {
                if c.follow != nil {
                    if !result.keptFollowers.contains(c.id) { result.keptFollowers.append(c.id) }
                    continue
                }
                guard let i = result.layout.controls.firstIndex(where: { $0.id == c.id }) else { continue }
                let z = ZoneFollowModel.derive(leader: reference, leaderSize: size, followerSize: size,
                                               at: layout.anchor(of: c), flipX: false, flipY: false)
                guard layout.zone(for: c) != z, let ok = z.sanitized(previous: c.validZone) else { continue }
                result.layout.controls[i].zone = ok
                result.explicit.insert(c.id)
            }
        }
        return result
    }
}
