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
    /// The controller's drawing as it is now: what the menus and the labels read. Follows the device's layout (`adoptLayout`).
    private(set) var layout: ControlLayout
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
    /// The Button Shifter layer the Layer chip chose (0: Base), what the labels show and the menus edit in Mapping (docs/plans/omega-plan.md, O7e).
    @Published private(set) var viewLayer = 0
    /// The Button Shifters the engine's mirror says are held, in the order they went down (Live view shows the layer of the last one).
    @Published private(set) var heldShifters: [String] = []
    /// The zone editor of a TrackPad Shifter, while it is open (docs/plans/omega-plan.md, O7f): it fills the drawing's place on the page.
    @Published var zoneEditor: TrackpadZoneEditor?
    /// A copy that does not own the engine changes nothing.
    var displayOnly = false
    /// Developer mode is open on this page (it is exclusive with Mapping, as on the Envision's).
    private(set) var developerOn = false

    // "Learn its key…"
    /// The control whose key is being waited for (Mapping mode, mirror up), nil when none.
    @Published private(set) var learning: String?
    /// The words on the hint line about Learn: what it waits for, or what became of it. Cleared by Mapping ending, a pick, or the next Learn.
    @Published var learnHint: String?
    /// The engine's mirror of this controller is subscribed (the app sees what the controller sends): Learn can be chosen only then.
    private(set) var mirrorUp = false
    /// How long Learn waits for a key.
    var learnTimeout: TimeInterval = 10
    private var learnTimer: DispatchWorkItem?
    /// "Learn all (guided)" while it walks the learnable groups, else nil; and "Re-learn a control…" while that mode is on (O7i-2; the logic is in
    /// `ListedMappingLearnAll.swift`, which is the only writer of these). Both need Mapping on and end with it.
    @Published var walk: LearnWalk?
    @Published var isRelearning = false
    /// How long the result of a step of Learn all is left to be read before the next control's turn starts.
    var walkPause: TimeInterval = 1
    var walkTimer: DispatchWorkItem?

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
        let plan = LearnedKeyPlan(groups: description.frameGroups, keys: learned)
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

    func adoptExternalProfiles(_ file: ProfilesFile) {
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
        followZoneEditor()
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
    var canBeginRemapping: Bool { description.allowsMapping && !displayOnly && !developerOn && !isEditingProfiles && !layoutEditingOn }
    var mappingSwitchShown: Bool { isRemapping || canBeginRemapping }
    var canBeginProfiles: Bool { description.allowsMapping && !displayOnly && !developerOn && !isEditingProfiles && !layoutEditingOn }

    /// Something is open that must not have its profile switched under it: the engine switches nothing while it is set
    /// (`EngineControllerRemote.setEditing`).
    var editingLevel: Bool { isRemapping || isEditingProfiles || developerOn || layoutEditingOn }

    func developerChanged(on: Bool) {
        developerOn = on
        if on { endRemapping(); endProfiles() }
        objectWillChange.send()
    }

    /// Edit layout is on for this controller's drawing (O7i-3): the page's top row is its bar, and Mapping, Profiles, Learn all and Re-learn (which
    /// begin Mapping) cannot start until it is over. The device only starts it when none of them is on (`ListedDevice.modeGate`), so nothing has to end here.
    private(set) var layoutEditingOn = false

    func layoutEditingChanged(on: Bool) {
        guard on != layoutEditingOn else { return }
        layoutEditingOn = on
        objectWillChange.send()
    }

    // MARK: Picks

    /// A pick on control `id` of the active profile: saved into the profile in the library (the engine applies it at once). A Button Shifter pick
    /// makes the control that shifter (the one that had it loses it); with a Shift layer chosen (Mapping) any other pick is that layer's pick.
    func setOutput(_ output: ControlOutput, for id: String) {
        guard !displayOnly, roles.role(of: id) != nil else { return }
        learnHint = nil
        if let n = output.shifterNumber { assignShifter(n, to: id); return }
        if output == .trackpadShifter { assignTrackpadShifter(to: id); return }
        let own = description.keyControls
        let defaults = description.ownDefaultOutputs
        // The controls that share one key (the touchpad's halves) are one button to the controller: a pick is made for all of them.
        let ids = description.learnableGroup(of: id) ?? [id]
        let layer = editingLayer
        if layer != 0 {
            _ = editProfiles { file in
                let active = self.activeID(in: file)
                guard var layers = file.profile(id: active)?.layers else { return false }
                for c in ids { layers[layer, default: [:]][c] = output }
                return file.setLayers(layers, for: active)
            }
            return
        }
        _ = editProfiles { file in
            let active = self.activeID(in: file)
            guard var outputs = file.profile(id: active)?.outputs else { return false }
            for c in ids { outputs = Self.outputs(applying: output, to: c, in: outputs, ownFunction: own, ownDefaults: defaults) }
            return file.setOutputs(outputs, for: active)
        }
    }

    /// "As the controller sends it": the control has no pick of its own in the active profile. In a Shift layer: "As in Base", the control has no pick
    /// in that layer.
    func resetOutput(for id: String) {
        guard !displayOnly else { return }
        let ids = description.learnableGroup(of: id) ?? [id]
        let layer = editingLayer
        if layer != 0 {
            guard mapping.layerPicks(layer)[id] != nil else { return }
            learnHint = nil
            _ = editProfiles { file in
                let active = self.activeID(in: file)
                guard var layers = file.profile(id: active)?.layers, ids.contains(where: { layers[layer]?[$0] != nil }) else { return false }
                for c in ids { layers[layer]?[c] = nil }
                return file.setLayers(layers, for: active)
            }
            return
        }
        guard mapping.isRemapped(id) else { return }
        learnHint = nil
        _ = editProfiles { file in
            let active = self.activeID(in: file)
            guard var outputs = file.profile(id: active)?.outputs, ids.contains(where: { outputs[$0] != nil }) else { return false }
            for c in ids { outputs[c] = nil }
            return file.setOutputs(outputs, for: active)
        }
    }

    /// Makes control `id` Button Shifter `n` in the active profile: the control that had `n` loses it, and `id` sends nothing in any layer.
    func assignShifter(_ n: Int, to id: String) {
        guard !displayOnly, n >= 1, n <= description.buttonShifters, roles.role(of: id) == .mappable,
              description.ownDefaultOutputs[id] == nil else { return }
        learnHint = nil
        _ = editProfiles { file in file.assignShifter(n, to: id, in: self.activeID(in: file)) }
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

    func activeID(in file: ProfilesFile) -> String {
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
        endZoneEditor()
        isRemapping = false
        viewLayer = 0
        remapMenuControl = nil
        endLearnTools()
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
        if !up { endLearnTools(); cancelLearn(); if !heldShifters.isEmpty { heldShifters = [] } }
        objectWillChange.send()
    }

    func learnName(_ id: String) -> String { roles.learnLabels[id] ?? layout.control(id: id)?.label ?? id }

    /// "Learn its key…" chosen for `id` (RemapHosting): the hint says what to press, and the next key that arrives from the controller's keyboard
    /// channel and no G-key's is the control's (`receive(input:)`), for `learnTimeout` seconds.
    func learnKey(for id: String) {
        guard canLearn, description.learnableGroup(of: id) != nil else { return }
        endLearnAll()                                    // a pick of the menu takes over from a walk (Re-learn stays: it is only a way to click)
        beginLearn(of: id)
    }

    /// The wait for the key of `id` (its group): the walk of Learn all and a click of Re-learn start theirs through here, a pick of the menu through
    /// `learnKey(for:)`.
    func beginLearn(of id: String) {
        guard canLearn, description.learnableGroup(of: id) != nil else { return }
        stopLearnWait()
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
        endLearnAll()                                    // Escape, a zone editor opening, the mirror going: a walk of Learn all ends with the wait
        stopLearnWait()
    }

    /// Ends the wait for a key, if there is one, and clears its hint; the walk of Learn all (if any) is not touched.
    func stopLearnWait() {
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
        walkStepEnded(learned: false)
    }

    /// What the engine's mirror says (`EngineEvent.inputChanges`), while Learn waits: the first thing that counts ends the wait.
    func receive(input entries: [EngineInputEntry]) {
        noteHeld(entries)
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
                finishLearn(KeyLearning.movedText(usage: usage, from: learnName(first), to: name), learned: true)
            } else {
                finishLearn(KeyLearning.learnedText(name, usage: usage), learned: true)
            }
        }
    }

    private func finishLearn(_ words: String, learned: Bool = false) {
        learnTimer?.cancel()
        learnTimer = nil
        learning = nil
        learnHint = words
        walkStepEnded(learned: learned)
    }

    /// The device's layout changed (an edit of its drawing): Mapping mode reads the new one. The roles are worked out again only when a
    /// control's id or label changed (they are made from the labels), not for a move of a label or a zone.
    func adoptLayout(_ new: ControlLayout) {
        func names(_ l: ControlLayout) -> Set<String> { Set(l.controls.map { "\($0.id)\u{1}\($0.label)" }) }
        let renamed = names(new) != names(layout)
        layout = new
        if renamed { roles = ListedControlRoles(description: description, layout: new, learned: learned) }
    }

    /// The keys learned changed (a Learn here, or the file changed): the roles, the buttons the controls are and the mapping shown follow.
    func adoptLearned(_ keys: LearnedKeys) {
        let normalised = keys.normalised(groups: description.learnableGroups)
        guard normalised != learned else { return }
        learned = normalised
        plan = LearnedKeyPlan(groups: description.frameGroups, keys: normalised)
        roles = ListedControlRoles(description: description, layout: layout, learned: normalised)
        showComposed()
    }
}

