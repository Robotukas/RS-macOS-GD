import Foundation
import Combine

/// The files a listed controller's Mapping mode reads and writes. The defaults are the controller's own files in the data folder (its own
/// mapping file, its own state file) and the one profile library; a test passes a folder of its own, so no test touches the real one.
struct ListedMappingStores {
    var files: DeviceFiles
    var mapping: MappingStore
    var profiles: ProfilesStore
    var state: ProfilesStateStore

    init(description: DeviceDescription) {
        let files = DeviceFiles.device(description.id)
        self.init(files: files, mapping: MappingStore(files: files), profiles: .envisionPro, state: .forDevice(files))
    }

    init(files: DeviceFiles, mapping: MappingStore, profiles: ProfilesStore, state: ProfilesStateStore) {
        self.files = files
        self.mapping = mapping
        self.profiles = profiles
        self.state = state
    }
}

/// Mapping mode of a described controller's page (docs/plans/omega-plan.md O7; the owner approved mockup D on 2026-12-08): the controller's own
/// profiles (its view of the one library), the mapping its active profile gives, the modes (Mapping, Profiles) and where a pick is saved. It is the
/// listed controller's counterpart of `EnvisionProDevice`'s Mapping and Profiles parts, and plugs into the same menu presenter and profile screens
/// through `RemapHosting`, `ProfilesHosting` and `ProfileSwitchingSource`; nothing here names a controller, everything comes from its description.
///
/// - **A pick** goes into the active profile's outputs in the shared library (owned by this controller) through `ProfilesStore.save`, the one
///   writer, with a backup. The engine watches the library and applies the new mapping to the pad at once. Nothing is written to the Envision's
///   own profiles or files: `ProfilesFile.replacingView` keeps every other controller's profiles as they were.
/// - **Until the owner makes one**, the controller's Default exists only in memory (its factory mapping). The first pick makes it in the library.
/// - **The engine decides which profile is active** (its status says it; the app follows and shows). A switch is asked of the engine
///   (`selectProfile`), which writes only its state file.
@MainActor
final class ListedMappingModel: ObservableObject {
    let description: DeviceDescription
    let layout: ControlLayout
    let roles: ListedControlRoles
    /// What the pad this controller drives calls its buttons.
    let names: PadButtonNames
    let deviceID: String

    private let stores: ListedMappingStores
    /// The mapping file as it is: the learned bindings are the shared ones (the controller's own factory ones until it learns any).
    private var sharedMapping: ControlMapping
    /// The whole library (every controller's profiles), nil while there is no file. Only `profiles` is shown and edited; a save merges it in.
    private var library: ProfilesFile?
    /// This controller's own profiles (its Default, made in memory, while it owns none).
    @Published private(set) var profiles: ProfilesFile
    private var activeProfileID: String?
    /// The mapping its active profile gives (the shared bindings with the profile's outputs), what the labels and the menus show.
    @Published private(set) var mapping: ControlMapping

    // The modes
    @Published private(set) var isRemapping = false
    @Published private(set) var isEditingProfiles = false
    @Published private(set) var remapMenuControl: String?
    /// A copy that does not own the engine changes nothing.
    var displayOnly = false
    /// Developer mode is open on this page (it is exclusive with Mapping, as on the Envision's).
    private(set) var developerOn = false

    // What the engine says
    @Published private(set) var profile: ProfileReadout?
    @Published private(set) var frontApp: FrontAppReadout?
    @Published private(set) var keysAllowed = false
    @Published private(set) var keysPath: KeysPath?
    /// How the app asks the engine to switch this controller's profile (engine mode only). nil: this copy cannot.
    var selectsProfile: ((_ deviceID: String, _ profileID: String) -> Void)?

    /// The profile chip and Profiles mode (the Envision's screens, on this controller's own profiles).
    lazy var profileScreens = ProfilesController(host: self, control: self)

    private var watcher: ProfilesWatcher?
    private static let watcherQueue = DispatchQueue(label: "gdhub.gui.listed-profiles-watch", qos: .utility)

    init(description: DeviceDescription, layout: ControlLayout, stores: ListedMappingStores? = nil) {
        let stores = stores ?? ListedMappingStores(description: description)
        self.description = description
        self.layout = layout
        self.stores = stores
        deviceID = description.id
        roles = ListedControlRoles(description: description, layout: layout)
        names = description.padButtonNames
        let shared = stores.mapping.load()
        sharedMapping = shared
        let lib = stores.profiles.load()
        library = lib
        let own = Self.view(of: lib, for: description.id, shared: shared)
        profiles = own
        activeProfileID = stores.state.load().active
        mapping = ProfileComposer(shared: shared, profiles: own, activeID: stores.state.load().active).composed()
    }

