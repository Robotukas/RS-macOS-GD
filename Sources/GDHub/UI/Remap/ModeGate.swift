import Foundation

/// Which modes may start and what a click on the drawing does (remap plan, "UI (R2)"). Pure: the device and the views
/// build one from their current state and ask it, so the rules live in one place and are tested as a table.
///
/// The rules, all of them "as today" except those that mention Mapping:
/// - **Mapping** is refused while the layout is being edited, while Developer mode is on, and in a display-only copy.
/// - **Edit layout** is refused while Developer mode is on (today's `beginEditingLayout`) and while Mapping is on.
///   A display-only copy may edit its layout (it did before).
/// - **Developer** is refused while the layout is being edited (today's `beginDeveloper`), while it is already on, and
///   while Mapping is on. A display-only copy can still open it (the session says why it cannot run).
/// - **Re-learn a control** (the Developer menu): a small mode whose click on a label or button starts that control's single learn.
///   Refused while Developer mode or Edit layout is on, while a learn is running and in a display-only copy; beginning it ends Mapping.
///   While it is on, Mapping, Edit layout, Developer and Learn all are refused (the way out is its own bar).
/// - **Learn** (guided or single) is refused only while Developer mode is on (today's `beginLearn`) and in a display-only
///   copy. Editing, Mapping and a running learn do not matter: a learn that is running **keeps going** when Mapping begins
///   or ends (the device must not cancel it there); beginning Developer mode still cancels it, as today.
struct ModeGate: Equatable {
    enum Learning: Equatable { case none, single, guided }

    /// What was clicked.
    enum ClickTarget: Equatable { case label, hotspot }

    /// What the click does.
    enum ClickAction: Equatable {
        case none
        /// Edit layout: the label becomes (part of) the selection.
        case selectLabel
        /// Mapping: open the menu for the control, anchored at the thing that was clicked.
        case openMenu
        /// Live view: no learn and no menu; the toolbar hint flashes `RemapHint.flash`.
        case flashHint
        /// Re-learn a control: start that control's single learn.
        case startLearn
    }

    var isEditing = false
    var devOn = false
    var remapping = false
    var learning: Learning = .none
    /// A display-only copy of the app (the engine belongs to another copy): it may not change what a button sends.
    var displayOnly = false
    /// "Re-learn a control…" is on (picking the control, learning it, or showing what was learned).
    var relearning = false
    /// Profiles mode ("Edit profiles…" in the profile chip's menu) is on: the profiles and their folders are edited in place of the controller's pictures.
    var profiling = false

    /// Something is open that must not have its profile switched under it: Mapping, a learn, Re-learn, Edit layout or Developer mode. The app tells the
    /// engine (`EngineControllerRemote.setEditing`), which switches nothing while it is set.
    var editingLevel: Bool { isEditing || devOn || remapping || relearning || profiling || learning != .none }

    // MARK: Which mode may begin

    var canBeginRemapping: Bool { !isEditing && !devOn && !displayOnly && !relearning && !profiling }

    /// Enabled state of the toolbar's Mapping button: it must stay usable to switch Mapping off ("Mapping ✓ Done").
    var mappingButtonEnabled: Bool { remapping || canBeginRemapping }

    var canBeginEditing: Bool { !devOn && !remapping && !relearning && !profiling }

    var canBeginDeveloper: Bool { !devOn && !isEditing && !remapping && !relearning && !profiling }

    /// A guided or single learn may start (and "Re-learn…" in the menu is enabled).
    var canLearn: Bool { !devOn && !displayOnly }

    /// Enabled state of "Learn all (guided)": disabled while a guided learn is running and while Re-learn is on.
    var learnAllEnabled: Bool { canLearn && learning != .guided && !relearning && !profiling }

    /// "Re-learn a control…" may begin (Mapping is switched off by it).
    var canBeginRelearn: Bool { canLearn && !isEditing && learning == .none && !relearning && !profiling }

    /// Profiles mode may begin: not while the layout is edited, Developer mode, Re-learn or a learn is on, and not in a display-only copy (it writes the
    /// profiles file). Mapping is ended by it (as Re-learn ends it).
    var canBeginProfiles: Bool { !isEditing && !devOn && !relearning && learning == .none && !displayOnly && !profiling }

    // MARK: Clicks

    func clickAction(on target: ClickTarget) -> ClickAction {
        if devOn || profiling { return .none }
        // Re-learn: a click picks the control to learn, unless a learn is running (it keeps going until it ends or is cancelled).
        if relearning { return learning == .none && !displayOnly ? .startLearn : .none }
        if isEditing { return target == .label ? .selectLabel : .none }
        // A display-only copy can neither map nor learn: the "switch Mapping on" hint would send the user nowhere.
        if displayOnly { return .none }
        return remapping ? .openMenu : .flashHint
    }

    /// The callout layer takes clicks exactly when a click on a label does something (today: only while editing).
    var labelsHitTestable: Bool { clickAction(on: .label) != .none }
}

/// The toolbar hint line next to the Mapping button (the developer-only "Driven by: App (…). Nothing to do." line, `InputPathMenu.appDrives(because:)`, is
/// built by the caller from `limit(of:)`).
enum RemapHint {
    static let flash = "Switch Mapping on first (button on the left)."
    static let mappingOn = "Mapping: click a label or a button to choose what it sends."
    static let live = "Live view. Switch Mapping on to change what a button sends."
    /// Some control sends a key or the mouse and macOS has not been told it may (the status strip has the button).
    static let needsOK = "Keys and mouse do nothing yet: GDHub needs your OK (the line at the top)."

    /// `flashing`: a click in the live view happened a moment ago (only meaningful while Mapping is off).
    static func text(remapping: Bool, flashing: Bool) -> String {
        if remapping { return mappingOn }
        return flashing ? flash : live
    }

    /// What the driver cannot do for this mapping yet, in the owner's words, or nil (`MapBlobEncoder.remapLimitInWords`).
    static func limit(of mapping: ControlMapping) -> String? { MapBlobEncoder.remapLimitInWords(mapping) }

    /// The signal-conflict line (an old learn gave another control a remapped paddle or SAX key's signal), in the warning
    /// colour, with no "Driven by" prefix: it is the same on every driver build. `label` gives layout labels.
    static func conflict(of mapping: ControlMapping, label: (String) -> String) -> String? { mapping.signalConflict(label: label) }
}
