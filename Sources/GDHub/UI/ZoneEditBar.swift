import SwiftUI

/// The edit bar's Zones part (Edit layout, Zones): the selected control, its shape, Redraw outline, Remove point, Reset zone
/// and Undo. Controls that cannot be used right now are not shown (the owner's rule), except Remove point, which stays
/// (disabled, with a tooltip) while a polygon is selected.
struct ZoneEditBar: View {
    @ObservedObject var device: EnvisionProDevice
    @ObservedObject var editor: LayoutEditor

    /// The least heights of the two Zones rows (row one holds a two-line hint, row two a line of controls).
    static let rowOneHeight: CGFloat = 34
    static let rowTwoHeight: CGFloat = 28
    /// The height kept for the "Too close" line (one caption line), also when it is empty.
    static let overlapLineHeight: CGFloat = 16

    private static let shapes: [(shape: Zone.Shape, title: String)] = [
        (.circle, "Circle"), (.pill, "Pill"), (.rect, "Rectangle"), (.polygon, "Polygon"),
    ]

    var body: some View {
        let control = device.selectedZoneControl
        let geometry = device.selectedZoneGeometry
        let several = device.selectedZoneControls
        HStack(spacing: 10) {
            Text("Selected:").font(.caption).foregroundStyle(.secondary)
            if several.count > 1 {
                // Several zones: the first one picked is the reference of Align and of Follow the first selected.
                Text("\(several.count) zones (first: \(several[0].label))")
                    .font(.callout.weight(.bold))
                    .foregroundStyle(Color(red: 0.55, green: 0.76, blue: 1.0))
                    .accessibilityIdentifier("zones.selectionCount")
            } else if let info = device.selectedLineInfo {
                Text("\(info.line.axis == .vertical ? "\u{2194}" : "\u{2195}") \(info.line.name) (mirror line)")
                    .font(.callout.weight(.bold))
                    .foregroundStyle(Color(red: 0.79, green: 0.72, blue: 1.0))
                    .accessibilityIdentifier("zones.selected")
            } else {
                Text(control?.label ?? "none")
                    .font(.callout.weight(.bold))
                    .foregroundStyle(control == nil ? Color.secondary : Color(red: 0.55, green: 0.76, blue: 1.0))
                    .accessibilityIdentifier("zones.selected")
                if control?.isLight == true {
                    Text("(a light)").font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("zones.selectedKind")
                }
            }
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
                } else if control.follow != nil {
                    // A follower has no shape tools: its shape is its leader's. Its summary and Unlink take their place.
                    if let summary = device.followSummary(for: control.id) {
                        Text(summary).font(.callout)
                            .foregroundStyle(Color(red: 0.79, green: 0.72, blue: 1.0))
                            .lineLimit(1).truncationMode(.tail)
                            .frame(maxWidth: 420, alignment: .leading)
                            .help(summary)
                            .accessibilityIdentifier("zones.followSummary")
                    }
                    Button("Unlink") { device.unlink(control.id) }
                        .help("Keep the zone as it is now and let it change on its own again")
                        .accessibilityIdentifier("zones.unlink")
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
                        .help("Click the corners of the \(control.isLight ? "light" : "button")'s outline in order, then click the first point to close it")
                        .accessibilityIdentifier("zones.redraw")
                    if geometry.zone.shape == .polygon {
                        Button("Remove point") { device.removeSelectedPoint() }
                            .disabled(!device.canRemoveSelectedPoint)
                            .help(editor.selectedPoint == nil ? "Select a point first"
                                  : (device.canRemoveSelectedPoint ? "Remove the selected point (⌫)" : "A polygon keeps at least three points"))
                            .accessibilityIdentifier("zones.removePoint")
                    }
                    if ZoneListModel.canReset(control) {
                        Button("Reset zone") { device.resetSelectedZone() }
                            .help(control.isLight ? "Back to the thin default shape this light starts with"
                                                  : "Back to the place and size this button had before zones")
                            .accessibilityIdentifier("zones.reset")
                    }
                }
                if editor.redraw == nil {
                    Button("Back to the list") { device.sendSelectedZoneBackToList() }
                        .help(control.isLight ? "Take this light off the drawing; it waits in the list to be dropped on a view again"
                                              : "Take this zone off the drawing; the button stays learned and waits in the list to be dropped on a view")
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

    /// The hint when nothing is selected. Buttons waiting in the list are unfinished work and the hint says to drag them on;
    /// lights are optional, so lights alone never turn it into a to-do ("drag one when you want it shown").
    static func hintWithNothingSelected(buttonsWaiting: Int, lightsWaiting: Int) -> String {
        if buttonsWaiting > 0 {
            return "Zones: click a zone to change it (Shift-click or drag a box for several), or drag one from the list onto a view."
        }
        let base = "Zones: click a zone to change it; Shift-click or drag a box to pick several."
        return lightsWaiting > 0 ? base + " Drag a light from the list when you want it shown." : base
    }

    /// The line at the right of the bar: what the current state lets the owner do.
    static func hint(device: EnvisionProDevice, editor: LayoutEditor) -> String {
        if let note = editor.zoneNote { return note }
        if let r = editor.redraw {
            let name = device.layout?.zoneItem(id: r.id)?.label ?? ""
            return "Redraw outline of \(name): click the corners in order, then click the first point to close it (Return closes, Esc cancels)."
        }
        if let info = device.selectedLineInfo {
            return "\(info.line.axis == .vertical ? "Vertical line: mirrors left \u{2194} right" : "Horizontal line: mirrors top \u{2195} bottom"). Drag its tag to move it; Remove line deletes it."
        }
        if device.selectedZoneControls.count > 1 {
            return "Several selected: Align them, or make them follow the first one. Shift-click adds or removes a zone."
        }
        guard let g = device.selectedZoneGeometry else {
            return hintWithNothingSelected(buttonsWaiting: device.unplacedControls.count, lightsWaiting: device.unplacedLights.count)
        }
        if device.selectedZoneControl?.follow != nil {
            return "This zone follows another: move it, or Unlink to change its shape."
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
        if device.isEditingZones, let layout = device.layout {
            // The one-line height is kept when there is nothing to say, so the line appearing does not move the drawing.
            if let line = ZoneEditModel.tooCloseLine(device.zoneTooClose, label: { layout.zoneItem(id: $0)?.label ?? $0 }) {
                Text(line)
                    .font(.caption)
                    .foregroundStyle(Color(red: 1.0, green: 0.36, blue: 0.36))
                    .frame(maxWidth: .infinity, minHeight: ZoneEditBar.overlapLineHeight, alignment: .topLeading)
                    .padding(.horizontal)
                    .accessibilityIdentifier("zones.tooClose")
            } else {
                Color.clear.frame(height: ZoneEditBar.overlapLineHeight)
            }
        }
    }
}