    /// This controller's view of the library, or its Default made in memory (the engine's `EngineProfiles.inMemoryDefaultID`).
    private static func view(of file: ProfilesFile?, for device: String, shared: ControlMapping) -> ProfilesFile {
        file?.view(for: device) ?? ProfilesFile.inMemoryDefault(from: shared, id: EngineProfiles.inMemoryDefaultID, device: device, in: file)
    }

    /// The controller owns a profile in the library (not only the Default made in memory).
    private var ownsProfiles: Bool { library?.view(for: deviceID) != nil }

    // MARK: Watching the library

    /// Follows the library file (another copy of the app, a script, the Envision's page saving its own view). Called once by the app; tests may call
    /// it with their own stores.
    func startWatching(debounce: TimeInterval = 0.05) {
        guard watcher == nil else { return }
        let w = ProfilesWatcher(store: stores.profiles, initial: library, queue: Self.watcherQueue, debounce: debounce) { [weak self] file in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.adoptExternalProfiles(file) } }
        }
        if w.start() { watcher = w }
    }

    func stopWatching() { watcher?.stop(); watcher = nil }

    private func adoptExternalProfiles(_ file: ProfilesFile) {
        guard file != library, (try? stores.profiles.loadStrict()) == file else { return }
        library = file
        profiles = Self.view(of: file, for: deviceID, shared: sharedMapping)
        showComposed()
    }

    // MARK: The engine says

    /// The engine's status of this controller (its active profile, the app in front); nil when it says nothing (no engine, an older one).
    func receive(engine status: EngineDeviceStatus?) {
        if profile != status?.profile { profile = status?.profile }
        if frontApp != status?.frontApp { frontApp = status?.frontApp }
        adoptActiveProfile(id: status?.profile?.id)
    }

    /// Whether macOS lets the engine type and click, and how keys go out (the app wires the Envision's status to these too).
    func noteKeys(allowed: Bool, path: KeysPath?) {
        if keysAllowed != allowed { keysAllowed = allowed }
        if keysPath != path { keysPath = path }
    }

    /// The mapping as the files and the active profile now say it, shown without saving anything.
    private func showComposed() {
        let m = ProfileComposer(shared: sharedMapping, profiles: profiles, activeID: activeProfileID).composed()
        if m != mapping { mapping = m }
    }

    // MARK: Modes

    /// The mode switch is offered (hidden, not greyed, where it would do nothing): the controller's mapping is GDHub's to decide, this copy owns
    /// the engine, and nothing else is open on the page.
    var canBeginRemapping: Bool { description.allowsMapping && !displayOnly && !developerOn && !isEditingProfiles }
    var mappingSwitchShown: Bool { isRemapping || canBeginRemapping }
    var canBeginProfiles: Bool { description.allowsMapping && !displayOnly && !developerOn && !isEditingProfiles }

    /// Something is open that must not have its profile switched under it: the engine switches nothing while it is set
    /// (`EngineControllerRemote.setEditing`).
    var editingLevel: Bool { isRemapping || isEditingProfiles || developerOn }

    func developerChanged(on: Bool) {
        developerOn = on
        if on { endRemapping(); endProfiles() }
        objectWillChange.send()
    }

    // MARK: Picks

    /// A pick on control `id` of the active profile: saved into the profile in the library (the engine applies it at once).
    func setOutput(_ output: ControlOutput, for id: String) {
        guard !displayOnly, roles.role(of: id) != nil else { return }
        let own = Set(description.ownFunctionControls ?? [])
        _ = editProfiles { file in
            let active = self.activeID(in: file)
            guard let current = file.profile(id: active)?.outputs else { return false }
            return file.setOutputs(Self.outputs(applying: output, to: id, in: current, ownFunction: own), for: active)
        }
    }

    /// "As the controller sends it": the control has no pick of its own in the active profile.
    func resetOutput(for id: String) {
        guard !displayOnly, mapping.isRemapped(id) else { return }
        _ = editProfiles { file in
            let active = self.activeID(in: file)
            guard var outputs = file.profile(id: active)?.outputs, outputs[id] != nil else { return false }
            outputs[id] = nil
            return file.setOutputs(outputs, for: active)
        }
    }

    /// The outputs after a pick: a control with a key of its own keeps any pick (Nothing included: it is mapped, so its key is off), and the
    /// controller's own function is the absence of an entry; every other control follows `ControlMapping.setOutput` (a pick equal to its default
    /// clears the remap).
    static func outputs(applying output: ControlOutput, to id: String, in outputs: [String: ControlOutput], ownFunction: Set<String>) -> [String: ControlOutput] {
        var out = outputs
        if ownFunction.contains(id) {
            if output == .builtIn { out[id] = nil } else if ControlSet.acceptsOnOwnFunctionControl(output) { out[id] = output }
            return out
        }
        var m = ControlMapping()
        m.outputs = outputs
        m.setOutput(output, for: id)
        return m.outputs
    }

    private func activeID(in file: ProfilesFile) -> String {
        ProfileComposer(shared: sharedMapping, profiles: file, activeID: activeProfileID).resolvedActiveID
    }

    // MARK: The library

    /// Changes this controller's profiles: `change` edits a copy and says whether it did anything; a changed copy is saved (the one writer keeps the
    /// backup) with the other controllers' profiles as they were, and the mapping shown follows. The first change of a controller that owns no
    /// profile makes its Default in the library.
    @discardableResult
    func editProfiles(_ change: (inout ProfilesFile) -> Bool) -> Bool {
        guard !displayOnly else { return false }
        var f = profiles
        let before = f
        if !ownsProfiles {
            // Its Default, made in memory until now, is written into the library with the id the engine and the screens already know (a profile that
            // already has that id, another controller's, is never reused).
            let free = library?.profile(id: EngineProfiles.inMemoryDefaultID) == nil
            f = ProfilesFile.inMemoryDefault(from: sharedMapping, id: free ? EngineProfiles.inMemoryDefaultID : UUID().uuidString, device: deviceID, in: library)
        }
        let base = f                                                    // the view the change starts from (what the controller had of the folders)
        guard change(&f), f != before else { return false }
        profiles = f
        activeProfileID = activeProfileID.flatMap { f.profile(id: $0) == nil ? nil : $0 }
        // The library as it is on disk now, not as this copy last saw it: another page (the Envision's) may have saved its own profiles since, and
        // they are kept as they are (`replacingView`).
        let merged = (stores.profiles.load() ?? library ?? f).replacingView(of: deviceID, with: f, from: base)
        library = merged
        stores.profiles.save(merged)
        showComposed()
        return true
    }

    func adoptActiveProfile(id: String?) {
        guard let id, id != activeProfileID else { return }
        activeProfileID = id
        showComposed()
    }

    // MARK: Modes: begin and end

    @discardableResult
    func beginRemapping() -> Bool {
        guard canBeginRemapping else { return false }
        isRemapping = true
        return true
    }

    func endRemapping() {
        guard isRemapping else { return }
        isRemapping = false
        remapMenuControl = nil
    }

    @discardableResult
    func beginProfiles() -> Bool {
        guard canBeginProfiles else { return false }
        endRemapping()
        isEditingProfiles = true
        return true
    }

    func endProfiles() {
        if isEditingProfiles { isEditingProfiles = false }
    }
}

