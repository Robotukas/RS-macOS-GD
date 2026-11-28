import Foundation

/// The list of zones not placed yet (Edit layout, Zones; and Mapping): which controls it holds, when it shows, what a chip
/// carries when it is dragged, and what dropping one on a view does to its control. Pure functions, so every rule is tested
/// without a window. Generic on purpose: nothing here knows a control id or switches on a view.
enum ZoneListModel {
    // MARK: What a chip carries

    static let payloadPrefix = "gdhub.zone:"

    /// The plain text a dragged chip carries.
    static func payload(for controlID: String) -> String { payloadPrefix + controlID }

    /// The control id inside a payload, or nil for any other text (a foreign drag, an empty id).
    static func controlID(fromPayload text: String) -> String? {
        guard text.hasPrefix(payloadPrefix) else { return nil }
        let id = String(text.dropFirst(payloadPrefix.count))
        return id.isEmpty ? nil : id
    }

    // MARK: The list

    /// The controls waiting for a place (`placed == false`), in layout order. Buttons only: Mapping shares this list and
    /// never shows a light; the Zones strip's second group is `unplacedLights`.
    static func unplaced(_ layout: ControlLayout) -> [ControlLayout.Control] {
        layout.controls.filter { !$0.isPlaced }      // buttons only: Mapping shares this list and never shows a light
    }

    /// The described lights waiting for a place, in the description's order.
    static func unplacedLights(_ layout: ControlLayout) -> [ControlLayout.Control] {
        layout.describedLights.filter { !$0.isPlaced }
    }

    // MARK: Lights

    /// A light's size when it is dropped: a thin pill, 0.06 of the picture's width long and 0.012 thick (zone sizes are
    /// fractions of the width).
    static let lightLength = 0.06
    static let lightThickness = 0.012

    /// The zone a light starts with at (x, y), and the one Reset zone returns to.
    static func lightDefaultZone(x: Double, y: Double) -> Zone { .pill(cx: x, cy: y, w: lightLength, h: lightThickness) }

    /// What Reset zone writes: nil for a button (its own x, y and radius again), the default pill at the light's x, y for a light.
    static func resetZone(for control: ControlLayout.Control) -> Zone? {
        control.isLight ? lightDefaultZone(x: control.x, y: control.y) : nil
    }

    /// True when Reset zone would change something: a button with a zone of its own, a light whose zone is not its default pill.
    static func canReset(_ control: ControlLayout.Control) -> Bool {
        control.isLight ? control.validZone != resetZone(for: control) : control.zone != nil
    }

    /// The strip shows in Edit layout → Zones and in Mapping, and only while something is waiting (hidden, not greyed).
    static func stripShown(unplacedCount: Int, editingZones: Bool, remapping: Bool) -> Bool {
        unplacedCount > 0 && (editingZones || remapping)
    }

    static func zonesTitle(count: Int) -> String { "Zones to place (\(count)) \u{2014} drag one onto the picture:" }
    static func lightsTitle(count: Int) -> String { "Lights to place (\(count)) \u{2014} drag one onto the picture where the light is:" }

    /// How many chips the strip holds: buttons in Mapping, buttons and lights in Edit layout → Zones (Mapping never lists a light).
    static func stripCount(buttons: Int, lights: Int, editingZones: Bool) -> Int { editingZones ? buttons + lights : buttons }

    /// The tooltip of a dragged chip: "Drag G3 onto the view where the button is" / "Drag Light bar onto the picture where that light is on your controller".
    static func dragHelp(for control: ControlLayout.Control) -> String {
        control.isLight ? "Drag \(control.label) onto the picture where that light is on your controller"
                        : "Drag \(control.label) onto the view where the button is"
    }
    static func mappingTitle(count: Int) -> String { "Not on the drawing yet (\(count)) \u{2014} click one to choose what it sends:" }

    // MARK: Dropping

    /// A label that is not placed by hand sits this far outside the image when the view has no column of its own.
    static let fallbackLeftColumn = -0.03
    static let fallbackRightColumn = 1.03

    /// The control (or light) after it was dropped on `side` at `fraction` (fractions of that view's image), or nil when the drop is
    /// refused: an id that is not in the layout, a control that is already placed, a point that is not finite.
    ///
    /// The control lands on that view as a circle of the default radius: `view`, `x`, `y` are the drop point (kept on the
    /// image) and everything that described an earlier placement is cleared (`radius`, `zone`, `placed`, `labelSide`,
    /// `labelDx/Dy`, `leader`, `leaderTarget*`, `leaderEnd*`), so the label starts fresh. The label goes to the nearer
    /// margin at the drop height: the left column when the drop is in the left half and the view has a left gutter (or has
    /// no right gutter), else the right column; anchor trailing on the left, leading on the right.
    static func dropped(_ controlID: String, onto side: ControlLayout.Side, atFraction fraction: (x: Double, y: Double),
                        in layout: ControlLayout) -> ControlLayout.Control? {
        guard var c = layout.zoneItem(id: controlID), !c.isPlaced, fraction.x.isFinite, fraction.y.isFinite else { return nil }
        let x = min(max(fraction.x, 0), 1), y = min(max(fraction.y, 0), 1)
        c.view = side
        c.x = x
        c.y = y
        c.radius = nil
        c.zone = nil
        c.placed = nil
        if c.isLight {
            // A light has no callout: no label fields; it starts as a thin pill at the drop point.
            c.zone = lightDefaultZone(x: x, y: y)
            return c
        }
        c.labelSide = nil
        c.labelDx = nil
        c.labelDy = nil
        c.leader = nil
        c.leaderTargetDx = nil
        c.leaderTargetDy = nil
        c.leaderEndDx = nil
        c.leaderEndDy = nil
        let gutters = layout.gutters(for: side)
        let columns = layout.labelColumns?[side.rawValue]
        let left = (x < 0.5 && gutters.left > 0) || gutters.right <= 0
        c.labelX = left ? (columns?.left ?? fallbackLeftColumn) : (columns?.right ?? fallbackRightColumn)
        c.labelY = y
        c.labelAnchor = left ? .trailing : .leading
        return c
    }
}
