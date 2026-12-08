import SwiftUI
import AppKit
import Combine

/// A small window (a sheet) the profile screens ask something in: a name and a folder, or a yes.
enum ProfileSheet: Identifiable, Equatable {
    case newProfile(from: String?, folder: String?, list: ProfileList?)
    case renameProfile(String)
    case deleteProfile(String)
    case newFolder(parent: String?)
    case renameFolder(String)
    case deleteFolder(String)

    var id: String {
        switch self {
        case .newProfile: return "newProfile"
        case .renameProfile(let id): return "renameProfile.\(id)"
        case .deleteProfile(let id): return "deleteProfile.\(id)"
        case .newFolder: return "newFolder"
        case .renameFolder(let id): return "renameFolder.\(id)"
        case .deleteFolder(let id): return "deleteFolder.\(id)"
        }
    }
}

/// What the profile screens ask of the controller's page (the device side): its profiles, one place to change them, and the modes they open and
/// close. `EnvisionProDevice` is the Envision's; `ListedMappingModel` is a listed controller's (docs/plans/omega-plan.md, O7).
@MainActor
protocol ProfilesHosting: AnyObject {
    /// This controller's own profiles (the library's view for it).
    var profiles: ProfilesFile { get }
    /// Calls `change` whenever `profiles` changes.
    func observeProfiles(_ change: @escaping () -> Void) -> AnyCancellable
    /// Edits a copy and saves it when it changed (one save, one backup); true when it did.
    @discardableResult func editProfiles(_ change: (inout ProfilesFile) -> Bool) -> Bool
    @discardableResult func beginProfiles() -> Bool
    func endProfiles()
    /// The engine says another profile is active: shown, never saved.
    func adoptActiveProfile(id: String?)
    @discardableResult func beginRemapping() -> Bool
    /// What the profile menus offer (Colour ▸ only where the light can be set; the volume tick only where those keys have a volume function).
    var profileMenuOptions: ProfileMenuOptions { get }
}

/// What the profile screens read of the engine for one controller (which profile is active, which app is in front) and ask of it (switch now).
/// `ControllerStatusModel` is the Envision's; `ListedMappingModel` a listed controller's.
@MainActor
protocol ProfileSwitchingSource: AnyObject {
    var profile: ProfileReadout? { get }
    var frontApp: FrontAppReadout? { get }
    var canChange: Bool { get }
    /// The chip shows only where the engine holds the controller and this copy may change it.
    var holdSettingAvailable: Bool { get }
    /// Calls `change` whenever the profile, the app in front or the right to change moves.
    func observeSwitching(_ change: @escaping () -> Void) -> [AnyCancellable]
    func selectProfile(id: String)
}

extension EnvisionProDevice: ProfilesHosting {
    func observeProfiles(_ change: @escaping () -> Void) -> AnyCancellable { $profiles.removeDuplicates().sink { _ in change() } }
    var profileMenuOptions: ProfileMenuOptions { ProfileMenuOptions() }
}

extension ControllerStatusModel: ProfileSwitchingSource {
    func observeSwitching(_ change: @escaping () -> Void) -> [AnyCancellable] {
        [$profile.removeDuplicates().sink { _ in change() },
         $frontApp.removeDuplicates().sink { _ in change() },
         $canChange.removeDuplicates().sink { _ in change() }]
    }
}

/// Carries out what the profile chip and Profiles mode ask (docs/plans/app-profiles-plan.md, "UI (P6)"): every edit of the library goes through
/// `EnvisionProDevice.editProfiles` (one save, one backup), a switch of profile is asked of the engine (`ControllerStatusModel.selectProfile`) and writes no
/// profiles file. It holds what Profiles mode has selected, searched and opened, and the sheet that is up. The views read; this decides.
@MainActor
final class ProfilesController: ObservableObject {
    let host: any ProfilesHosting
    let control: any ProfileSwitchingSource
    /// The Envision's device, for the Envision's page and its tests (a controller of another kind has none).
    var device: EnvisionProDevice { host as! EnvisionProDevice }

