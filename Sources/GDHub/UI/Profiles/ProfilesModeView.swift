import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// A button that opens a profiles menu at itself.
struct ProfileMenuTrigger<Label: View>: View {
    @ObservedObject var controller: ProfilesController
    let specs: () -> [ProfileMenuSpec]
    @ViewBuilder var label: () -> Label
    @State private var handle = ProfileAnchorHandle()

    var body: some View {
        Button { controller.present(specs(), from: handle) } label: { label() }
            .buttonStyle(.plain)
            .background(ProfileMenuAnchor(handle: handle))
    }
}

/// Profiles mode (docs/plans/app-profiles-plan.md, "UI (P6)"; mockup keyboard-mouse v8): folders on the left, what is in the selected one on the right.
/// A narrow window shows one panel at a time (the folder list, then the contents with "‹ Folders").
struct ProfilesModeView: View {
    @ObservedObject var controller: ProfilesController
    static let narrowBelow: CGFloat = 560
    static let leftWidth: CGFloat = 200

    var body: some View {
        GeometryReader { geo in
            let narrow = geo.size.width < Self.narrowBelow
            let model = controller.panelModel
            let searching = model.isSearching
            HStack(alignment: .top, spacing: 0) {
                if !narrow || !controller.showsContent || searching {
                    ProfilesLeftPanel(controller: controller, model: model, narrow: narrow)
                        .frame(width: narrow ? nil : Self.leftWidth)
                        .frame(maxWidth: narrow ? .infinity : Self.leftWidth)
                }
                if !narrow { Divider() }
                if !narrow || (controller.showsContent && !searching) {
                    ProfilesRightPanel(controller: controller, model: model, narrow: narrow)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("profiles.mode")
    }
}

// MARK: The left panel

private struct ProfilesLeftPanel: View {
    @ObservedObject var controller: ProfilesController
    let model: ProfilesPanelModel
    let narrow: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Search games and profiles", text: $controller.query)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("profiles.search")
            if narrow && model.isSearching {
                ProfilesRightPanel(controller: controller, model: model, narrow: false)
            } else {
                pinned
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(model.treeRows()) { row in FolderRow(controller: controller, row: row) }
                    }
                }
                .accessibilityIdentifier("profiles.tree")
                Divider()
                Button("New folder") { controller.perform(.newFolder(parent: nil)) }
                    .accessibilityIdentifier("profiles.newFolder")
            }
        }
        .padding(.vertical, 6)
        .padding(.trailing, narrow ? 0 : 8)
    }

    private var pinned: some View {
        VStack(alignment: .leading, spacing: 1) {
            let any = model.selection == .anyOtherApp
            pinRow(selected: any, title: ProfileChipModel.anyOtherApp, count: nil, dot: true) { controller.select(.anyOtherApp) }
                .accessibilityIdentifier("profiles.any")
            let top = model.selection == .notInFolder
            pinRow(selected: top, title: "Not in a folder", count: model.topLevelCount, dot: false) { controller.select(.notInFolder) }
                .onDrop(of: [.plainText], isTargeted: nil) { providers, _ in ProfilesDropping.accept(providers, controller: controller, folder: nil) }
                .accessibilityIdentifier("profiles.top")
        }
    }

    private func pinRow(selected: Bool, title: String, count: Int?, dot: Bool, _ pick: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            if dot { Circle().fill(Color.secondary).frame(width: 9, height: 9) } else { Color.clear.frame(width: 9, height: 9) }
            Text(title).lineLimit(1)
            Spacer(minLength: 4)
            if let count { Text("\(count)").font(.caption).foregroundStyle(.secondary).monospacedDigit() }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 5).fill(selected ? Color.accentColor.opacity(0.28) : .clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: pick)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct FolderRow: View {
    @ObservedObject var controller: ProfilesController
    let row: ProfilesPanelModel.TreeRow
    @State private var targeted = false

    var body: some View {
        HStack(spacing: 4) {
            Group {
                if row.hasSubfolders {
                    Button { controller.toggleOpen(row.id) } label: {
                        Image(systemName: row.isOpen ? "chevron.down" : "chevron.right").font(.caption2).frame(width: 12)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(row.isOpen ? "Close \(row.name)" : "Open \(row.name)")
                } else {
                    Color.clear.frame(width: 12)
                }
            }
            Image(systemName: "folder.fill").foregroundStyle(Color.accentColor).font(.caption)
            Text(row.name).lineLimit(1).truncationMode(.tail)
            Text("\(row.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Spacer(minLength: 2)
            ProfileMenuTrigger(controller: controller, specs: { controller.panelModel.folderMenu(row.id) }) {
                Text("⋯").foregroundStyle(.secondary).padding(.horizontal, 4)
            }
            .help("Folder menu")
            .accessibilityLabel("Menu of \(row.name)")
        }
        .padding(.leading, CGFloat(row.depth) * 14 + 4).padding(.trailing, 2).padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 5).fill(row.isSelected ? Color.accentColor.opacity(0.28) : (targeted ? Color.accentColor.opacity(0.18) : .clear)))
        .contentShape(Rectangle())
        .onTapGesture { controller.select(.folder(row.id)) }
        .overlay(ProfileContextMenu { controller.folderContext(row.id) })
        .onDrag { NSItemProvider(object: ProfilesPanelModel.Payload.folder(row.id).text as NSString) }
        .onDrop(of: [.plainText], isTargeted: $targeted) { providers, _ in
            ProfilesDropping.accept(providers, controller: controller, folder: row.id)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(row.isSelected ? .isSelected : [])
        .accessibilityIdentifier("profiles.folder.\(row.id)")
    }
}

enum ProfilesDropping {
    /// Reads the dragged text and moves what it names onto `folder`.
    static func accept(_ providers: [NSItemProvider], controller: ProfilesController, folder: String?) -> Bool {
        guard let p = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return false }
        _ = p.loadObject(ofClass: NSString.self) { object, _ in
            guard let text = object as? String else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { _ = controller.drop(text, onto: folder) } }
        }
        return true
    }
}

