import Foundation

// The profiles model (docs/plans/app-profiles-plan.md, "P4: the profiles and the composer"). Foundation only: the app writes the
// profiles file and the engine reads it, so both processes compile this.

/// The bar colours a profile can have. A colour is an LED value `#RRGGBB`, not a screen colour: the screen green #39C16C showed as cyan on
/// the controller's LEDs (row 21, 2026-11-30), so Green is pure green.
enum ProfileColours {
    static let green = "#00FF00"

    /// The colours with a name, in the order a new profile takes them (the next free one).
    static let palette: [(name: String, hex: String)] = [
        ("Green", green), ("Blue", "#0000FF"), ("Red", "#FF0000"), ("Yellow", "#FFFF00"),
        ("Magenta", "#FF00FF"), ("Cyan", "#00FFFF"), ("Orange", "#FF8000"), ("White", "#FFFFFF"),
    ]

    /// `#RRGGBB` in capitals for any `#rrggbb` (the `#` optional), or nil.
    static func normalised(_ hex: String) -> String? {
        guard let c = LEDColor(hex: hex.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return String(format: "#%02X%02X%02X", c.r, c.g, c.b)
    }

    /// The colour's name for the screens, or its hex when it has none.
    static func name(forHex hex: String) -> String {
        let n = normalised(hex) ?? hex
        return palette.first { $0.hex == n }?.name ?? n
    }
}

/// One profile: a name, a bar colour and the outputs, and nothing else. The learned bindings (`buttons`, `sticks`, `physicalBits`)
/// stay shared in the mapping file.
struct Profile: Equatable, Sendable, Codable {
    var id: String
    var name: String
    /// `#RRGGBB`, the LED value.
    var colour: String
    /// Control id -> what it sends, as `ControlMapping.outputs` holds them: only remappable controls, `.builtIn` only where it is
    /// valid, never an entry equal to the control's default. Stored as `ControlOutput.string`, so every output the mapping can say
    /// (and the ones keyboard and mouse add later) goes through the same text.
    var outputs: [String: ControlOutput]
    /// The folder the profile sits in (`ProfilesFile.folders`); nil = at the top level. The engine ignores it. An id that names no folder reads as
    /// the top level (`ProfilesFile` fixes it when it is made).
    var folder: String?

    init(id: String = UUID().uuidString, name: String, colour: String = ProfileColours.green, outputs: [String: ControlOutput] = [:],
         folder: String? = nil) {
        self.id = id
        self.name = name
        self.colour = ProfileColours.normalised(colour) ?? ProfileColours.green
        self.outputs = Self.normalised(outputs)
        self.folder = folder
    }

    /// The outputs as the mapping would keep them (`ControlMapping.setOutput` drops what it cannot hold).
    static func normalised(_ outputs: [String: ControlOutput]) -> [String: ControlOutput] {
        var m = ControlMapping()
        for (id, o) in outputs { m.setOutput(o, for: id) }
        return m.outputs
    }

    /// What the engine reports and the screens show of it.
    var readout: ProfileReadout { ProfileReadout(id: id, name: name, colour: colour) }

    private enum CodingKeys: String, CodingKey { case id, name, colour, outputs, folder }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        guard !id.isEmpty else { throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "a profile has an empty id") }
        self.id = id
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Profile"
        let rawColour = (try? c.decodeIfPresent(String.self, forKey: .colour)) ?? nil
        colour = rawColour.flatMap(ProfileColours.normalised) ?? ProfileColours.green
        var found: [String: ControlOutput] = [:]
        if let raw = (try? c.decodeIfPresent([String: String].self, forKey: .outputs)) ?? nil {
            for (control, text) in raw {
                guard let o = ControlOutput(string: text) else {
                    print("Profile: dropped output for \"\(control)\": not a known value.")
                    continue
                }
                found[control] = o
            }
        }
        outputs = Self.normalised(found)
        folder = ((try? c.decodeIfPresent(String.self, forKey: .folder)) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(colour, forKey: .colour)
        try c.encode(outputs.mapValues(\.string), forKey: .outputs)
        try c.encodeIfPresent(folder, forKey: .folder)         // left out at the top level: a file without folders keeps its bytes
    }
}

