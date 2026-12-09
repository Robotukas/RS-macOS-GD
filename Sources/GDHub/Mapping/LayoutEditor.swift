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
    /// Zones: the controls whose zones are selected, in the order they were picked (the first is the reference of Align and
    /// of "Follow the first selected"), and the selected polygon point (one selected zone only).
    @Published var zoneSelection: [String] = []
    @Published var selectedPoint: Int?
    /// Zones: the selected mirror line. Exclusive with the zone selection.
    @Published var selectedLine: String?
    /// The zone being dragged, drawn by the zone layer only; written to the layout once, on release.
    @Published var liveZone: (id: String, zone: Zone)?
    /// While a zone (or a mirror line) is dragged: the dragged zone and every zone that follows it, as the write would leave
    /// them (`EnvisionProDevice.liveFollowers`). Drawn by the zone layer instead of the layout's; their hotspots are hidden.
    @Published var liveZones: [String: Zone] = [:]
    /// The mirror line being dragged and where it is now (a fraction of its picture); written once, on release.
    @Published var liveLine: (id: String, at: Double)?
    /// The box being dragged on empty space of a picture (frame points of that picture): zones it touches are selected on release.
    @Published var zoneMarquee: (side: ControlLayout.Side, rect: CGRect)?
    /// A message about the last Align / Follow ("2 followers kept: they follow X", a refusal); cleared by the next selection.
    @Published var zoneNote: String?
    /// The mirror line drag in progress (from the press on its tag).
    var lineDrag: LineDrag?
    /// Shift was held at the press of the Zones layer's gesture (read once there, used at the release).
    var zonePressShift = false

    /// True while this control's zone is drawn by the zone layer instead of its hotspot.
    func isLive(_ id: String) -> Bool { liveZones[id] != nil || liveZone?.id == id }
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
    /// One undo step: the layout before the edit, and, for a change of the window layout shared by every controller (moving a view), the
    /// arrangement before it (nil for a step that did not touch it: Undo then leaves the shared arrangement alone).
    struct UndoStep {
        var layout: ControlLayout
        var arrangement: [[ControlLayout.Side]]?
    }

    @Published private(set) var undoStack: [UndoStep] = []
    private(set) var undoBurstOpen = false
    var isUndoing = false
    static let undoLimit = 200

    func recordUndo(_ layout: ControlLayout, arrangement: [[ControlLayout.Side]]? = nil) {
        undoStack.append(UndoStep(layout: layout, arrangement: arrangement))
        if undoStack.count > Self.undoLimit { undoStack.removeFirst(undoStack.count - Self.undoLimit) }
        undoBurstOpen = true
    }

    func closeUndoBurst() { undoBurstOpen = false }

    func popUndo() -> UndoStep? { undoStack.popLast() }

    func clearUndo() {
        if !undoStack.isEmpty { undoStack = [] }
        undoBurstOpen = false
    }

    /// Changes what is edited. Anything half done in the other part (an outline being redrawn, a drag, a selected point)
    /// is dropped.
    func switchTarget(_ target: EditTarget) {
        redraw = nil
        liveZone = nil
        if !liveZones.isEmpty { liveZones = [:] }
        liveLine = nil
        lineDrag = nil
        zoneMarquee = nil
        zoneNote = nil
        zonePressShift = false
        selectedLine = nil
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
        zoneSelection = []
        zoneNote = nil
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
    /// "Make even" pressed under a view. That view's callout layer answers it: only it knows where its labels are drawn, so it
    /// works out what they need and hands that to `EnvisionProDevice.evenLabelSpace`.
    struct EvenSpaceRequest: Equatable {
        let id: UUID
        let side: ControlLayout.Side
    }
    @Published var evenSpaceRequest: EvenSpaceRequest?
    func requestEvenSpace(_ side: ControlLayout.Side) { evenSpaceRequest = EvenSpaceRequest(id: UUID(), side: side) }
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

/// A mirror line being dragged by its tag: where it was when the press landed and where the pointer was.
struct LineDrag: Equatable {
    var lineID: String
    var side: ControlLayout.Side
    var startAt: Double
    var startPoint: CGPoint
    var moved = false
}

/// Collects the rendered frame (in the shared "grid" space) of every label pill so alignment can
/// use real edges, across views.
struct PillSizeKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}