// MARK: The right panel

private struct ProfilesRightPanel: View {
    @ObservedObject var controller: ProfilesController
    let model: ProfilesPanelModel
    let narrow: Bool

    var body: some View {
        let content = model.content()
        VStack(alignment: .leading, spacing: 6) {
            header(content)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !content.subfolders.isEmpty {
                        FlowRow {
                            ForEach(content.subfolders) { f in
                                Button { controller.select(.folder(f.id)) } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "folder.fill").foregroundStyle(Color.accentColor).font(.caption)
                                        Text(f.name)
                                        Text("\(f.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                    }
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                                }
                                .buttonStyle(.plain)
                                .onDrop(of: [.plainText], isTargeted: nil) { providers, _ in
                                    ProfilesDropping.accept(providers, controller: controller, folder: f.id)
                                }
                            }
                        }
                        .padding(.bottom, 6)
                    }
                    ForEach(content.games) { g in GameRowView(controller: controller, model: model, row: g) }
                    if !content.loose.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(content.looseTitle ?? "Profiles").font(.caption).foregroundStyle(.secondary)
                            FlowRow { ForEach(content.loose) { c in LooseChipView(controller: controller, chip: c) } }
                        }
                        .padding(.vertical, 8)
                    }
                    if let text = model.emptyText() {
                        Text(text).foregroundStyle(.secondary).padding(.vertical, 12)
                            .accessibilityIdentifier("profiles.empty")
                    }
                    if content.showsAddButtons { buttons }
                }
                .padding(.trailing, 4)
            }
        }
        .padding(.vertical, 6)
        .padding(.leading, narrow ? 0 : 10)
    }

    private func header(_ c: ProfilesPanelModel.Content) -> some View {
        HStack(spacing: 6) {
            if narrow && controller.showsContent && !model.isSearching {
                Button("‹ Folders") { controller.showsContent = false }.accessibilityIdentifier("profiles.back")
            }
            if let path = c.parentPath { Text(path).foregroundStyle(.secondary).lineLimit(1) }
            Text(c.title).font(.headline).lineLimit(1)
            if let id = c.folderMenuFor {
                ProfileMenuTrigger(controller: controller, specs: { controller.panelModel.folderMenu(id) }) {
                    Text("⋯").foregroundStyle(.secondary).padding(.horizontal, 6)
                }
                .help("Folder menu")
            }
            Spacer()
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            ProfileMenuTrigger(controller: controller, specs: { controller.panelModel.addAppMenu(running: controller.runningApps()) }) {
                Text("+ Add app").padding(.horizontal, 10).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.1)))
            }
            .accessibilityIdentifier("profiles.addApp")
            Button("New profile") {
                let m = controller.panelModel
                controller.perform(.newProfile(from: controller.chipModel.active.id, folder: m.targetFolder, list: nil))
            }
            .accessibilityIdentifier("profiles.newProfile")
        }
        .padding(.top, 10)
    }
}