/// What the engine says of the active profile (its controller status), and what the screens show.
struct ProfileReadout: Codable, Equatable, Sendable {
    var id: String
    var name: String
    /// `#RRGGBB`: the colour the hold's bar shows.
    var colour: String
}

/// How an app in front is recognised (matched by bundle id, else by executable path; the name is for the screens).
struct AppMatch: Codable, Equatable, Sendable {
    var bundleID: String?
    var path: String?
    var name: String?

    /// True when `app` is this one: by bundle id when both sides have one, else by path (the `.app` folder, or the executable of a program
    /// that is not in a bundle).
    func matches(_ app: FrontApp) -> Bool {
        if let b = bundleID, !b.isEmpty, let ab = app.bundleID { return b == ab }
        if let p = path, !p.isEmpty, let ap = app.path { return p == ap }
        return false
    }
}

/// The app that has the front window, as the engine sees it (`FrontAppWatcher`): its bundle id when it is in an `.app` bundle, the path of
/// that bundle (else of the executable), and a name for the screens.
struct FrontApp: Equatable, Sendable {
    var bundleID: String?
    var path: String?
    var name: String?

    /// What the engine says of it in its status (the path stays in the engine).
    var readout: FrontAppReadout { FrontAppReadout(bundleID: bundleID, name: name) }
}

/// What the engine's status says of the app in front: bundle id (nil for a program that is not in a bundle) and name.
struct FrontAppReadout: Codable, Equatable, Sendable {
    var bundleID: String?
    var name: String?
}

/// A folder of the profiles library (docs/plans/app-profiles-plan.md, "UI": folders and subfolders, any depth). The engine ignores folders: they
/// only organise the screens' list.
struct ProfileFolder: Codable, Equatable, Sendable {
    var id: String
    var name: String
    /// The folder it sits in; nil = at the top level.
    var parent: String?

    init(id: String = UUID().uuidString, name: String, parent: String? = nil) {
        self.id = id
        self.name = name
        self.parent = parent
    }

    private enum CodingKeys: String, CodingKey { case id, name, parent }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        guard !id.isEmpty else { throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "a folder has an empty id") }
        self.id = id
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "Folder"
        parent = ((try? c.decodeIfPresent(String.self, forKey: .parent)) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(parent, forKey: .parent)
    }
}

/// One thing in a folder (or at the top level), for the library's list.
enum ProfileTreeItem: Equatable, Sendable {
    case folder(ProfileFolder)
    case app(ProfileApp)
    case profile(Profile)
}

/// One app with its own list of profiles (position 1, 2, 3 ... is what Profile + G1...G5 jumps to).
struct ProfileApp: Codable, Equatable, Sendable {
    var match: AppMatch
    var profiles: [String]
    /// The folder the app's entry sits in (`ProfilesFile.folders`: the library holds games and profiles alike); nil = at the top level. The engine
    /// ignores it. An id that names no folder reads as the top level.
    var folder: String?

    init(match: AppMatch, profiles: [String], folder: String? = nil) {
        self.match = match
        self.profiles = profiles
        self.folder = folder
    }

    private enum CodingKeys: String, CodingKey { case match, profiles, folder }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        match = try c.decode(AppMatch.self, forKey: .match)
        profiles = try c.decode([String].self, forKey: .profiles)
        folder = ((try? c.decodeIfPresent(String.self, forKey: .folder)) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(match, forKey: .match)
        try c.encode(profiles, forKey: .profiles)
        try c.encodeIfPresent(folder, forKey: .folder)         // left out at the top level: a file without folders keeps its bytes
    }

    /// What the state file calls this app (`ProfilesState.lastUsed`): its bundle id, else its path.
    var key: String { match.bundleID ?? match.path ?? match.name ?? "" }
}

/// `envision-pro-profiles.json` (schema 1): the profiles, the apps with their own lists, and the list every other app uses.
struct ProfilesFile: Equatable, Sendable, Codable {
    static let schema = 1

