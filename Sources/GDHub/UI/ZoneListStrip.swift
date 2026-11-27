import SwiftUI
import UniformTypeIdentifiers

/// The strip above the drawing that lists the controls that are not on it yet (`placed == false`), one chip per control.
///
/// Edit layout → Zones: drag a chip onto a view to place it (the side views take the drop, see `ZoneDropHighlight` and the
/// `onDrop` of `ControllerSideView`). Mapping: a click on a chip opens that control's menu at the chip, because a control
/// that is not drawn has no label or button to click. The caller shows the strip only when `ZoneListModel.stripShown`.
struct ZoneListStrip: View {
    @ObservedObject var device: EnvisionProDevice
    @ObservedObject var editor: LayoutEditor
    let presenter: RemapMenuPresenter

    /// The strip's own coordinate space: chip frames are read in it and the menu pops up from an anchor that fills it.
    static let spaceName = "zoneListStrip"

    private static let blue = Color(red: 0.30, green: 0.62, blue: 1.0)
    private static let chipFill = Color(red: 0.114, green: 0.165, blue: 0.239)
    private static let chipText = Color(red: 0.84, green: 0.91, blue: 1.0)

    var body: some View {
        let items = device.unplacedControls
        let editingZones = device.isEditingZones
        HStack(alignment: .top, spacing: 8) {
            Text(editingZones ? ZoneListModel.zonesTitle(count: items.count) : ZoneListModel.mappingTitle(count: items.count))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
                .padding(.vertical, 3)
                .accessibilityIdentifier("zones.list.title")
            ZoneChipFlow(spacing: 6) {
                ForEach(items) { c in chip(c, draggable: editingZones) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .background(RemapStripAnchor(presenter: presenter).allowsHitTesting(false).accessibilityHidden(true))
        .coordinateSpace(name: Self.spaceName)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func chip(_ c: ControlLayout.Control, draggable: Bool) -> some View {
        let text = Text(c.label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Self.chipText)
            .padding(.horizontal, 10)
            .padding(.vertical, 2)
            .background(Self.chipFill, in: Capsule())
            .overlay(Capsule().strokeBorder(Self.blue, style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
            .contentShape(Capsule())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(c.label)
            .accessibilityIdentifier("zones.list.\(c.id)")
        if draggable {
            text
                .onDrag {
                    editor.draggingZoneID = c.id
                    return NSItemProvider(object: ZoneListModel.payload(for: c.id) as NSString)
                }
                .help("Drag \(c.label) onto the view where the button is")
        } else {
            // Mapping: a click opens the control's menu at the chip (the same path as a click on a label).
            text
                .overlay(
                    GeometryReader { g in
                        let frame = g.frame(in: .named(Self.spaceName))
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { open(c, below: frame) }
                    }
                )
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { open(c, below: nil) }
                .help("Click to choose what \(c.label) sends")
        }
    }

    /// The menu's top left goes at the chip's bottom left (or, for an accessibility press, the strip's origin).
    private func open(_ c: ControlLayout.Control, below frame: CGRect?) {
        let point = frame.map { CGPoint(x: $0.minX, y: $0.maxY + 4) } ?? .zero
        device.handleClick(on: .label, controlID: c.id) {
            presenter.presentFromStrip(controlID: c.id, at: point, device: device)
        }
    }
}

/// The dashed outline of a view while a chip is dragged over it.
struct ZoneDropHighlight: View {
    let side: ControlLayout.Side
    @ObservedObject var editor: LayoutEditor

    var body: some View {
        if editor.dropTarget == side {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color(red: 0.30, green: 0.62, blue: 1.0), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                .background(Color(red: 0.30, green: 0.62, blue: 1.0).opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Chips left to right, wrapping to a new row when the next one does not fit.
struct ZoneChipFlow: Layout {
    var spacing: CGFloat = 6

    private func rows(_ subviews: Subviews, width: CGFloat) -> [[Int]] {
        var rows: [[Int]] = [[]]
        var x: CGFloat = 0
        for (i, sub) in subviews.enumerated() {
            let w = sub.sizeThatFits(.unspecified).width
            if x > 0, x + w > width { rows.append([]); x = 0 }
            rows[rows.count - 1].append(i)
            x += w + spacing
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var height: CGFloat = 0, widest: CGFloat = 0
        for (r, row) in rows(subviews, width: width).enumerated() {
            let sizes = row.map { subviews[$0].sizeThatFits(.unspecified) }
            height += (sizes.map(\.height).max() ?? 0) + (r > 0 ? spacing : 0)
            widest = max(widest, sizes.map(\.width).reduce(0, +) + spacing * CGFloat(max(sizes.count - 1, 0)))
        }
        return CGSize(width: proposal.width ?? widest, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            var x = bounds.minX
            var rowHeight: CGFloat = 0
            for i in row {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
                rowHeight = max(rowHeight, size.height)
            }
            y += rowHeight + spacing
        }
    }
}
