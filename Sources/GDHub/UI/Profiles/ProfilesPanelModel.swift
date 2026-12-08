import Foundation

/// A program that is running, as the "+ Add app" menu lists it (`NSWorkspace` in the app; never in the engine).
struct RunningApp: Equatable {
    var bundleID: String?
    var path: String?
    var name: String

    var match: AppMatch { AppMatch(bundleID: bundleID, path: path, name: name) }
}

/// What Profiles mode shows (docs/plans/app-profiles-plan.md, "UI (P6)"; mockup keyboard-mouse v8): a left panel with a search field, "Any other app"
/// and "Not in a folder" pinned and the folder tree; a right panel with what is in the selected folder. Pure: made from the profiles file, what is
/// selected and open, and the search text, so the tree, the counts, the contents, the search results with their paths, the move rules and the menus
/// are tested without a window.
struct ProfilesPanelModel: Equatable {
    enum Selection: Equatable {
        case anyOtherApp
        case notInFolder
        case folder(String)
    }

    var file: ProfilesFile
    var selection: Selection = .anyOtherApp
    var query = ""
    /// The folders whose subfolders are shown in the tree.
    var open: Set<String> = []
    /// The profile the engine says is active (its chip is marked on the row of the app in front).
    var activeID: String?
    /// The list the app in front uses.
    var front: ProfileList = .otherApps
    var options = ProfileMenuOptions()

    init(file: ProfilesFile, selection: Selection = .anyOtherApp, query: String = "", open: Set<String> = [], activeID: String? = nil,
         front: ProfileList = .otherApps, options: ProfileMenuOptions = ProfileMenuOptions()) {
        self.options = options
        self.file = file
        self.selection = selection
        self.query = query
        self.open = open
        self.activeID = activeID
        self.front = front
    }

    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isSearching: Bool { !trimmedQuery.isEmpty }

    /// The folder the selection stands for (nil at the top level and for Any other app).
    var selectedFolderID: String? {
        if case .folder(let id) = selection, file.folder(id: id) != nil { return id }
        return nil
    }

    /// New things ("+ Add app", "New profile") go into the selected folder; Any other app has none, so they go to the top level.
    var targetFolder: String? { selectedFolderID }

    // MARK: The left panel

    struct TreeRow: Equatable, Identifiable {
        var id: String
        var name: String
        var depth: Int
        var count: Int
        var isOpen: Bool
        var hasSubfolders: Bool
        var isSelected: Bool
    }

    /// Everything in `folder` and below: its games, its profiles and what its subfolders hold (the mockup's count).
    func count(of folder: String?) -> Int {
        file.apps(in: folder).count + file.profiles(in: folder).count + file.folders(in: folder).reduce(0) { $0 + count(of: $1.id) }
    }

    /// What "Not in a folder" holds directly.
    var topLevelCount: Int { file.apps(in: nil).count + file.profiles(in: nil).count }

    /// The visible rows of the folder tree, by name, deeper levels only under an open folder.
    func treeRows() -> [TreeRow] {
        var out: [TreeRow] = []
        func walk(_ parent: String?, _ depth: Int) {
            for f in ProfileFolderMenus.sortedFolders(parent, in: file) {
                let hasSubs = !file.folders(in: f.id).isEmpty
                let isOpen = open.contains(f.id)
                out.append(TreeRow(id: f.id, name: f.name, depth: depth, count: count(of: f.id), isOpen: isOpen, hasSubfolders: hasSubs,
                                   isSelected: selection == .folder(f.id)))
                if isOpen { walk(f.id, depth + 1) }
            }
        }
        walk(nil, 0)
        return out
    }

    /// "Racing ▸ Sim" for a folder; "Not in a folder" for the top level.
    func folderPath(_ id: String?) -> String {
        let names = file.path(to: id).map(\.name)
        return names.isEmpty ? "Not in a folder" : names.joined(separator: " ▸ ")
    }

    /// The folders to open so that `id` shows in the tree (every folder above it).
    func ancestors(of id: String) -> Set<String> { Set(file.path(to: id).dropLast().map(\.id)) }

    // MARK: The right panel

    struct Chip: Equatable, Identifiable {
        var id: String { "\(number)-\(profileID)" }
        var profileID: String
        /// Its place in the list: Profile + G`number` jumps to it when it is 1…5.
        var number: Int
        var name: String
        var colour: String
        /// The profile in use, on the row of the app in front.
        var isActive: Bool
    }

