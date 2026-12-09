import SwiftUI

/// The editing row of the toolbar while Edit layout is on: the way out (Done, Cancel), Labels / Zones, Align, Leader, Orthogonal, Views,
/// Reset layout, Undo, Zoom and the hint. It moved out of `LayoutToolbar` (`ControllerView.swift`) unchanged; it reads and writes only the
/// `EditableLayout` it is given, so every controller's page can show it.
struct LayoutEditBar: View {
    @ObservedObject var edit: EditableLayout
    @ObservedObject var editor: LayoutEditor

    var body: some View {
        HStack(spacing: 10) {
            Button("Done (lock layout)") { edit.lock() }.buttonStyle(.borderedProminent)
            Button("Cancel") { edit.cancel() }
            Divider().frame(height: 16)
            Picker("Edit", selection: SwiftUI.Binding<LayoutEditor.EditTarget>(
                get: { editor.editTarget }, set: { editor.switchTarget($0) })) {
                ForEach(LayoutEditor.EditTarget.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("zones.switch")
            .help("Edit the labels and their lines, or the zones where each button lights")
            Divider().frame(height: 16)
            if editor.editTarget == .labels {
                Menu("Align") {
                    ForEach(LayoutEditor.AlignAction.allCases, id: \.self) { action in
                        Button(action.title) { editor.perform(action) }
                            .disabled(editor.selection.count < action.minimumSelection)
                    }
                }
                .fixedSize()
                .disabled(editor.selection.count < 2)
                Menu("Leader") {
                    Button("Straight") { edit.setLeaderPreset(nil, for: editor.selection) }
                    Button("L shape (one corner)") { edit.setLeaderPreset("oneCorner", for: editor.selection) }
                    Button("Z shape (two corners)") { edit.setLeaderPreset("twoCorners", for: editor.selection) }
                    Button("Horizontal first") { edit.setLeaderOrientation("hFirst", for: editor.selection) }
                    Button("Vertical first") { edit.setLeaderOrientation("vFirst", for: editor.selection) }
                    Button("Flip corner direction") { edit.flipLeaderOrientation(for: editor.selection) }
                    Divider()
                    Button("Leaves label: automatic") { edit.setLeaderAttach(nil, for: editor.selection) }
                    Button("Leaves label: side") { edit.setLeaderAttach("side", for: editor.selection) }
                    Button("Leaves label: below") { edit.setLeaderAttach("below", for: editor.selection) }
                    Button("Leaves label: above") { edit.setLeaderAttach("above", for: editor.selection) }
                }
                .fixedSize()
                .disabled(editor.selection.isEmpty)
                Toggle("Orthogonal", isOn: $editor.orthogonal).toggleStyle(.checkbox)
                Menu("Views") {
                    Button("Row: left, front, back, right") { edit.setViewColumns([[.sideLeft], [.front], [.back], [.sideRight]]) }
                    Button("Front over back, sides beside") { edit.setViewColumns([[.sideLeft], [.front, .back], [.sideRight]]) }
                    Button("Front over back, sides stacked") { edit.setViewColumns([[.sideLeft, .sideRight], [.front, .back]]) }
                    Button("Two by two") { edit.setViewColumns([[.front, .sideLeft], [.back, .sideRight]]) }
                }
                .fixedSize()
                Divider().frame(height: 16)
                Button("Reset layout") { edit.reset() }
                if edit.canUndoEdit {
                    Button("Undo") { edit.undoEdit() }
                        .help("Put back the last change (also ⌘Z in the Layout menu)")
                        .accessibilityIdentifier("zones.undo")
                }
            }
            Divider().frame(height: 16)
            Text("Zoom").font(.caption).foregroundStyle(.secondary)
            Slider(value: $editor.zoom, in: 1...4).frame(width: 120)
            Text(String(format: "%.1fx", editor.zoom)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Spacer()
            if editor.editTarget == .labels {
                Text("Drag labels, or drag a box on empty space to select several (Shift adds); selected labels move together. Double-click or right-click a leader to add a corner; double-click or right-click a corner to remove it. Sliders under each view set the label space. Leader menu sets shape and corner direction; drag the yellow square to move where the line meets the label and the green dot to move where it meets the control. Mouse wheel zooms toward the pointer.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.horizontal)
    }
}

/// The Zones tools while Edit layout → Zones is on, on two rows of their own (2026-11-27): on the first row they squeezed the shape buttons
/// into grey bars and pushed the window sideways. They moved out of `LayoutToolbar` (`ControllerView.swift`) unchanged. The two rows
/// are one stack whose spacing is the page's (12), so they sit exactly where two siblings of the page's column did.
struct LayoutZonesRows: View {
    @ObservedObject var edit: EditableLayout
    @ObservedObject var editor: LayoutEditor

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZoneEditBar(edit: edit, editor: editor)
                    .fixedSize()
                Spacer(minLength: 12)
                Text(ZoneEditBar.hint(edit: edit, editor: editor))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    .accessibilityIdentifier("zones.hint")
            }
            // A stable height: the selection changes what is in the rows, never how tall they are (the drawing above stays put).
            .frame(minHeight: ZoneEditBar.rowOneHeight, alignment: .center)
            .padding(.horizontal)
            // The second Zones row: + line buttons, the Follow box, Align and Follow the first selected.
            ZoneFollowBar(edit: edit, editor: editor)
                .frame(minHeight: ZoneEditBar.rowTwoHeight, alignment: .topLeading)
                .padding(.horizontal)
        }
    }
}

/// Label font controls: point size, fixed or scaled with the view, and the lock range for scaled.
struct FontToolbar: View {
    @ObservedObject var edit: EditableLayout

    private var font: ControlLayout.LabelFont { edit.layout?.font ?? .standard }

    private func update(_ change: (inout ControlLayout.LabelFont) -> Void) { edit.setFont(change) }

    var body: some View {
        HStack(spacing: 10) {
            Text("Label font").font(.caption).foregroundStyle(.secondary)
            Slider(value: SwiftUI.Binding<Double>(get: { font.size }, set: { v in update { $0.size = v } }), in: 6...20, step: 0.5)
                .frame(width: 140)
            Text(String(format: "%.1f pt", font.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Picker("", selection: SwiftUI.Binding<Bool>(get: { font.scaled }, set: { v in update { $0.scaled = v } })) {
                Text("Fixed size").tag(false)
                Text("Scales with view").tag(true)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            if font.scaled {
                Text("lock between").font(.caption).foregroundStyle(.secondary)
                Stepper(String(format: "%.0f pt", font.minSize),
                        value: SwiftUI.Binding<Double>(get: { font.minSize }, set: { v in update { $0.minSize = v } }), in: 4...30)
                Text("and").font(.caption).foregroundStyle(.secondary)
                Stepper(String(format: "%.0f pt", font.maxSize),
                        value: SwiftUI.Binding<Double>(get: { font.maxSize }, set: { v in update { $0.maxSize = max(v, $0.minSize) } }), in: 4...40)
            }
            Spacer()
        }
        .controlSize(.small)
    }
}
