import SwiftUI

/// The second Zones row (Edit layout, Zones): the + line buttons, and for what is selected the Follow box (one zone), the
/// Align and Follow-the-first controls (several zones) or Remove line (one mirror line). It wraps instead of running out of
/// the window (the first row overflowed once). Controls that cannot be used right now are not shown (the owner's rule), so
/// the mirror and Position selects appear only once a leader is chosen.
struct ZoneFollowBar: View {
    @ObservedObject var device: EnvisionProDevice
    @ObservedObject var editor: LayoutEditor

    /// Follow the first selected: the choices next to the button (kept while the selection changes; checked when used).
    @State private var allV: String?
    @State private var allH: String?
    @State private var allPosition: ZoneFollow.Position = .off

    private static let purple = Color(red: 0.79, green: 0.72, blue: 1.0)

    var body: some View {
        ZoneChipFlow(spacing: 8) {
            Button("+ \u{2194} line") { device.addLine(axis: .vertical) }
                .help("Add a vertical mirror line (mirrors left \u{2194} right) to the selected zone's picture")
                .accessibilityIdentifier("zones.addLineV")
            Button("+ \u{2195} line") { device.addLine(axis: .horizontal) }
                .help("Add a horizontal mirror line (mirrors top \u{2195} bottom) to the selected zone's picture")
                .accessibilityIdentifier("zones.addLineH")
            if let info = device.selectedLineInfo {
                lineBox(info.side, info.line)
            } else if let control = device.selectedZoneControl {
                followBox(control)
            } else if device.selectedZoneIDs.count > 1 {
                severalBox()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: A selected line

    @ViewBuilder
    private func lineBox(_ side: ControlLayout.Side, _ line: MirrorLine) -> some View {
        Text("Mirror line: \(line.axis == .vertical ? "\u{2194}" : "\u{2195}") \(line.name)")
            .font(.callout.weight(.bold))
            .foregroundStyle(Self.purple)
            .accessibilityIdentifier("zones.selectedLine")
        Button("Remove line") { device.removeSelectedLine() }
            .help("Remove this line; zones that mirror across it stop mirroring")
            .accessibilityIdentifier("zones.removeLine")
    }

    // MARK: One zone: the Follow box

    @ViewBuilder
    private func followBox(_ control: ControlLayout.Control) -> some View {
        let id = control.id
        Text("Follow").font(.caption.weight(.bold)).foregroundStyle(.secondary)
        Picker("Follows", selection: SwiftUI.Binding<String?>(
            get: { control.follow?.of },
            set: { device.changeLeader(of: id, to: $0) })) {
            Text("Follows: nobody").tag(String?.none)
            ForEach(device.followLeaderChoices(for: id), id: \.id) { Text("Follows: \($0.label)").tag(String?.some($0.id)) }
        }
        .labelsHidden()
        .fixedSize()
        .accessibilityIdentifier("zones.follow")
        if let f = control.follow {
            Text("Mirror left \u{2194} right across").font(.caption).foregroundStyle(.secondary)
            mirrorPicker(device.mirrorChoices(for: id, axis: .vertical), current: f.mirrorV, id: "zones.mirrorV") {
                device.changeMirror(of: id, axis: .vertical, to: $0)
            }
            Text("Mirror top \u{2195} bottom across").font(.caption).foregroundStyle(.secondary)
            mirrorPicker(device.mirrorChoices(for: id, axis: .horizontal), current: f.mirrorH, id: "zones.mirrorH") {
                device.changeMirror(of: id, axis: .horizontal, to: $0)
            }
            positionPicker(selection: SwiftUI.Binding<ZoneFollow.Position>(
                get: { f.position }, set: { device.changePosition(of: id, to: $0) }))
            // The summary and Unlink are on the first row (ZoneEditBar), where the shape tools would be.
        } else {
            Text("choose who it follows first").font(.caption).foregroundStyle(.secondary)
        }
        if let by = device.followedByText(for: id) {
            Text(by).font(.callout).foregroundStyle(Self.purple).accessibilityIdentifier("zones.followedBy")
        }
    }

    // MARK: Several zones

    @ViewBuilder
    private func severalBox() -> some View {
        let ids = device.selectedZoneControls
        let first = ids.first
        let v = Self.usable(allV, in: batchChoices(.vertical))
        let h = Self.usable(allH, in: batchChoices(.horizontal))
        Menu("Align") {
            ForEach(ZoneAlignAction.allCases, id: \.self) { action in
                Button(action.title) { device.alignSelectedZones(action) }
                    .disabled(!device.canAlignZones(action))
                    .accessibilityIdentifier("zones.align.\(action.key)")
            }
        }
        .fixedSize()
        .accessibilityIdentifier("zones.align")
        Button("Follow the first selected") {
            device.followFirstSelected(mirrorV: v, mirrorH: h, position: allPosition)
        }
        .help("The other selected zones follow \(first?.label ?? "the first one"): same shape, size and turn")
        .accessibilityIdentifier("zones.followFirst")
        Text("Mirror left \u{2194} right across").font(.caption).foregroundStyle(.secondary)
        mirrorPicker(batchChoices(.vertical), current: v, id: "zones.mirrorV") { allV = $0 }
        Text("top \u{2195} bottom across").font(.caption).foregroundStyle(.secondary)
        mirrorPicker(batchChoices(.horizontal), current: h, id: "zones.mirrorH") { allH = $0 }
        positionPicker(selection: SwiftUI.Binding<ZoneFollow.Position>(get: { allPosition }, set: { allPosition = $0 }))
        if Set(ids.map(\.view)).count > 1 {
            Text("Zones on two pictures: Align uses the first one's picture only.").font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The mirror choices next to Follow the first selected: the lines of the first zone's picture, and "picture edges" when
    /// some selected zone is on another picture.
    private func batchChoices(_ axis: MirrorLine.Axis) -> [(id: String?, title: String)] {
        let ids = device.selectedZoneControls
        guard let l = device.layout, let first = ids.first else { return [(nil, "none")] }
        var out: [(id: String?, title: String)] = [(nil, "none")]
        out += l.lines(on: first.view).filter { $0.axis == axis }.map { (Optional($0.id), $0.name) }
        if axis == .vertical, ids.contains(where: { $0.view != first.view }) { out.append((ZoneFollow.pictureEdges, "picture edges")) }
        return out
    }

    private static func usable(_ id: String?, in choices: [(id: String?, title: String)]) -> String? {
        choices.contains { $0.id == id } ? id : nil
    }

    // MARK: Selects

    private func mirrorPicker(_ choices: [(id: String?, title: String)], current: String?, id: String,
                              set: @escaping (String?) -> Void) -> some View {
        Picker("Mirror", selection: SwiftUI.Binding<String?>(
            get: { Self.usable(current, in: choices) }, set: set)) {
            ForEach(choices, id: \.id) { Text($0.title).tag($0.id) }
        }
        .labelsHidden()
        .fixedSize()
        .accessibilityIdentifier(id)
    }

    private func positionPicker(selection: SwiftUI.Binding<ZoneFollow.Position>) -> some View {
        Picker("Position", selection: selection) {
            ForEach(ZoneFollow.Position.allCases, id: \.self) { Text("Position: \(Self.title($0))").tag($0) }
        }
        .labelsHidden()
        .fixedSize()
        .help("Which of the leader's moves the zone copies: none, vertical, horizontal or both")
        .accessibilityIdentifier("zones.position")
    }

    private static func title(_ p: ZoneFollow.Position) -> String {
        switch p {
        case .off: return "no"
        case .vertical: return "vertical"
        case .horizontal: return "horizontal"
        case .both: return "both"
        }
    }
}

extension ZoneAlignAction {
    /// The case name, for accessibility ids (`zones.align.leftEdges`).
    var key: String { String(describing: self) }
}
