import SwiftUI

/// Edit-mode state for the callout layout: selection, measured pill sizes, drag origins and the
/// align actions the toolbar can trigger. Each view's callout layer registers an aligner for itself.
@MainActor
final class LayoutEditor: ObservableObject {
    enum AlignAction: CaseIterable {
        case leftEdges, rightEdges, centersHorizontal, topEdges, bottomEdges, sameRow, distributeVertically, distributeHorizontally

        var title: String {
            switch self {
            case .leftEdges: return "Left edges"
            case .rightEdges: return "Right edges"
            case .centersHorizontal: return "Centres (vertical line)"
            case .topEdges: return "Top edges"
            case .bottomEdges: return "Bottom edges"
            case .sameRow: return "Centres (same row)"
            case .distributeVertically: return "Distribute vertically"
            case .distributeHorizontally: return "Distribute horizontally"
            }
        }

        /// Cmd-Option-1 ... 8, in menu order (letters would collide with system shortcuts).
        var shortcutKey: KeyEquivalent {
            switch self {
            case .leftEdges: return "1"
            case .rightEdges: return "2"
            case .centersHorizontal: return "3"
            case .topEdges: return "4"
            case .bottomEdges: return "5"
            case .sameRow: return "6"
            case .distributeVertically: return "7"
            case .distributeHorizontally: return "8"
            }
        }

        /// Minimum number of selected labels the action makes sense for.
        var minimumSelection: Int {
            switch self {
            case .distributeVertically, .distributeHorizontally: return 3
            default: return 2
            }
        }
    }

    @Published var isEditing = false

    /// What the edit bar and the drawing edit: the labels (and their leaders), or the zones.
    enum EditTarget: String, CaseIterable {
        case labels, zones

        var title: String { self == .labels ? "Labels" : "Zones" }
    }

    @Published var editTarget: EditTarget = .labels
    /// Zones: the control whose zone is selected, and its selected polygon point.
    @Published var zoneSelection: String?
    @Published var selectedPoint: Int?
    /// The zone being dragged, drawn by the zone layer only; written to the layout once, on release.
    @Published var liveZone: (id: String, zone: Zone)?
    /// Redraw outline: the control and the points clicked so far, in the pixels of its view image.
    @Published var redraw: (id: String, points: [CGPoint])?
    /// The drag in progress and whether a press of the zone layer is going (the gesture reports its start only once).
    var zoneDrag: ZoneDrag?
    var zoneGestureActive = false
    /// A press on empty space (screen point): released as a click it deselects the zone.
    var zoneEmptyPress: CGPoint?
    /// The chip of the list being dragged (set when the drag starts; there is no callback when it is cancelled, so it can be
    /// stale: a drop is still checked against its own payload). Lets a view tell a chip drag from any other text.
    var draggingZoneID: String?
    /// The view a chip drag is over right now (drawn with a dashed outline).
    @Published var dropTarget: ControlLayout.Side?

    // MARK: Undo

    /// The layouts before each edit, oldest first (labels and zones). While editing, the device pushes the layout it is
    /// about to replace when no burst is open; the burst closes when the autosave fires (or a discrete action ends), so one
    /// drag, or one align across two views, is one step. Undo sets `isUndoing`, so putting a layout back is not a step.
    @Published private(set) var undoStack: [ControlLayout] = []
    private(set) var undoBurstOpen = false
    var isUndoing = false
    static let undoLimit = 200

    func recordUndo(_ layout: ControlLayout) {
        undoStack.append(layout)
        if undoStack.count > Self.undoLimit { undoStack.removeFirst(undoStack.count - Self.undoLimit) }
        undoBurstOpen = true
    }

    func closeUndoBurst() { undoBurstOpen = false }

    func popUndo() -> ControlLayout? { undoStack.popLast() }

    func clearUndo() {
        if !undoStack.isEmpty { undoStack = [] }
        undoBurstOpen = false
    }

    /// Changes what is edited. Anything half done in the other part (an outline being redrawn, a drag, a selected point)
    /// is dropped.
    func switchTarget(_ target: EditTarget) {
        redraw = nil
        liveZone = nil
        zoneDrag = nil
        zoneGestureActive = false
        zoneEmptyPress = nil
        draggingZoneID = nil
        if dropTarget != nil { dropTarget = nil }
        selectedPoint = nil
        if editTarget != target { editTarget = target }
    }

    /// Back to nothing selected, Labels and an empty undo stack: when Edit layout begins and when it ends in any way.
    func endEditSession() {
        switchTarget(.labels)
        zoneSelection = nil
        clearUndo()
    }

    @Published var selection: Set<String> = []
    @Published var pillSizes: [String: CGSize] = [:]
    /// Every label pill's frame in the shared "grid" coordinate space (all views), for cross-view alignment.
    var pillFrames: [String: CGRect] = [:]
    /// Magnification of the controller row while editing (1 = fit to window).
    @Published var zoom: Double = 1
    /// Keep leader segments horizontal / vertical while dragging corners.
    @Published var orthogonal = true
    /// Last pointer position per view (frame coordinates), for "Add corner here".
    var hoverPoint: [String: CGPoint] = [:]

    var dragOrigin: [String: CGPoint] = [:]
    /// Label anchors while a drag is in progress (frame coordinates); committed to the layout on release.
    @Published var liveAnchors: [String: CGPoint] = [:]

    /// An align action to carry out. Each view's callout layer observes this and runs the action with
    /// its *current* geometry (a closure captured at registration would use stale sizes after zooming).
    struct AlignRequest: Equatable {
        let id: UUID
        let action: AlignAction
    }
    @Published var alignRequest: AlignRequest?
    /// Rubber-band selection in progress: which view it belongs to and its rectangle (frame coordinates).
    @Published var marquee: (view: String, rect: CGRect)?
    var marqueeStart: CGPoint?
    func toggleSelection(_ id: String, extend: Bool) {
        if extend {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = selection == [id] ? [] : [id]
        }
    }

    func perform(_ action: AlignAction) {
        alignRequest = AlignRequest(id: UUID(), action: action)
    }

    /// Align the selection, making sure the label the user right-clicked is part of it.
    func perform(_ action: AlignAction, including id: String) {
        selection.insert(id)
        perform(action)
    }
}

/// Collects the rendered frame (in the shared "grid" space) of every label pill so alignment can
/// use real edges, across views.
struct PillSizeKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}
