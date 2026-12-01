import Foundation

/// What picking a row of a profiles menu does (docs/plans/app-profiles-plan.md, "UI (P6)"). One list for the chip's menu and for Profiles mode, so
/// `ProfilesController` is the one place that carries them out.
enum ProfileAction: Equatable {
    /// Switch to this profile now (the engine does it; the chip's list and Other profiles ▸).
    case switchTo(String)
    /// Add the profile to a list (Other profiles ▸ "Add to <app> ▸", a game's "+").
    case addToList(profile: String, list: ProfileList)
    /// The New profile sheet: a copy of `from`, in `folder`, added to `list` when one is named.
    case newProfile(from: String?, folder: String?, list: ProfileList?)
    case renameProfile(String)
    case recolour(profile: String, hex: String)
    case deleteProfile(String)
    /// Opens Mapping mode on that profile (the engine switches to it first).
    case editMapping(String)
    case editProfiles
    /// The "G2–G4 change the volume" tick.
    case toggleVolume(profile: String)
    case move(profile: String, list: ProfileList, step: Int)
    case removeFromList(profile: String, list: ProfileList)
    case moveProfileToFolder(profile: String, folder: String?)
    case moveAppToFolder(key: String, folder: String?)
    case removeApp(key: String)
    case addApp(AppMatch)
    case newFolder(parent: String?)
    case renameFolder(String)
    case deleteFolder(String)
    case moveFolder(id: String, parent: String?)
}

/// One row of a profiles menu, in the order it is shown. Pure: the models make the list and `ProfileNSMenuBuilder` turns it into an `NSMenu`, so
/// the order, the ticks, the submenus and what is hidden are tested without a window. A submenu opens to the side (a native `NSMenu`).
struct ProfileMenuSpec: Equatable {
    enum Kind: Equatable {
        /// A small heading (disabled).
        case header
        /// A choice: `action` is set.
        case entry
        case separator
        /// A row that opens a submenu to the side (`children`).
        case submenu
        /// A line of grey explanation (disabled).
        case note
    }

    var kind: Kind
    var title: String = ""
    var action: ProfileAction?
    var isOn = false
    /// Grey text after the title ("Green" on Colour ▸).
    var detail: String?
    /// A colour dot before the title (`#RRGGBB`, an LED value).
    var dot: String?
    /// A folder picture before the title.
    var isFolder = false
    /// A red title (Delete).
    var isDestructive = false
    var children: [ProfileMenuSpec] = []

    static func header(_ t: String) -> ProfileMenuSpec { ProfileMenuSpec(kind: .header, title: t) }
    static var separator: ProfileMenuSpec { ProfileMenuSpec(kind: .separator) }
    static func note(_ t: String) -> ProfileMenuSpec { ProfileMenuSpec(kind: .note, title: t) }
    static func entry(_ t: String, _ a: ProfileAction, on: Bool = false, dot: String? = nil, folder: Bool = false,
                      destructive: Bool = false, detail: String? = nil) -> ProfileMenuSpec {
        ProfileMenuSpec(kind: .entry, title: t, action: a, isOn: on, detail: detail, dot: dot, isFolder: folder, isDestructive: destructive)
    }
    static func submenu(_ t: String, _ children: [ProfileMenuSpec], on: Bool = false, detail: String? = nil, dot: String? = nil,
                        folder: Bool = false) -> ProfileMenuSpec {
        ProfileMenuSpec(kind: .submenu, title: t, isOn: on, detail: detail, dot: dot, isFolder: folder, children: children)
    }

    /// Every action in the menu, depth first (tests).
    var allActions: [ProfileAction] { (action.map { [$0] } ?? []) + children.flatMap(\.allActions) }
}

/// The menus that follow the folders, as sideways submenus (the mockup's `treeSub`).
enum ProfileFolderMenus {
    /// What a tree is for.
    enum Kind: Equatable {
        /// The chip's Other profiles ▸: a pick switches to the profile now; each folder's list ends with "Add to <app> ▸".
        case other(addTo: ProfileList, appLabel: String, active: String?)
        /// "Add a profile to <app>": a game's "+".
        case pick(list: ProfileList, appLabel: String)
        /// Move this profile to a folder.
        case moveProfile(String)
        /// Move this game (app entry) to a folder.
        case moveApp(String)
        /// Move this folder into another (never into itself or below it).
        case moveFolder(String)
    }

    /// The rows for the folder `folder` (nil = the top level) and everything below it.
    static func rows(_ kind: Kind, folder: String?, in file: ProfilesFile) -> [ProfileMenuSpec] {
        switch kind {
        case .other(let list, let label, let active): return otherRows(folder, file, list, label, active)
        case .pick(let list, let label): return pickRows(folder, file, list, label)
        case .moveProfile(let id): return moveRows(kind, folder: folder, file: file, here: file.profile(id: id)?.folder, excluded: nil)
        case .moveApp(let key): return moveRows(kind, folder: folder, file: file, here: file.app(key: key)?.folder, excluded: nil)
        case .moveFolder(let id): return moveRows(kind, folder: folder, file: file, here: file.folder(id: id)?.parent, excluded: id)
        }
    }

