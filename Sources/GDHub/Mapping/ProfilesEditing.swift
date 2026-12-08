import Foundation

// What the profiles screens do to the profiles file (docs/plans/app-profiles-plan.md, "UI (P6)"): the chip's menu and Profiles mode. Foundation
// only, and pure: each function changes a `ProfilesFile` in memory and says whether it did; the app saves the result through `ProfilesStore.save`
// (which keeps the backup). The engine never calls any of this.

/// One of the lists of profiles: the one every app without its own entry uses, or one app's own (`ProfileApp.key`).
enum ProfileList: Equatable, Hashable, Sendable {
    case otherApps
    case app(String)

    /// From `ProfileSwitching.Bucket.appKey` (nil = the list of every other app).
    init(appKey: String?) { self = appKey.map(ProfileList.app) ?? .otherApps }
}

extension ProfilesFile {
    // MARK: Lists

    /// The profile ids in `list`, in order (empty for an app that has no entry).
    func ids(in list: ProfileList) -> [String] {
        switch list {
        case .otherApps: return otherApps
        case .app(let key): return apps.first { $0.key == key }?.profiles ?? []
        }
    }

    /// The app's entry (nil for "Any other app" and for an app with no entry).
    func app(key: String) -> ProfileApp? { apps.first { $0.key == key } }

    /// The list the app in front uses: its own when it has an entry, else Any other app's (`ProfileSwitching.bucket`).
    func list(for front: FrontApp?) -> ProfileList { ProfileList(appKey: ProfileSwitching.bucket(for: front, in: self).appKey) }

    private mutating func setIDs(_ ids: [String], in list: ProfileList) {
        switch list {
        case .otherApps: otherApps = ids
        case .app(let key):
            if let i = apps.firstIndex(where: { $0.key == key }) { apps[i].profiles = ids }
        }
    }

    /// Puts the file back in the shape the engine reads (no empty list, no dangling id): the `init` normalises.
    private mutating func settle() {
        self = ProfilesFile(profiles: profiles, apps: apps, otherApps: otherApps, folders: folders)
    }

    // MARK: Making profiles

    /// The colour a new profile takes: the first of the palette no profile has, else the palette in turn.
    func nextFreeColour() -> String {
        let used = Set(profiles.map(\.colour))
        if let free = ProfileColours.palette.first(where: { !used.contains($0.hex) }) { return free.hex }
        return ProfileColours.palette[profiles.count % ProfileColours.palette.count].hex
    }

    /// "Profile 3": the first "Profile N" (N from the number of profiles + 1) that no profile has.
    func nextProfileName() -> String {
        let names = Set(profiles.map(\.name))
        var n = profiles.count + 1
        while names.contains("Profile \(n)") { n += 1 }
        return "Profile \(n)"
    }

