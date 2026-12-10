import SwiftUI
import UniformTypeIdentifiers

// The read-only drawing of a device from its bundled layout (the page of a listed device). It is built from the Envision page's own
// pure parts, used as they are: `ViewTab` and `ViewTab.visibleColumns` (the tabs and the views a Developer step focuses),
// `DevFocus.sides`, `ViewGeometry`, `ZoneDrawing` (draw order, zone frames), `ZoneShape`, `CalloutGeometry` (label places and leader
// lines, moved out of `CalloutLayer`), `DevHighlightOutline` (the zone's mark for a step, moved out of `HotspotView`) and
// `ControllerImages`. What is written again here, line for line as the Envision draws it in its live view, is only the label's pill
// and its three-way placement, the leader's stroke, and the arithmetic of the grid (it is inline in `ControllerView.body`).
// Nothing here edits, maps, learns or clicks. A zone is marked by a Developer step's `DevOverlay`, and lit for a press by `PressLighting` (what the
// engine's input mirror says is held, lit by the Envision's own `ZoneLightMark` through `RemapLighting`).

/// The arithmetic of the drawing, apart from the views so that it can be tested.
enum LayoutDrawingMath {
    /// The gap between views and the height of the caption above each, as on the Envision's page.
    static let spacing: CGFloat = 16
    static let titleHeight: CGFloat = 18
    /// A focused view is never wider than this (the Envision's cap).
    static let focusCap: CGFloat = 900
    /// Room left between an outside label and the edge of what is reserved for it.
    static let labelMargin = 0.03

    /// Room above and below the pictures, as fractions of a picture's height, for labels placed outside it (above the top edge or
    /// below the bottom one). The same for every view of the layout so that the pictures of a row stay level; zero when no label
    /// is outside. Labels beside a picture need none: they sit in the gutters.
    static func reserve(_ layout: ControlLayout) -> (top: Double, bottom: Double) {
        let ys = layout.controls.filter(\.isPlaced).compactMap(\.labelY).filter(\.isFinite)
        let top = (ys.min()).map { $0 < 0 ? -$0 + labelMargin : 0 } ?? 0
        let bottom = (ys.max()).map { $0 > 1 ? $0 - 1 + labelMargin : 0 } ?? 0
        return (top, bottom)
    }

    /// The height of a view's picture with its reserve, in picture pixels.
    static func framedHeight(_ layout: ControlLayout, _ side: ControlLayout.Side) -> Double {
        let r = reserve(layout)
        return layout.images.info(for: side).height * (1 + r.top + r.bottom)
    }

    /// The extra height under each view's caption while Edit layout is on: the space sliders, the arrows and Make even (the Envision's 50).
    static let editChromeHeight: CGFloat = 50
    /// The room round the arrangement inside the zooming scroll view of Edit layout.
    static let zoomPadding: CGFloat = 8

    /// One scale for every view of the grid: the largest that fits `size` (the Envision's arithmetic, `ControllerView.body`). `titleHeight` is
    /// what sits above and below each picture besides the picture: the caption, and in Edit layout the sliders and arrows as well.
    static func gridScale(layout: ControlLayout, columns: [[ControlLayout.Side]], size: CGSize,
                          titleHeight: CGFloat = LayoutDrawingMath.titleHeight) -> CGFloat {
        guard !columns.isEmpty else { return 1 }
        let colWidths = columns.map { col in col.map { layout.framedWidth(for: $0) }.max() ?? 1 }
        let totalWidth = max(colWidths.reduce(0, +), 1)
        let colHeights = columns.map { col in col.reduce(0.0) { $0 + framedHeight(layout, $1) } }
        let maxRows = columns.map(\.count).max() ?? 1
        let totalHeight = max(colHeights.max() ?? 1, 1)
        let availWidth = max(size.width - spacing * CGFloat(columns.count - 1), 1)
        let availHeight = max(size.height - CGFloat(maxRows) * titleHeight - spacing * CGFloat(maxRows - 1), 1)
        return min(availWidth / totalWidth, availHeight / totalHeight)
    }

    /// The size of the zooming scroll view's content in Edit layout (the Envision's arithmetic, `ControllerView.body`): the arrangement at `scale`
    /// with its captions and gaps and the padding, never smaller than what is on show (`viewport`).
    static func zoomContentSize(layout: ControlLayout, columns: [[ControlLayout.Side]], scale: CGFloat, titleHeight: CGFloat,
                                viewport: CGSize) -> CGSize {
        let colWidths = columns.map { col in col.map { layout.framedWidth(for: $0) }.max() ?? 1 }
        let totalWidth = colWidths.reduce(0, +)
        let colHeights = columns.map { col in col.reduce(0.0) { $0 + framedHeight(layout, $1) } }
        let totalHeight = colHeights.max() ?? 1
        let maxRows = columns.map(\.count).max() ?? 1
        return CGSize(
            width: max(totalWidth * scale + spacing * CGFloat(max(columns.count - 1, 0)) + zoomPadding * 2, viewport.width),
            height: max(totalHeight * scale + CGFloat(maxRows) * titleHeight + spacing * CGFloat(max(maxRows - 1, 0)) + zoomPadding * 2, viewport.height))
    }