// MARK: What the menu asks

extension ListedMappingModel: RemapHosting {
    var remapLayout: ControlLayout? { layout }
    var clickOpensMenu: Bool { isRemapping && !displayOnly && !isRelearning }
    var keysNeedNoPermission: Bool { keysAllowed || !(keysPath?.needsPermission ?? true) }

    func setRemapMenuControl(_ id: String?) {
        if remapMenuControl != id { remapMenuControl = id }
    }

    func menuSpecs(for control: ControlLayout.Control, recentKeys: [KeyChord]) -> [RemapMenuItemSpec]? {
        guard let role = roles.role(of: control.id) else { return nil }
        // In a Shift layer the menu is made over the layer's own picks (no pick: "As in Base").
        let layer = editingLayer
        var shown = mapping
        if layer != 0 { shown.outputs = mapping.layerPicks(layer) }
        var menu = ListedRemapMenuModel(control: control, role: role, mapping: shown, names: names, ownFunctionKey: roles.ownFunctionKeys[control.id],
                                        keysAllowed: keysNeedNoPermission, recentKeys: recentKeys)
        menu.layer = layer
        menu.shifters = description.buttonShifters
        menu.shifterOwners = mapping.shifterControls.mapValues { layout.control(id: $0)?.label ?? $0 }
        menu.baseShifter = mapping.shifterNumber(of: control.id)
        menu.trackpadShifters = description.hasTrackpadShifters
        menu.zoneCount = mapping.zoneSet(of: control.id)?.zones.count
        menu.showZonesOnScreen = mapping.zoneSet(of: control.id)?.showOnScreen ?? true
        menu.learnable = description.learnableGroup(of: control.id) != nil
        menu.hasLearnedKey = description.learnableGroup(of: control.id).flatMap { learned.usage(ofGroup: $0) } != nil
        menu.touchHalf = description.touchHalf(of: control.id)?.word
        menu.profileName = activeProfile.name
        menu.touchSetting = description.touchLayout?.setting
        menu.vendorApp = description.vendorApp
        menu.canLearn = canLearn
        return menu.itemSpecs()
    }

