import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
enum ControllerImages {
    private static var cache: [String: NSImage] = [:]

    static func image(file: String) -> NSImage? {
        if let img = cache[file] { return img }
        let ns = file as NSString
        guard let url = Bundle.module.url(forResource: ns.deletingPathExtension, withExtension: ns.pathExtension),
              let img = NSImage(contentsOf: url) else { return nil }
        cache[file] = img
        return img
    }
}

struct ControllerView: View {
    @ObservedObject var device: EnvisionProDevice
    @ObservedObject var control: ControllerStatusModel
    @ObservedObject var hostAudio: HostAudioState
    @StateObject private var menuPresenter = RemapMenuPresenter()
    @StateObject private var profiles: ProfilesController
    @AppStorage("controllerViewTab") private var savedTab = ViewTab.all.rawValue
    @AppStorage(DeveloperSetting.key) private var developer = false

    init(device: EnvisionProDevice, control: ControllerStatusModel, hostAudio: HostAudioState) {
        self.device = device
        self.control = control
        self.hostAudio = hostAudio
        _profiles = StateObject(wrappedValue: ProfilesController(device: device, control: control))
    }

    var body: some View {
        if let layout = device.layout {
            // Which drawings light this frame, computed once for all views (pressed = as before remaps, linked = fed by a
            // remap). Developer mode keeps its own overlay and draws no linked.
            let levels = lightLevels(layout: layout)
            // What the controller's lights show now (the Profile light, the bar, the battery, the Mute light), by light id.
            let lightPaints = LightColors.paints(description: control.lights, isActive: device.status == .active,
                                                 profileSlot: control.profileSlot, batteryPercent: control.batteryPercent,
                                                 outputMuted: hostAudio.outputMuted, hold: control.hold)
            // Pinned to the top: when the content is taller than the window the bottom is what gets cut off,
            // never the Developer panel (a plain VStack inside `frame(maxHeight: .infinity)` is centred, which
            // pushed the top of an overflowing run above the window edge).
            VStack(alignment: .leading, spacing: 12) {
                // The way out of Developer mode and of Re-learn is at the top (the owner's rule for modes).
                ModeBar(device: device)
                // Edit layout's bar (Done, Cancel first) is at the top too, as on every controller's page (owner, 2026-12-09); the Zones rows
                // and the label font stay under the drawing.
                if device.editor.isEditing {
                    LayoutEditBar(edit: device.layoutEdit, editor: device.editor)
                }
                if let dev = device.dev {
                    DevPanel(session: dev, onDone: {
                        if dev.isRunning { dev.stop() }
                        device.endDeveloper()
                    })
                        .layoutPriority(2)
                }
                // Profiles mode (Edit profiles…): the folders and the profiles take the place of the pictures.
                if device.isEditingProfiles {
                    ProfilesModeView(controller: profiles)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                // One scale factor for all four views: each gets a width proportional to its image,
                // so resizing the window grows or shrinks every view by the same amount.
                DevObserved(session: device.dev) { dev in
                VStack(spacing: 6) {
                viewTabPicker(dev: dev)
                // Controls that are not on the drawing yet: dragged onto a view in Edit layout → Zones, clicked for their
                // menu in Mapping. Hidden when there are none.
                if ZoneListModel.stripShown(unplacedCount: ZoneListModel.stripCount(buttons: device.unplacedControls.count,
                                                                                    lights: device.unplacedLights.count,
                                                                                    editingZones: device.isEditingZones),
                                            editingZones: device.isEditingZones,
                                            remapping: device.isRemapping) {
                    ZoneListStrip(edit: device.layoutEdit, editor: device.editor, presenter: menuPresenter) { c, point in
                        device.handleClick(on: .label, controlID: c.id) {
                            menuPresenter.presentFromStrip(controlID: c.id, at: point, device: device)
                        }
                    }
                }
                GeometryReader { geo in
                    let focus = device.editor.isEditing ? [] : DevFocus.sides(overlay: dev, layout: layout)
                    let columns = ViewTab.visibleColumns(
                        tab: ViewTab.resolved(savedTab, for: layout), editing: device.editor.isEditing,
                        devRunning: dev?.isRunning ?? false, devFocus: focus,
                        guidedLearn: device.learn?.mode == .guided, allColumns: device.layoutEdit.viewColumns)
                    let spacing: CGFloat = 16
                    // Title above each view, plus the sliders / arrows while the layout is being edited.
                    let titleHeight: CGFloat = 18 + (device.editor.isEditing ? 50 : 0)
                    // Natural size of the arrangement in image pixels (titles added in points below).
                    let colWidths = columns.map { col in col.map { layout.framedWidth(for: $0) }.max() ?? 1 }
                    let totalWidth = colWidths.reduce(0, +)
                    let colHeights = columns.map { col in col.reduce(0.0) { $0 + layout.images.info(for: $1).height } }
                    let maxRows = columns.map(\.count).max() ?? 1
                    let totalHeight = colHeights.max() ?? 1
                    let availWidth = max(geo.size.width - spacing * CGFloat(columns.count - 1), 1)
                    let availHeight = max(geo.size.height - CGFloat(maxRows) * titleHeight - spacing * CGFloat(maxRows - 1), 1)
                    let zoom = device.editor.isEditing ? CGFloat(device.editor.zoom) : 1
                    let scale = min(availWidth / totalWidth, availHeight / totalHeight) * zoom
                    Group {
                    if !focus.isEmpty {
                        focusedViews(focus, layout: layout, dev: dev, levels: levels, lightPaints: lightPaints, size: geo.size)
                            .transition(.opacity)
                    } else {
                        let grid = HStack(alignment: .bottom, spacing: spacing) {
                            ForEach(0..<columns.count, id: \.self) { ci in
                                VStack(spacing: spacing) {
                                    ForEach(columns[ci], id: \.self) { side in
                                        let info = layout.images.info(for: side)
                                        ControllerSideView(device: device, layout: layout, side: side, dev: dev,
                                                           levels: levels, lightPaints: lightPaints, presenter: menuPresenter)
                                            .frame(width: layout.framedWidth(for: side) * scale, height: info.height * scale + titleHeight)
                                    }
                                }
                            }
                        }
                        .coordinateSpace(name: "grid")
                        if device.editor.isEditing {
                            // Editing: the grid lives in a scroll view that zooms toward the pointer on mouse wheel.
                            let padding: CGFloat = 8
                            let contentSize = CGSize(
                                width: max(totalWidth * scale + spacing * CGFloat(columns.count - 1) + padding * 2, geo.size.width),
                                height: max(totalHeight * scale + CGFloat(maxRows) * titleHeight + spacing * CGFloat(maxRows - 1) + padding * 2, geo.size.height))
                            ZoomScrollView(editor: device.editor, contentSize: contentSize,
                                           content: grid.padding(padding).frame(width: contentSize.width, height: contentSize.height, alignment: .center))
                                .frame(width: geo.size.width, height: geo.size.height)
                        } else {
                            grid.frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    }
                    .animation(.easeInOut(duration: 0.2), value: focus)
                }
                .padding(.horizontal)
                }
                .frame(minHeight: device.dev == nil ? 0 : 140, maxHeight: .infinity)
                }
                }
                // The label check line is for developers (GDHub ▸ Developer).
                if developer { ZoneOverlapLine(edit: device.layoutEdit) }
                if let dev = device.dev, dev.finishedWithResults || !dev.rows.isEmpty {
                    DevResultTable(session: dev)
                        .layoutPriority(1)
                }
                if !device.editor.isEditing && device.learn == nil && device.dev == nil {
                    ControllerStatusStrip(device: device, control: control, profiles: profiles)
                }
                LayoutToolbar(device: device, editor: device.editor, profiles: profiles, needsKeysOK: control.needsKeysPermission)
                if device.dev == nil {
                    HStack(alignment: .top, spacing: 16) {
                        LearnToolbar(device: device)
                        if let current = device.learn?.currentControl {
                            MagnifierView(device: device, layout: layout, control: current)
                                .padding(.trailing)
                        }
                    }
                }
                // Developer mode: no loupe. A step with a wanted control shows that view large (focused layout).
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 8)
            .sheet(item: $profiles.sheet) { ProfileSheetView(controller: profiles, sheet: $0) }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                Text("Could not load envision-pro-layout.json from the app bundle.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

extension ControllerView {
    /// `RemapLighting.levels` for every control, once per frame; the sources table is cached on the device.
    fileprivate func lightLevels(layout: ControlLayout) -> [String: RemapLighting.Level] {
        let all = RemapLighting.levels(frame: device.frame, mapping: device.mapping, controls: layout.controls,
                                       sources: device.remapSources)
        // While Developer mode is on its own overlay says what is linked.
        return device.dev == nil ? all : all.filter { $0.value == .pressed }
    }

    /// The tabs above the drawing: All / Top / Bottom / Front / Back / Sides (Front and Back only when the layout has those pictures). Disabled while something else decides the views (Edit layout
    /// and a guided Learn all show All, a Developer run shows its focus); the saved tab comes back afterwards.
    @ViewBuilder
    fileprivate func viewTabPicker(dev: DevOverlay?) -> some View {
        let guided = device.learn?.mode == .guided
        let editing = device.editor.isEditing
        let enabled = ViewTab.tabPickerEnabled(editing: editing, devRunning: dev?.isRunning ?? false, guidedLearn: guided)
        let shown: ViewTab = (editing || guided) ? .all : ViewTab.resolved(savedTab, for: device.layout)
        Picker("Views", selection: SwiftUI.Binding<ViewTab>(get: { shown }, set: { savedTab = $0.rawValue })) {
            ForEach(ViewTab.tabs(for: device.layout), id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .disabled(!enabled)
        .accessibilityIdentifier("viewTabs")
        .help(enabled ? "Which views of the controller to draw" : "Edit layout, Learn all and Developer runs choose the views")
        .frame(maxWidth: .infinity)
    }

    /// Developer mode, active step: only the view(s) holding the wanted control, as large as the area allows.
    /// One view fills the area (capped at 900 pt wide); two views (wanted + its linked output) share the width
    /// 62 / 38. Each view gets its own scale.
    @ViewBuilder
    fileprivate func focusedViews(_ sides: [ControlLayout.Side], layout: ControlLayout, dev: DevOverlay?,
                                  levels: [String: RemapLighting.Level], lightPaints: [String: LightPaint],
                                  size: CGSize) -> some View {
        let spacing: CGFloat = 16
        let titleHeight: CGFloat = 18
        let share: [CGFloat] = sides.count == 1 ? [1] : [0.62, 0.38]
        let usable = max(size.width - spacing * CGFloat(sides.count - 1), 1)
        HStack(alignment: .center, spacing: spacing) {
            ForEach(Array(sides.enumerated()), id: \.element) { i, side in
                let info = layout.images.info(for: side)
                let fw = layout.framedWidth(for: side)
                let w = min(usable * share[i], 900)
                let scale = max(min(w / fw, (size.height - titleHeight) / info.height), 0.01)
                ControllerSideView(device: device, layout: layout, side: side, dev: dev,
                                   levels: levels, lightPaints: lightPaints, presenter: menuPresenter)
                    .frame(width: fw * scale, height: info.height * scale + titleHeight)
            }
        }
        .coordinateSpace(name: "grid")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ControllerSideView: View {
    @ObservedObject var device: EnvisionProDevice
    let layout: ControlLayout
    let side: ControlLayout.Side
    let dev: DevOverlay?
    let levels: [String: RemapLighting.Level]
    /// What the controller's lights show now, by light id (see `LightColors.paints`).
    let lightPaints: [String: LightPaint]
    let presenter: RemapMenuPresenter

    /// A click (or an accessibility press) on a drawn button. `point` is where the menu's top left goes.
    private func hotspotClick(_ c: ControlLayout.Control, at point: CGPoint) {
        device.handleClick(on: .hotspot, controlID: c.id) {
            presenter.present(controlID: c.id, side: side, at: point, device: device)
        }
    }

    private func hotspotHelp(_ c: ControlLayout.Control) -> String {
        if device.dev != nil || device.editor.isEditing { return c.label }
        return device.isRemapping ? "Click to choose what \(c.label) sends" : "Switch Mapping on to change what \(c.label) sends"
    }

    var body: some View {
        let info = layout.images.info(for: side)
        let labelMode: RemapLabel.Mode = device.editor.isEditing ? .editLayout : (device.isRemapping ? .mapping : .live)
        // Larger zones first so small ones on top of them (L3 over the left stick) stay clickable; controls that are not on
        // the drawing yet are left out (their labels too).
        let controls = ZoneDrawing.drawOrder(layout: layout, side: side, cache: device.zoneGeometry)
        let learningId = device.learn?.currentControl?.id
        // Lit lights placed on this view; none while the Zones editor is on (it draws the lights itself).
        let litLights = device.isEditingZones ? [] : LightColors.lit(layout: layout, side: side, paints: lightPaints)
        let gutters = layout.gutters(for: side)
        let framedFraction = 1 + gutters.left + gutters.right
        VStack(spacing: 4) {
            Text(side.title).font(.caption).foregroundStyle(.secondary)
            GeometryReader { geo in
                let imgW = geo.size.width / framedFraction
                let imgH = imgW / info.aspectRatio
                let originX = gutters.left * imgW
                let view = ViewGeometry(originX: originX, imgW: imgW, imgH: imgH)
                let scale = view.imageScale(info)
                ZStack(alignment: .topLeading) {
                    // The menu pops up from here: one invisible view over the whole drawn view, never takes a click.
                    RemapAnchor(presenter: presenter, side: side)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    if let img = ControllerImages.image(file: info.file) {
                        Image(nsImage: img).resizable().frame(width: imgW, height: imgH).offset(x: originX)
                    } else {
                        Rectangle().fill(.quaternary).frame(width: imgW, height: imgH).offset(x: originX)
                    }
                    // Lights come right after the picture, before every hotspot and callout: whatever is drawn later is
                    // on top of them in hit testing, so a light can never take a click from a button.
                    ForEach(litLights) { l in
                        let zone = ZoneDrawing.geometry(of: l.control, layout: layout, cache: device.zoneGeometry)
                        LightGlowView(light: l, geometry: zone, frame: ZoneDrawing.hotspotFrame(zone, in: view))
                    }
                    ForEach(controls) { c in
                        let zone = ZoneDrawing.geometry(of: c, layout: layout, cache: device.zoneGeometry)
                        let frame = ZoneDrawing.hotspotFrame(zone, in: view)
                        HotspotView(
                            control: c,
                            zone: zone,
                            scale: scale,
                            level: levels[c.id],
                            selected: device.remapMenuControl == c.id,
                            mapped: device.mapping.isMapped(c.id),
                            learning: learningId == c.id,
                            stick: c.kind == .stick ? device.mapping.stickPosition(c.id, device.frame) : nil,
                            trigger: c.kind == .trigger ? device.mapping.triggerValue(c.id, device.frame) : nil,
                            coverage: learningId == c.id ? device.learn?.circleCovered : nil,
                            dev: dev?.control(c),
                            help: hotspotHelp(c),
                            accessibilityText: RemapLabel(label: c.label, id: c.id, mapping: device.mapping, mode: labelMode, kind: c.kind).fullText,
                            accessibilityID: "remap.hotspot.\(c.id)",
                            onTap: { hotspotClick(c, at: ZoneDrawing.menuAnchor(frame)) }
                        )
                        .allowsHitTesting(device.dev == nil)
                        // Zones: the zone being dragged, and the zones that follow it, are drawn by the zone layer only.
                        .opacity(device.editor.isLive(c.id) ? 0 : 1)
                        .position(x: frame.midX, y: frame.midY)
                    }
                    CalloutLayer(controls: controls, side: side, layout: layout, view: view,
                                 frameSize: geo.size, device: device, editor: device.editor, learningId: learningId, dev: dev,
                                 presenter: presenter)
                        .allowsHitTesting(device.modeGate.labelsHitTestable && device.editor.editTarget == .labels)
                    // Zones: this layer takes every click (it exists only while editing with Zones showing).
                    if device.isEditingZones {
                        ZoneEditLayer(side: side, layout: layout, view: view, frameSize: geo.size, edit: device.layoutEdit, editor: device.editor,
                                      lightPaints: lightPaints)
                        ZoneDropHighlight(side: side, editor: device.editor)
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
                .coordinateSpace(name: ZoneEditLayer.spaceName(side))
                // A chip of the list dropped here: the drop point is in this ZStack's own space, the one `view` describes.
                .contentShape(Rectangle())
                .onDrop(of: [UTType.plainText], isTargeted: SwiftUI.Binding<Bool>(
                    get: { device.editor.dropTarget == side },
                    set: { over in
                        if over, device.canAcceptZoneDrop { device.editor.dropTarget = side }
                        else if !over, device.editor.dropTarget == side { device.editor.dropTarget = nil }
                    })) { providers, location in
                    device.acceptZoneDrop(providers: providers, side: side, at: location, view: view)
                }
            }
            .aspectRatio(info.aspectRatio * framedFraction, contentMode: .fit)
            if device.editor.isEditing {
                ViewEditChrome(edit: device.layoutEdit, side: side, gutters: gutters)
            }
        }
    }
}

/// Loupe: a zoomed crop of the view that holds the control being learned, with the live hotspot on top.
private struct MagnifierView: View {
    @ObservedObject var device: EnvisionProDevice
    let layout: ControlLayout
    let control: ControlLayout.Control
    var dev: DevOverlay?

    private let size: CGFloat = 200
    private let baseZoom: CGFloat = 3.2

    var body: some View {
        let info = layout.images.info(for: control.view)
        let zone = ZoneDrawing.geometry(of: control, layout: layout, cache: device.zoneGeometry)
        let anchor = ZoneDrawing.anchor(of: control, layout: layout, cache: device.zoneGeometry)
        // The crop is `zoom` times wider than the loupe (lowered when a big zone would not fit); the hotspot is scaled with it.
        let zoom = ZoneDrawing.loupeZoom(box: zone.box, imageWidth: info.width, base: baseZoom)
        let dw = size * zoom
        let dh = dw / info.aspectRatio
        VStack(spacing: 4) {
            ZStack {
                if !control.isPlaced {
                    Color.gray.opacity(0.35)
                    Text("Not on the drawing yet")
                        .font(.callout.weight(.medium))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .padding(24)
                } else {
                    if let img = ControllerImages.image(file: info.file) {
                        Image(nsImage: img)
                            .resizable()
                            .frame(width: dw, height: dh)
                            .offset(x: size / 2 - anchor.x * dw, y: size / 2 - anchor.y * dh)
                    } else {
                        Color.gray
                    }
                    HotspotView(
                        control: control,
                        zone: zone,
                        scale: info.width > 0 ? dw / info.width : 1,
                        level: device.mapping.isActive(control.id, device.frame) ? .pressed : nil,
                        selected: false,
                        mapped: device.mapping.isMapped(control.id),
                        learning: dev == nil,
                        stick: control.kind == .stick ? device.mapping.stickPosition(control.id, device.frame) : nil,
                        trigger: control.kind == .trigger ? device.mapping.triggerValue(control.id, device.frame) : nil,
                        coverage: dev == nil ? device.learn?.circleCovered : nil,
                        dev: dev?.control(control),
                        help: control.label,
                        accessibilityText: control.label,
                        accessibilityID: nil,
                        onTap: {}
                    )
                    .allowsHitTesting(false)
                    // The crop is centred on the zone centre; a polygon's box is not centred on it.
                    .offset(x: zone.zone.shape == .polygon ? (zone.box.midX - zone.centre.x) * dw / max(info.width, 1) : 0,
                            y: zone.zone.shape == .polygon ? (zone.box.midY - zone.centre.y) * dw / max(info.width, 1) : 0)
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().stroke(Color.white.opacity(0.6), lineWidth: 1.5))
            .shadow(radius: 6)
            Text("\(control.view.title): \(control.label)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct HotspotView: View {
    let control: ControlLayout.Control
    /// The zone this hotspot is drawn in (from the device's cache) and the points per image pixel of the view it sits in.
    let zone: ZoneGeometry
    let scale: CGFloat
    /// Pressed: orange as before remaps. Linked: a dimmer orange (the pad is sending the item this drawing stands for).
    let level: RemapLighting.Level?
    /// The menu of this control is open: outline.
    let selected: Bool
    let mapped: Bool
    let learning: Bool
    let stick: CGPoint?
    let trigger: Double?
    /// Circle-capture sectors while this stick is being learned (nil otherwise).
    let coverage: [Bool]?
    var dev: DevControlOverlay?
    let help: String
    let accessibilityText: String
    /// nil for the loupe, which is a copy of a button that already has its element.
    let accessibilityID: String?
    let onTap: () -> Void

    /// The zone's box in points: the frame of the hotspot. For an un-zoned circle d by d, for an un-zoned pill 2d by d.
    private var width: CGFloat { zone.box.width * scale }
    private var height: CGFloat { zone.box.height * scale }
    /// What sizes the contents (dot, ring, glyph, fill) were taken from: the smaller box side (the diameter of a circle).
    private var diameter: CGFloat { min(width, height) }
    private var shape: ZoneShape { ZoneShape(geometry: zone) }
    /// A polygon's centre is not the middle of its box; its contents (stick dot, coverage ring, paused glyph) follow the centre.
    private var centreOffset: CGSize {
        guard zone.zone.shape == .polygon else { return .zero }
        return CGSize(width: (zone.centre.x - zone.box.midX) * scale, height: (zone.centre.y - zone.box.midY) * scale)
    }

    var body: some View {
        ZStack {
            // The press lighting (pressed, linked, a trigger's fill, a stick's dot) is `ZoneLightMark`'s, shared with the listed controllers' pages.
            ZoneLightMark(shape: shape, kind: control.kind, level: level, trigger: trigger, stick: stick, height: height, diameter: diameter,
                          centreOffset: centreOffset)

            if learning {
                LearningPulse(shape: shape)
            }

            if let dev {
                devOverlay(dev)
            }

            if let cov = coverage, !cov.isEmpty {
                CoverageRing(covered: cov)
                    .frame(width: diameter * 1.25, height: diameter * 1.25)
                    .offset(centreOffset)
                    .allowsHitTesting(false)
            }

            if selected {
                if zone.isLegacy {
                    shape.stroke(RemapColors.selection, lineWidth: 2).padding(-2)
                } else {
                    shape.stroke(RemapColors.selection, lineWidth: 2)
                }
            }
        }
        .frame(width: width, height: height)
        .contentShape(shape)
        .onTapGesture(perform: onTap)
        .help(help)
        .modifier(HotspotAccessibility(text: accessibilityText, id: accessibilityID, action: onTap))
    }

    /// Developer mode: the purple pad state, then the ring that says what the step wants or how it ended.
    @ViewBuilder private func devOverlay(_ d: DevControlOverlay) -> some View {
        let purple = DevPalette.purple
        if let pad = d.pad {
            if pad.pressed {
                shape.fill(purple.opacity(0.55))
            }
            if let t = pad.trigger, t > 0.02 {
                ZStack(alignment: .bottomTrailing) {
                    Color.clear
                    Rectangle().fill(purple.opacity(0.85)).frame(width: width * 0.4, height: height * t)
                }
                .clipShape(shape)
            }
            if let p = pad.stick {
                let travel = diameter / 2 * 0.65
                Circle()
                    .fill(purple)
                    .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 0.75))
                    .frame(width: diameter * 0.18, height: diameter * 0.18)
                    .offset(x: p.x * travel + centreOffset.width, y: p.y * travel + centreOffset.height)
            }
        }
        DevHighlightOutline(highlight: d.highlight, paused: d.paused, shape: shape, width: width, height: height,
                            diameter: diameter, centreOffset: centreOffset)
    }
}

/// A hotspot has no element of its own by default: give it one (a button that does what a click does).
private struct HotspotAccessibility: ViewModifier {
    let text: String
    let id: String?
    let action: () -> Void

    func body(content: Content) -> some View {
        if let id {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(text)
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier(id)
                .accessibilityAction(.default, action)
        } else {
            content.accessibilityHidden(true)
        }
    }
}

/// Callout labels beside each control with a thin leader line to it. Orange while the control is
/// active, blue while it is being learned, dimmed when it has no mapping yet.
private struct CalloutLayer: View {
    let controls: [ControlLayout.Control]
    let side: ControlLayout.Side
    let layout: ControlLayout
    /// Where the controller image sits inside the framed area of `frameSize`, and its drawn size.
    let view: ViewGeometry
    let frameSize: CGSize
    @ObservedObject var device: EnvisionProDevice
    @ObservedObject var editor: LayoutEditor
    let learningId: String?
    var dev: DevOverlay?
    let presenter: RemapMenuPresenter

    typealias Placed = CalloutGeometry.Placed

    /// What Edit layout does to these labels (marquee, drags, handles, menus, Align) is `CalloutEditing`, shared with every page that edits
    /// its labels; its `geo` is the pure part (placements, leaders, pill rectangles: `CalloutGeometry`, shared with the page of a listed device).
    private var editing: CalloutEditing {
        CalloutEditing(edit: device.layoutEdit, controls: controls, side: side, layout: layout, view: view, fontSize: fontSize)
    }
    private var geo: CalloutGeometry { editing.geo }

    /// Edit layout with Labels showing: the handles, the marquee and the leader hit strips are there. With Zones showing the
    /// labels are only drawn (dimmed, the selected zone's label in blue).
    private var labelsEditing: Bool { editor.isEditing && editor.editTarget == .labels }
    private var zonesEditing: Bool { editor.isEditing && editor.editTarget == .zones }
    private var size: CGSize { view.size }

    /// Label font for this view: fixed, or scaled by how large the image is drawn versus its pixel size.
    private var fontSize: CGFloat {
        let natural = layout.images.info(for: side).width
        return CGFloat(layout.font.pointSize(viewScale: natural > 0 ? size.width / natural : 1))
    }

    /// User positions win; then column labels (stacked and pushed apart); then per-control offsets.
    private var placements: [String: Placed] { geo.placements }

    /// Points of the leader polyline: control edge, corners, label.
    private func leaderPoints(_ c: ControlLayout.Control, _ p: Placed) -> [CGPoint] { geo.leaderPoints(c, p) }

    private func color(_ c: ControlLayout.Control) -> Color {
        if zonesEditing && editor.zoneSelection.contains(c.id) { return Color(red: 0.30, green: 0.62, blue: 1.0) }
        if labelsEditing && editor.selection.contains(c.id) { return .yellow }
        if learningId == c.id { return .blue }
        if let h = dev?.highlights[c.id], h != .restOutline { return DevPalette.color(for: h) }
        if device.mapping.isActive(c.id, device.frame) { return .orange }
        return device.mapping.isMapped(c.id) ? .white : .gray
    }

    /// ✓ / ✗ after the label once a step has a verdict.
    private func devMark(_ c: ControlLayout.Control) -> String {
        switch dev?.highlights[c.id] {
        case .passed?: return " ✓"
        case .failed?: return " ✗"
        case .inconclusive?: return " ?"
        case .recorded?: return ""
        default: return ""
        }
    }

    /// Rendered rectangle of a label pill (frame coordinates).
    private func pillRect(_ id: String, _ p: Placed) -> CGRect { geo.pillRect(id, p) }

    // MARK: Body

    var body: some View {
        // Hide the callouts entirely when the view is too small for 10pt text to be useful.
        if size.width >= 110 {
            let placed = placements
            ZStack(alignment: .topLeading) {
                if labelsEditing {
                    editing.marqueeBackground(placed)
                }
                ForEach(controls) { c in
                    if let pl = placed[c.id] {
                        let pts = leaderPoints(c, pl)
                        let col = color(c)
                        leaderView(c, pts, col)
                        if labelsEditing {
                            editing.cornerHandles(c, pts)
                        }
                    }
                }
                ForEach(controls) { c in
                    if let pl = placed[c.id] {
                        // A label with "→ Y" is longer than its neighbours (the G1…G5 row): it draws above them, nothing moves.
                        labelView(c, pl, placed)
                            .zIndex(device.remapMenuControl == c.id ? 2 : (device.mapping.isRemapped(c.id) && !editor.isEditing ? 1 : 0))
                    }
                }
                editing.marqueeBox
            }
            .frame(width: frameSize.width, height: frameSize.height)
            .coordinateSpace(name: "callouts")
            .modifier(editing.handlers(alignRequest: editor.alignRequest, evenSpaceRequest: editor.evenSpaceRequest))
        }
    }

    @ViewBuilder
    private func leaderView(_ c: ControlLayout.Control, _ pts: [CGPoint], _ col: Color) -> some View {
        Path { path in
            path.move(to: pts[0])
            for p in pts.dropFirst() { path.addLine(to: p) }
        }
        .stroke(col.opacity(0.75), lineWidth: 0.75)
        Circle().fill(col.opacity(0.95)).frame(width: 3, height: 3).position(pts[0])
        if labelsEditing {
            editing.leaderHitStrips(c, pts)
        }
    }

    /// Edit layout: dashed in the label's colour. Remapped: 1 pt orange. Mapping: dashed blue-grey. Otherwise as before.
    @ViewBuilder
    private func labelBorder(col: Color, remapped: Bool, mapping: Bool) -> some View {
        if editor.isEditing {
            Capsule().stroke(col.opacity(0.9), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        } else if remapped {
            Capsule().stroke(RemapColors.accent, lineWidth: 1)
        } else if mapping {
            Capsule().stroke(RemapColors.mappingBorder, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        } else {
            Capsule().stroke(col.opacity(0.5), lineWidth: 0.5)
        }
    }

    /// A click or accessibility press on a label: select it (Edit layout), open its menu (Mapping) or flash the hint (live view).
    private func labelClick(_ c: ControlLayout.Control, _ pl: Placed) {
        device.handleClick(on: .label, controlID: c.id, extendSelection: NSEvent.modifierFlags.contains(.shift)) {
            let r = pillRect(c.id, pl)
            presenter.present(controlID: c.id, side: c.view, at: CGPoint(x: r.minX, y: r.maxY + 4), device: device)
        }
    }

    @ViewBuilder
    private func labelView(_ c: ControlLayout.Control, _ pl: Placed, _ placed: [String: Placed]) -> some View {
        let col = color(c)
        let fs = fontSize
        let mark = devMark(c)
        let dimmed = (dev.map { $0.isRunning && $0.highlights[c.id] == nil } ?? false)
            || (zonesEditing && !editor.zoneSelection.contains(c.id))
        let mode: RemapLabel.Mode = editor.isEditing ? .editLayout : (device.isRemapping ? .mapping : .live)
        let rl = RemapLabel(label: c.label, id: c.id, mapping: device.mapping, mode: mode, kind: c.kind)
        let remapped = rl.isRemapped
        let selected = device.remapMenuControl == c.id
        let pill = RemapLabelContent(label: rl, mark: mark, color: col, fontSize: fs)
            .font(.system(size: fs, weight: .medium))
            .padding(.horizontal, fs * 0.5)
            .padding(.vertical, fs * 0.2)
            .background(remapped ? RemapColors.accentSoft.opacity(0.95) : Color.black.opacity(0.6), in: Capsule())
            .overlay(labelBorder(col: col, remapped: remapped, mapping: mode == .mapping))
            .overlay {
                if selected { Capsule().inset(by: -2).stroke(RemapColors.selection, lineWidth: 2) }
            }
            .opacity(dimmed ? 0.45 : 1)
            .fixedSize()
            .background(GeometryReader { g in Color.clear.preference(key: PillSizeKey.self, value: [c.id: g.frame(in: .named("grid"))]) })
            .onTapGesture { labelClick(c, pl) }
            .help(rl.tooltip)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(rl.fullText)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("remap.label.\(c.id)")
            .accessibilityAction(.default) { labelClick(c, pl) }
            .contextMenu { editing.labelContextMenu(c) }
            .gesture(editing.labelDragGesture(c, pl, placed))
        switch pl.kind {
        case .center:
            if rl.suffix != nil {
                // A centred pill that grew by " → Y" would shift its own name sideways. The plain pill keeps the place and
                // the size; the remapped one is laid over it from the same left edge, so "G1" stays exactly where it was.
                let plain = RemapLabel(label: c.label, id: c.id, mapping: device.mapping, mode: .editLayout, kind: c.kind)
                RemapLabelContent(label: plain, mark: mark, color: col, fontSize: fs)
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
            // Right-aligned: the pill ends on the anchor x.
            let w = max(pl.anchor.x, 1)
            pill.frame(width: w, alignment: .trailing).position(x: w / 2, y: pl.anchor.y)
        case .leading:
            let w = max(frameSize.width - pl.anchor.x, 1)
            pill.frame(width: w, alignment: .leading).position(x: pl.anchor.x + w / 2, y: pl.anchor.y)
        }
    }
}

/// Ring of sectors around a stick: green where the circle capture has been, red where it is still missing.
/// Sector 0 starts at 9 o'clock and sectors run clockwise, matching LearnSession.trackCircle.
private struct CoverageRing: View {
    let covered: [Bool]

    var body: some View {
        let n = covered.count
        ZStack {
            ForEach(0..<n, id: \.self) { i in
                let start = (Double(i) / Double(n) + 0.5).truncatingRemainder(dividingBy: 1)
                Circle()
                    .trim(from: start, to: start + 1 / Double(n) - 0.004)
                    .stroke(covered[i] ? Color.green : Color.red.opacity(0.8),
                            style: StrokeStyle(lineWidth: 4, lineCap: .butt))
            }
        }
    }
}

private struct LearningPulse: View {
    let shape: ZoneShape

    var body: some View {
        // TimelineView instead of @State: the SwiftUI @State macro plugin is missing from
        // the Command Line Tools toolchain.
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let phase = 0.5 + 0.5 * sin(t * 2 * .pi / 1.2)
            ZStack {
                shape.fill(Color.blue.opacity(0.35))
                shape.stroke(Color.blue, lineWidth: 3)
            }
            .opacity(0.25 + 0.75 * phase)
        }
    }
}

private struct LearnToolbar: View {
    @ObservedObject var device: EnvisionProDevice
    @AppStorage(DeveloperSetting.key) private var developer = false

    var body: some View {
        let learn = device.learn
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button("Back") { device.backLearn() }.disabled(learn?.canGoBack != true)
                Button("Skip") { device.skipLearn() }.disabled(learn == nil)
                Button("Cancel") { device.cancelLearn() }.disabled(learn == nil)
                Spacer()
                if let learn {
                    Text("Control \(learn.progress.text)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if let learn {
                ProgressView(value: Double(learn.progress.current - 1), total: Double(max(learn.progress.total, 1)))
                Text(learn.instruction).font(.title3.weight(.semibold))
                if !learn.lastResult.isEmpty {
                    Text("Last: \(learn.lastResult)").font(.callout).foregroundStyle(.secondary)
                }
            } else {
                // Learning is for developers: the plain screen says nothing about it (Developer menu ▸ Learn all, Re-learn a control…).
                if developer {
                    Text("Use Developer ▸ Learn all (guided) to teach every control, or Developer ▸ Re-learn a control… to teach just that one. Keep the controller untouched until prompted.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !device.lastLearnResult.isEmpty {
                    Text("Last: \(device.lastLearnResult)").font(.callout).foregroundStyle(.secondary)
                }
            }
            if device.status != .active {
                Text(statusHint)
                    .font(.callout).foregroundStyle(.orange)
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private var statusHint: String {
        switch device.status {
        case .asleep: return "Controller is asleep - press a button to wake it before learning."
        case .receiverIdle: return "Receiver is idle - turn the controller on (Start) to link it."
        case .disconnected: return "Receiver not found - plug it in."
        case .active: return ""
        }
    }
}

/// Edit-mode controls: unlock/lock the callout layout, align selected labels, reset.
private struct LayoutToolbar: View {
    @ObservedObject var device: EnvisionProDevice
    @ObservedObject var editor: LayoutEditor
    @ObservedObject var profiles: ProfilesController
    /// A control sends keys or the mouse and macOS has not been told it may: the hint line points at the status strip.
    let needsKeysOK: Bool

    var body: some View {
        // While editing, the edit bar is at the top of the page (`ControllerView.body`); under the drawing stay the Zones rows and the label font.
        if !editor.isEditing {
            HStack(spacing: 10) {
                // The owner's rule (2026-11-10): a mode that cannot be used right now is not shown at all, instead of a
                // greyed button that does not say why. Edit layout, Learn all (guided) and Developer live in the Developer menu.
                let gate = device.modeGate
                if gate.mappingButtonEnabled {
                    Button(device.isRemapping ? "Mapping ✓ Done" : "Mapping") {
                        if device.isRemapping { device.endRemapping() } else { _ = device.beginRemapping() }
                    }
                    .help("Choose what a button sends: click a label or a button")
                    .accessibilityIdentifier("toolbar.mapping")
                }
                // Nothing remapped, nothing to reset: the button is not shown (the owner's rule, 2026-11-10).
                if device.isRemapping && !device.mapping.outputs.isEmpty {
                    Button("Reset all remaps") { device.resetAllRemaps() }
                        .help("Every button sends what it did before; learned buttons stay")
                        .accessibilityIdentifier("toolbar.resetAllRemaps")
                }
                if let dev = device.dev {
                    DevToolbarHint(session: dev)
                } else if device.isEditingProfiles {
                    ProfilesHintLine(controller: profiles)
                } else {
                    RemapHintLine(device: device, needsKeysOK: needsKeysOK)
                }
                Spacer()
            }
            .padding(.horizontal)
        }
        if editor.isEditing && editor.editTarget == .zones {
            LayoutZonesRows(edit: device.layoutEdit, editor: editor)
        }
        if editor.isEditing {
            FontToolbar(edit: device.layoutEdit)
                .padding(.horizontal)
        }
    }
}

/// The line next to the Mapping button: what a click does now, a signal conflict, keys that need macOS's OK, who drives the controller
/// when the driver cannot do the mapping yet (developers only), and the flash after a click in the live view (in that order of priority).
private struct RemapHintLine: View {
    @ObservedObject var device: EnvisionProDevice
    let needsKeysOK: Bool
    @AppStorage(DeveloperSetting.key) private var developer = false

    var body: some View {
        let flashing = !device.isRemapping && device.remapHintFlashing
        if flashing {
            Text(RemapHint.flash).font(.caption).foregroundStyle(RemapColors.flash).lineLimit(1).truncationMode(.tail)
        } else if let conflict = device.remapConflict {
            // An old learn gave another control a remapped key's signal: the warning colour, no "Driven by" prefix.
            Text(conflict)
                .font(.caption.weight(.semibold)).foregroundStyle(RemapColors.warning).lineLimit(1).truncationMode(.tail)
                .help(conflict)
        } else if needsKeysOK {
            Text(RemapHint.needsOK).font(.caption).foregroundStyle(RemapColors.warning).lineLimit(1).truncationMode(.tail)
        } else if developer, let limit = device.remapLimit {
            Text(InputPathMenu.appDrives(because: limit))
                .font(.caption).foregroundStyle(RemapColors.flash).lineLimit(1).truncationMode(.tail)
                .help(InputPathMenu.appDrives(because: limit))
        } else {
            Text(RemapHint.text(remapping: device.isRemapping, flashing: false))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
        }
    }
}

/// The bar at the top while Developer mode or Re-learn is on: what the mode is and its way out (the owner's rule: the way out of a mode is at
/// the top). Edit layout has its own bar (`LayoutEditBar`, Done and Cancel first), placed right under this one.
private struct ModeBar: View {
    @ObservedObject var device: EnvisionProDevice

    var body: some View {
        if let dev = device.dev {
            bar(title: "Developer mode", detail: "The template picker and the run panel show here.") {
                Button("Developer ✓ Done") {
                    if dev.isRunning { dev.stop() }
                    device.endDeveloper()
                }
                .buttonStyle(.borderedProminent)
                .help("Leave Developer mode")
                .accessibilityIdentifier("modebar.developerDone")
            }
        } else if device.isRelearning {
            let label = device.relearnTarget.flatMap { device.layout?.control(id: $0)?.label }
            if device.learn != nil, let label {
                bar(title: "Re-learning \(label)", detail: "Follow the line under the pictures.") {
                    Button("Cancel") { device.endRelearn() }.accessibilityIdentifier("modebar.relearnCancel")
                }
            } else if let label {
                bar(title: "\(label) re-learned.", detail: "Click another control to re-learn it, or press Done.") {
                    Button("Done") { device.endRelearn() }.buttonStyle(.borderedProminent).accessibilityIdentifier("modebar.relearnDone")
                }
            } else {
                bar(title: "Click the control to re-learn", detail: "") {
                    Button("Cancel") { device.endRelearn() }.accessibilityIdentifier("modebar.relearnCancel")
                }
            }
        } else if device.isEditingProfiles {
            bar(title: "Profiles", detail: "Folders on the left; what is in the selected one on the right.") {
                Button("Done") { device.endProfiles() }.buttonStyle(.borderedProminent).help("Leave Profiles")
                    .accessibilityIdentifier("modebar.profilesDone")
            }
        }
    }

    private func bar<Trailing: View>(title: String, detail: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.headline)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            trailing()
        }
        .padding(.horizontal)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("modebar")
    }
}

/// The line next to the Developer button: what to do in the current state.
private struct DevToolbarHint: View {
    @ObservedObject var session: DevSession

    var body: some View {
        Text(text).font(.caption).foregroundStyle(DevPalette.purple).lineLimit(2)
    }

    private var text: String {
        if session.isPaused { return "Paused. Space resumes, Esc stops." }
        if session.isRunning { return "Follow the purple control. Space pauses, ← back, → skip, Esc stops." }
        if session.finishedWithResults { return "Run finished. Click a red or amber chip to run that step again, or press Start for a new run." }
        return "Pick where to record and a template, then press Start. Press Developer ✓ Done to leave."
    }
}

/// Debug aid: set GDHUB_DRAG_LOG=1 in the environment (or create ~/Library/Application Support/GDHub/drag.log)
/// to append one line per drag update.
enum DragLog {
    private static let url: URL? = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("GDHub", isDirectory: true)
        let u = dir.appendingPathComponent("drag.log")
        let enabled = ProcessInfo.processInfo.environment["GDHUB_DRAG_LOG"] != nil || FileManager.default.fileExists(atPath: u.path)
        return enabled ? u : nil
    }()

    static func record(_ line: String) {
        guard let url else { return }
        let stamp = String(format: "%.3f", Date().timeIntervalSinceReferenceDate)
        let data = (stamp + " " + line + "\n").data(using: .utf8)!
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}


/// Battery, profile and (when keys need macOS's OK) the permission line, under the controller views. The turn-off timer is in the Controller menu.
private struct ControllerStatusStrip: View {
    @ObservedObject var device: EnvisionProDevice
    @ObservedObject var control: ControllerStatusModel
    @ObservedObject var profiles: ProfilesController

    private var active: Bool { device.status == .active }

    /// The profile chip replaces the onboard-profile display while the engine holds the controller and says which profile is active (hidden otherwise).
    private var showsChip: Bool { profiles.chipAvailable }

    /// The onboard profile; nil (so the item is hidden, not greyed) when the slot is unknown or the controller is not active.
    private var profileDisplay: ProfileDisplay? {
        LightColors.profileDisplay(description: control.lights, slot: active ? control.profileSlot : nil, hold: active ? control.hold : nil)
    }

    /// The label of the button that steps the profile, in the layout.
    private var profileButtonLabel: String? {
        control.lights.profile?.button.flatMap { device.layout?.control(id: $0)?.label }
    }

    private var batteryIcon: String {
        guard let p = control.batteryPercent else { return "battery.0percent" }
        switch p {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    var body: some View {
        HStack(spacing: 16) {
            Label(control.batteryPercent.map { "\(Int($0.rounded()))%" } ?? "--", systemImage: batteryIcon)
                .monospacedDigit()
                .help("Controller battery")
            if showsChip {
                Divider().frame(height: 18)
                ProfileChipView(controller: profiles)
            }
            // The onboard profile as before; with the hold on the chip's dot is the bar's colour, so the second display would only repeat it.
            if let profile = profileDisplay, !(showsChip && control.hold.isOn) {
                Divider().frame(height: 18)
                HStack(spacing: 6) {
                    if let c = profile.color {
                        let color = Color(lightRGB: c)
                        Circle().fill(color).frame(width: 10, height: 10)
                            .shadow(color: color.opacity(0.85), radius: 3)
                    }
                    Text(profile.stripText)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("strip.profile")
                .help(LightColors.profileHelp(description: control.lights, buttonLabel: profileButtonLabel))
            }
            // Keys and mouse need macOS's OK (`PostEventPermission.listName`): one plain line with the button that opens the right page.
            if control.needsKeysPermission {
                Divider().frame(height: 18)
                Text(PostEventPermission.stripText)
                    .foregroundStyle(RemapColors.warning)
                    .lineLimit(2)
                    .accessibilityIdentifier("strip.keysNeedOK")
                Button(PostEventPermission.stripButton) { NSWorkspace.shared.open(PostEventPermission.settingsURL()) }
                    .accessibilityIdentifier("strip.openSettings")
            }
            Spacer()
        }
        .padding(.horizontal)
        .padding(.vertical, 2)
    }
}


extension Color {
    init(lightRGB c: LightRGB) { self.init(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: 1) }
}

/// One lit light, drawn from its zone: the shape filled with the light's colour and a soft blurred copy under it (the glow).
/// It sits under the hotspots and callouts. The critical battery level blinks, and nothing else moves.
private struct LightGlowView: View {
    let light: LitLight
    let geometry: ZoneGeometry
    /// The zone's box in the side view's coordinates.
    let frame: CGRect

    var body: some View {
        if light.paint.blink == .none {
            glow(on: true)
        } else {
            TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: LightBlink.halfPeriod)) { context in
                glow(on: light.paint.blink.isOn(at: context.date))
            }
        }
    }

    private func glow(on: Bool) -> some View {
        let color = Color(lightRGB: light.paint.color)
        return ZStack {
            ZoneShape(geometry: geometry).fill(color).blur(radius: 3.5).opacity(0.9).allowsHitTesting(false)
            ZoneShape(geometry: geometry).fill(color).opacity(0.95)
        }
        .opacity(on ? 1 : 0)
        .frame(width: frame.width, height: frame.height)
        // Only the light's own area answers the pointer (the tooltip); the room around a thin light is a few points.
        .contentShape(Rectangle().inset(by: -3))
        .help(light.help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(light.accessibilityText)
        .accessibilityIdentifier(light.accessibilityID)
        .position(x: frame.midX, y: frame.midY)
    }
}