    /// A copy of `source` (its outputs) with the next free colour, in `folder`, named `name`; appended to `list` when one is given. Nil when `name` is
    /// empty, `source` or `folder` names nothing, or `list` is an app with no entry. `id` is for tests.
    @discardableResult
    mutating func addProfile(copyOf source: String?, name: String, folder: String?, to list: ProfileList? = nil,
                             id: String = UUID().uuidString) -> Profile? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, profile(id: id) == nil else { return nil }
        if let folder, self.folder(id: folder) == nil { return nil }
        if case .app(let key)? = list, app(key: key) == nil { return nil }
        let from = source.flatMap { profile(id: $0) } ?? defaultProfile
        // A copy belongs to the controller its source was made for (a controller edits only its own profiles; the Envision's have none stored).
        let p = Profile(id: id, name: clean, colour: nextFreeColour(), outputs: from.outputs, folder: folder, device: from.device, touch: from.touch,
                        layers: from.layers, zones: from.zones)
        profiles.append(p)
        if let list { setIDs(ids(in: list) + [p.id], in: list) }
        return p
    }

    @discardableResult
    mutating func renameProfile(id: String, to name: String) -> Bool {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let i = profiles.firstIndex(where: { $0.id == id }) else { return false }
        profiles[i].name = clean
        return true
    }

    /// False for an unknown profile or a value that is not `#RRGGBB`.
    @discardableResult
    mutating func setColour(id: String, to hex: String) -> Bool {
        guard let n = ProfileColours.normalised(hex), let i = profiles.firstIndex(where: { $0.id == id }) else { return false }
        profiles[i].colour = n
        return true
    }

    // MARK: Deleting

    /// Delete is offered only when no list is left without a profile where the owner is looking: Any other app's, and `front`'s (the app in front).
    /// Another app whose only profile this is loses its own entry and uses Any other app's (`appsLeftWithoutProfiles`).
    func canDeleteProfile(_ id: String, front: ProfileList = .otherApps) -> Bool {
        guard profile(id: id) != nil else { return false }
        if otherApps == [id] { return false }
        if ids(in: front) == [id] { return false }
        return true
    }

    /// The apps that use only `id` (they will use Any other app's profiles once it is deleted), by name.
    func appsLeftWithoutProfiles(deleting id: String) -> [String] {
        apps.filter { $0.profiles == [id] }.map(\.displayName)
    }

    /// Takes the profile away from the library and from every list. False when there is none, or when `canDeleteProfile` would say no for Any other
    /// app (that list must keep one).
    @discardableResult
    mutating func deleteProfile(id: String) -> Bool {
        guard profile(id: id) != nil, otherApps != [id] else { return false }
        profiles.removeAll { $0.id == id }
        for i in apps.indices { apps[i].profiles.removeAll { $0 == id } }
        otherApps.removeAll { $0 == id }
        settle()
        return true
    }

    // MARK: A list's order and members

    /// Moves `id` one place left (-1) or right (+1) in `list`. False at the end of the list or when it is not in it.
    @discardableResult
    mutating func moveProfile(_ id: String, in list: ProfileList, by step: Int) -> Bool {
        var l = ids(in: list)
        guard let i = l.firstIndex(of: id), step != 0 else { return false }
        let j = i + (step < 0 ? -1 : 1)
        guard l.indices.contains(j) else { return false }
        l.swapAt(i, j)
        setIDs(l, in: list)
        return true
    }

    /// True when `id` can leave `list`: it is in it and the list keeps another.
    func canRemoveProfile(_ id: String, from list: ProfileList) -> Bool {
        let l = ids(in: list)
        return l.contains(id) && l.count > 1
    }

    @discardableResult
    mutating func removeProfile(_ id: String, from list: ProfileList) -> Bool {
        guard canRemoveProfile(id, from: list) else { return false }
        setIDs(ids(in: list).filter { $0 != id }, in: list)
        return true
    }

    /// Appends `id` to `list`. False when there is no such profile or app, or it is in the list already.
    @discardableResult
    mutating func addProfile(_ id: String, to list: ProfileList) -> Bool {
        guard profile(id: id) != nil else { return false }
        if case .app(let key) = list, app(key: key) == nil { return false }
        let l = ids(in: list)
        guard !l.contains(id) else { return false }
        setIDs(l + [id], in: list)
        return true
    }

    // MARK: Apps

    /// Gives `match` an entry of its own, holding a copy of Any other app's first profile (named the same, next free colour), in `folder`. False when the app
    /// has an entry already or `folder` names nothing. `copyID` is for tests.
    @discardableResult
    mutating func addApp(_ match: AppMatch, in folder: String?, copyID: String = UUID().uuidString) -> Bool {
        let entry = ProfileApp(match: match, profiles: [], folder: folder)
        guard !entry.key.isEmpty, !apps.contains(where: { $0.key == entry.key || $0.match == match }) else { return false }
        if let folder, self.folder(id: folder) == nil { return false }
        let base = defaultProfile
        guard let copy = addProfile(copyOf: base.id, name: base.name, folder: folder, id: copyID) else { return false }
        apps.append(ProfileApp(match: match, profiles: [copy.id], folder: folder))
        return true
    }

    /// Takes the app's own entry away (its profiles stay in the library); the app then uses Any other app's.
    @discardableResult
    mutating func removeApp(key: String) -> Bool {
        guard apps.contains(where: { $0.key == key }) else { return false }
        apps.removeAll { $0.key == key }
        return true
    }

    // MARK: The volume keys

    /// G2-G4 are the keys the "G2–G4 change the volume" item is about.
    static let volumeKeyIDs = ["g2", "g3", "g4"]

    /// The volume keys the item can switch: those of the profile that send the built-in volume or Nothing (a key remapped to something else is the
    /// owner's choice and stays).
    func volumeKeysSwitchable(in id: String) -> [String] {
        guard let p = profile(id: id) else { return [] }
        var m = ControlMapping()
        m.outputs = p.outputs
        return Self.volumeKeyIDs.filter { let o = m.effectiveOutput($0); return o == .builtIn || o == .nothing }
    }

    /// Ticked: none of the keys the item can switch sends Nothing.
    func volumeKeysOn(in id: String) -> Bool {
        guard let p = profile(id: id) else { return false }
        var m = ControlMapping()
        m.outputs = p.outputs
        return !volumeKeysSwitchable(in: id).contains { m.effectiveOutput($0) == .nothing }
    }

    /// On: those keys send the built-in volume (the default, so the entry is dropped); off: Nothing. False when there is no such profile or no key to switch.
    @discardableResult
    mutating func setVolumeKeys(on: Bool, in id: String) -> Bool {
        let keys = volumeKeysSwitchable(in: id)
        guard let i = profiles.firstIndex(where: { $0.id == id }), !keys.isEmpty else { return false }
        var m = ControlMapping()
        m.outputs = profiles[i].outputs
        for k in keys { m.setOutput(on ? .builtIn : .nothing, for: k) }
        profiles[i].outputs = Profile.normalised(m.outputs)
        return true
    }
}

extension ProfileApp {
    /// What the screens call the app: its name, else its bundle id or path.
    var displayName: String {
        for s in [match.name, match.bundleID, match.path] { if let s, !s.isEmpty { return s } }
        return "App"
    }
}
