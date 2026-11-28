import Foundation

/// The label space beside a view (its left and right gutters, set with the two "space" sliders in Edit layout) and
/// "Make even": both sides the same, so the picture sits centred under its title and in line with the views above and below.
///
/// Every value is a fraction of the picture's width, the unit `ControlLayout.LabelGutters` stores.
enum LabelSpace {
    /// The sliders' range.
    static let range: ClosedRange<Double> = 0...1.2
    /// Room left between the outermost label and the view's edge when the labels decide the space.
    static let pad = 0.02
    /// Closer than this the two sides count as the same (a slider cannot show the difference).
    static let tolerance = 0.005

    /// True when the two sides differ, so the picture is off-centre under its title. "Make even" is shown only then.
    static func isUneven(_ g: ControlLayout.LabelGutters) -> Bool { abs(g.left - g.right) > tolerance }

    /// How far the view's labels reach past the picture on the side where they reach furthest, plus `pad`; zero when every
    /// label is on the picture. Each span is a label's left and right edge, where 0 is the picture's left edge and 1 its right.
    static func need(labelSpans: [(left: Double, right: Double)]) -> Double {
        var beyond = 0.0
        for s in labelSpans where s.left.isFinite && s.right.isFinite {
            beyond = max(beyond, -s.left, s.right - 1)
        }
        return beyond > 0 ? beyond + pad : 0
    }

    /// Both sides the same: the smaller of the two, but never less than the labels `need`, so making the space even never
    /// leaves a label outside its view. Kept within the sliders' range.
    static func even(_ g: ControlLayout.LabelGutters, need: Double) -> ControlLayout.LabelGutters {
        let base = min(g.left, g.right)
        let v = min(max(base.isFinite ? base : 0, need.isFinite ? need : 0, range.lowerBound), range.upperBound)
        return ControlLayout.LabelGutters(left: v, right: v)
    }
}

extension ControlLayout {
    /// Sets one view's label space (what the "space" sliders and "Make even" change).
    mutating func setGutters(_ g: LabelGutters, for side: Side) {
        var all = labelGutters ?? [:]
        all[side.rawValue] = g
        labelGutters = all
    }
}
