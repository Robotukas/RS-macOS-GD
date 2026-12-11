import SwiftUI

/// The sidebar row of a listed device: the same look as the Envision's row (a status dot, the name, the status words).
struct ListedDeviceRow: View {
    @ObservedObject var device: ListedDevice

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(device.shownDotColor).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.displayName)
                Text(device.shownLabel).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// The page of a listed device that has no decoding yet. It reads the description, the status and, when the app bundles one for the device
/// (`<id>-layout.json`), its drawing, read-only; so any registered device gets it.
struct ListedDeviceScreen: View {
    @ObservedObject var device: ListedDevice
    /// GDHub ▸ Developer: while it is off nothing of Developer mode shows (hidden, not greyed).
    @AppStorage(DeveloperSetting.key) private var developer = false

    var body: some View {
        // The Envision page's structure (ControllerView): pinned to the top, so that when the content is taller than the window the
        // bottom is cut off and never the Developer panel (a plain VStack inside `frame(maxHeight: .infinity)` is centred, which
        // pushed the top of an overflowing run above the window edge); the panel first in priority, the area where a drawing would be
        // in the flexible middle, the result table bounded below it, then the status line.
        VStack(alignment: .leading, spacing: 12) {
            // The same bar as the Envision's, above the page's content, with this controller's rows only.
            if developer, let dev = device.dev {
                DevPanel(session: dev, onDone: { device.endDeveloper() })
                    .layoutPriority(2)
            }
            // The device's drawing when it has one; otherwise, during a listening run, the step's words take its place, else the plain status text.
            areaOfTheDrawing
                .frame(minHeight: developer && device.dev != nil ? 140 : 0, maxHeight: .infinity, alignment: .topLeading)
            // The label check line of Edit layout → Zones (which zones are too close), as under the Envision's drawing.
            if developer, let edit = device.layoutEdit, edit.isEditingZones { ZoneOverlapLine(edit: edit) }
            if developer, let dev = device.dev, dev.finishedWithResults || !dev.rows.isEmpty {
                DevResultTable(session: dev)
                    .layoutPriority(1)
            }
            statusLine
            // K2d: where the Omega's keys come from (Developer only; no line while the controller is off).
            if developer, let keys = device.keysStatus { KeysStatusLine(model: keys) }
            // The input monitor, under the drawing and its status strip, as on the Envision's page: for developers (GDHub ▸ Developer),
            // hidden, not greyed, otherwise. Its panel is bounded, so that the page still fits on the screen.
            if developer, let monitor = device.inputMonitor {
                ListedInputMonitorSection(device: device, monitor: monitor)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 8)
        .navigationTitle(device.displayName)
        // The page asks the engine for the controller's input only while it is shown (and the link is up); the engine does nothing for a page
        // that is not (docs/plans/omega-plan.md V3-Q5, O3c).
        .onAppear { device.setPageShown(true) }
        .onDisappear { device.setPageShown(false) }
    }

    @ViewBuilder private var areaOfTheDrawing: some View {
        if let layout = device.layout {
            // The device's bundled drawing, read-only. During a listening run the step's words are the instruction box's above,
            // so what is left of them here is one line of what was seen.
            ListedDrawingArea(device: device, layout: layout)
        } else if developer, let dev = device.dev, dev.isRunning, dev.isListeningRun {
            // Like the drawing's GeometryReader on the Envision's page, a scroll view has no minimum height of its own, so the area
            // is as high as the window leaves it (at least 140) and the words scroll when they do not fit, never the page.
            ScrollView(.vertical) { DevListenWords(session: dev) }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text("GDHub does not read this controller's buttons yet.")
                    .foregroundStyle(.secondary)
                if developer, device.dev == nil {
                    Button("Developer") { device.beginDeveloper() }
                        .help("Developer mode for this controller: the template picker and the run panel")
                        .accessibilityIdentifier("listed.developer")
                }
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    /// The status line at the bottom, like the Envision's status strip: the dot and the words of the sidebar row.
    private var statusLine: some View {
        HStack(spacing: 8) {
            Circle().fill(device.shownDotColor).frame(width: 9, height: 9)
            Text(device.shownLabel)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .accessibilityIdentifier("listed.status")
    }
}

extension ListedDevice {
    /// The Envision row's colours: green connected, yellow asleep; otherwise the USB watch's (orange plugged in, grey not).
    var shownDotColor: Color {
        switch shownController {
        case .active?: return .green
        case .asleep?: return .yellow
        default: return status.dotColor
        }
    }
}

extension ListedDeviceStatus {
    /// Grey while disconnected, orange (the Envision row's "receiver idle" colour) while plugged in.
    var dotColor: Color { isPluggedIn ? .orange : .gray }
}

/// The area of the drawing when the device has one: the view tabs, the drawing (marked by a Developer step), and in a listening run one
/// line of what was seen. The tab is remembered per device.
private struct ListedDrawingArea: View {
    @ObservedObject var device: ListedDevice
    /// What the input monitor lights (empty while it is not reading).
    @ObservedObject var lights: DevInputMonitorLights
    let layout: ControlLayout
    @AppStorage private var savedTab: String
    @AppStorage(DeveloperSetting.key) private var developer = false
    /// The one menu presenter of the page's Mapping mode.
    @StateObject private var menuPresenter = RemapMenuPresenter()

    init(device: ListedDevice, layout: ControlLayout) {
        self.device = device
        self.lights = device.inputLights
        self.layout = layout
        _savedTab = AppStorage(wrappedValue: ViewTab.all.rawValue, "listedDrawingTab.\(device.id)")
    }

    private static func overlay(_ step: DevOverlay?, lit: [String: DevLit]) -> DevOverlay? {
        guard !lit.isEmpty else { return step }
        var o = step ?? DevOverlay()
        o.lit = lit
        return o
    }

    var body: some View {
        VStack(spacing: 6) {
            if let model = device.mapping {
                // The page can be mapped: it follows the model (what the labels say, which mode is on, the profile chip).
                MappingObserver(model: model) { model in
                    if model.isEditingProfiles {
                        ListedProfilesBar(model: model)
                        ProfilesModeView(controller: model.profileScreens)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let editor = model.zoneEditor {
                        // The zone editor of a TrackPad Shifter fills the drawing's place, with Done at the top (O7f).
                        TrackpadZoneEditorView(editor: editor, presenter: menuPresenter, onDone: { model.endZoneEditor() })
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    } else {
                        drawing(model: model)
                    }
                }
                .modifier(ListedProfileSheets(controller: model.profileScreens))
            } else {
                drawing(model: nil)
            }
            if developer, let dev = device.dev { DevSeenLine(session: dev) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// The tabs and the drawing (marked by a Developer step, and, on a page that can be mapped, its Mapping mode).
    private func drawing(model: ListedMappingModel?) -> some View {
        DevObserved(session: developer ? device.dev : nil) { stepOverlay in
            // The monitor's orange on top of a step's purple; with nothing lit the overlay is the step's alone (or nil).
            let overlay = Self.overlay(stepOverlay, lit: developer ? lights.lit : [:])
            let edit = device.layoutEdit
            let editing = edit?.editor.isEditing ?? false
            VStack(spacing: 6) {
                if editing, let edit {
                    // Edit layout: its bar is the page's top row, with the way out (Done, Cancel) first. The picture tabs wait (every view is
                    // shown), and the profile chip, the Mapping switch and the Developer button are hidden until it is over.
                    ListedEditBars(edit: edit, editor: edit.editor)
                } else {
                    ZStack {
                        LayoutTabPicker(tab: SwiftUI.Binding<ViewTab>(get: { ViewTab.resolved(savedTab, for: layout) },
                                                                       set: { savedTab = $0.rawValue }),
                                        runChoosesViews: overlay?.isRunning ?? false, tabs: ViewTab.tabs(for: layout))
                        HStack {
                            if let model { ListedMappingToolbar(model: model, profiles: model.profileScreens) }
                            Spacer(minLength: 0)
                            if developer, device.dev == nil {
                                Button("Developer") { device.beginDeveloper() }
                                    .help("Developer mode for this controller: the template picker and the run panel")
                                    .accessibilityIdentifier("listed.developer")
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                }
                if let model, !editing { ListedMappingHint(model: model) }
                // Controls that are not on the drawing yet: dragged onto a view in Edit layout → Zones, clicked for their menu in Mapping.
                if let edit, ZoneListModel.stripShown(
                    unplacedCount: ZoneListModel.stripCount(buttons: edit.unplacedControls.count, lights: edit.unplacedLights.count,
                                                            editingZones: edit.isEditingZones),
                    editingZones: edit.isEditingZones, remapping: model?.isRemapping ?? false) {
                    ZoneListStrip(edit: edit, editor: edit.editor, presenter: menuPresenter) { c, point in
                        guard let model else { return }
                        if model.isRelearning { model.relearnClick(c.id) } else { menuPresenter.presentFromStrip(controlID: c.id, at: point, device: model) }
                    }
                }
                if let model {
                    ListedMappedDrawing(model: model, presenter: menuPresenter, layout: layout, zoneGeometry: device.zoneGeometry, overlay: overlay,
                                        tab: ViewTab.resolved(savedTab, for: layout), press: device.pressLights, developerRun: developer && device.dev != nil,
                                        windowColumns: edit?.viewColumns, edit: edit)
                } else {
                    LayoutDrawingView(layout: layout, zoneGeometry: device.zoneGeometry, overlay: overlay, tab: ViewTab.resolved(savedTab, for: layout),
                                      windowColumns: edit?.viewColumns, edit: edit)
                }
            }
        }
    }
}

/// The tools of Edit layout at the top of a listed controller's page (mockup G): the edit bar first, so the way out is the first thing (Done, Cancel),
/// then with Zones showing the two Zones rows, then the label font. They are the Envision's own (`LayoutEditBar`, `LayoutZonesRows`, `FontToolbar`),
/// which read and write only the `EditableLayout` they are given.
struct ListedEditBars: View {
    @ObservedObject var edit: EditableLayout
    @ObservedObject var editor: LayoutEditor

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LayoutEditBar(edit: edit, editor: editor)
            if editor.editTarget == .zones { LayoutZonesRows(edit: edit, editor: editor) }
            FontToolbar(edit: edit).padding(.horizontal)
        }
    }
}

/// The drawing of a page that can be mapped. It holds the model itself, so it is redrawn by the model's own changes (the mode, a pick, the control
/// whose menu is open), whatever the views around it do. The values the drawing reads (`ListedMappingDrawing`) are made here, from the model, and
/// not by a closure further up: `DevObserved` and `MappingObserver` take their content as closures, which SwiftUI cannot compare, so a drawing
/// made inside one kept the values of its last evaluation until something else (the view tab) redrew it (2026-12-08: Mapping switched on, the
/// labels still in the live style and a click opening nothing). The drawing keeps its identity, so the measured pill sizes stay.
private struct ListedMappedDrawing: View {
    @ObservedObject var model: ListedMappingModel
    let presenter: RemapMenuPresenter
    let layout: ControlLayout
    let zoneGeometry: [String: ZoneGeometry]
    let overlay: DevOverlay?
    let tab: ViewTab
    /// What the engine's input mirror says is held. Observed here, with the model, for the same reason: the lighting is made in this body, from
    /// the mirror's own object, so a press redraws the drawing with no change of tab (the 16:18 lesson).
    @ObservedObject var press: ListedPressLights
    /// Developer mode is on: it keeps its own overlay and draws no linked (as the Envision's page).
    let developerRun: Bool
    /// The window layout shared by every controller (`EditableLayout.viewColumns`).
    let windowColumns: [[ControlLayout.Side]]?
    /// The controller's layout while it can be edited (Edit layout).
    var edit: EditableLayout? = nil

    var body: some View {
        LayoutDrawingView(layout: layout, zoneGeometry: zoneGeometry, overlay: overlay, tab: tab,
                          mapping: ListedMappingDrawing(model: model, presenter: presenter, mapping: model.mapping, isMapping: model.isRemapping,
                                                        selected: model.remapMenuControl, layer: model.displayedLayer),
                          press: press.lighting(mapping: model.lightingMapping, controls: layout.controls, developerRun: developerRun,
                                                touch: model.description.touchLayout, names: model.names),
                          windowColumns: windowColumns, edit: edit)
    }
}
