import Foundation

/// What the profile chip of the status strip shows and offers (docs/plans/app-profiles-plan.md, "UI (P6)"; mockup keyboard-mouse v8). Pure: it is made
/// from the profiles file, the id the engine says is active and the app the engine says is in front, so the strip, the menu and the tests read one
/// model.
/// What a controller's profile menus offer beyond the profiles themselves: Colour ▸ only where GDHub can set the controller's light, and the
/// "G2–G4 change the volume" tick only where those keys have a volume function of their own (hidden, not greyed, where not).
struct ProfileMenuOptions: Equatable, Sendable {
    var colour = true
    var volumeKeys = true
}

struct ProfileChipModel: Equatable {
    var file: ProfilesFile
    /// The id in the engine's status (`ControllerStatusModel.profile`). One that names no profile reads as the default profile.
    var activeID: String? = nil
    /// The app in front, from the engine's status.
    var front: FrontAppReadout? = nil
    var options = ProfileMenuOptions()

    /// How the label of "Any other app" reads.
    static let anyOtherApp = "Any other app"
    /// Profile + G1…G5 jump to places 1…5, so only those are numbered.
    static let numbered = 5

    var frontApp: FrontApp? { front.map { FrontApp(bundleID: $0.bundleID, path: nil, name: $0.name) } }

    var active: Profile { file.active(id: activeID) }

    /// The list the app in front uses: its own, or Any other app's.
    var list: ProfileList { file.list(for: frontApp) }

    /// The app in front's name when it has a list of its own, else "Any other app".
    var appLabel: String {
        if case .app(let key) = list, let entry = file.app(key: key) { return entry.displayName }
        return Self.anyOtherApp
    }

    /// The profiles of the list, in order.
    var listProfiles: [Profile] { file.ids(in: list).compactMap { file.profile(id: $0) } }

    /// The chip's text: "Racing · GeForce NOW".
    var chipText: String { "\(active.name) · \(appLabel)" }

    /// The current profile is not one of the list's (picked from Other profiles ▸).
    var isAway: Bool { !file.ids(in: list).contains(active.id) }

    /// Delete is offered for the current profile (`ProfilesFile.canDeleteProfile`).
    var canDelete: Bool { file.canDeleteProfile(active.id, front: list) }

    /// Where the profile to switch to goes after the current one is deleted: the first of the list that is left.
    func replacementAfterDeleting(_ id: String) -> String? {
        var f = file
        guard f.deleteProfile(id: id) else { return nil }
        return f.ids(in: f.list(for: frontApp)).first
    }

    // MARK: The menu

    /// Header (the app's name), the app's profiles numbered 1…5 with a tick on the current one, Other profiles ▸, New profile…, Rename "<name>"…,
    /// Colour ▸, Delete "<name>"… (hidden when it would leave Any other app or the app in front with no profile), Edit profiles….
    func menu() -> [ProfileMenuSpec] {
        let a = active
        var out: [ProfileMenuSpec] = [.header(appLabel)]
        for (i, p) in listProfiles.enumerated() {
            let title = i < Self.numbered ? "\(i + 1)   \(p.name)" : p.name
            out.append(.entry(title, .switchTo(p.id), on: p.id == a.id, dot: p.colour))
        }
        out.append(.submenu("Other profiles", ProfileFolderMenus.rows(.other(addTo: list, appLabel: appLabel, active: a.id), folder: nil, in: file),
                            on: isAway, detail: isAway ? a.name : nil))
        out.append(.separator)
        out.append(.entry("New profile…", .newProfile(from: a.id, folder: a.folder, list: list)))
        out.append(.entry("Rename \"\(a.name)\"…", .renameProfile(a.id)))
        if options.colour { out.append(colourMenu(for: a)) }
        if canDelete { out.append(.entry("Delete \"\(a.name)\"…", .deleteProfile(a.id), destructive: true)) }
        out.append(.separator)
        out.append(.entry("Edit profiles…", .editProfiles))
        return out
    }

    /// Colour ▸ with a swatch per colour of `ProfileColours.palette` (the current one ticked).
    func colourMenu(for p: Profile) -> ProfileMenuSpec {
        let current = ProfileColours.normalised(p.colour) ?? p.colour
        let rows = ProfileColours.palette.map { c in
            ProfileMenuSpec.entry(c.name, .recolour(profile: p.id, hex: c.hex), on: c.hex == current, dot: c.hex)
        }
        return .submenu("Colour", rows, detail: ProfileColours.name(forHex: p.colour), dot: nil)
    }
}

/// The two things the sheets ask that need words: what they say. In one place so a test can hold them.
enum ProfileSheetText {
    static func deleteProfileTitle(_ name: String) -> String { "Delete \"\(name)\"?" }
    static let deleteProfileBody = "It is removed from every app that uses it. A copy is kept in the profile backups."
    static func deleteProfileExtra(apps: [String]) -> String? {
        guard !apps.isEmpty else { return nil }
        let names = apps.count <= 3 ? apps.joined(separator: ", ") : apps.prefix(3).joined(separator: ", ") + " and \(apps.count - 3) more"
        return "\(names) \(apps.count == 1 ? "has" : "have") no other profile and will use \"Any other app\" instead."
    }
    static let deleteFolderBody = "Its games, profiles and subfolders move up to the folder it was in."
    static func deleteFolderTitle(_ name: String) -> String { "Delete folder \"\(name)\"?" }
    static func newProfileNote(copyOf name: String, addedTo app: String?) -> String {
        "A copy of \"\(name)\", with the next free colour" + (app.map { ", added to \($0)" } ?? "") + "."
    }
}