private struct GameRowView: View {
    @ObservedObject var controller: ProfilesController
    let model: ProfilesPanelModel
    let row: ProfilesPanelModel.GameRow

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if row.isAnyOtherApp {
                    Text(row.name).fontWeight(.bold)
                } else if case .app(let key) = row.list {
                    ProfileMenuTrigger(controller: controller, specs: { controller.panelModel.gameMenu(key: key) }) {
                        Text(row.name).fontWeight(.bold)
                    }
                    .onDrag { NSItemProvider(object: ProfilesPanelModel.Payload.game(key).text as NSString) }
                    .help("Menu of \(row.name)")
                }
                if let s = row.subtitle { Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(row.chips) { chip in
                        ProfileMenuTrigger(controller: controller, specs: { controller.panelModel.chipMenu(profile: chip.profileID, in: row.list) }) {
                            HStack(spacing: 6) {
                                Text("\(chip.number)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                    .frame(minWidth: 14).padding(.vertical, 1).background(Circle().fill(Color.primary.opacity(0.1)))
                                ProfileDot(hex: chip.colour, glow: chip.isActive)
                                Text(chip.name).lineLimit(1)
                            }
                            .padding(.leading, 5).padding(.trailing, 11).padding(.vertical, 4)
                            .background(Capsule().fill(Color.primary.opacity(chip.isActive ? 0.16 : 0.08)))
                            .overlay(Capsule().stroke(chip.isActive ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: chip.isActive ? 1.5 : 1))
                            .padding(1)                                   // room for the stroke, which a scroll view would clip
                        }
                        .accessibilityLabel("\(chip.name), place \(chip.number)\(chip.isActive ? ", in use" : "")")
                    }
                    if row.chips.isEmpty {
                        Text("no profile of its own: it uses Any other app's").font(.caption).foregroundStyle(.secondary)
                    }
                    ProfileMenuTrigger(controller: controller, specs: { controller.panelModel.plusMenu(for: row.list) }) {
                        Text("+").padding(.horizontal, 11).padding(.vertical, 4)
                            .background(Capsule().stroke(Color.primary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                            .padding(1)
                    }
                    .help("Add a profile to \(row.name)")
                    .accessibilityLabel("Add a profile to \(row.name)")
                }
                .padding(.vertical, 2)
            }
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityIdentifier("profiles.game.\(row.id)")
    }
}

private struct LooseChipView: View {
    @ObservedObject var controller: ProfilesController
    let chip: ProfilesPanelModel.LooseChip

    var body: some View {
        ProfileMenuTrigger(controller: controller, specs: { controller.panelModel.looseMenu(profile: chip.profileID) }) {
            HStack(spacing: 6) {
                ProfileDot(hex: chip.colour)
                Text(chip.name).lineLimit(1)
                if let path = chip.path { Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            .padding(.leading, 8).padding(.trailing, 11).padding(.vertical, 4)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
            .overlay(Capsule().stroke(Color.primary.opacity(0.15), lineWidth: 1))
            .padding(1)
        }
        .onDrag { NSItemProvider(object: ProfilesPanelModel.Payload.profile(chip.profileID).text as NSString) }
    }
}

/// Chips that wrap onto the next line.
private struct FlowRow<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View { FlowLayout(spacing: 6) { content() } }
}

private struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
            maxX = max(maxX, x - spacing)
        }
        return CGSize(width: maxX, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
        }
    }
}

/// The line next to the toolbar in Profiles mode: what was just done (in the flash colour; a warning in the warning colour), else what to do.
struct ProfilesHintLine: View {
    @ObservedObject var controller: ProfilesController
    static let hint = "Click a folder to see what is in it; ⋯ is its menu. Click a game's name, a profile or a chip for its menu."

    var body: some View {
        if let m = controller.message {
            Text(m).font(.caption).foregroundStyle(controller.messageIsWarning ? RemapColors.warning : RemapColors.flash)
                .lineLimit(1).truncationMode(.tail).help(m)
        } else {
            Text(Self.hint).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
        }
    }
}
