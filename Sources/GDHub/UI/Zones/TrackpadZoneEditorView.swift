import SwiftUI

/// The zone editor of a TrackPad Shifter (docs/plans/omega-plan.md, O7f; mockup E v2 section 5): it takes the drawing's place on the controller's page, with
/// its name ("Zone editor · Side button left · profile WoW") and **Done** at the top (the way out of a mode is at the top). Below: Start from 2 / 3 / 4 / 6 /
/// 8 / 9, ＋ Add zone, Delete zone, the touchpad drawn large with its zones, and a line of words. All the rules are `TrackpadZoneEditor`'s; this draws it and
/// turns the pointer into the pad's normalised space.
struct TrackpadZoneEditorView: View {
    @ObservedObject var editor: TrackpadZoneEditor
    let presenter: RemapMenuPresenter
    let onDone: () -> Void

    /// The pad's own proportions (the DualSense's range, 1920 by 1079).
    static let padAspect = 1920.0 / 1079.0
    static let edgeTolerance: CGFloat = 7
    private static let zoneBlue = Color(red: 0.30, green: 0.62, blue: 1.0)

    private enum Drag { case none, draft, resize(vertical: Bool), click }
    @State private var drag = Drag.none
    @State private var dragStart = CGPoint.zero

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            topBar
            toolRow
            pad
            Text(editor.message)
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("listed.zoneMessage")
            Text("Click a zone for its menu (Controller, Keyboard, Mouse, Media, Nothing), as any button's. Drag a zone's edge to resize it. Zones may not overlap.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .background(alignment: .leading) {
            if editor.tool != .pick {
                Button("") { editor.cancelTool() }.keyboardShortcut(.escape, modifiers: []).frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("listed.zoneEditor")
    }

    /// The name of the editor and its way out, at the top.
    private var topBar: some View {
        HStack(spacing: 10) {
            Text(editor.title).font(.headline).lineLimit(1)
            Spacer()
            Button("Done", action: onDone).buttonStyle(.borderedProminent).help("Leave the zone editor")
                .accessibilityIdentifier("listed.zonesDone")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("listed.zoneBar")
    }

    private var toolRow: some View {
        HStack(spacing: 8) {
            Text("Start from:").font(.caption).foregroundStyle(.secondary)
            ForEach(TrackpadZoneRules.presets.map(\.zones), id: \.self) { n in
                Button("\(n)") { editor.startFrom(zones: n) }
                    .help("A grid of \(n) zones")
                    .accessibilityIdentifier("listed.zonePreset.\(n)")
            }
            Button("＋ Add zone") { editor.beginAdd() }
                .tint(editor.tool == .add ? .accentColor : nil)
                .help("Then drag on the pad where no zone is")
                .accessibilityIdentifier("listed.zoneAdd")
            Button("Delete zone") { editor.beginDelete() }
                .tint(editor.tool == .delete ? .accentColor : nil)
                .help("Deletes the zone you clicked last, or the next one you click")
                .accessibilityIdentifier("listed.zoneDelete")
            Spacer(minLength: 0)
        }
    }

    // MARK: The pad

    private var pad: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                RemapAnchor(presenter: presenter, side: .front)
                    .frame(width: size.width, height: size.height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.35))
                RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.25), lineWidth: 1)
                ForEach(Array(editor.zones.enumerated()), id: \.offset) { k, z in
                    zoneView(k, z, in: size)
                }
                if let d = editor.draft {
                    RoundedRectangle(cornerRadius: 6).stroke(style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])).foregroundStyle(Self.zoneBlue)
                        .frame(width: d.w * size.width, height: d.h * size.height)
                        .offset(x: d.x * size.width, y: d.y * size.height)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in changed(value, size: size) }
                .onEnded { value in ended(value, size: size) })
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("listed.zonePad")
        }
        .aspectRatio(Self.padAspect, contentMode: .fit)
        .frame(maxWidth: 640)
    }

    private func zoneView(_ k: Int, _ z: TrackpadZone, in size: CGSize) -> some View {
        let selected = editor.selected == k || editor.menuZone == k
        return ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Self.zoneBlue.opacity(selected ? 0.28 : 0.12))
            RoundedRectangle(cornerRadius: 6).stroke(selected ? RemapColors.selection : Self.zoneBlue, lineWidth: selected ? 2 : 1)
            Text("\(k + 1) · \(TrackpadZoneLabels.text(z.pick, names: editor.names))")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.5).padding(2)
        }
        .frame(width: z.w * size.width, height: z.h * size.height)
        .offset(x: z.x * size.width, y: z.y * size.height)
        .allowsHitTesting(false)
        .help("\(TrackpadZoneLabels.name(zone: k)): \(TrackpadZoneLabels.words(z.pick, names: editor.names))")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(TrackpadZoneLabels.name(zone: k)), sends \(TrackpadZoneLabels.words(z.pick, names: editor.names))")
        .accessibilityIdentifier("listed.zoneEdit.\(k + 1)")
    }

    // MARK: The pointer

    private func normalised(_ p: CGPoint, _ size: CGSize) -> (x: Double, y: Double) {
        (max(0, min(1, Double(p.x / max(size.width, 1)))), max(0, min(1, Double(p.y / max(size.height, 1)))))
    }

    private func changed(_ value: DragGesture.Value, size: CGSize) {
        switch drag {
        case .none:
            dragStart = value.startLocation
            let s = normalised(value.startLocation, size)
            switch editor.tool {
            case .add:
                editor.beginDraft(atX: s.x, y: s.y)
                drag = .draft
            case .pick:
                if let hit = editor.hitEdge(atX: s.x, y: s.y, tolX: Double(Self.edgeTolerance / max(size.width, 1)), tolY: Double(Self.edgeTolerance / max(size.height, 1))) {
                    editor.beginResize(zone: hit.zone, edge: hit.edge)
                    drag = .resize(vertical: hit.edge == .top || hit.edge == .bottom)
                } else {
                    drag = .click
                }
            case .delete:
                drag = .click
            }
        case .draft:
            let p = normalised(value.location, size)
            editor.updateDraft(toX: p.x, y: p.y)
        case .resize(let vertical):
            let p = normalised(value.location, size)
            editor.resize(to: vertical ? p.y : p.x)
        case .click:
            break
        }
    }

    private func ended(_ value: DragGesture.Value, size: CGSize) {
        defer { drag = .none }
        switch drag {
        case .draft:
            editor.endDraft()
        case .resize:
            editor.endResize()
        case .click:
            let moved = hypot(value.location.x - dragStart.x, value.location.y - dragStart.y)
            guard moved < 5 else { return }
            let p = normalised(value.startLocation, size)
            if let k = editor.click(atX: p.x, y: p.y), editor.tool == .pick {
                presenter.present(controlID: TrackpadZoneLabels.controlID(zone: k), side: .front, at: value.startLocation, device: editor)
            }
        case .none:
            break
        }
    }
}