    var profiles: [Profile]
    var apps: [ProfileApp]
    /// The profiles of every app that has no entry in `apps`.
    var otherApps: [String]
    /// The library's folders (the owner, 2026-12-01: "allow to organise profiles with Folder and subfolder structure"). Additive: a file without
    /// them has every profile at the top level.
    var folders: [ProfileFolder]

    init(profiles: [Profile], apps: [ProfileApp] = [], otherApps: [String], folders: [ProfileFolder] = []) {
        self.profiles = profiles
        self.apps = apps
        self.otherApps = otherApps
        self.folders = folders
        normalise()
    }

    /// The first launch with profiles: "Default" holds the mapping's outputs (today's remaps, unchanged), colour Green, for every app.
    /// The mapping file keeps its meaning; nothing is taken out of it.
    static func migrated(from mapping: ControlMapping, id: String = UUID().uuidString) -> ProfilesFile {
        let d = Profile(id: id, name: "Default", colour: ProfileColours.green, outputs: mapping.outputs)
        return ProfilesFile(profiles: [d], apps: [], otherApps: [d.id])
    }

    func profile(id: String?) -> Profile? { id.flatMap { id in profiles.first { $0.id == id } } }

    /// The profile an app with no list of its own starts on: the first of `otherApps`.
    var defaultProfile: Profile { profile(id: otherApps.first) ?? profiles.first ?? Profile(id: "default", name: "Default") }

    /// `id`'s profile, or the default one when `id` is nil or names none.
    func active(id: String?) -> Profile { profile(id: id) ?? defaultProfile }