    /// The scale of one focused view (`focusedViews`): one view fills the area up to the cap, two share the width 62 / 38.
    static func focusScale(layout: ControlLayout, sides: [ControlLayout.Side], index: Int, size: CGSize) -> CGFloat {
        let share: [CGFloat] = sides.count == 1 ? [1] : [0.62, 0.38]
        let usable = max(size.width - spacing * CGFloat(sides.count - 1), 1)
        let side = sides[index]
        let fw = layout.framedWidth(for: side)
        let w = min(usable * share[index], focusCap)
        return max(min(w / fw, (size.height - titleHeight) / framedHeight(layout, side)), 0.01)
    }
}

/// The views of one device, as the Envision page draws them, with the tab picker above when asked for. `overlay` is a Developer
/// run's marks (nil outside a run).
struct LayoutDrawingView: View {
    let layout: ControlLayout
    let zoneGeometry: [String: ZoneGeometry]
    let overlay: DevOverlay?
    let tab: ViewTab
    /// Mapping mode of the page (nil for a page without one): what the labels say and what a click does.
    var mapping: ListedMappingDrawing? = nil
    /// What is lit for a press (from the engine's mirror); nothing for a page without one.
    var press: PressLighting = .none
    /// The window layout shared by every controller (`EditableLayout.viewColumns`); nil: this layout's own `viewColumns` (a drawing hosted
    /// with no controller).
    var windowColumns: [[ControlLayout.Side]]? = nil
    /// This controller's layout while it can be edited (Edit layout, docs/plans/omega-plan.md O7i-3), nil for a drawing hosted with none: nil draws
    /// exactly what it always did. With one, the drawing follows its editor: while Edit layout is on every view is shown (the tab waits), in a
    /// zooming scroll view, each view with its space sliders and arrows, its labels and zones editable.
    var edit: EditableLayout? = nil

    var body: some View {
        if let edit {
            EditObserved(edit) { content(edit: edit) }
        } else {
            content(edit: nil)
        }
    }