    @Published var sheet: ProfileSheet?
    @Published var selection: ProfilesPanelModel.Selection = .anyOtherApp
    @Published var query = ""
    @Published var open: Set<String> = []
    /// Narrow window: the contents (true) or the folder list (false) is shown.
    @Published var showsContent = false
    /// What was just done, in plain words, and whether it is a warning.
    @Published private(set) var message: String?
    @Published private(set) var messageIsWarning = false
    private var messageWork: DispatchWorkItem?
    private(set) var menuOpen = false
    private var pending = false

    private var subscriptions: [AnyCancellable] = []

    convenience init(device: EnvisionProDevice, control: ControllerStatusModel) {
        self.init(host: device, control: control)
    }

    init(host: any ProfilesHosting, control: any ProfileSwitchingSource) {
        self.host = host
        self.control = control
        // The screens read the library, the engine's profile and the app in front through this object, so it says when any of them moves (not for each
        // report of the controller, which the device publishes too).
        subscriptions = [host.observeProfiles { [weak self] in self?.objectWillChange.send() }]
            + control.observeSwitching { [weak self] in self?.objectWillChange.send() }
    }

    // MARK: What the screens read

    var file: ProfilesFile { host.profiles }

    var chipModel: ProfileChipModel { ProfileChipModel(file: file, activeID: control.profile?.id, front: control.frontApp, options: host.profileMenuOptions) }

    var panelModel: ProfilesPanelModel {
        ProfilesPanelModel(file: file, selection: selection, query: query, open: open, activeID: control.profile?.id, front: chipModel.list,
                           options: host.profileMenuOptions)
    }

    /// The chip shows only where the engine holds the controller, this copy may change it and the engine has said which profile is active (hidden
    /// otherwise, not greyed).
    var chipAvailable: Bool { control.holdSettingAvailable && control.profile != nil }

    // MARK: Messages