    /// Replaces the outputs of profile `id`; false when there is no such profile.
    @discardableResult
    mutating func setOutputs(_ outputs: [String: ControlOutput], for id: String) -> Bool {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return false }
        profiles[i].outputs = Profile.normalised(outputs)
        return true
    }

    // MARK: Folders (the library's tree; the engine ignores them)

    func folder(id: String?) -> ProfileFolder? { id.flatMap { id in folders.first { $0.id == id } } }

    /// The folders directly in `parent` (nil = the top level), in file order.
    func folders(in parent: String?) -> [ProfileFolder] { folders.filter { $0.parent == parent } }

    /// The profiles directly in `folder` (nil = the top level), in file order.
    func profiles(in folder: String?) -> [Profile] { profiles.filter { $0.folder == folder } }

    /// The apps' entries directly in `folder` (nil = the top level), in file order.
    func apps(in folder: String?) -> [ProfileApp] { apps.filter { $0.folder == folder } }

    /// What is directly in `folder` (nil = the top level), in order: its subfolders first, then its apps, then its profiles, each in file order.
    func children(of folder: String?) -> [ProfileTreeItem] {
        folders(in: folder).map(ProfileTreeItem.folder) + apps(in: folder).map(ProfileTreeItem.app) + profiles(in: folder).map(ProfileTreeItem.profile)
    }

    /// The folders from the top level down to `id` (empty for the top level or an id that names none).
    func path(to id: String?) -> [ProfileFolder] {
        var out: [ProfileFolder] = []
        var at = folder(id: id)
        while let f = at, out.count <= folders.count {
            out.insert(f, at: 0)
            at = folder(id: f.parent)
        }
        return out
    }

    /// True when `id` is `ancestor` or sits somewhere below it.
    func isInside(_ id: String?, of ancestor: String) -> Bool { path(to: id).contains { $0.id == ancestor } }

    /// Makes a folder in `parent` (nil = the top level); nil when `parent` names no folder or the name is empty. `id` is for tests.
    @discardableResult
    mutating func createFolder(name: String, in parent: String? = nil, id: String = UUID().uuidString) -> ProfileFolder? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !id.isEmpty, folder(id: id) == nil else { return nil }
        if let parent, folder(id: parent) == nil { return nil }
        let f = ProfileFolder(id: id, name: clean, parent: parent)
        folders.append(f)
        return f
    }

    /// False when there is no such folder or the name is empty.
    @discardableResult
    mutating func renameFolder(id: String, to name: String) -> Bool {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let i = folders.firstIndex(where: { $0.id == id }) else { return false }
        folders[i].name = clean
        return true
    }

    /// Moves a folder (with everything in it) into `parent` (nil = the top level). False when either names no folder, or `parent` is the folder
    /// itself or inside it (a folder cannot go into its own subfolder).
    @discardableResult
    mutating func moveFolder(id: String, to parent: String?) -> Bool {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { return false }
        if let parent {
            guard folder(id: parent) != nil, !isInside(parent, of: id) else { return false }
        }
        folders[i].parent = parent
        return true
    }

    /// Takes a folder away. What is in it (its subfolders, its apps and its profiles) moves up into the folder's parent; no profile is deleted. False when
    /// there is no such folder.
    @discardableResult
    mutating func deleteFolder(id: String) -> Bool {
        guard let gone = folder(id: id) else { return false }
        for i in folders.indices where folders[i].parent == id { folders[i].parent = gone.parent }
        for i in profiles.indices where profiles[i].folder == id { profiles[i].folder = gone.parent }
        for i in apps.indices where apps[i].folder == id { apps[i].folder = gone.parent }
        folders.removeAll { $0.id == id }
        return true
    }

    /// Puts the entry of the app with `key` (`ProfileApp.key`) in `folder` (nil = the top level). False when there is no such app or folder.
    @discardableResult
    mutating func moveApp(key: String, to folder: String?) -> Bool {
        guard let i = apps.firstIndex(where: { $0.key == key }) else { return false }
        if let folder, self.folder(id: folder) == nil { return false }
        apps[i].folder = folder
        return true
    }

    /// Puts a profile in `folder` (nil = the top level). False when there is no such profile or folder.
    @discardableResult
    mutating func moveProfile(id: String, to folder: String?) -> Bool {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return false }
        if let folder, self.folder(id: folder) == nil { return false }
        profiles[i].folder = folder
        return true
    }

    /// Keeps the file consistent: no duplicate ids, lists that name only existing profiles, no app with an empty list, and a
    /// non-empty `otherApps` (the first profile when it names none).
    private mutating func normalise() {
        var seen = Set<String>()
        profiles = profiles.filter { seen.insert($0.id).inserted }
        let ids = Set(profiles.map(\.id))
        apps = apps.compactMap { app in
            var a = app
            a.profiles = a.profiles.filter { ids.contains($0) }
            return a.profiles.isEmpty ? nil : a
        }
        otherApps = otherApps.filter { ids.contains($0) }
        if otherApps.isEmpty, let first = profiles.first { otherApps = [first.id] }
        normaliseFolders()
    }

    /// Folders: no duplicate or empty ids, a parent that names no folder reads as the top level, a folder that is its own ancestor (a loop in a
    /// file written by hand) goes to the top level, and a profile in a folder that is not there is at the top level.
    private mutating func normaliseFolders() {
        var seen = Set<String>()
        folders = folders.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        let known = Set(folders.map(\.id))
        for i in folders.indices {
            if let p = folders[i].parent, p == folders[i].id || !known.contains(p) { folders[i].parent = nil }
        }
        for i in folders.indices {                              // a loop: walk up; more steps than folders means one
            var steps = 0
            var at = folders[i].parent
            while let id = at, steps <= folders.count {
                at = folders.first { $0.id == id }?.parent
                steps += 1
            }
            if at != nil { folders[i].parent = nil }
        }
        for i in profiles.indices {
            if let f = profiles[i].folder, !known.contains(f) { profiles[i].folder = nil }
        }
        for i in apps.indices {
            if let f = apps[i].folder, !known.contains(f) { apps[i].folder = nil }
        }
    }

    private enum CodingKeys: String, CodingKey { case schema, profiles, apps, otherApps, folders }

    /// A file with no profile, or from a schema this build does not know, cannot be read: the engine keeps the last good one and the
    /// app does not write over it.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? Self.schema
        guard schema == Self.schema else {
            throw DecodingError.dataCorruptedError(forKey: .schema, in: c, debugDescription: "unknown profiles schema \(schema)")
        }
        var found: [Profile] = []
        var list = try c.nestedUnkeyedContainer(forKey: .profiles)
        while !list.isAtEnd {
            if let p = try? list.decode(Profile.self) { found.append(p) } else { _ = try? list.decode(DiscardedValue.self) }
        }
        guard !found.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .profiles, in: c, debugDescription: "the profiles file has no profile")
        }
        var folders: [ProfileFolder] = []
        if var list = try? c.nestedUnkeyedContainer(forKey: .folders) {
            while !list.isAtEnd {
                if let f = try? list.decode(ProfileFolder.self) { folders.append(f) } else { _ = try? list.decode(DiscardedValue.self) }
            }
        }
        self.init(profiles: found, apps: (try? c.decodeIfPresent([ProfileApp].self, forKey: .apps)) ?? [],
                  otherApps: (try? c.decodeIfPresent([String].self, forKey: .otherApps)) ?? [], folders: folders)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.schema, forKey: .schema)
        try c.encode(profiles, forKey: .profiles)
        try c.encode(apps, forKey: .apps)
        try c.encode(otherApps, forKey: .otherApps)
        if !folders.isEmpty { try c.encode(folders, forKey: .folders) }          // left out when there are none: an older file keeps its bytes
    }

    /// Steps over one array element that could not be read, so the rest of the list still is.
    private struct DiscardedValue: Decodable { init(from decoder: Decoder) throws {} }
}