    struct GameRow: Equatable, Identifiable {
        var id: String
        var name: String
        var list: ProfileList
        /// Grey text after the name: "used for every app that has no list of its own", or (in a search) the folder path.
        var subtitle: String?
        var chips: [Chip]
        /// Any other app's row: its name has no menu.
        var isAnyOtherApp: Bool { list == .otherApps }
    }

    struct LooseChip: Equatable, Identifiable {
        var id: String { profileID }
        var profileID: String
        var name: String
        var colour: String
        /// The folder path, in a search.
        var path: String?
    }

    struct SubfolderChip: Equatable, Identifiable {
        var id: String
        var name: String
        var count: Int
    }

    struct Content: Equatable {
        var title: String
        /// The folders above the selected one: "Racing ▸".
        var parentPath: String?
        var subfolders: [SubfolderChip] = []
        var games: [GameRow] = []
        /// "Profiles here that these games do not use" (or "Profiles here" when the folder has no game).
        var looseTitle: String?
        var loose: [LooseChip] = []
        /// "This folder is empty."
        var isEmpty: Bool { subfolders.isEmpty && games.isEmpty && loose.isEmpty && showsAddButtons }
        /// "+ Add app" and "New profile" are shown (a folder or Not in a folder; not Any other app).
        var showsAddButtons: Bool
        /// The folder's own ⋯ (a real folder, not while searching).
        var folderMenuFor: String?
    }

    private func game(_ entry: ProfileApp, subtitle: String? = nil) -> GameRow {
        let list = ProfileList.app(entry.key)
        return GameRow(id: entry.key, name: entry.displayName, list: list, subtitle: subtitle, chips: chips(in: list))
    }

    private func chips(in list: ProfileList) -> [Chip] {
        let active = file.active(id: activeID).id
        return file.ids(in: list).enumerated().compactMap { i, id in
            guard let p = file.profile(id: id) else { return nil }
            return Chip(profileID: id, number: i + 1, name: p.name, colour: p.colour, isActive: id == active && list == front)
        }
    }

    /// Any other app's row.
    var anyOtherAppRow: GameRow {
        GameRow(id: "*", name: ProfileChipModel.anyOtherApp, list: .otherApps, subtitle: "used for every app that has no list of its own",
                chips: chips(in: .otherApps))
    }

    /// What the right panel shows: the search results while there is a search, else the selection's contents.
    func content() -> Content {
        if isSearching { return searchContent() }
        switch selection {
        case .anyOtherApp:
            return Content(title: ProfileChipModel.anyOtherApp, games: [anyOtherAppRow], showsAddButtons: false)
        case .notInFolder:
            return folderContent(nil, title: "Not in a folder", parentPath: nil, withSubfolders: false)
        case .folder:
            guard let id = selectedFolderID, let f = file.folder(id: id) else {
                return folderContent(nil, title: "Not in a folder", parentPath: nil, withSubfolders: false)
            }
            let up = file.path(to: id).dropLast().map(\.name)
            return folderContent(id, title: f.name, parentPath: up.isEmpty ? nil : up.joined(separator: " ▸ ") + " ▸", withSubfolders: true)
        }
    }

    private func folderContent(_ id: String?, title: String, parentPath: String?, withSubfolders: Bool) -> Content {
        var c = Content(title: title, parentPath: parentPath, showsAddButtons: true)
        if withSubfolders {
            c.subfolders = ProfileFolderMenus.sortedFolders(id, in: file).map { SubfolderChip(id: $0.id, name: $0.name, count: count(of: $0.id)) }
        }
        c.games = file.apps(in: id).map { game($0) }
        let used = Set(file.apps(in: id).flatMap(\.profiles))
        let loose = file.profiles(in: id).filter { !used.contains($0.id) }
        c.loose = loose.map { LooseChip(profileID: $0.id, name: $0.name, colour: $0.colour, path: nil) }
        if !loose.isEmpty { c.looseTitle = c.games.isEmpty ? "Profiles here" : "Profiles here that these games do not use" }
        c.folderMenuFor = id
        return c
    }