    private func content(edit: EditableLayout?) -> some View {
        GeometryReader { geo in
            let editing = edit?.editor.isEditing ?? false
            let focus = editing ? [] : DevFocus.sides(overlay: overlay, layout: layout)
            let present = Set(layout.presentSides)
            let all = (windowColumns ?? layout.columns).map { $0.filter(present.contains) }.filter { !$0.isEmpty }
            let tabbed = ViewTab.visibleColumns(tab: tab, editing: editing, devRunning: overlay?.isRunning ?? false, devFocus: focus,
                                                guidedLearn: false, allColumns: all)
            // A tab whose view this layout has no picture for draws everything (the page resolves the saved tab before it gets here).
            let columns = tabbed.flatMap { $0 }.allSatisfy(present.contains) ? tabbed : all
            Group {
                if !focus.isEmpty {
                    HStack(alignment: .center, spacing: LayoutDrawingMath.spacing) {
                        ForEach(Array(focus.enumerated()), id: \.element) { i, side in
                            let scale = LayoutDrawingMath.focusScale(layout: layout, sides: focus, index: i, size: geo.size)
                            sideView(side, scale: scale, titleHeight: LayoutDrawingMath.titleHeight, edit: edit)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
                } else {
                    // Under each view's caption Edit layout has the sliders and the arrows (the Envision's 18 + 50).
                    let titleHeight = LayoutDrawingMath.titleHeight + (editing ? LayoutDrawingMath.editChromeHeight : 0)
                    let zoom = editing ? CGFloat(edit?.editor.zoom ?? 1) : 1
                    let scale = LayoutDrawingMath.gridScale(layout: layout, columns: columns, size: geo.size, titleHeight: titleHeight) * zoom
                    let grid = HStack(alignment: .bottom, spacing: LayoutDrawingMath.spacing) {
                        ForEach(0..<columns.count, id: \.self) { ci in
                            VStack(spacing: LayoutDrawingMath.spacing) {
                                ForEach(columns[ci], id: \.self) { side in sideView(side, scale: scale, titleHeight: titleHeight, edit: edit) }
                            }
                        }
                    }
                    if editing, let edit {
                        // Editing: the grid lives in a scroll view that zooms toward the pointer on mouse wheel (the Envision's). The labels
                        // report their frames in "grid", so Align works across views.
                        let contentSize = LayoutDrawingMath.zoomContentSize(layout: layout, columns: columns, scale: scale, titleHeight: titleHeight,
                                                                            viewport: geo.size)
                        ZoomScrollView(editor: edit.editor, contentSize: contentSize,
                                       content: grid.coordinateSpace(name: "grid").padding(LayoutDrawingMath.zoomPadding)
                                        .frame(width: contentSize.width, height: contentSize.height, alignment: .center))
                            .frame(width: geo.size.width, height: geo.size.height)
                    } else {
                        grid.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .animation(.easeInOut(duration: 0.2), value: focus)
        }
        .padding(.horizontal)
        .accessibilityIdentifier("listed.drawing")
    }

    private func sideView(_ side: ControlLayout.Side, scale: CGFloat, titleHeight: CGFloat, edit: EditableLayout?) -> some View {
        LayoutSideView(layout: layout, side: side, zoneGeometry: zoneGeometry, overlay: overlay, mapping: mapping, press: press, edit: edit)
            .frame(width: layout.framedWidth(for: side) * scale,
                   height: CGFloat(LayoutDrawingMath.framedHeight(layout, side)) * scale + titleHeight)
    }
}

/// The tabs above the drawing, as `ControllerView.viewTabPicker` makes them: All / Top / Bottom / (Front / Back) / Sides, disabled while a Developer run
/// chooses the views (the saved tab is untouched and comes back afterwards).
struct LayoutTabPicker: View {
    /// `SwiftUI.Binding`: the app has a type of its own called Binding.
    let tab: SwiftUI.Binding<ViewTab>
    let runChoosesViews: Bool
    /// The tabs to show (`ViewTab.tabs(for:)`): Front and Back only for a layout with those pictures.
    var tabs: [ViewTab] = ViewTab.tabs(for: nil)

    var body: some View {
        let enabled = ViewTab.tabPickerEnabled(editing: false, devRunning: runChoosesViews, guidedLearn: false)
        Picker("Views", selection: tab) {
            ForEach(tabs, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .disabled(!enabled)
        .accessibilityIdentifier("viewTabs")
        .help(enabled ? "Which views of the controller to draw" : "A Developer run chooses the views")
    }
}

/// One view: its picture between its label gutters, its zones (marked only by a Developer step) and its labels with leader lines.
struct LayoutSideView: View {
    let layout: ControlLayout
    let side: ControlLayout.Side
    let zoneGeometry: [String: ZoneGeometry]
    let overlay: DevOverlay?
    var mapping: ListedMappingDrawing? = nil
    var press: PressLighting = .none
    /// The controller's layout while it can be edited (nil: the read-only view it always was). While its Edit layout is on the view is the
    /// Envision's editing view: label space sliders and arrows under it, labels editable, and with Zones showing the zone layer over it and the
    /// place a chip of the list is dropped on.
    var edit: EditableLayout? = nil

    var body: some View {
        if let edit {
            EditObserved(edit) { content(edit: edit) }
        } else {
            content(edit: nil)
        }
    }

    @ViewBuilder private func content(edit: EditableLayout?) -> some View {
        let editing = edit?.editor.isEditing ?? false
        let info = layout.images.info(for: side)
        let controls = ZoneDrawing.drawOrder(layout: layout, side: side, cache: zoneGeometry)
        let gutters = layout.gutters(for: side)
        let framedFraction = 1 + gutters.left + gutters.right
        let reserve = LayoutDrawingMath.reserve(layout)
        let heightFraction = 1 + reserve.top + reserve.bottom
        VStack(spacing: 4) {
            Text(side.title).font(.caption).foregroundStyle(.secondary)
            GeometryReader { geo in
                let imgW = geo.size.width / framedFraction
                let imgH = imgW / info.aspectRatio
                let originX = gutters.left * imgW
                let view = ViewGeometry(originX: originX, originY: reserve.top * imgH, imgW: imgW, imgH: imgH)
                ZStack(alignment: .topLeading) {
                    if let mapping {
                        // The menu pops up from here: one invisible view over the whole drawn view, never takes a click.
                        RemapAnchor(presenter: mapping.presenter, side: side)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    if let img = ControllerImages.image(file: info.file) {
                        Image(nsImage: img).resizable().frame(width: imgW, height: imgH).offset(x: originX, y: view.originY)
                    } else {
                        Rectangle().fill(.quaternary).frame(width: imgW, height: imgH).offset(x: originX, y: view.originY)
                    }
                    ForEach(controls) { c in
                        let zone = ZoneDrawing.geometry(of: c, layout: layout, cache: zoneGeometry)
                        let frame = ZoneDrawing.hotspotFrame(zone, in: view)
                        LayoutZoneMark(zone: zone, scale: view.imageScale(info), highlight: overlay?.highlights[c.id], paused: overlay?.isPaused ?? false,
                                       lit: overlay?.lit[c.id], kind: c.kind, level: press.levels[c.id], trigger: press.triggers[c.id],
                                       stick: press.sticks[c.id])
                            .allowsHitTesting(false)
                            // Edit layout, Zones: the zone being dragged, and the zones that follow it, are drawn by the zone layer only.
                            .opacity(editing && edit?.editor.isLive(c.id) == true ? 0 : 1)
                            .position(x: frame.midX, y: frame.midY)
                    }
                    // The zones of a held TrackPad Shifter (O7f), over the pad, the pressed ones lit.
                    LayoutZoneRects(press: press, controls: controls, layout: layout, zoneGeometry: zoneGeometry, view: view)
                        .allowsHitTesting(false)
                    // A finger on the touchpad (O7c): a dot over the pad, as a stick's, one for each finger.
                    LayoutFingerDots(press: press, controls: controls, layout: layout, zoneGeometry: zoneGeometry, view: view)
                        .allowsHitTesting(false)
                    // Mapping on: a click on the button itself opens the same menu (or note) as its label. Under the labels.
                    if let mapping, mapping.isMapping {
                        ForEach(controls) { c in
                            let zone = ZoneDrawing.geometry(of: c, layout: layout, cache: zoneGeometry)
                            let frame = ZoneDrawing.hotspotFrame(zone, in: view)
                            let words = mapping.model.label(for: c)
                            ListedHotspot(zone: zone, scale: view.imageScale(info), selected: mapping.selected == c.id,
                                          help: words.tooltip, accessibilityText: words.fullText, accessibilityID: "remap.hotspot.\(c.id)",
                                          onTap: { mapping.click(c, side: side, at: ZoneDrawing.menuAnchor(frame)) })
                                .position(x: frame.midX, y: frame.midY)
                        }
                    }
                    LayoutCalloutLayer(controls: controls, side: side, layout: layout, view: view, frameSize: geo.size,
                                       zoneGeometry: zoneGeometry, overlay: overlay, mapping: mapping, press: press, edit: edit)
                        // The labels take clicks in Mapping, and in Edit layout with Labels showing (with Zones showing the zone layer does).
                        .allowsHitTesting((mapping?.isMapping ?? false) || (editing && edit?.editor.editTarget == .labels))
                    // Zones: this layer takes every click (it exists only while editing with Zones showing).
                    if let edit, edit.isEditingZones {
                        ZoneEditLayer(side: side, layout: layout, view: view, frameSize: geo.size, edit: edit, editor: edit.editor)
                        ZoneDropHighlight(side: side, editor: edit.editor)
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
                .modifier(ZoneDropTarget(edit: edit, side: side, view: view))
            }
            .aspectRatio(info.aspectRatio * framedFraction / heightFraction, contentMode: .fit)
            if editing, let edit {
                ViewEditChrome(edit: edit, side: side, gutters: gutters)
            }
        }
    }
}

/// The view's own coordinate space and the place a chip of the list of controls waiting for a zone is dropped on (Edit layout, Zones). The drop
/// point is in the view's space, the one the `ViewGeometry` describes. Nothing is added to a view with no `EditableLayout`.
///
/// O7p: the place is there only while a drop can happen (`EditableLayout.isEditingZones`; `canAcceptZoneDrop` needs it too), and it lies behind the
/// view as its background, never as a modifier of the view itself. Before, every view of every page that had an `EditableLayout` (all of them since
/// O7i-3) carried a `contentShape(Rectangle())` and a drag destination (an `NSView` over the whole view, put in the hosting view's own subviews) in
/// the live view and in Mapping, where no chip is ever dropped: one more thing between the mouse and the labels and buttons that Mapping clicks.
private struct ZoneDropTarget: ViewModifier {
    let edit: EditableLayout?
    let side: ControlLayout.Side
    let view: ViewGeometry

    @ViewBuilder func body(content: Content) -> some View {
        if let edit {
            content
                .coordinateSpace(name: ZoneEditLayer.spaceName(side))
                .background {
                    if edit.isEditingZones {
                        Color.clear
                            .contentShape(Rectangle())
                            .onDrop(of: [UTType.plainText], isTargeted: SwiftUI.Binding<Bool>(
                                get: { edit.editor.dropTarget == side },
                                set: { over in
                                    if over, edit.canAcceptZoneDrop { edit.editor.dropTarget = side }
                                    else if !over, edit.editor.dropTarget == side { edit.editor.dropTarget = nil }
                                })) { providers, location in
                                edit.acceptZoneDrop(providers: providers, side: side, at: location, view: view)
                            }
                    }
                }
        } else {
            content
        }
    }
}

/// The dots of the fingers on a touchpad (docs/plans/omega-plan.md, O7c), drawn as a stick's dot is (orange, a thin dark ring): each finger at its place
/// over the area the pad's zones cover together (`PressLighting.fingerPad`), on the view that has them. Nothing is drawn without a finger.
struct LayoutFingerDots: View {
    let press: PressLighting
    let controls: [ControlLayout.Control]
    let layout: ControlLayout
    let zoneGeometry: [String: ZoneGeometry]
    let view: ViewGeometry

    /// The rectangle the pad's zones cover together on this view, nil when none of them is drawn here.
    static func padRect(_ ids: [String], controls: [ControlLayout.Control], layout: ControlLayout, zoneGeometry: [String: ZoneGeometry],
                        view: ViewGeometry) -> CGRect? {
        var rect: CGRect?
        for c in controls where ids.contains(c.id) {
            let f = ZoneDrawing.hotspotFrame(ZoneDrawing.geometry(of: c, layout: layout, cache: zoneGeometry), in: view)
            rect = rect.map { $0.union(f) } ?? f
        }
        return rect
    }

    var body: some View {
        if !press.fingers.isEmpty, let pad = Self.padRect(press.fingerPad, controls: controls, layout: layout, zoneGeometry: zoneGeometry, view: view) {
            let d = min(pad.width, pad.height) * 0.28
            ForEach(press.fingers.keys.sorted(), id: \.self) { n in
                let p = press.fingers[n] ?? .zero
                Circle()
                    .fill(Color.orange)
                    .overlay(Circle().stroke(Color.black.opacity(0.5), lineWidth: 0.5))
                    .frame(width: d, height: d)
                    .position(x: pad.minX + p.x * pad.width, y: pad.minY + p.y * pad.height)
                    .accessibilityIdentifier("listed.finger.\(n)")
            }
        }
    }
}

/// The zones of the TrackPad Shifter that is held (docs/plans/omega-plan.md, O7f), drawn over the area the pad's halves cover: each a rounded rectangle
/// with its pick's symbol, blue and thin while it is up, orange and filled while it is pressed (as the mockup's simulation draws them).
struct LayoutZoneRects: View {
    let press: PressLighting
    let controls: [ControlLayout.Control]
    let layout: ControlLayout
    let zoneGeometry: [String: ZoneGeometry]
    let view: ViewGeometry

    var body: some View {
        if !press.zones.isEmpty, let pad = LayoutFingerDots.padRect(press.fingerPad, controls: controls, layout: layout, zoneGeometry: zoneGeometry, view: view) {
            ForEach(Array(press.zones.enumerated()), id: \.offset) { k, z in
                let w = z.w * pad.width, h = z.h * pad.height
                RoundedRectangle(cornerRadius: 3)
                    .fill(z.pressed ? Color.orange.opacity(0.55) : Color(red: 0.30, green: 0.62, blue: 1.0).opacity(0.18))
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(z.pressed ? Color.orange : Color(red: 0.30, green: 0.62, blue: 1.0), lineWidth: 1))
                    .overlay(Text(z.label).font(.system(size: max(6, min(h * 0.45, 11)), weight: .medium)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.4).padding(1))
                    .frame(width: w, height: h)
                    .position(x: pad.minX + z.x * pad.width + w / 2, y: pad.minY + z.y * pad.height + h / 2)
                    .accessibilityIdentifier("listed.zone.\(k + 1)\(z.pressed ? ".pressed" : "")")
            }
        }
    }
}

/// What the Envision's `HotspotView` draws for a zone during a Developer step, and nothing else: no click, no menu, no press state.
struct LayoutZoneMark: View {
    let zone: ZoneGeometry
    let scale: CGFloat
    let highlight: DevHighlight?
    let paused: Bool
    /// The input monitor's lighting of this control (orange), under a step's purple.
    var lit: DevLit? = nil
    /// The press lighting the engine's mirror gives (the Envision's: pressed, linked, a trigger's fill, a stick's dot), under the monitor's and a
    /// step's. Where the monitor lights the same control the monitor's mark stands and this one steps aside, so a control is never drawn twice.
    var kind: ControlLayout.Kind = .button
    var level: RemapLighting.Level? = nil
    var trigger: Double? = nil
    var stick: CGPoint? = nil

    var body: some View {
        let width = zone.box.width * scale, height = zone.box.height * scale
        let shape = ZoneShape(geometry: zone)
        let centreOffset = zone.zone.shape == .polygon
            ? CGSize(width: (zone.centre.x - zone.box.midX) * scale, height: (zone.centre.y - zone.box.midY) * scale) : .zero
        ZStack {
            if lit == nil {
                ZoneLightMark(shape: shape, kind: kind, level: level, trigger: trigger, stick: stick, height: height, diameter: min(width, height),
                              centreOffset: centreOffset)
            }
            DevLitOutline(lit: lit, shape: shape)
            DevHighlightOutline(highlight: highlight, paused: paused, shape: shape, width: width, height: height,
                                diameter: min(width, height), centreOffset: centreOffset)
        }
        .frame(width: width, height: height)
    }
}

/// The labels of one view with a thin leader line to each zone: `CalloutLayer`'s live view without anything that edits or maps.
/// A step's wanted control has its label filled purple; a finished step's control keeps its verdict colour as on the Envision page.
struct LayoutCalloutLayer: View {
    let controls: [ControlLayout.Control]
    let side: ControlLayout.Side
    let layout: ControlLayout
    let view: ViewGeometry
    let frameSize: CGSize
    let zoneGeometry: [String: ZoneGeometry]
    let overlay: DevOverlay?
    var mapping: ListedMappingDrawing? = nil
    var press: PressLighting = .none
    /// The controller's layout while it can be edited (nil: the read-only layer it always was). While its Edit layout is on the labels are the
    /// Envision's editing labels (`CalloutEditing`): dragged, selected, aligned, with their leaders' handles; their sizes and places are kept in
    /// the editor, and their frames reported in the shared "grid" space.
    var edit: EditableLayout? = nil
    /// The measured size of each pill (40 by 16 until it has been measured), as the Envision keeps them in its editor.
    @State private var pillSizes: [String: CGSize] = [:]

    private var fontSize: CGFloat {
        let natural = layout.images.info(for: side).width
        return CGFloat(layout.font.pointSize(viewScale: natural > 0 ? view.imgW / natural : 1))
    }

    private var geometry: CalloutGeometry {
        CalloutGeometry(controls: controls, side: side, layout: layout, view: view, fontSize: fontSize, cache: zoneGeometry,
                        pillSizes: pillSizes)
    }

    /// A step has a wanted control: the other labels step back.
    private var stepPointsAtSomething: Bool { overlay?.highlights.values.contains(.wanted) ?? false }

    private func isWanted(_ c: ControlLayout.Control) -> Bool { overlay?.highlights[c.id] == .wanted }

    private func color(_ c: ControlLayout.Control) -> Color {
        if let h = overlay?.highlights[c.id], h != .restOutline { return DevPalette.color(for: h) }
        if isPressed(c) { return .orange }                                       // the Envision's: a pressed control's leader and label turn orange
        if let mapping, mapping.model.label(for: c).isRemapped { return RemapColors.accent }
        if overlay?.lit[c.id] != nil { return .orange }
        return .white
    }

    /// The mirror says this control is pressed (not merely linked: the Envision colours only a pressed control's label).
    private func isPressed(_ c: ControlLayout.Control) -> Bool { press.levels[c.id] == .pressed }

    /// The input monitor lights this control: its label is filled orange (pressed) or outlined by a dashed orange line (the same signal).
    private func lit(_ c: ControlLayout.Control) -> DevLit? { overlay?.lit[c.id] }

    /// ✓ / ✗ after the label once a step has a verdict, as the Envision's.
    private func mark(_ c: ControlLayout.Control) -> String {
        switch overlay?.highlights[c.id] {
        case .passed?: return " ✓"
        case .failed?: return " ✗"
        case .inconclusive?: return " ?"
        default: return ""
        }
    }

    var body: some View {
        if let edit {
            // Edit layout is on or off by the editor, which changes much more often than the layout: this layer observes it itself.
            EditorObserved(edit.editor) {
                if edit.editor.isEditing { editingLayer(edit) } else { liveLayer }
            }
        } else {
            liveLayer
        }
    }

    // MARK: Edit layout

    /// What colour a label and its leader have while Edit layout is on: the selected zone's blue and the selected labels' yellow, over everything
    /// the press lighting and a step would say.
    private func editColor(_ c: ControlLayout.Control, _ editor: LayoutEditor) -> Color {
        if editor.editTarget == .zones && editor.zoneSelection.contains(c.id) { return Color(red: 0.30, green: 0.62, blue: 1.0) }
        if editor.editTarget == .labels && editor.selection.contains(c.id) { return .yellow }
        return color(c)
    }

    @ViewBuilder private func editingLayer(_ edit: EditableLayout) -> some View {
        let editor = edit.editor
        let editing = CalloutEditing(edit: edit, controls: controls, side: side, layout: layout, view: view, fontSize: fontSize)
        // Hidden entirely when the view is too small for the text to be useful, as on the Envision's page.
        if view.imgW >= 110 {
            let geo = editing.geo
            let placed = geo.placements
            ZStack(alignment: .topLeading) {
                if editing.labelsEditing { editing.marqueeBackground(placed) }
                ForEach(controls) { c in
                    if let pl = placed[c.id] {
                        let pts = geo.leaderPoints(c, pl)
                        let col = editColor(c, editor)
                        Path { path in
                            path.move(to: pts[0])
                            for p in pts.dropFirst() { path.addLine(to: p) }
                        }
                        .stroke(col.opacity(0.75), lineWidth: 0.75)
                        Circle().fill(col.opacity(0.95)).frame(width: 3, height: 3).position(pts[0])
                        if editing.labelsEditing {
                            editing.leaderHitStrips(c, pts)
                            editing.cornerHandles(c, pts)
                        }
                    }
                }
                ForEach(controls) { c in
                    if let pl = placed[c.id] { editLabel(c, pl, placed, editing: editing) }
                }
                editing.marqueeBox
            }
            .frame(width: frameSize.width, height: frameSize.height)
            .coordinateSpace(name: "callouts")
            .modifier(editing.handlers(alignRequest: editor.alignRequest, evenSpaceRequest: editor.evenSpaceRequest))
        }
    }

    /// One label while Edit layout is on: the plain name in a pill with a dashed border in the label's colour (the Envision's), dimmed with Zones
    /// showing unless its zone is selected. A click selects it (Shift adds); a drag moves it; the right-click menu is `CalloutEditing`'s.
    @ViewBuilder private func editLabel(_ c: ControlLayout.Control, _ pl: CalloutGeometry.Placed, _ placed: [String: CalloutGeometry.Placed],
                                        editing: CalloutEditing) -> some View {
        let editor = editing.editor
        let col = editColor(c, editor)
        let fs = fontSize
        let dimmed = editor.editTarget == .zones && !editor.zoneSelection.contains(c.id)
        let rl = RemapLabel(label: c.label, id: c.id, mapping: mapping?.mapping ?? ControlMapping(), mode: .editLayout, kind: c.kind)
        let select = { if editor.editTarget == .labels { editor.toggleSelection(c.id, extend: NSEvent.modifierFlags.contains(.shift)) } }
        let pill = RemapLabelContent(label: rl, mark: "", color: col, fontSize: fs)
            .font(.system(size: fs, weight: .medium))
            .padding(.horizontal, fs * 0.5)
            .padding(.vertical, fs * 0.2)
            .background(Color.black.opacity(0.6), in: Capsule())
            .overlay(Capsule().stroke(col.opacity(0.9), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
            .opacity(dimmed ? 0.45 : 1)
            .fixedSize()
            .background(GeometryReader { g in Color.clear.preference(key: PillSizeKey.self, value: [c.id: g.frame(in: .named("grid"))]) })
            .onTapGesture(perform: select)
            .help(rl.tooltip)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(rl.fullText)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("remap.label.\(c.id)")
            .accessibilityAction(.default, select)
            .contextMenu { editing.labelContextMenu(c) }
            .gesture(editing.labelDragGesture(c, pl, placed))
        switch pl.kind {
        case .center:
            pill.position(pl.anchor).transaction { $0.animation = nil }
        case .trailing:
            // Right-aligned: the pill ends on the anchor x.
            let w = max(pl.anchor.x, 1)
            pill.frame(width: w, alignment: .trailing).position(x: w / 2, y: pl.anchor.y)
        case .leading:
            let w = max(frameSize.width - pl.anchor.x, 1)
            pill.frame(width: w, alignment: .leading).position(x: pl.anchor.x + w / 2, y: pl.anchor.y)
        }
    }

    // MARK: Live and Mapping

    @ViewBuilder private var liveLayer: some View {
        // Hidden entirely when the view is too small for the text to be useful, as on the Envision's page.
        if view.imgW >= 110 {
            let geo = geometry
            let placed = geo.placements
            ZStack(alignment: .topLeading) {
                ForEach(controls) { c in
                    if let pl = placed[c.id] {
                        let pts = geo.leaderPoints(c, pl)
                        let col = color(c)
                        Path { path in
                            path.move(to: pts[0])
                            for p in pts.dropFirst() { path.addLine(to: p) }
                        }
                        .stroke(col.opacity(0.75), lineWidth: 0.75)
                        .allowsHitTesting(false)                       // a leader is drawn, never hit: it runs over the buttons and the other labels
                        Circle().fill(col.opacity(0.95)).frame(width: 3, height: 3).position(pts[0])
                            .allowsHitTesting(false)
                    }
                }
                ForEach(controls) { c in
                    if let pl = placed[c.id] { label(c, pl).zIndex(isWanted(c) ? 1 : 0) }
                }
            }
            .frame(width: frameSize.width, height: frameSize.height)
            .onPreferenceChange(PillSizeKey.self) { frames in
                let sizes = frames.mapValues(\.size)
                if pillSizes != sizes { pillSizes.merge(sizes) { $1 } }
            }
        }
    }

    /// A label of a page that can be mapped (docs/plans/omega-plan.md O7): the pill of the Envision's Mapping mode, with its click.
    @ViewBuilder private func mappingLabel(_ c: ControlLayout.Control, _ pl: CalloutGeometry.Placed, _ m: ListedMappingDrawing) -> some View {
        let words = m.model.label(for: c)
        let isNote: Bool = { if case .note? = m.model.roles.role(of: c.id) { return true }; return false }()
        let fs = fontSize
        let dimmed = (stepPointsAtSomething && overlay?.highlights[c.id] == nil) || words.asInBase       // "As in Base" in a Shift layer is dimmed (O7e)
        let click = { m.click(c, side: side, at: CGPoint(x: geometry.pillRect(c.id, pl).minX, y: geometry.pillRect(c.id, pl).maxY + 4)) }
        let pill = ListedMappingPill(label: words, isNote: isNote, mapping: m.isMapping, selected: m.selected == c.id, fontSize: fs, dimmed: dimmed,
                                     pressed: isPressed(c))
            .background(GeometryReader { g in Color.clear.preference(key: PillSizeKey.self, value: [c.id: g.frame(in: .local)]) })
            .onTapGesture(perform: click)
            .help(words.tooltip)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(words.fullText)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("remap.label.\(c.id)")
            .accessibilityAction(.default, click)
        switch pl.kind {
        case .center:
            if words.suffix != nil {
                // A centred pill that grew by " → Y" would shift its own name sideways: the plain pill keeps the place and the size, and the
                // mapped one is laid over it from the same left edge (the Envision's rule).
                let plain = RemapLabel(label: c.label, id: c.id, mapping: m.mapping, mode: .editLayout, kind: c.kind)
                RemapLabelContent(label: plain, mark: "", color: .white, fontSize: fs)
                    .font(.system(size: fs, weight: .medium))
                    .padding(.horizontal, fs * 0.5)
                    .padding(.vertical, fs * 0.2)
                    .fixedSize()
                    .hidden()
                    .overlay(alignment: .leading) { pill }
                    .position(pl.anchor).transaction { $0.animation = nil }
            } else {
                pill.position(pl.anchor).transaction { $0.animation = nil }
            }
        case .trailing:
            let w = max(pl.anchor.x, 1)
            pill.frame(width: w, alignment: .trailing).position(x: w / 2, y: pl.anchor.y)
        case .leading:
            let w = max(frameSize.width - pl.anchor.x, 1)
            pill.frame(width: w, alignment: .leading).position(x: pl.anchor.x + w / 2, y: pl.anchor.y)
        }
    }

    @ViewBuilder private func label(_ c: ControlLayout.Control, _ pl: CalloutGeometry.Placed) -> some View {
        if let mapping { mappingLabel(c, pl, mapping) } else { plainLabel(c, pl) }
    }

    @ViewBuilder private func plainLabel(_ c: ControlLayout.Control, _ pl: CalloutGeometry.Placed) -> some View {
        let wanted = isWanted(c)
        let col = wanted ? DevPalette.purpleSoft : (lit(c) == .pressed ? Color.black : color(c))
        let fs = fontSize
        let dimmed = stepPointsAtSomething && overlay?.highlights[c.id] == nil
        let pill = HStack(spacing: 0) {
            Text(c.label).foregroundColor(col)
            let m = mark(c)
            if !m.isEmpty { Text(m).foregroundColor(col) }
        }
            .font(.system(size: fs, weight: .medium))
            .padding(.horizontal, fs * 0.5)
            .padding(.vertical, fs * 0.2)
            .background(wanted ? DevPalette.purple : (lit(c) == .pressed ? Color.orange : Color.black.opacity(0.6)), in: Capsule())
            .overlay(Capsule().stroke(wanted ? DevPalette.purple.opacity(0.9) : col.opacity(0.5), lineWidth: 0.5))
            .overlay(Capsule().stroke(Color.orange, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2])).opacity(lit(c) == .same ? 1 : 0))
            .opacity(dimmed ? 0.45 : 1)
            .fixedSize()
            .background(GeometryReader { g in Color.clear.preference(key: PillSizeKey.self, value: [c.id: g.frame(in: .local)]) })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(c.label)
            .accessibilityIdentifier("listed.label.\(c.id)")
        switch pl.kind {
        case .center:
            pill.position(pl.anchor).transaction { $0.animation = nil }
        case .trailing:
            // Right-aligned: the pill ends on the anchor x.
            let w = max(pl.anchor.x, 1)
            pill.frame(width: w, alignment: .trailing).position(x: w / 2, y: pl.anchor.y)
        case .leading:
            let w = max(frameSize.width - pl.anchor.x, 1)
            pill.frame(width: w, alignment: .leading).position(x: pl.anchor.x + w / 2, y: pl.anchor.y)
        }
    }
}