    /// The choices of the New profile sheet's folder picker: "Not in a folder", then every folder by name, each level indented.
    static func options(in file: ProfilesFile) -> [(id: String?, title: String, depth: Int)] {
        var out: [(id: String?, title: String, depth: Int)] = [(nil, "Not in a folder", 0)]
        func walk(_ parent: String?, _ depth: Int) {
            for f in sortedFolders(parent, in: file) {
                out.append((f.id, String(repeating: "\u{00A0}\u{00A0}\u{00A0}", count: depth) + f.name, depth + 1))
                walk(f.id, depth + 1)
            }
        }
        walk(nil, 0)
        return out
    }

    /// True when `id` or something below it holds a profile.
    static func holdsProfile(_ id: String?, in file: ProfilesFile) -> Bool {
        !file.profiles(in: id).isEmpty || file.folders(in: id).contains { holdsProfile($0.id, in: file) }
    }

    /// Folders in a menu go by name, the way the left panel lists them.
    static func sortedFolders(_ parent: String?, in file: ProfilesFile) -> [ProfileFolder] {
        file.folders(in: parent).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func otherRows(_ f: String?, _ file: ProfilesFile, _ list: ProfileList, _ label: String, _ active: String?) -> [ProfileMenuSpec] {
        let inList = Set(file.ids(in: list))
        var out: [ProfileMenuSpec] = []
        let subs = sortedFolders(f, in: file).filter { holdsProfile($0.id, in: file) }
        for k in subs { out.append(.submenu(k.name, otherRows(k.id, file, list, label, active), folder: true)) }
        let here = file.profiles(in: f)
        if !subs.isEmpty, !here.isEmpty { out.append(.separator) }
        for p in here { out.append(.entry(p.name, .switchTo(p.id), on: p.id == active, dot: p.colour)) }
        if here.contains(where: { !inList.contains($0.id) }) {
            out.append(.separator)
            out.append(.submenu("Add to \(label)", addRows(f, file, list, label)))
        }
        return out.isEmpty ? [.note("No profiles here")] : out
    }

    /// "Add to <app> ▸" under a folder: the profiles in it that the app does not have.
    private static func addRows(_ f: String?, _ file: ProfilesFile, _ list: ProfileList, _ label: String) -> [ProfileMenuSpec] {
        let inList = Set(file.ids(in: list))
        let out = file.profiles(in: f).filter { !inList.contains($0.id) }
            .map { ProfileMenuSpec.entry($0.name, .addToList(profile: $0.id, list: list), dot: $0.colour) }
        return out.isEmpty ? [.note("Every profile here is already in \(label)")] : out
    }

    private static func pickRows(_ f: String?, _ file: ProfilesFile, _ list: ProfileList, _ label: String) -> [ProfileMenuSpec] {
        let inList = Set(file.ids(in: list))
        var out: [ProfileMenuSpec] = []
        let subs = sortedFolders(f, in: file).filter { holdsProfile($0.id, in: file) }
        for k in subs { out.append(.submenu(k.name, pickRows(k.id, file, list, label), folder: true)) }
        let ps = file.profiles(in: f).filter { !inList.contains($0.id) }
        if !subs.isEmpty, !ps.isEmpty { out.append(.separator) }
        for p in ps { out.append(.entry(p.name, .addToList(profile: p.id, list: list), dot: p.colour)) }
        return out.isEmpty ? [.note("Every profile here is already in \(label)")] : out
    }

    /// Move to ▸: the first row puts the thing in this very folder ("In "Sim"", "Not in a folder", "Top level" for a folder), then the subfolders;
    /// a subfolder that has subfolders of its own opens a submenu, one that has none is a row.
    private static func moveRows(_ kind: Kind, folder f: String?, file: ProfilesFile, here: String?, excluded: String?) -> [ProfileMenuSpec] {
        func action(_ target: String?) -> ProfileAction {
            switch kind {
            case .moveProfile(let id): return .moveProfileToFolder(profile: id, folder: target)
            case .moveApp(let key): return .moveAppToFolder(key: key, folder: target)
            case .moveFolder(let id): return .moveFolder(id: id, parent: target)
            default: return .editProfiles
            }
        }
        let moving = excluded.map { _ in true } ?? false
        var title = "Not in a folder"
        if let f, let name = file.folder(id: f)?.name { title = "In \"\(name)\"" } else if moving { title = "Top level" }
        var out: [ProfileMenuSpec] = [.entry(title, action(f), on: here == f)]
        let subs = sortedFolders(f, in: file).filter { k in excluded.map { !file.isInside(k.id, of: $0) } ?? true }
        if !subs.isEmpty { out.append(.separator) }
        for k in subs {
            let deeper = sortedFolders(k.id, in: file).contains { x in excluded.map { !file.isInside(x.id, of: $0) } ?? true }
            if deeper { out.append(.submenu(k.name, moveRows(kind, folder: k.id, file: file, here: here, excluded: excluded), on: false, folder: true)) }
            else { out.append(.entry(k.name, action(k.id), on: here == k.id, folder: true)) }
        }
        return out
    }
}
