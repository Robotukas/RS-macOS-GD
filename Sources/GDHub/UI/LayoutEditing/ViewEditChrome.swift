import SwiftUI

/// What sits under each drawn view while Edit layout is on: the label-space sliders, the arrows that move the view between and within columns,
/// and Make even. It moved out of `ControllerSideView` (`ControllerView.swift`) unchanged; it reads and writes only the `EditableLayout` it
/// is given. The caller shows it only while editing. Its two rows are one stack with the page's spacing (4), where they were two siblings
/// of the view's own stack.
struct ViewEditChrome: View {
    @ObservedObject var edit: EditableLayout
    let side: ControlLayout.Side
    let gutters: ControlLayout.LabelGutters

    var body: some View {
        VStack(spacing: 4) {
            GutterSliders(edit: edit, side: side, gutters: gutters)
            HStack(spacing: 4) {
                HStack(spacing: 4) {
                    Button { edit.moveView(side, dx: -1, dy: 0) } label: { Image(systemName: "arrow.left") }
                    Button { edit.moveView(side, dx: 0, dy: -1) } label: { Image(systemName: "arrow.up") }
                    Button { edit.moveView(side, dx: 0, dy: 1) } label: { Image(systemName: "arrow.down") }
                    Button { edit.moveView(side, dx: 1, dy: 0) } label: { Image(systemName: "arrow.right") }
                }
                .help("Move this view between and within columns")
                // On this shorter row rather than beside the sliders, which already fill a narrow view's width. Only while
                // the two sides differ: then the picture is off-centre under its title.
                if LabelSpace.isUneven(gutters) {
                    Button("Make even") { edit.editor.requestEvenSpace(side) }
                        .help("Give both sides the same label space, so the picture is centred under its title. "
                              + "Never less than the labels on this view need.")
                        .accessibilityIdentifier("gutters.even.\(side.rawValue)")
                        .fixedSize()
                        .padding(.leading, 6)
                }
            }
            .controlSize(.mini)
        }
    }
}

/// Left / right label-space sliders shown under a view while editing the layout.
struct GutterSliders: View {
    @ObservedObject var edit: EditableLayout
    let side: ControlLayout.Side
    let gutters: ControlLayout.LabelGutters

    private func set(left: Double? = nil, right: Double? = nil) { edit.setGutters(for: side, left: left, right: right) }

    var body: some View {
        HStack(spacing: 6) {
            Text("space").font(.caption2).foregroundStyle(.secondary)
            Slider(value: SwiftUI.Binding<Double>(get: { gutters.left }, set: { set(left: $0) }), in: LabelSpace.range)
                .frame(maxWidth: 110)
                .accessibilityIdentifier("gutters.left.\(side.rawValue)")
            Text("|").font(.caption2).foregroundStyle(.secondary)
            Slider(value: SwiftUI.Binding<Double>(get: { gutters.right }, set: { set(right: $0) }), in: LabelSpace.range)
                .frame(maxWidth: 110)
                .accessibilityIdentifier("gutters.right.\(side.rawValue)")
        }
        .controlSize(.mini)
    }
}
