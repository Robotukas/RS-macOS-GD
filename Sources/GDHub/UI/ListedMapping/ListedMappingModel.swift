import Foundation
import Combine

/// The files a listed controller's Mapping mode reads and writes. The defaults are the controller's own files in the data folder (its own
/// mapping file, its own state file) and the one profile library; a test passes a folder of its own, so no test touches the real one.
struct ListedMappingStores {
    var files: DeviceFiles
    var mapping: MappingStore
    var profiles: ProfilesStore
    var state: ProfilesStateStore
    /// The keys learned for the controller's learnable controls (its own file); nil: the file of `files`, for the description's learnable groups.
    var learned: LearnedKeysStore?

    init(description: DeviceDescription) {
        let files = DeviceFiles.device(description.id)
        self.init(files: files, mapping: MappingStore(files: files), profiles: .envisionPro, state: .forDevice(files),
                  learned: LearnedKeysStore(files: files, groups: description.learnableGroups))
    }

    init(files: DeviceFiles, mapping: MappingStore, profiles: ProfilesStore, state: ProfilesStateStore, learned: LearnedKeysStore? = nil) {
        self.files = files
        self.mapping = mapping
        self.profiles = profiles
        self.state = state
        self.learned = learned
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
    /// What each control is for Mapping mode (a menu, a note, a note with "Learn its key…"); follows the keys learned.
    @Published private(set) var roles: ListedControlRoles
    /// What the pad this controller drives calls its buttons.
    let names: PadButtonNames
    let deviceID: String

    private let stores: ListedMappingStores
    private let learnedStore: LearnedKeysStore
    /// The keys learned for this controller's learnable controls, and the frame buttons they are (`LearnedKeyPlan`).
    @Published private(set) var learned: LearnedKeys
    private var plan: LearnedKeyPlan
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

    // "Learn its key…"
    /// The control whose key is being waited for (Mapping mode, mirror up), nil when none.
    @Published private(set) var learning: String?
    /// The words on the hint line about Learn: what it waits for, or what became of it. Cleared by Mapping ending, a pick, or the next Learn.
    @Published private(set) var learnHint: String?
    /// The engine's mirror of this controller is subscribed (the app sees what the controller sends): Learn can be chosen only then.
    private(set) var mirrorUp = false
    /// How long Learn waits for a key.
    var learnTimeout: TimeInterval = 10
    private var learnTimer: DispatchWorkItem?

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
    private var learnedWatcher: LearnedKeysWatcher?
    private static let watcherQueue = DispatchQueue(label: "gdhub.gui.listed-profiles-watch", qos: .utility)

    init(description: DeviceDescription, layout: ControlLayout, stores: ListedMappingStores? = nil) {
        let stores = stores ?? ListedMappingStores(description: description)
        self.description = description
        self.layout = layout
        self.stores = stores
        deviceID = description.id
        let learnedStore = stores.learned ?? LearnedKeysStore(files: stores.files, groups: description.learnableGroups)
        self.learnedStore = learnedStore
        let learned = learnedStore.load()
        self.learned = learned
        let plan = LearnedKeyPlan(groups: description.learnableGroups, keys: learned)
        self.plan = plan
        roles = ListedControlRoles(description: description, layout: layout, learned: learned)
        names = description.padButtonNames
        let shared = stores.mapping.load()
        sharedMapping = shared
        let lib = stores.profiles.load()
        library = lib
        let own = Self.view(of: lib, for: description.id, shared: shared)
        profiles = own
        activeProfileID = stores.state.load().active
        mapping = ProfileComposer(shared: shared, profiles: own, activeID: stores.state.load().active,
                                  ownButtons: description.ownButtons(plan: plan), extraControls: description.ownExtraControls,
                                  ownDefaults: description.ownDefaultOutputs).composed()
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
        // The learned keys file too (another copy of the app, a restored backup): the menus and the labels follow it.
        let l = LearnedKeysWatcher(store: learnedStore, initial: learned, queue: Self.watcherQueue, debounce: debounce) { [weak self] keys in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.adoptLearned(keys) } }
        }
        if l.start() { learnedWatcher = l }
    }

    func stopWatching() { watcher?.stop(); watcher = nil; learnedWatcher?.stop(); learnedWatcher = nil }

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
        let m = composer(profiles: profiles).composed()
        if m != mapping { mapping = m }
    }

    /// The composer of `file` (this controller's profiles) with what belongs to the controller itself: the learned keys' buttons and the extra
    /// control ids.
    private func composer(profiles file: ProfilesFile) -> ProfileComposer {
        ProfileComposer(shared: sharedMapping, profiles: file, activeID: activeProfileID,
                        ownButtons: description.ownButtons(plan: plan), extraControls: description.ownExtraControls,
                        ownDefaults: description.ownDefaultOutputs)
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
        learnHint = nil
        let own = description.keyControls
        let defaults = description.ownDefaultOutputs
        // The controls that share one key (the touchpad's halves) are one button to the controller: a pick is made for all of them.
        let ids = description.learnableGroup(of: id) ?? [id]
        _ = editProfiles { file in
            let active = self.activeID(in: file)
            guard var outputs = file.profile(id: active)?.outputs else { return false }
            for c in ids { outputs = Self.outputs(applying: output, to: c, in: outputs, ownFunction: own, ownDefaults: defaults) }
            return file.setOutputs(outputs, for: active)
        }
    }

    /// "As the controller sends it": the control has no pick of its own in the active profile.
    func resetOutput(for id: String) {
        guard !displayOnly, mapping.isRemapped(id) else { return }
        learnHint = nil
        let ids = description.learnableGroup(of: id) ?? [id]
        _ = editProfiles { file in
            let active = self.activeID(in: file)
            guard var outputs = file.profile(id: active)?.outputs, ids.contains(where: { outputs[$0] != nil }) else { return false }
            for c in ids { outputs[c] = nil }
            return file.setOutputs(outputs, for: active)
        }
    }

    /// The outputs after a pick: a control with a key of its own keeps any pick (Nothing included: it is mapped, so its key is off), and the
    /// controller's own function is the absence of an entry; every other control follows `ControlMapping.setOutput` (a pick equal to its default
    /// clears the remap).
    static func outputs(applying output: ControlOutput, to id: String, in outputs: [String: ControlOutput], ownFunction: Set<String>,
                        ownDefaults: [String: ControlOutput] = [:]) -> [String: ControlOutput] {
        var out = outputs
        // A touchpad half sends a pad output of its own until mapped: Nothing is a pick, and so is any other output; the pick equal to what it sends
        // anyway (the touchpad click) is the absence of one.
        if let d = ownDefaults[id] {
            if output == .builtIn || output == d { out[id] = nil } else if ControlSet.acceptsOnOwnDefaultControl(output) { out[id] = output }
            return out
        }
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
        composer(profiles: file).resolvedActiveID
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
        cancelLearn()
        learnHint = nil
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

// MARK: Learn its key

extension ListedMappingModel {
    /// Learn can be chosen now: Mapping is on, this copy owns the engine, and the engine's mirror of the controller is up (the app sees what it sends).
    var canLearn: Bool { isRemapping && !displayOnly && mirrorUp }

    var isLearning: Bool { learning != nil }

    /// The engine's mirror of this controller came up or went. Without it nothing can arrive, so a Learn that waits is ended.
    func setMirror(up: Bool) {
        guard up != mirrorUp else { return }
        mirrorUp = up
        if !up { cancelLearn() }
        objectWillChange.send()
    }

    private func learnName(_ id: String) -> String { roles.learnLabels[id] ?? layout.control(id: id)?.label ?? id }

    /// "Learn its key…" chosen for `id` (RemapHosting): the hint says what to press, and the next key that arrives from the controller's keyboard
    /// channel and no G-key's is the control's (`receive(input:)`), for `learnTimeout` seconds.
    func learnKey(for id: String) {
        guard canLearn, description.learnableGroup(of: id) != nil else { return }
        cancelLearn()
        learning = id
        learnHint = KeyLearning.waitingText(learnName(id))
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.learnTimedOut() }
        }
        learnTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + learnTimeout, execute: work)
    }

    /// Escape, leaving Mapping, the mirror going: the wait ends and the hint is cleared.
    func cancelLearn() {
        learnTimer?.cancel()
        learnTimer = nil
        guard learning != nil else { return }
        learning = nil
        learnHint = nil
    }

    private func learnTimedOut() {
        guard learning != nil else { return }
        learnTimer = nil
        learning = nil
        learnHint = KeyLearning.timeoutText
    }

    /// What the engine's mirror says (`EngineEvent.inputChanges`), while Learn waits: the first thing that counts ends the wait.
    func receive(input entries: [EngineInputEntry]) {
        guard let id = learning, let group = description.learnableGroup(of: id) else { return }
        let state = KeyLearning(control: id, description: description, label: { [layout] c in layout.control(id: c)?.label ?? c })
        switch state.step(entries, learned: learned) {
        case .keepWaiting:
            return
        case .refused(let words):
            finishLearn(words)
        case .learned(let usage):
            let groups = description.learnableGroups
            let before = learned.group(of: usage, in: groups)
            let next = learned.assigning(usage, to: group, in: groups)
            if next != learned {
                guard learnedStore.save(next) else { finishLearn("Could not keep the key (the file could not be written)."); return }
                adoptLearned(next)
            }
            let name = learnName(id)
            if let before, before != group, let first = before.first {
                finishLearn(KeyLearning.movedText(usage: usage, from: learnName(first), to: name))
            } else {
                finishLearn(KeyLearning.learnedText(name, usage: usage))
            }
        }
    }

    private func finishLearn(_ words: String) {
        learnTimer?.cancel()
        learnTimer = nil
        learning = nil
        learnHint = words
    }

    /// The keys learned changed (a Learn here, or the file changed): the roles, the buttons the controls are and the mapping shown follow.
    func adoptLearned(_ keys: LearnedKeys) {
        let normalised = keys.normalised(groups: description.learnableGroups)
        guard normalised != learned else { return }
        learned = normalised
        plan = LearnedKeyPlan(groups: description.learnableGroups, keys: normalised)
        roles = ListedControlRoles(description: description, layout: layout, learned: normalised)
        showComposed()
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
        var menu = ListedRemapMenuModel(control: control, role: role, mapping: mapping, names: names, ownFunctionKey: roles.ownFunctionKeys[control.id],
                                        keysAllowed: keysNeedNoPermission, recentKeys: recentKeys)
        menu.learnable = description.learnableGroup(of: control.id) != nil
        menu.touchHalf = description.touchHalf(of: control.id)?.word
        menu.profileName = activeProfile.name
        menu.touchSetting = description.touchLayout?.setting
        menu.vendorApp = description.vendorApp
        menu.canLearn = canLearn
        return menu.itemSpecs()
    }

    /// What a label or a drawn button shows and says now.
    func label(for control: ControlLayout.Control) -> RemapLabel {
        if case .touch? = roles.role(of: control.id) { return touchLabel(for: control) }
        var label = RemapLabel(label: control.label, id: control.id, mapping: mapping, mode: isRemapping ? .mapping : .live, kind: control.kind,
                               names: names, ownFunction: roles.ownFunctionKeys)
        if case .note(let note)? = roles.role(of: control.id) { label.tooltip = note.tooltip }
        if let touch = description.touchLayout, let half = description.touchHalf(of: control.id), !mapping.isRemapped(control.id) {
            // A half of the touchpad until it is mapped: what it sends, where the finger decides it, and what has to be on in the controller's app.
            var words = "\(control.label) sends: its own click"
            if case .pad(let p) = mapping.defaultOutput(control.id) { words = "\(control.label) sends: the \(names.menu(p).lowercased())" }
            // In Trackpad mode the click of a half that is not mapped is the trackpad's (O7d): a left click, a right click with two fingers on the pad.
            if mapping.isTrackpadClick(control.id) { words = "\(control.label) sends: \(TouchSettings.trackpadClickTooltip)" }
            words += " (as the controller sends it; a click with your finger on the \(half.word) half)."
            if let setting = touch.setting { words += " Needs \"\(setting)\" on in \(description.vendorApp ?? "the controller's own app")." }
            label.tooltip = words
        }
        return label
    }
}