    func flash(_ text: String, warning: Bool = false) {
        message = text
        messageIsWarning = warning
        messageWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.message = nil } }
        messageWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
    }

    // MARK: Menus

    /// Pops `specs` at the anchor (below it, left edges level). Deferred one turn of the run loop, so the click that asked has finished first.
    func present(_ specs: [ProfileMenuSpec], from handle: ProfileAnchorHandle) {
        guard !specs.isEmpty, !pending, !menuOpen else { return }
        pending = true
        RunLoop.main.perform(inModes: [.common]) { [weak self, weak handle] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pending = false
                guard let anchor = handle?.view, anchor.window != nil else { return }
                let target = ProfileMenuTarget { [weak self] action in
                    // After the menu has closed: a sheet opened inside the menu's own tracking would be stuck behind it.
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.perform(action) } }
                }
                let menu = ProfileNSMenuBuilder.menu(for: specs, target: target)
                self.menuOpen = true
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 2), in: anchor)
                self.menuOpen = false
                withExtendedLifetime(target) {}
            }
        }
    }

    func presentChipMenu(from handle: ProfileAnchorHandle) { present(chipModel.menu(), from: handle) }

    /// The right-click menu of a folder row.
    func folderContext(_ id: String) -> (specs: [ProfileMenuSpec], handler: (ProfileAction) -> Void) {
        (panelModel.folderMenu(id), { [weak self] action in DispatchQueue.main.async { MainActor.assumeIsolated { self?.perform(action) } } })
    }

    // MARK: Actions

    func perform(_ action: ProfileAction) {
        switch action {
        case .switchTo(let id):
            control.selectProfile(id: id)
        case .addToList(let id, let list):
            let name = file.profile(id: id)?.name ?? ""
            if host.editProfiles({ $0.addProfile(id, to: list) }) {
                flash("\"\(name)\" added to \(panelModel.label(of: list)).")
            }
        case .newProfile(let from, let folder, let list):
            sheet = .newProfile(from: from, folder: folder, list: list)
        case .renameProfile(let id):
            sheet = .renameProfile(id)
        case .recolour(let id, let hex):
            host.editProfiles { $0.setColour(id: id, to: hex) }
        case .deleteProfile(let id):
            sheet = .deleteProfile(id)
        case .editMapping(let id):
            editMapping(id)
        case .editProfiles:
            beginProfilesMode()
        case .toggleVolume(let id):
            host.editProfiles { $0.setVolumeKeys(on: !$0.volumeKeysOn(in: id), in: id) }
        case .move(let id, let list, let step):
            host.editProfiles { $0.moveProfile(id, in: list, by: step) }
        case .removeFromList(let id, let list):
            host.editProfiles { $0.removeProfile(id, from: list) }
        case .moveProfileToFolder(let id, let folder):
            let name = file.profile(id: id)?.name ?? ""
            if host.editProfiles({ $0.moveProfile(id: id, to: folder) }) { moved("\"\(name)\"", to: folder) }
        case .moveAppToFolder(let key, let folder):
            let name = file.app(key: key)?.displayName ?? ""
            if host.editProfiles({ $0.moveApp(key: key, to: folder) }) { moved(name, to: folder) }
        case .removeApp(let key):
            let name = file.app(key: key)?.displayName ?? ""
            if host.editProfiles({ $0.removeApp(key: key) }) { flash("\(name) removed. It now uses \"\(ProfileChipModel.anyOtherApp)\".") }
        case .addApp(let match):
            let target = panelModel.targetFolder
            let name = match.name ?? match.bundleID ?? "The app"
            if host.editProfiles({ $0.addApp(match, in: target) }) {
                flash("\(name) added, with a copy of \(file.defaultProfile.name).")
            } else {
                flash("\(name) could not be added.", warning: true)
            }
        case .newFolder(let parent):
            sheet = .newFolder(parent: parent)
        case .renameFolder(let id):
            sheet = .renameFolder(id)
        case .deleteFolder(let id):
            sheet = .deleteFolder(id)
        case .moveFolder(let id, let parent):
            let name = file.folder(id: id)?.name ?? ""
            if host.editProfiles({ $0.moveFolder(id: id, to: parent) }) {
                if let parent { open.insert(parent) }
                flash("Folder \"\(name)\" moved to \(parent == nil ? "the top level" : panelModel.folderPath(parent)).")
            } else {
                flash("A folder cannot go inside itself.", warning: true)
            }
        }
    }

    private func moved(_ what: String, to folder: String?) {
        if let folder { open.formUnion(panelModel.ancestors(of: folder)); open.insert(folder) }
        flash("\(what) moved to \(panelModel.folderPath(folder)).")
    }

    // MARK: Modes

    /// "Edit profiles…": the folder of the app in front, or Any other app.
    func beginProfilesMode() {
        guard host.beginProfiles() else { return }
        query = ""
        showsContent = false
        message = nil
        if case .app(let key) = chipModel.list, let folder = file.app(key: key)?.folder {
            selection = .folder(folder)
            open.formUnion(panelModel.ancestors(of: folder))
        } else {
            selection = .anyOtherApp
        }
    }

    /// Edit mapping: the engine switches to that profile, then Mapping mode opens on it. The mapping shown follows at once (the engine's status says the
    /// same a moment later).
    func editMapping(_ id: String) {
        guard file.profile(id: id) != nil else { return }
        control.selectProfile(id: id)
        host.adoptActiveProfile(id: id)
        host.endProfiles()
        if !host.beginRemapping() { flash("Mapping could not be opened now.", warning: true) }
    }

    // MARK: Sheets

    /// The default name of the New profile sheet.
    var suggestedProfileName: String { file.nextProfileName() }

    func confirmNewProfile(name: String, folder: String?, from: String?, list: ProfileList?) {
        let id = UUID().uuidString
        let useNow = list != nil && list == chipModel.list
        var made: Profile?
        host.editProfiles { f in made = f.addProfile(copyOf: from, name: name, folder: folder, to: list, id: id); return made != nil }
        sheet = nil
        guard let made else { return }
        if let folder { open.formUnion(panelModel.ancestors(of: folder)); open.insert(folder) }
        if useNow { control.selectProfile(id: made.id) }
        flash("\"\(made.name)\" made" + (folder.map { " in \(panelModel.folderPath($0))" } ?? "")
              + (list.map { ", added to \(panelModel.label(of: $0))" } ?? "") + (useNow ? ", and in use now." : "."))
    }

    func confirmRename(profile id: String, name: String) {
        if host.editProfiles({ $0.renameProfile(id: id, to: name) }) { flash("Renamed to \"\(name.trimmingCharacters(in: .whitespaces))\".") }
        sheet = nil
    }

    func confirmDelete(profile id: String) {
        let name = file.profile(id: id)?.name ?? ""
        let wasActive = chipModel.active.id == id
        let replacement = chipModel.replacementAfterDeleting(id)
        let deleted = host.editProfiles { $0.deleteProfile(id: id) }
        sheet = nil
        guard deleted else { return }
        if wasActive, let replacement { control.selectProfile(id: replacement) }
        flash("\"\(name)\" deleted." + (wasActive ? " The chip is back on \(file.profile(id: replacement ?? "")?.name ?? file.defaultProfile.name)." : ""))
    }

    func confirmNewFolder(name: String, parent: String?) {
        var made: ProfileFolder?
        host.editProfiles { f in made = f.createFolder(name: name, in: parent); return made != nil }
        sheet = nil
        guard let made else { return }
        if let parent { open.insert(parent) }
        selection = .folder(made.id)
        flash("Folder \"\(made.name)\" made.")
    }

    func confirmRenameFolder(id: String, name: String) {
        if host.editProfiles({ $0.renameFolder(id: id, to: name) }) { flash("Folder renamed to \"\(name.trimmingCharacters(in: .whitespaces))\".") }
        sheet = nil
    }

    func confirmDeleteFolder(id: String) {
        guard let f = file.folder(id: id) else { sheet = nil; return }
        let up = f.parent
        if host.editProfiles({ $0.deleteFolder(id: id) }) {
            if selection == .folder(id) { selection = up.map { .folder($0) } ?? .notInFolder }
            open.remove(id)
            flash("Folder \"\(f.name)\" deleted; what was in it moved up to \(up.map { "\"\(panelModel.file.folder(id: $0)?.name ?? "")\"" } ?? "the top level").")
        }
        sheet = nil
    }

    // MARK: Profiles mode

    func select(_ s: ProfilesPanelModel.Selection) {
        selection = s
        query = ""
        showsContent = true
        message = nil
    }

    func toggleOpen(_ id: String) {
        if open.contains(id) { open.remove(id) } else { open.insert(id) }
    }

    /// A drop on a folder of the left panel (nil = "Not in a folder").
    func drop(_ text: String, onto folder: String?) -> Bool {
        guard let payload = ProfilesPanelModel.Payload(text: text) else { return false }
        var result: (moved: Bool, message: String) = (false, "")
        host.editProfiles { f in result = ProfilesPanelModel.drop(payload, onto: folder, in: &f); return result.moved }
        if result.moved, let folder { open.formUnion(panelModel.ancestors(of: folder)); open.insert(folder) }
        flash(result.message, warning: !result.moved)
        return result.moved
    }

    /// The programs that are running and have a window of their own (`NSWorkspace`: the app's, never the engine's).
    func runningApps() -> [RunningApp] {
        let me = Bundle.main.bundleIdentifier
        return NSWorkspace.shared.runningApplications.compactMap { a in
            guard a.activationPolicy == .regular, let name = a.localizedName, a.bundleIdentifier != me else { return nil }
            return RunningApp(bundleID: a.bundleIdentifier, path: a.bundleURL?.path ?? a.executableURL?.path, name: name)
        }
    }

    func presentAddApp(from handle: ProfileAnchorHandle) { present(panelModel.addAppMenu(running: runningApps()), from: handle) }
}
