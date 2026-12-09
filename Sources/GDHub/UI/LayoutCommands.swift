import SwiftUI
import Combine

// The Layout menu and Edit > Undo, for the controller selected in the sidebar (docs/plans/omega-plan.md, O7i-3; the owner's rule of 2026-12-09: Edit
// layout is one tool for every controller, and the Developer and Layout menus act on the one selected). They moved out of `App.swift` and are
// generic over the controller: what they need of it is `LayoutEditingHost`.

/// A controller whose drawing can be edited. The Layout menu, Undo and the Developer menu's Edit layout ask only this of it.
@MainActor
protocol LayoutEditingHost: ObservableObject {
    /// The drawing's edit; nil when the controller has no drawing (then there is nothing to edit and the menus are not there).
    var editableLayout: EditableLayout? { get }
    /// Edit layout may start now (the controller's `ModeGate`). The menus grey their item when this is false and the layout is not being edited.
    var canBeginEditingLayout: Bool { get }
    /// Starts Edit layout, unless the controller's modes refuse (Developer mode, Mapping, ...).
    func beginEditingLayout()
}

extension LayoutEditingHost {
    /// The Developer menu's "Edit layout" toggle and the Layout menu's first item: on starts it, off is Done (the layout is locked and kept).
    func setEditingLayout(_ on: Bool) {
        if on { beginEditingLayout() } else { editableLayout?.lock() }
    }
}

/// What the Layout menu lists and which controller it acts on, kept pure so that it is tested without a menu bar.
enum LayoutMenu {
    /// One line of "Restore layout from backup": its words, and the file it puts back (nil: the controller's built-in drawing).
    struct RestoreItem: Equatable {
        let title: String
        let url: URL?
    }

    static let builtInTitle = "Built-in layout"

    /// The edit the Layout menu and Undo act on: the listed controller selected in the sidebar, else the Envision. A listed controller with no
    /// drawing has none (the menu is not there; it never falls back to the Envision's, which can still be open on its own page).
    @MainActor
    static func selectedEdit(selected: ListedDevice?, envision: EnvisionProDevice) -> EditableLayout? {
        if let selected { return selected.editableLayout }
        return envision.editableLayout
    }

    /// The Layout menu is there while GDHub ▸ Developer is ticked and the selected controller has a drawing (hidden, not greyed, otherwise).
    @MainActor
    static func isShown<Host: LayoutEditingHost>(developer: Bool, host: Host) -> Bool { developer && host.editableLayout != nil }

    /// The list of "Restore layout from backup" of one controller's edit: its own store's backups (never another controller's). The Envision's is the
    /// pinned `layout before zones` first, then the newest backups. Another controller's starts with "Built-in layout" (the drawing the app bundles
    /// for it, which is what its pinned copy is) and goes on with its dated backups.
    @MainActor
    static func restoreItems(_ edit: EditableLayout, limit: Int = 15) -> [RestoreItem] {
        let store = edit.store
        let backups = store.restorableBackups(limit: limit)
        func item(_ url: URL) -> RestoreItem { RestoreItem(title: url.deletingPathExtension().lastPathComponent, url: url) }
        if store.files.isEnvision { return backups.map(item) }
        return [RestoreItem(title: builtInTitle, url: nil)] + backups.filter { $0 != store.beforeZonesURL }.map(item)
    }

    /// Undo (⌘Z) is on only while that controller's layout is being edited and has a step to put back.
    @MainActor
    static func undoEnabled(_ edit: EditableLayout?) -> Bool {
        guard let editor = edit?.editor else { return false }
        return editor.isEditing && !editor.undoStack.isEmpty
    }
}

/// Menu-bar commands for the layout editor; a view so the items follow edit-mode state. It acts on `host`, the controller selected.
struct LayoutCommands<Host: LayoutEditingHost>: View {
    @ObservedObject var host: Host

    var body: some View {
        if let edit = host.editableLayout {
            Items(host: host, edit: edit, editor: edit.editor)
        }
    }

    private struct Items: View {
        let host: Host
        @ObservedObject var edit: EditableLayout
        @ObservedObject var editor: LayoutEditor