/// The engine's own memory, `state/profiles-state.json`: which profile is active, and the one last used in each app. A switch writes
/// this file and never the profiles file, so it races no edit and pushes out no backup.
struct ProfilesState: Equatable, Sendable, Codable {
    static let fileName = "state/profiles-state.json"

    var schema = 1
    /// The active profile's id; nil until the engine has chosen one.
    var active: String?
    /// App key (`ProfileApp.key`: its bundle id, else its path) -> the profile last used there. Only apps with a list of their own are kept here.
    var lastUsed: [String: String] = [:]
    /// The profile last used in the apps with no list of their own, all of them together (the owner, 2026-12-02: "It suppsoe to remember last state
    /// if app is not assigned"). nil until one was used there.
    var lastOther: String?

    init(active: String? = nil, lastUsed: [String: String] = [:], lastOther: String? = nil) {
        self.active = active
        self.lastUsed = lastUsed
        self.lastOther = lastOther
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? 1
        active = try c.decodeIfPresent(String.self, forKey: .active)
        lastUsed = try c.decodeIfPresent([String: String].self, forKey: .lastUsed) ?? [:]
        lastOther = try c.decodeIfPresent(String.self, forKey: .lastOther)
        // A file from before `lastOther`: when no app with a list of its own was ever used, the active profile is the one last used in the others.
        if lastOther == nil, lastUsed.isEmpty { lastOther = active }
    }
}

/// Reads and writes the state file. With no URL it keeps the state in memory (a test, and an engine without a data folder).
final class ProfilesStateStore: @unchecked Sendable {
    /// The owner's file (`GDHUB_SUPPORT_DIR`, a throw-away folder under the unit tests).
    static var standard: ProfilesStateStore { ProfilesStateStore(url: MappingStore.defaultURL(fileName: ProfilesState.fileName)) }

    private let url: URL?
    private let lock = NSLock()
    private var memory = ProfilesState()

    init(url: URL? = nil) { self.url = url }

    /// An empty state when there is no file or it cannot be read.
    func load() -> ProfilesState {
        lock.lock(); defer { lock.unlock() }
        guard let url else { return memory }
        guard let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(ProfilesState.self, from: data), s.schema == 1 else {
            return ProfilesState()
        }
        return s
    }

    func save(_ state: ProfilesState) {
        lock.lock(); defer { lock.unlock() }
        memory = state
        guard let url else { return }
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .prettyPrinted]
        guard let data = try? e.encode(state) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
