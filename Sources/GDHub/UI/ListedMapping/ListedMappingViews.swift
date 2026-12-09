import SwiftUI
import AppKit

/// What a listed controller's drawing needs while it can be mapped (docs/plans/omega-plan.md O7, mockup D): the model that says what each label
/// shows and what a click does, the one menu presenter of the page, and the values that change the picture (so SwiftUI redraws when they do).
/// Made by `ListedMappedDrawing`, which observes the model, so it is rebuilt on every change of the model; the drawing itself only reads it.
struct ListedMappingDrawing {
    let model: ListedMappingModel
    let presenter: RemapMenuPresenter
    let mapping: ControlMapping
    let isMapping: Bool
    let selected: String?
    /// The Button Shifter layer the labels show (`ListedMappingModel.displayedLayer`, O7e): a value of the drawing, so that it is redrawn when the layer shown
    /// changes (the Layer chip, or a shifter held on the controller), as it is for the mapping and the mode.
    var layer = 0

    var labelMode: RemapLabel.Mode { isMapping ? .mapping : .live }

    /// A click or an accessibility press on a label or a drawn button: opens its menu (Mapping on), else nothing (the live view just shows).
    @MainActor
    func click(_ control: ControlLayout.Control, side: ControlLayout.Side, at point: CGPoint) {
        guard isMapping else { return }
        if model.isRelearning { model.relearnClick(control.id); return }          // Re-learn: a click is a learn (or a word that there is none), not a menu
        presenter.present(controlID: control.id, side: side, at: point, device: model)
    }
}

/// Re-renders its content whenever `model` changes. Only for what the model changes by itself (which screen is open); a view that reads the model
/// must observe it (`@ObservedObject`) and not rely on this closure being evaluated again.
struct MappingObserver<Content: View>: View {
    @ObservedObject var model: ListedMappingModel
    @ViewBuilder let content: (ListedMappingModel) -> Content

    var body: some View { content(model) }
}

/// The invisible, clickable shape of a control's zone while Mapping is on: a click opens the control's menu (or its note), and the zone whose
/// menu is open is outlined.
struct ListedHotspot: View {
    let zone: ZoneGeometry
    let scale: CGFloat
    let selected: Bool
    let help: String
    let accessibilityText: String
    let accessibilityID: String
    let onTap: () -> Void

    var body: some View {
        let shape = ZoneShape(geometry: zone)
        ZStack {
            if selected {
                if zone.isLegacy { shape.stroke(RemapColors.selection, lineWidth: 2).padding(-2) } else { shape.stroke(RemapColors.selection, lineWidth: 2) }
            }
        }
        .frame(width: zone.box.width * scale, height: zone.box.height * scale)
        .contentShape(shape)
        .onTapGesture(perform: onTap)
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(accessibilityID)
        .accessibilityAction(.default, onTap)
    }
}

/// The label pill of a control as the Envision's Mapping mode draws it (`RemapLabelContent`): its name and, once mapped, the pick in orange (a
/// G-key only its symbol, Nothing a grey ⊘); the dashed blue-grey border while Mapping is on, a dashed muted one for a control that has a note.
struct ListedMappingPill: View {
    let label: RemapLabel
    let isNote: Bool
    let mapping: Bool
    let selected: Bool
    let fontSize: CGFloat
    let dimmed: Bool
    /// The control is pressed now (the engine's mirror): its text turns orange, as the Envision's label does.
    var pressed = false

    var body: some View {
        let remapped = label.isRemapped
        let colour: Color = pressed ? .orange : (isNote ? Color.white.opacity(0.7) : .white)
        RemapLabelContent(label: label, mark: "", color: colour, fontSize: fontSize)
            .font(.system(size: fontSize, weight: .medium))
            .padding(.horizontal, fontSize * 0.5)
            .padding(.vertical, fontSize * 0.2)
            .background(remapped ? RemapColors.accentSoft.opacity(0.95) : Color.black.opacity(0.6), in: Capsule())
            .overlay(border(remapped: remapped))
            .overlay { if selected { Capsule().inset(by: -2).stroke(RemapColors.selection, lineWidth: 2) } }
            .opacity(dimmed ? 0.45 : 1)
            .fixedSize()
    }

    @ViewBuilder private func border(remapped: Bool) -> some View {
        if remapped {
            Capsule().stroke(RemapColors.accent, lineWidth: 1)
        } else if mapping {
            Capsule().stroke(isNote ? Color.gray.opacity(0.7) : RemapColors.mappingBorder, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        } else {
            Capsule().stroke((pressed ? Color.orange : Color.white).opacity(0.5), lineWidth: 0.5)
        }
    }
}

/// The row above a mappable controller's drawing: the mode switch (Live view / Mapping) and the profile chip, as mockup D shows them. Each is hidden,
/// not greyed, where it would do nothing.
struct ListedMappingToolbar: View {
    @ObservedObject var model: ListedMappingModel
    @ObservedObject var profiles: ProfilesController