    /// Search: every game whose name has the text and every profile whose name has it, in every folder, each with its folder path.
    private func searchContent() -> Content {
        let q = trimmedQuery
        func has(_ s: String) -> Bool { s.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        var c = Content(title: "Search: \"\(q)\"", showsAddButtons: false)
        c.games = file.apps.filter { has($0.displayName) }.map { game($0, subtitle: folderPath($0.folder)) }
        c.loose = file.profiles.filter { has($0.name) }.map { LooseChip(profileID: $0.id, name: $0.name, colour: $0.colour, path: folderPath($0.folder)) }
        if !c.loose.isEmpty { c.looseTitle = "Profiles" }
        return c
    }

    /// The right panel says so when nothing in it matches (a search) or when the folder is empty.
    func emptyText() -> String? {
        let c = content()
        if isSearching { return c.games.isEmpty && c.loose.isEmpty ? "Nothing matches \"\(trimmedQuery)\"." : nil }
        return c.isEmpty ? "This folder is empty." : nil
    }

    // MARK: Moving

    /// What a drag carries: a game, a profile or a folder.
    enum Payload: Equatable {
        case game(String)
        case profile(String)
        case folder(String)

        var text: String {
            switch self {
            case .game(let k): return "g:\(k)"
            case .profile(let id): return "p:\(id)"
            case .folder(let id): return "f:\(id)"
            }
        }

        init?(text: String) {
            guard text.count > 2, text.dropFirst().first == ":" else { return nil }
            let rest = String(text.dropFirst(2))
            switch text.first {
            case "g": self = .game(rest)
            case "p": self = .profile(rest)
            case "f": self = .folder(rest)
            default: return nil
            }
        }
    }

    /// Drops `payload` onto a folder (nil = "Not in a folder"). The result says what happened, in the owner's words, and whether it changed anything.
    static func drop(_ payload: Payload, onto folder: String?, in file: inout ProfilesFile) -> (moved: Bool, message: String) {
        let panel = ProfilesPanelModel(file: file)
        let target = folder.map { panel.folderPath($0) } ?? "Not in a folder"
        switch payload {
        case .game(let key):
            guard let entry = file.app(key: key) else { return (false, "That app is not in the list.") }
            guard file.moveApp(key: key, to: folder) else { return (false, "That folder is not there.") }
            return (true, "\(entry.displayName) moved to \(target).")
        case .profile(let id):
            guard let p = file.profile(id: id) else { return (false, "That profile is not there.") }
            guard file.moveProfile(id: id, to: folder) else { return (false, "That folder is not there.") }
            return (true, "\"\(p.name)\" moved to \(target).")
        case .folder(let id):
            guard let f = file.folder(id: id) else { return (false, "That folder is not there.") }
            guard file.moveFolder(id: id, to: folder) else { return (false, "A folder cannot go inside itself.") }
            return (true, "Folder \"\(f.name)\" moved to \(folder == nil ? "the top level" : target).")
        }
    }

    // MARK: The menus

    /// A chip of a game's row: Rename, Colour ▸, Edit mapping, "G2–G4 change the volume", Move left / right, Move to folder ▸, Remove from this app,
    /// Delete profile…. Each is hidden where it cannot apply.
    func chipMenu(profile id: String, in list: ProfileList) -> [ProfileMenuSpec] {
        guard let p = file.profile(id: id) else { return [] }
        let l = file.ids(in: list)
        let pos = l.firstIndex(of: id)
        let appLabel = list == .otherApps ? ProfileChipModel.anyOtherApp : (file.apps.first { ProfileList.app($0.key) == list }?.displayName ?? "")
        var out: [ProfileMenuSpec] = [.header("\(p.name) · \(appLabel)"), .entry("Rename", .renameProfile(id))]
        if options.colour { out.append(ProfileChipModel(file: file).colourMenu(for: p)) }
        out += [.entry("Edit mapping", .editMapping(id)), .note("Opens Mapping mode on this profile")]
        if options.volumeKeys, !file.volumeKeysSwitchable(in: id).isEmpty {
            out.append(.entry("G2–G4 change the volume", .toggleVolume(profile: id), on: file.volumeKeysOn(in: id)))
        }
        out.append(.separator)
        if let pos {
            if pos > 0 { out.append(.entry("Move left", .move(profile: id, list: list, step: -1))) }
            if pos < l.count - 1 { out.append(.entry("Move right", .move(profile: id, list: list, step: 1))) }
        }
        out.append(moveToFolder(profile: p))
        if file.canRemoveProfile(id, from: list) { out.append(.entry("Remove from this app", .removeFromList(profile: id, list: list))) }
        if file.canDeleteProfile(id, front: list) { out.append(.entry("Delete profile…", .deleteProfile(id), destructive: true)) }
        return out
    }

    /// A profile that no game of the folder uses: Rename…, Colour ▸, Edit mapping, Move to folder ▸, Add to app ▸, Delete profile….
    func looseMenu(profile id: String) -> [ProfileMenuSpec] {
        guard let p = file.profile(id: id) else { return [] }
        var out: [ProfileMenuSpec] = [.header(p.name), .entry("Rename…", .renameProfile(id))]
        if options.colour { out.append(ProfileChipModel(file: file).colourMenu(for: p)) }
        out += [.entry("Edit mapping", .editMapping(id)), moveToFolder(profile: p)]
        var targets: [ProfileMenuSpec] = []
        if !file.otherApps.contains(id) { targets.append(.entry(ProfileChipModel.anyOtherApp, .addToList(profile: id, list: .otherApps))) }
        for a in file.apps where !a.profiles.contains(id) {
            targets.append(.entry(a.displayName, .addToList(profile: id, list: .app(a.key))))
        }
        if !targets.isEmpty { out.append(.submenu("Add to app", targets)) }
        if file.canDeleteProfile(id) { out.append(.separator); out.append(.entry("Delete profile…", .deleteProfile(id), destructive: true)) }
        return out
    }

    private func moveToFolder(profile p: Profile) -> ProfileMenuSpec {
        .submenu("Move to folder", ProfileFolderMenus.rows(.moveProfile(p.id), folder: nil, in: file), detail: folderName(p.folder))
    }

    private func folderName(_ id: String?) -> String { id.flatMap { file.folder(id: $0)?.name } ?? "Not in a folder" }

    /// A game's "+": the profiles it does not have, following the folders, then New profile….
    func plusMenu(for list: ProfileList) -> [ProfileMenuSpec] {
        let label = label(of: list)
        let from = file.ids(in: list).first ?? file.defaultProfile.id
        return [.header("Add a profile to \(label)")] + ProfileFolderMenus.rows(.pick(list: list, appLabel: label), folder: nil, in: file)
            + [.separator, .entry("New profile…", .newProfile(from: from, folder: file.profile(id: from)?.folder, list: list))]
    }

    func label(of list: ProfileList) -> String {
        switch list {
        case .otherApps: return ProfileChipModel.anyOtherApp
        case .app(let key): return file.app(key: key)?.displayName ?? ""
        }
    }

    /// A game's name: Move to folder ▸, Remove app.
    func gameMenu(key: String) -> [ProfileMenuSpec] {
        guard let a = file.app(key: key) else { return [] }
        return [.header(a.displayName),
                .submenu("Move to folder", ProfileFolderMenus.rows(.moveApp(key), folder: nil, in: file), detail: folderName(a.folder)),
                .separator, .entry("Remove app", .removeApp(key: key), destructive: true),
                .note("Its profiles stay; the app then uses \"\(ProfileChipModel.anyOtherApp)\".")]
    }

    /// A folder's ⋯ and right-click: New subfolder…, New profile here…, Rename…, Move to ▸, Delete folder….
    func folderMenu(_ id: String) -> [ProfileMenuSpec] {
        guard let f = file.folder(id: id) else { return [] }
        return [.header(f.name), .entry("New subfolder…", .newFolder(parent: id)),
                .entry("New profile here…", .newProfile(from: activeID, folder: id, list: nil)), .entry("Rename…", .renameFolder(id)),
                .submenu("Move to", ProfileFolderMenus.rows(.moveFolder(id), folder: nil, in: file)),
                .separator, .entry("Delete folder…", .deleteFolder(id), destructive: true)]
    }

    /// "+ Add app": the running programs that have no entry yet. The note says where the app goes.
    func addAppMenu(running: [RunningApp]) -> [ProfileMenuSpec] {
        let known = file.apps.map(\.match)
        let rows = running.filter { r in !known.contains { $0.bundleID != nil && $0.bundleID == r.bundleID || $0.path != nil && $0.path == r.path } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { ProfileMenuSpec.entry($0.name, .addApp($0.match)) }
        var out: [ProfileMenuSpec] = [.header("Running apps")]
        if rows.isEmpty { return out + [.note("Every running app is already in the list")] }
        out += rows
        if let id = targetFolder, let f = file.folder(id: id) { out.append(.note("It goes into \"\(f.name)\".")) }
        out.append(.note("Apps already in the list are not shown. A new app gets a copy of \(file.defaultProfile.name)."))
        return out
    }
}
