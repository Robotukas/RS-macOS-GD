import SwiftUI

/// The small sheets of the profile screens: New profile (name and folder), Rename, New folder, and the two confirmations. Plain words; the way out
/// (Cancel) is always there, and Return does the main thing.
struct ProfileSheetView: View {
    @ObservedObject var controller: ProfilesController
    let sheet: ProfileSheet
    @State private var name: String
    @State private var folder: String?
    @FocusState private var focused: Bool

    init(controller: ProfilesController, sheet: ProfileSheet) {
        self.controller = controller
        self.sheet = sheet
        let file = controller.file
        switch sheet {
        case .newProfile(_, let folder, _):
            _name = State(initialValue: controller.suggestedProfileName)
            _folder = State(initialValue: folder)
        case .renameProfile(let id):
            _name = State(initialValue: file.profile(id: id)?.name ?? "")
            _folder = State(initialValue: nil)
        case .newFolder:
            _name = State(initialValue: "New folder")
            _folder = State(initialValue: nil)
        case .renameFolder(let id):
            _name = State(initialValue: file.folder(id: id)?.name ?? "")
            _folder = State(initialValue: nil)
        case .deleteProfile, .deleteFolder:
            _name = State(initialValue: "")
            _folder = State(initialValue: nil)
        }
    }

    private var file: ProfilesFile { controller.file }
    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content
        }
        .padding(20)
        .frame(width: 340)
        .accessibilityIdentifier("profiles.sheet")
        .onAppear { focused = true }
    }

    @ViewBuilder private var content: some View {
        switch sheet {
        case .newProfile(let from, _, let list):
            let source = from.flatMap { file.profile(id: $0) }?.name ?? file.defaultProfile.name
            let app = list.map { controller.panelModel.label(of: $0) }
            Text("New profile").font(.headline)
            Text(ProfileSheetText.newProfileNote(copyOf: source, addedTo: app)).font(.callout).foregroundStyle(.secondary)
            nameField("Name")
            Text("Folder").font(.caption).foregroundStyle(.secondary)
            Picker("Folder", selection: $folder) {
                ForEach(Array(ProfileFolderMenus.options(in: file).enumerated()), id: \.offset) { _, o in Text(o.title).tag(o.id) }
            }
            .labelsHidden()
            .accessibilityIdentifier("profiles.sheet.folder")
            buttons(ok: "Create") { controller.confirmNewProfile(name: trimmed, folder: folder, from: from, list: list) }
        case .renameProfile(let id):
            Text("Rename \"\(file.profile(id: id)?.name ?? "")\"").font(.headline)
            nameField("Name")
            buttons(ok: "Rename") { controller.confirmRename(profile: id, name: trimmed) }
        case .newFolder(let parent):
            Text("New folder").font(.headline)
            Text(parent.flatMap { file.folder(id: $0) }.map { "Inside \"\($0.name)\"." } ?? "At the top level of the library.")
                .font(.callout).foregroundStyle(.secondary)
            nameField("Name")
            buttons(ok: "Create") { controller.confirmNewFolder(name: trimmed, parent: parent) }
        case .renameFolder(let id):
            Text("Rename folder \"\(file.folder(id: id)?.name ?? "")\"").font(.headline)
            nameField("Name")
            buttons(ok: "Rename") { controller.confirmRenameFolder(id: id, name: trimmed) }
        case .deleteProfile(let id):
            let p = file.profile(id: id)
            Text(ProfileSheetText.deleteProfileTitle(p?.name ?? "")).font(.headline)
            Text(ProfileSheetText.deleteProfileBody).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let extra = ProfileSheetText.deleteProfileExtra(apps: file.appsLeftWithoutProfiles(deleting: id)) {
                Text(extra).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            buttons(ok: "Delete", destructive: true) { controller.confirmDelete(profile: id) }
        case .deleteFolder(let id):
            Text(ProfileSheetText.deleteFolderTitle(file.folder(id: id)?.name ?? "")).font(.headline)
            Text(ProfileSheetText.deleteFolderBody).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            buttons(ok: "Delete", destructive: true) { controller.confirmDeleteFolder(id: id) }
        }
    }

    private func nameField(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, text: $name)
                .textFieldStyle(.roundedBorder)
                .onChange(of: name) { _, new in if new.count > 30 { name = String(new.prefix(30)) } }
                .onSubmit { if !trimmed.isEmpty { submit() } }
                .focused($focused)
                .accessibilityIdentifier("profiles.sheet.name")
        }
    }

    private func buttons(ok: String, destructive: Bool = false, _ action: @escaping () -> Void) -> some View {
        HStack {
            Spacer()
            Button("Cancel") { controller.sheet = nil }.keyboardShortcut(.cancelAction)
            if destructive {
                Button(ok, role: .destructive, action: action).keyboardShortcut(.defaultAction)
            } else {
                Button(ok, action: action).keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
            }
        }
        .padding(.top, 4)
        .onAppear { submitAction = action }
    }

    @State private var submitAction: (() -> Void)?
    private func submit() { submitAction?() }
}

/// The profile chip of the status strip: `● Racing · GeForce NOW ▾`, its dot the profile's colour. Click opens `ProfileChipModel.menu()`.
struct ProfileChipView: View {
    @ObservedObject var controller: ProfilesController
    @State private var handle = ProfileAnchorHandle()

    var body: some View {
        let model = controller.chipModel
        Button { controller.presentChipMenu(from: handle) } label: {
            HStack(spacing: 6) {
                ProfileDot(hex: model.active.colour, glow: true)
                Text(model.active.name).fontWeight(.medium)
                Text("· \(model.appLabel)").foregroundStyle(.secondary)
                Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(ProfileMenuAnchor(handle: handle))
        .help("Profile in use: click for the profiles of the app in front")
        .accessibilityLabel("Profile \(model.active.name), \(model.appLabel)")
        .accessibilityIdentifier("strip.profileChip")
    }
}

/// A round dot in a profile's colour (an LED value, drawn as `LightColors` draws it).
struct ProfileDot: View {
    let hex: String
    var glow = false
    var size: CGFloat = 10

    var body: some View {
        if let c = LightColors.color(hex, for: "a profile's dot") {
            let color = Color(lightRGB: c)
            Circle().fill(color).frame(width: size, height: size)
                .overlay(Circle().stroke(Color.primary.opacity(0.25), lineWidth: 0.5))
                .shadow(color: glow ? color.opacity(0.85) : .clear, radius: glow ? 3 : 0)
        } else {
            Circle().fill(Color.secondary).frame(width: size, height: size)
        }
    }
}