// MARK: The Touch label and its menu (O7d)

extension ListedMappingModel {
    /// The touch settings of the active profile (the standard ones while the mapping carries none).
    var touchSettings: TouchSettings { mapping.touch ?? .standard }

    /// The active profile of this controller's view of the library (its Default, made in memory, while it owns none).
    var activeProfile: Profile { profiles.active(id: activeProfileID) }

    /// The Touch label: its name and the mode as a symbol (⌖ Trackpad, ▭ PlayStation touchpad, ⊘ Off), the words in the tooltip. It is never "remapped":
    /// the mode is a setting of the profile, not a pick.
    func touchLabel(for control: ControlLayout.Control) -> RemapLabel {
        let mode = touchSettings.mode
        var label = RemapLabel(label: "\(control.label) \(mode.symbol)", id: control.id, mapping: ControlMapping(), mode: isRemapping ? .mapping : .live, kind: control.kind,
                               names: names)
        label.tooltip = "\(control.label): \(mode.name) (\(mode.tooltipWords))."
        return label
    }

    /// A pick of the Touch menu: saved into the active profile (the engine applies it at once). A mode or setting equal to the standard one clears the
    /// stored field, so a profile that went back to Trackpad is the profile it was.
    /// Choosing Trackpad is the deliberate act that makes GDHub send mouse events: while macOS has not been told it may, the pick asks it now (the
    /// presenter does; never at launch), as a key pick does.
    func touchPickAsksPermission(_ choice: TouchChoice) -> Bool { choice == .mode(.trackpad) && !keysNeedNoPermission }

    func setTouch(_ choice: TouchChoice) {
        guard !displayOnly, description.touchLayout != nil else { return }
        learnHint = nil
        _ = editProfiles { file in
            let active = self.activeID(in: file)
            guard let profile = file.profile(id: active) else { return false }
            return file.setTouch(choice.applied(to: profile.touchSettings), for: active)
        }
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