    /// What a label or a drawn button shows and says now: Base's picks, or the picks of the Shift layer the chip chose (Mapping) or the held shifter
    /// turned on (Live view).
    func label(for control: ControlLayout.Control) -> RemapLabel {
        let layer = displayedLayer
        guard layer != 0 else { return baseLabel(for: control) }
        return layerLabel(for: control, layer: layer)
    }

    private func baseLabel(for control: ControlLayout.Control) -> RemapLabel {
        if case .touch? = roles.role(of: control.id) { return touchLabel(for: control) }
        var label = RemapLabel(label: control.label, id: control.id, mapping: mapping, mode: isRemapping ? .mapping : .live, kind: control.kind,
                               names: names, ownFunction: roles.ownFunctionKeys)
        if case .note(let note)? = roles.role(of: control.id) { label.tooltip = note.tooltip }
        if let zones = mapping.zoneSet(of: control.id)?.zones.count {
            label.tooltip = "\(control.label): \(RemapLabel.trackpadShifterWords), \(zones == 1 ? "1 zone" : "\(zones) zones"). Hold it and touch the pad's zones; it sends nothing by itself."
        }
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

// MARK: Button Shifter layers (docs/plans/omega-plan.md, O7e; mockup F v2)

extension ListedMappingModel {
    /// One row of the Layer chip's menu.
    struct LayerChoice: Equatable, Identifiable {
        var layer: Int
        var title: String
        var isOn: Bool
        var id: Int { layer }
    }

    /// How a layer is made, said under the chip's rows.
    static let layerChipNote = "A Shift layer is listed once a button is its shifter: in Base, click a button, then Shifter, then Button Shifter 1 to 8."

    /// This controller's description has Button Shifters.
    var hasShifters: Bool { description.buttonShifters > 0 }

    /// The Layer chip is next to the profile chip while Mapping is on, on a controller that has Button Shifters (hidden, not greyed, otherwise).
    var layerChipShown: Bool { hasShifters && isRemapping && !displayOnly }

    /// The layer of the Button Shifter held last (the engine's mirror), 0 while none is held.
    var liveLayer: Int {
        for id in heldShifters.reversed() { if let n = mapping.shifterNumber(of: id) { return n } }
        return 0
    }

    /// The layer whose picks the labels show: in Mapping the one the chip chose, in Live view the one the held shifter turned on. A layer with no
    /// shifter (its shifter was moved or taken away) is not shown: Base is.
    var displayedLayer: Int {
        let n = isRemapping ? viewLayer : liveLayer
        return n != 0 && mapping.shifterControl(n) != nil ? n : 0
    }

    /// The layer a pick is made in: the one shown while Mapping is on, never one in Live view.
    var editingLayer: Int { isRemapping ? displayedLayer : 0 }

    private func labelOfControl(_ id: String) -> String { layout.control(id: id)?.label ?? id }

    /// "Shift 3 · Paddle outer left" for the layer that has that shifter, "Base" for 0.
    func layerTitle(_ layer: Int) -> String {
        guard layer != 0 else { return "Base" }
        guard let id = mapping.shifterControl(layer) else { return "Shift \(layer)" }
        return "Shift \(layer) · \(labelOfControl(id))"
    }

    /// The chip's rows: Base, then only the layers that have a shifter (hidden, not greyed, the rest), in order.
    var layerChoices: [LayerChoice] {
        let shown = displayedLayer
        var out = [LayerChoice(layer: 0, title: "Base", isOn: shown == 0)]
        for n in mapping.activeLayers where n <= description.buttonShifters {
            out.append(LayerChoice(layer: n, title: layerTitle(n), isOn: shown == n))
        }
        return out
    }

    /// The chip's text: "Layer: Base", "Layer: Shift 3".
    var layerChipText: String { displayedLayer == 0 ? "Layer: Base" : "Layer: Shift \(displayedLayer)" }

    /// The line under the toolbar while a Shift layer is shown in Mapping.
    var layerHint: String {
        let n = displayedLayer
        let holder = mapping.shifterControl(n).map(labelOfControl) ?? "its shifter"
        return "Shift \(n): what each button sends while you hold \(holder). Dimmed means as in Base. Click a label to give it a pick in Shift \(n)."
    }

    /// The chip's tooltip, in words.
    var layerChipHelp: String {
        displayedLayer == 0 ? "Layer: Base. The picks of every button when no shifter is held. Click to choose a Shift layer to show and edit."
            : "Layer: \(layerTitle(displayedLayer)). The labels show what each button sends while you hold \(labelOfControl(mapping.shifterControl(displayedLayer) ?? "")); a button with no pick there is dimmed (as in Base)."
    }

    /// The chip chose a layer (Base or one that has a shifter).
    func setViewLayer(_ n: Int) {
        guard n == 0 || mapping.shifterControl(n) != nil, n <= description.buttonShifters, viewLayer != n else { return }
        viewLayer = n
    }

    /// What the mirror says (`EngineEvent.inputChanges`): the Button Shifters that go down join the held list in order, the ones let go leave it.
    func noteHeld(_ entries: [EngineInputEntry]) {
        guard hasShifters else { return }
        var next = heldShifters
        for e in entries {
            guard e.finger == nil, e.usage == nil, !e.control.isEmpty, let down = e.down else { continue }
            guard mapping.shifterNumber(of: e.control) != nil || next.contains(e.control) else { continue }
            if down { if !next.contains(e.control) { next.append(e.control) } } else { next.removeAll { $0 == e.control } }
        }
        if next != heldShifters { heldShifters = next }
    }

    /// The mapping the drawing lights its "linked" controls under: Base, or the layer the held shifter turned on (Live view) or the chip chose.
    var lightingMapping: ControlMapping {
        let layer = displayedLayer
        return layer == 0 ? mapping : mapping.resolved(layer: layer)
    }

    /// A label in Shift layer `layer`: the layer's pick in orange; the layer's own shifter "(held)"; another shifter as in Base (⇧n); a control with no
    /// pick there dimmed ("As in Base"), its tooltip saying what it sends in Base.
    fileprivate func layerLabel(for control: ControlLayout.Control, layer: Int) -> RemapLabel {
        let base = baseLabel(for: control)
        let id = control.id
        switch roles.role(of: id) {
        case .touch?, .note?, nil: return base
        default: break
        }
        let name = "Shift \(layer)"
        if mapping.isTrackpadShifter(id) { return base }                   // a TrackPad Shifter stays one in every layer
        if let n = mapping.shifterNumber(of: id) {
            guard n == layer else { return base }                       // another shifter stays one in every layer
            var l = base
            l.text = "\(control.label) (held)"
            l.suffix = nil
            l.symbolOnly = false
            l.tooltip = "\(control.label): holding it turns \(name) on. It has no pick in \(name)."
            return l
        }
        guard let pick = mapping.layerPicks(layer)[id] else {
            var l = RemapLabel(label: control.label, id: id, mapping: ControlMapping(), mode: .live, kind: control.kind, names: names)
            l.asInBase = true
            let words = base.tooltip.components(separatedBy: " sends: ").dropFirst().joined(separator: " sends: ")
            l.tooltip = "\(control.label) in \(name): as in Base" + (words.isEmpty ? "." : " (\(words)).")
            return l
        }
        var shown = ControlMapping()
        shown.outputs = [id: pick]
        shown.ownDefaults = mapping.ownDefaults
        shown.extraControlIDs = mapping.extraControlIDs
        shown.touch = mapping.touch
        var l = RemapLabel(label: control.label, id: id, mapping: shown, mode: .live, kind: control.kind, names: names, ownFunction: roles.ownFunctionKeys)
        // A stick given "Nothing" in a layer sends the pad's stick there (Base may have given it to the pointer).
        if ControlMapping.stickIDs.contains(id), pick == .nothing {
            l.suffix = RemapLabel.Suffix(text: "→ Stick", style: .remapped)
            l.tooltip = "\(control.label) sends: its stick (as the controller sends it)"
        }
        l.tooltip = l.tooltip.replacingOccurrences(of: "\(control.label) sends:", with: "\(control.label) in \(name) sends:")
        return l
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