    var body: some View {
        HStack(spacing: 10) {
            if model.mappingSwitchShown {
                Picker("Mode", selection: SwiftUI.Binding<Bool>(
                    get: { model.isRemapping },
                    set: { on in if on { _ = model.beginRemapping() } else { model.endRemapping() } })) {
                    Text("Live view").tag(false)
                    Text("Mapping").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Mapping: choose what a button sends. Click a label or a button.")
                .accessibilityIdentifier("listed.modeSwitch")
            }
            if profiles.chipAvailable, !model.isEditingProfiles {
                ProfileChipView(controller: profiles)
            }
            if model.layerChipShown, !model.isEditingProfiles {
                LayerChipView(model: model)
            }
        }
    }
}

/// The Layer chip next to the profile chip (docs/plans/omega-plan.md, O7e; mockup F v2): "Layer: Base ▾". Its menu lists Base and only the Shift layers
/// that have a shifter, each with its shifter's name, and says how to make one. It chooses which layer the labels show and the menus edit.
struct LayerChipView: View {
    @ObservedObject var model: ListedMappingModel

    var body: some View {
        Menu {
            Text("Layer to show and edit")
            ForEach(model.layerChoices) { choice in
                Button {
                    model.setViewLayer(choice.layer)
                } label: {
                    if choice.isOn { Label(choice.title, systemImage: "checkmark") } else { Text(choice.title) }
                }
                .accessibilityIdentifier("listed.layerChoice.\(choice.layer)")
            }
            Divider()
            Text(ListedMappingModel.layerChipNote)
        } label: {
            HStack(spacing: 6) {
                Text(model.layerChipText).fontWeight(.medium)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.visible)
        .fixedSize()
        .help(model.layerChipHelp)
        .accessibilityLabel(model.layerChipText)
        .accessibilityIdentifier("listed.layerChip")
    }
}

/// The line under the toolbar: what a click does now, or (in the warning colour) that keys and mouse need macOS's OK first. Hidden where there is
/// nothing to say (a page without a Mapping mode). While Learn all walks, its Back / Skip / Cancel are at its end; while Re-learn is on, its Done (the
/// way out of a mode is at the top); Escape ends either.
struct ListedMappingHint: View {
    @ObservedObject var model: ListedMappingModel

    var body: some View {
        if let text = Self.text(model) {
            HStack(spacing: 8) {
                Text(text).font(.caption)
                    .foregroundStyle(text == RemapHint.needsOK ? RemapColors.warning : Color.secondary)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("listed.mappingHint")
                if let walk = model.walk {
                    Button("Back") { model.backWalkStep() }.disabled(!walk.canGoBack).accessibilityIdentifier("listed.learnAllBack")
                    Button("Skip") { model.skipWalkStep() }.accessibilityIdentifier("listed.learnAllSkip")
                    Button("Cancel") { model.endLearnAll() }.accessibilityIdentifier("listed.learnAllCancel")
                } else if model.isRelearning {
                    Button("Done") { model.endRelearn() }.accessibilityIdentifier("listed.relearnDone")
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 20)
            .background(alignment: .leading) {
                // Escape ends a Learn that is waiting, a walk of Learn all and Re-learn (the way out of a wait is the key the owner expects).
                if model.learnToolsShown {
                    Button("") { model.escapeLearn() }
                        .keyboardShortcut(.escape, modifiers: [])
                        .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
                }
            }
        }
    }

    /// The words: what "Learn its key…" waits for or found, else the keys warning while a pick sends keys or the mouse and macOS has not been told it
    /// may, else what Mapping or the live view does.
    static func text(_ model: ListedMappingModel) -> String? {
        if model.isRemapping, let learn = model.learnHint { return learn }
        if model.isRemapping, model.isRelearning { return KeyLearning.relearnText(model.description) }
        if model.mapping.sendsKeyboardOrMouse, !model.keysNeedNoPermission { return RemapHint.needsOK }
        if model.isRemapping, model.displayedLayer != 0 { return model.layerHint }
        if model.isRemapping { return RemapHint.mappingOn }
        return model.mappingSwitchShown ? RemapHint.live : nil
    }
}

/// The bar above Profiles mode: what it is and its way out (the owner's rule: the way out of a mode is at the top).
struct ListedProfilesBar: View {
    @ObservedObject var model: ListedMappingModel

    var body: some View {
        HStack(spacing: 10) {
            Text("Profiles").font(.headline)
            Text("The profiles of \(model.description.displayName): folders on the left; what is in the selected one on the right.")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Button("Done") { model.endProfiles() }.buttonStyle(.borderedProminent).help("Leave Profiles")
                .accessibilityIdentifier("listed.profilesDone")
        }
        .padding(.horizontal)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("listed.profilesBar")
    }
}

/// The sheet the profile screens ask something in (a name and a folder, or a yes), over the page.
struct ListedProfileSheets: ViewModifier {
    @ObservedObject var controller: ProfilesController

    func body(content: Content) -> some View {
        content.sheet(item: $controller.sheet) { ProfileSheetView(controller: controller, sheet: $0) }
    }
}
