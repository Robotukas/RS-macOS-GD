import SwiftUI

/// The edit bar's Zones part (Edit layout, Zones): the selected control, its shape, Redraw outline, Remove point, Reset zone
/// and Undo. Controls that cannot be used right now are not shown (the owner's rule), except Remove point, which stays
/// (disabled, with a tooltip) while a polygon is selected.
struct ZoneEditBar: View {
    @ObservedObject var device: EnvisionProDevice
    @ObservedObject var editor: LayoutEditor

    private static let shapes: [(shape: Zone.Shape, title: String)] = [
        (.circle, "Circle"), (.pill, "Pill"), (.rect, "Rectangle"), (.polygon, "Polygon"),
    ]

    var body: some View {
        let control = device.selectedZoneControl
        let geometry = device.selectedZoneGeometry
        HStack(spacing: 10) {
            Text("Selected:").font(.caption).foregroundStyle(.secondary)
            Text(control?.label ?? "none")
                .font(.callout.weight(.bold))
                .foregroundStyle(control == nil ? Color.secondary : Color(red: 0.55, green: 0.76, blue: 1.0))
                .accessibilityIdentifier("zones.selected")
            if let control, let geometry {
                if editor.redraw != nil {
                    if device.canCloseRedraw {
                        Button("Close outline") { device.closeRedraw() }
                            .help("Closes the outline at the points clicked so far (Return)")
                            .accessibilityIdentifier("zones.redraw.close")
                    }
                    Button("Cancel outline") { device.cancelRedraw() }
                        .help("Stops redrawing and keeps the zone as it was (Esc)")
                        .accessibilityIdentifier("zones.redraw.cancel")
                } else {
                    HStack(spacing: 4) {
                        ForEach(Self.shapes, id: \.shape) { item in
                            let on = geometry.zone.shape == item.shape
                            Button(item.title) { device.setZoneShape(item.shape) }
                                .buttonStyle(ZoneShapeButtonStyle(on: on))
                                .accessibilityAddTraits(on ? .isSelected : [])
                                .accessibilityIdentifier("zones.shape.\(item.shape.rawValue)")
                                .help(on ? "\(item.title) is the current shape" : "Change the zone to a \(item.title.lowercased())")
                        }
                    }
                    Button("Redraw outline") { device.beginRedraw() }
                        .help("Click the corners of the button's outline in order, then click the first point to close it")
                        .accessibilityIdentifier("zones.redraw")
                    if geometry.zone.shape == .polygon {
                        Button("Remove point") { device.removeSelectedPoint() }
                            .disabled(!device.canRemoveSelectedPoint)
                            .help(editor.selectedPoint == nil ? "Select a point first"
                                  : (device.canRemoveSelectedPoint ? "Remove the selected point (⌫)" : "A polygon keeps at least three points"))
                            .accessibilityIdentifier("zones.removePoint")
                    }
                    if control.zone != nil {
                        Button("Reset zone") { device.resetSelectedZone() }
                            .help("Back to the place and size this button had before zones")
                            .accessibilityIdentifier("zones.reset")
                    }
                    Button("Back to the list") { device.sendSelectedZoneBackToList() }
                        .help("Take this zone off the drawing; the button stays learned and waits in the list to be dropped on a view")
                        .accessibilityIdentifier("zones.unplace")
                }
            }
            if device.canUndoEdit {
                Button("Undo") { device.undoEdit() }
                    .help("Put back the last change, labels too (⌘Z in the Layout menu)")
                    .accessibilityIdentifier("zones.undo")
            }
        }
    }

    /// The line at the right of the bar: what the current state lets the owner do.
    static func hint(device: EnvisionProDevice, editor: LayoutEditor) -> String {
        if let r = editor.redraw {
            let name = device.layout?.control(id: r.id)?.label ?? ""
            return "Redraw outline of \(name): click the corners in order, then click the first point to close it (Return closes, Esc cancels)."
        }
        guard let g = device.selectedZoneGeometry else {
            return device.unplacedControls.isEmpty ? "Zones: click a zone to change it."
                : "Zones: click a zone to change it, or drag one from the list onto a view."
        }
        switch g.zone.shape {
        case .circle:
            return "Drag inside to move; drag the white handle to change the size."
        case .pill, .rect:
            return "Drag inside to move; drag the white handles for length and thickness and the blue one above to turn it."
        case .polygon:
            if editor.selectedPoint != nil {
                return "Point selected: drag it, or click the red × (or Remove point, or ⌫) to remove it. At least three stay."
            }
            return "Drag inside to move; drag a point to reshape; click a + between two points to add one; click a point to select it."
        }
    }
}

/// The shape buttons: the current shape is filled.
struct ZoneShapeButtonStyle: ButtonStyle {
    let on: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(on ? Color.accentColor.opacity(0.9) : Color.secondary.opacity(configuration.isPressed ? 0.35 : 0.18),
                        in: RoundedRectangle(cornerRadius: 6))
            .foregroundStyle(on ? Color.white : Color.primary)
    }
}

/// Under the drawing while Zones is showing: which zones are too close (overlap without one holding the other).
struct ZoneOverlapLine: View {
    @ObservedObject var device: EnvisionProDevice

    var body: some View {
        if device.isEditingZones, let layout = device.layout,
           let line = ZoneEditModel.tooCloseLine(device.zoneTooClose, label: { layout.control(id: $0)?.label ?? $0 }) {
            Text(line)
                .font(.caption)
                .foregroundStyle(Color(red: 1.0, green: 0.36, blue: 0.36))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .accessibilityIdentifier("zones.tooClose")
        }
    }
}
