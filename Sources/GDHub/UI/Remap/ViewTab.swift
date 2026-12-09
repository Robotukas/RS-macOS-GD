import Foundation

/// The view tabs of the drawing: All / Top / Bottom / Front / Back / Sides, in that order. Front and Back (the edges) are there only for a
/// controller whose layout has a picture for them (`tabs(for:)`). Raw values are what `@AppStorage` stores: `front` is the Top tab and `back`
/// the Bottom tab (the names the owner sees changed, not what is stored).
enum ViewTab: String, CaseIterable, Equatable {
    case all, front, back, frontEdge, backEdge, sides

    var title: String {
        switch self {
        case .all: return "All"
        case .front: return ControlLayout.Side.front.title
        case .back: return ControlLayout.Side.back.title
        case .frontEdge: return ControlLayout.Side.frontEdge.title
        case .backEdge: return ControlLayout.Side.backEdge.title
        case .sides: return "Sides"
        }
    }

    /// The tabs a controller shows, in order: the edge tabs only when its layout has those pictures. Without a layout, the four of a layout
    /// with no edge pictures.
    static func tabs(for layout: ControlLayout?) -> [ViewTab] {
        allCases.filter { tab in
            switch tab {
            case .frontEdge: return layout?.images.frontEdge != nil
            case .backEdge: return layout?.images.backEdge != nil
            default: return true
            }
        }
    }

    /// The saved tab (its raw value), or All when it is not a tab this controller shows (an edge tab saved from another controller, or unknown).
    static func resolved(_ raw: String, for layout: ControlLayout?) -> ViewTab {
        let tab = ViewTab(rawValue: raw) ?? .all
        return tabs(for: layout).contains(tab) ? tab : .all
    }

    /// Whether something other than the tab decides which views are shown: Edit layout (always All), a Developer run
    /// (its focused views, or All) and a guided Learn all (All). While true the picker is disabled; the saved tab is
    /// untouched and comes back afterwards.
    static func tabPickerEnabled(editing: Bool, devRunning: Bool, guidedLearn: Bool) -> Bool {
        !editing && !devRunning && !guidedLearn
    }

    /// The columns of views to draw, each column listing its views top to bottom (the type `ControlLayout.columns` has).
    /// - Edit layout: all views, in `allColumns` (the user's arrangement).
    /// - A Developer run: its focused views (`DevFocus.sides`), one column each; All when the focus is empty. Never the tab.
    /// - Guided Learn all: all views.
    /// - Otherwise the tab: All = `allColumns`, Top, Bottom, Front, Back (one view each), Sides = left side then right side.
    static func visibleColumns(tab: ViewTab, editing: Bool, devRunning: Bool, devFocus: [ControlLayout.Side],
                               guidedLearn: Bool,
                               allColumns: [[ControlLayout.Side]] = ControlLayout.defaultViewColumns) -> [[ControlLayout.Side]] {
        if editing || guidedLearn { return allColumns }
        if devRunning { return devFocus.isEmpty ? allColumns : devFocus.map { [$0] } }
        switch tab {
        case .all: return allColumns
        case .front: return [[.front]]
        case .back: return [[.back]]
        case .frontEdge: return [[.frontEdge]]
        case .backEdge: return [[.backEdge]]
        case .sides: return [[.sideLeft], [.sideRight]]
        }
    }
}