// MARK: What the menu asks

extension ListedMappingModel: RemapHosting {
    var remapLayout: ControlLayout? { layout }
    var clickOpensMenu: Bool { isRemapping && !displayOnly }
    var keysNeedNoPermission: Bool { keysAllowed || !(keysPath?.needsPermission ?? true) }

    func setRemapMenuControl(_ id: String?) {
        if remapMenuControl != id { remapMenuControl = id }
    }

    func menuSpecs(for control: ControlLayout.Control, recentKeys: [KeyChord]) -> [RemapMenuItemSpec]? {
        guard let role = roles.role(of: control.id) else { return nil }
        return ListedRemapMenuModel(control: control, role: role, mapping: mapping, names: names, ownFunctionKey: roles.ownFunctionKeys[control.id],
                                    keysAllowed: keysNeedNoPermission, recentKeys: recentKeys).itemSpecs()
    }

    /// What a label or a drawn button shows and says now.
    func label(for control: ControlLayout.Control) -> RemapLabel {
        var label = RemapLabel(label: control.label, id: control.id, mapping: mapping, mode: isRemapping ? .mapping : .live, kind: control.kind,
                               names: names, ownFunction: roles.ownFunctionKeys)
        if case .note(let note)? = roles.role(of: control.id) { label.tooltip = note.tooltip }
        return label
    }
}

// MARK: What the profile screens ask

extension ListedMappingModel: ProfilesHosting {
    func observeProfiles(_ change: @escaping () -> Void) -> AnyCancellable { $profiles.removeDuplicates().sink { _ in change() } }

    var profileMenuOptions: ProfileMenuOptions {
        // Colour ▸ only where GDHub can set the controller's light; the volume tick only where G2-G4 have a volume function of their own (not
        // where the controller's own function for them is a key).
        ProfileMenuOptions(colour: description.canSetLight, volumeKeys: !(description.ownFunctionControls ?? []).contains("g2"))
    }
}

extension ListedMappingModel: ProfileSwitchingSource {
    var canChange: Bool { selectsProfile != nil && !displayOnly }
    var holdSettingAvailable: Bool { canChange }

    func observeSwitching(_ change: @escaping () -> Void) -> [AnyCancellable] {
        [$profile.removeDuplicates().sink { _ in change() }, $frontApp.removeDuplicates().sink { _ in change() }]
    }

    func selectProfile(id: String) {
        guard canChange else { return }
        selectsProfile?(deviceID, id)
    }
}
