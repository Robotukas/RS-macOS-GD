import XCTest
import CoreGraphics
@testable import GDHub

/// O7i-3 S2: `CalloutAlign` (the arithmetic of Align and of snapping a dragged label, now pure) against a frozen copy of the code it was
/// moved out of (`CalloutLayer.align` / `snapped` in `ControllerView.swift`, as they were at 928357c). Same inputs, same moves in the same
/// order, bit for bit. Pure values: no view, no folder.
final class CalloutAlignTests: XCTestCase {
    typealias Placed = CalloutGeometry.Placed

    // MARK: The frozen reference (copied, not shared)

    /// The old `align` with its two inputs from the editor (`pillFrames`, `selection`) and the layer's `controls.map(\.id)` as parameters, and
    /// `move` recording what it would have applied (the old one wrote the label through `setLabel`).
    private func frozenAlign(_ action: LayoutEditor.AlignAction, frames: [String: CGRect], selection: Set<String>, controlIDs: [String],
                             move record: (String, CGFloat, CGFloat, ControlLayout.LabelAnchor?) -> Void) {
        let all = selection.filter { frames[$0] != nil }
        guard all.count >= action.minimumSelection else { return }
        let mine = controlIDs.filter { all.contains($0) }
        guard !mine.isEmpty else { return }
        func f(_ id: String) -> CGRect { frames[id]! }
        func move(_ id: String, dx: CGFloat, dy: CGFloat, kind: ControlLayout.LabelAnchor? = nil) { record(id, dx, dy, kind) }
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
            guard sorted.count > 2 else { return }
            let top = f(sorted.first!).midY, bottom = f(sorted.last!).midY
            let step = (bottom - top) / CGFloat(sorted.count - 1)
            for (i, id) in sorted.enumerated() where mine.contains(id) {
                move(id, dx: 0, dy: (top + step * CGFloat(i)) - f(id).midY)
            }
        case .distributeHorizontally:
            let sorted = all.sorted { f($0).midX < f($1).midX }
            guard sorted.count > 2 else { return }
            let left = f(sorted.first!).midX, right = f(sorted.last!).midX
            let step = (right - left) / CGFloat(sorted.count - 1)
            for (i, id) in sorted.enumerated() where mine.contains(id) {
                move(id, dx: (left + step * CGFloat(i)) - f(id).midX, dy: 0)
            }
        }
    }

    /// The old `snapped`.
    private func frozenSnapped(_ p: CGPoint, kind: ControlLayout.LabelAnchor, excluding id: String, in placed: [String: Placed]) -> CGPoint {
        var out = p
        let tol: CGFloat = 6
        for (oid, o) in placed where oid != id {
            if o.kind == kind && abs(o.anchor.x - p.x) < tol { out.x = o.anchor.x }
            if abs(o.anchor.y - p.y) < tol { out.y = o.anchor.y }
        }
        return out
    }

    // MARK: Inputs

    /// Pill frames in the shared grid space: a column of three, a row, a stray, and one in another view.
    private let frames: [String: CGRect] = [
        "a": CGRect(x: 10, y: 20, width: 40, height: 16),
        "b": CGRect(x: 14.5, y: 62.25, width: 52, height: 16),
        "c": CGRect(x: 8, y: 101, width: 30.5, height: 16),
        "d": CGRect(x: 120, y: 60, width: 44, height: 18),
        "e": CGRect(x: 300.5, y: 33, width: 36, height: 16),
        "f": CGRect(x: 310, y: 90.75, width: 60, height: 16),
        "g": CGRect(x: 15, y: 20, width: 40, height: 16),
    ]
    /// This view's controls: a to d; e, f and g are other views' (g shares a's top edge, to tie the sort).
    private let mine = ["a", "b", "c", "d"]

    private var selections: [Set<String>] {
        [[], ["a"], ["a", "b"], ["a", "b", "c"], ["a", "b", "c", "d"], ["a", "b", "e"], ["a", "e", "f"], ["e", "f"], ["e", "f", "g"],
         ["a", "b", "c", "d", "e", "f"], ["a", "b", "zz"], ["zz", "yy", "xx"], ["c", "d", "g"]]
    }

    // MARK: Align

    func testEveryActionMovesTheSameLabelsTheSameDistancesAsTheOldCode() {
        var compared = 0
        for action in LayoutEditor.AlignAction.allCases {
            for selection in selections {
                var old: [CalloutAlign.Move] = []
                frozenAlign(action, frames: frames, selection: selection, controlIDs: mine) { id, dx, dy, kind in
                    old.append(CalloutAlign.Move(id: id, dx: dx, dy: dy, kind: kind))
                }
                let new = CalloutAlign.moves(action, frames: frames, selection: selection, controlIDs: mine)
                XCTAssertEqual(new, old, "\(action) on \(selection.sorted())")
                compared += 1
            }
        }
        XCTAssertEqual(compared, LayoutEditor.AlignAction.allCases.count * selections.count)
        XCTAssertEqual(LayoutEditor.AlignAction.allCases.count, 8, "a new Align action needs a case in the frozen copy")
    }

    func testTheTableReallyMovesSomething() {
        // Guards the table above against a reference and a result that are both empty everywhere.
        var withMoves = Set<LayoutEditor.AlignAction>()
        for action in LayoutEditor.AlignAction.allCases {
            for selection in selections where !CalloutAlign.moves(action, frames: frames, selection: selection, controlIDs: mine).isEmpty {
                withMoves.insert(action)
            }
        }
        XCTAssertEqual(withMoves, Set(LayoutEditor.AlignAction.allCases))
    }

    func testLeftEdgesPutsEveryLabelOnTheLeftmostEdgeAndAnchorsThemByTheirLeadingEdge() {
        let moves = CalloutAlign.moves(.leftEdges, frames: frames, selection: ["a", "b", "c", "e"], controlIDs: mine)
        XCTAssertEqual(moves.map(\.id), ["a", "b", "c"], "only this view's labels move, in the view's order; e is another view's")
        XCTAssertEqual(moves.map(\.dx), [-2, -6.5, 0])
        XCTAssertTrue(moves.allSatisfy { $0.kind == .leading && $0.dy == 0 })
    }

    func testTooFewLabelsAndLabelsOfAnotherViewMoveNothing() {
        XCTAssertTrue(CalloutAlign.moves(.leftEdges, frames: frames, selection: ["a"], controlIDs: mine).isEmpty)
        XCTAssertTrue(CalloutAlign.moves(.leftEdges, frames: frames, selection: ["e", "f"], controlIDs: mine).isEmpty)
        XCTAssertTrue(CalloutAlign.moves(.distributeVertically, frames: frames, selection: ["a", "b"], controlIDs: mine).isEmpty,
                      "distributing needs three")
        XCTAssertTrue(CalloutAlign.moves(.sameRow, frames: frames, selection: ["a", "nobody"], controlIDs: mine).isEmpty,
                      "a selected id with no frame does not count")
    }

    // MARK: Snapping

    func testSnappedMatchesTheOldCodeOnATable() {
        let placed: [String: Placed] = [
            "a": Placed(anchor: CGPoint(x: 100, y: 50), kind: .leading),
            "b": Placed(anchor: CGPoint(x: 104, y: 80), kind: .trailing),
            "c": Placed(anchor: CGPoint(x: 220.5, y: 50.5), kind: .center),
            "d": Placed(anchor: CGPoint(x: 99, y: 140), kind: .leading),
            "me": Placed(anchor: CGPoint(x: 101, y: 51), kind: .leading),
        ]
        var points: [CGPoint] = []
        for x in stride(from: 90.0, through: 230.0, by: 2.25) { for y in stride(from: 40.0, through: 150.0, by: 3.5) { points.append(CGPoint(x: x, y: y)) } }
        var changed = 0
        for kind in [ControlLayout.LabelAnchor.leading, .trailing, .center] {
            for p in points {
                let old = frozenSnapped(p, kind: kind, excluding: "me", in: placed)
                let new = CalloutAlign.snapped(p, kind: kind, excluding: "me", in: placed)
                XCTAssertEqual(new, old, "\(p) \(kind)")
                if new != p { changed += 1 }
            }
        }
        XCTAssertGreaterThan(changed, 100, "the table includes points that snap")
        XCTAssertEqual(CalloutAlign.snapped(CGPoint(x: 222, y: 400), kind: .center, excluding: "me", in: placed), CGPoint(x: 220.5, y: 400),
                       "within 6 points of another label's x with the same edge kind: onto it; 'me' is never a target")
        XCTAssertEqual(CalloutAlign.snapped(CGPoint(x: 150, y: 300), kind: .leading, excluding: "me", in: placed), CGPoint(x: 150, y: 300))
    }
}