        var body: some View {
            Button(editor.isEditing ? "Done (lock layout)" : "Edit layout") { host.setEditingLayout(!editor.isEditing) }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!editor.isEditing && !host.canBeginEditingLayout)
            Button("Cancel editing") { edit.cancel() }
                .keyboardShortcut(".", modifiers: [.command, .shift])
                .disabled(!editor.isEditing)
            Menu("Restore layout from backup") {
                let items = LayoutMenu.restoreItems(edit)
                if items.isEmpty { Text("No backups yet") }
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Button(item.title) { if let url = item.url { edit.restore(from: url) } else { edit.restoreBuiltIn() } }
                }
            }
            Divider()
            Button("Select all labels") { edit.selectAllLabels() }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(!editor.isEditing)
            Button("Deselect all") { editor.selection = [] }
                .keyboardShortcut("d", modifiers: [.command, .option])
                .disabled(!editor.isEditing || editor.selection.isEmpty)
            Divider()
            ForEach(LayoutEditor.AlignAction.allCases, id: \.self) { action in
                // With Zones showing these align the selected zones; otherwise the selected labels.
                Button("Align: \(action.title)") { edit.performAlign(action) }
                    .keyboardShortcut(action.shortcutKey, modifiers: [.command, .option])
                    .disabled(!edit.canPerformAlign(action))
            }
            Divider()
            // Zones: keys are menu commands (the app has no focus target for them); each is enabled only when it does something.
            Button("Remove point") { edit.removeSelectedPoint() }
                .keyboardShortcut(.delete, modifiers: [])
                .disabled(!edit.canRemoveSelectedPoint)
            Button("Close outline") { edit.closeRedraw() }
                .keyboardShortcut(.return, modifiers: [])
                .disabled(!edit.canCloseRedraw)
            Button("Cancel outline") { edit.cancelRedraw() }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(!edit.isEditingZones || editor.redraw == nil)
        }
    }
}

/// Edit > Undo (⌘Z): puts the selected controller's layout back as it was before the last step, labels and zones. Enabled only while that layout
/// is being edited with something to undo; the other controller's edit (the Envision's can stay open while another page is shown) is not touched.
struct UndoCommand<Host: LayoutEditingHost>: View {
    @ObservedObject var host: Host

    var body: some View {
        if let edit = host.editableLayout {
            Step(edit: edit, editor: edit.editor)
        } else {
            Button("Undo") {}
                .keyboardShortcut("z", modifiers: .command)
                .disabled(true)
        }
    }

    private struct Step: View {
        @ObservedObject var edit: EditableLayout
        @ObservedObject var editor: LayoutEditor

        var body: some View {
            Button("Undo") { edit.undoEdit() }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!LayoutMenu.undoEnabled(edit))
        }
    }
}

/// The Developer menu's "Edit layout" for a listed controller (its place is between Developer mode and Learn all): ticked while it is on, grey when it
/// cannot start now, and not there at all for a controller with no drawing.
struct ListedEditLayoutItem: View {
    @ObservedObject var device: ListedDevice

    var body: some View {
        if let edit = device.layoutEdit {
            Item(device: device, edit: edit, editor: edit.editor)
        }
    }

    private struct Item: View {
        @ObservedObject var device: ListedDevice
        @ObservedObject var edit: EditableLayout
        @ObservedObject var editor: LayoutEditor

        var body: some View {
            Toggle("Edit layout", isOn: SwiftUI.Binding(get: { editor.isEditing }, set: { device.setEditingLayout($0) }))
                .disabled(!editor.isEditing && !device.canBeginEditingLayout)
                .accessibilityIdentifier(DeveloperMenuItem.editLayout.accessibilityID)
        }
    }
}

// MARK: The controllers

extension EnvisionProDevice: LayoutEditingHost {
    /// Nil only when its bundled drawing could not be loaded (the page says so).
    var editableLayout: EditableLayout? { layoutEdit.layout == nil ? nil : layoutEdit }
    var canBeginEditingLayout: Bool { modeGate.canBeginEditing }
    // `beginEditingLayout()` is the device's own (`EnvisionProDevice+LayoutEditing.swift`): it asks the mode gate first.
}

extension ListedDevice: LayoutEditingHost {
    var editableLayout: EditableLayout? { layoutEdit }

    /// Starts Edit layout, unless the page's modes refuse (Developer mode, Mapping, Profiles, Learn all, Re-learn). Nothing without a drawing.
    func beginEditingLayout() {
        guard let layoutEdit, modeGate.canBeginEditing, !layoutEdit.editor.isEditing else { return }
        layoutEdit.begin()
    }
}
