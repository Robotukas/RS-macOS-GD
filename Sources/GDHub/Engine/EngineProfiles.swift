import Foundation
import os

/// The engine's end of the profiles (docs/plans/app-profiles-plan.md, "P4: the profiles and the composer"): it holds the mapping file's learned
/// bindings, the profiles file and the active profile in one `ProfileComposer`, watches both files, and says "changed" with the mapping to drive
/// and the active profile whenever either moves. It keeps the active profile's id in `state/profiles-state.json`, with the profile last used in
/// each app that has a list of its own (`select`, from `ProfileSwitcher`). A switch writes no file but that one.
///
/// With no profiles file yet (the app has not run since profiles arrived) the engine composes from the mapping file's own `outputs`, as a "Default"
/// made in memory (`ProfilesFile.migrated`): the mapping it drives is today's, unchanged. The app makes the file.
///
/// Any thread may ask what is in force; the watchers deliver on `queue`, which is never the pad's queue.
final class EngineProfiles: @unchecked Sendable {
    /// The id of the "Default" made in memory while there is no profiles file.
    static let inMemoryDefaultID = "default"

    private static let log = Logger(subsystem: GDHubID.subsystem, category: "engine")

    private let mappingStore: MappingStore
    private let profilesStore: ProfilesStore
    private let stateStore: ProfilesStateStore
    private let queue: DispatchQueue
    private let debounce: TimeInterval
    private let box: Locked<ProfileComposer>
    private let hasFile: Locked<Bool>
    private let announced = Locked<(mapping: ControlMapping, profile: ProfileReadout)?>(nil)
    private let savedState: Locked<ProfilesState>
    private let markerStore: TestSetMarkerStore
    /// A test set is held (Developer mode's rows 22-24): what the owner had, to be put back. Changed only under `holdLock`.
    private var held: HeldOwnerState?
    private let holdLock = NSLock()
    /// True while a set is held; read by `persist` (inside `savedState`'s lock), so it is a lock of its own.
    private let testActive = Locked(false)
    private var mappingWatcher: MappingWatcher?
    private var profilesWatcher: ProfilesWatcher?

    /// Called on whichever queue noticed (the watchers' `queue`, or the caller of `start()`) when the mapping to drive or the active profile is not
    /// what it was last said to be, and once from `start()`. The first argument is the composed mapping without the hold's composition; the
    /// engine applies `composed(holdEngaged:)` itself.
    var onChange: ((_ composed: ControlMapping, _ profile: ProfileReadout) -> Void)?

    /// Called (after `onChange`'s own announcement) when a test set begins (true) or ends (false); the switcher starts its lists again.
    var onTestSetChange: (@Sendable (Bool) -> Void)?

    /// What the owner had while a test set is held: the profiles as the composer had them (kept up to date when the owner's file changes
    /// meanwhile), the active profile, whether there was a file, and the state.
    private struct HeldOwnerState {
        var profiles: ProfilesFile
        var activeID: String?
        var hadFile: Bool
        var state: ProfilesState
    }

    /// - Parameter shared: the mapping file as the engine read it at launch (its learned bindings are what count here).
    init(shared: ControlMapping, mapping: MappingStore = .envisionPro, profiles: ProfilesStore = .envisionPro,
         state: ProfilesStateStore = .standard, marker: TestSetMarkerStore = .standard, queue: DispatchQueue, debounce: TimeInterval = 0.05) {
        mappingStore = mapping
        profilesStore = profiles
        stateStore = state
        markerStore = marker
        self.queue = queue
        self.debounce = debounce
        let loaded = profiles.load()
        // A test set that was held when the last engine died: its marker holds the state as the owner had it. It goes back first, so nothing below
        // reads a test profile.
        if let left = marker.load() {
            Self.log.notice("a test profile set was left held by an engine that stopped; the profiles state is put back")
            state.save(left.state)
            marker.remove()
        }
        let saved = state.load()
        hasFile = Locked(loaded != nil)
        savedState = Locked(saved)
        box = Locked(ProfileComposer(shared: shared, profiles: loaded ?? ProfilesFile.migrated(from: shared, id: Self.inMemoryDefaultID),
                                     activeID: saved.active))
    }

    /// The mapping the engine drives: the shared bindings with the active profile's outputs, and, while the hold is engaged, the paddles and SAX
    /// keys composed.
    func composed(holdEngaged: Bool) -> ControlMapping { box.get().composed(holdEngaged: holdEngaged) }

    /// The mapping another controller drives (docs/plans/omega-plan.md §4, V3-Q2): that device's own bindings under that device's own Default
    /// profile, whose outputs are the bindings' own. Profiles belong to the controller they were made for, so the Envision's active profile
    /// (and the hold's composition) never act on it. The engine reads and writes no file of that device in O3; `bindings` come from its
    /// description (`ControlMapping.default` for the Omega).
    func composed(bindings: ControlMapping) -> ControlMapping {
        ProfileComposer.compose(shared: bindings, profile: Profile(id: "device-default", name: "Default", outputs: bindings.outputs))
    }

    /// The active profile: id, name, colour.
    var activeProfile: ProfileReadout { box.get().active.readout }

    /// The profiles file as the engine has it (the one made in memory while there is none).
    var profilesFile: ProfilesFile { box.get().profiles }

    /// The profile last used in each app with a list of its own, by `ProfileApp.key`.
    var lastUsed: [String: String] { savedState.get().lastUsed }

    /// The profile last used in the apps with no list of their own.
    var lastOther: String? { savedState.get().lastOther }

    /// Whether profile `id` is known. One that is not is looked for in the file once more first: the app writes a new profile and asks for it at
    /// once, before the file watcher has told the engine (2026-12-02 15:30: "profile not switched: no such profile" for a profile just made, while
    /// the app said it was in use). Not while a test set is held: the owner's file is not what is composed from then. Any queue but the pad's.
    func knows(id: String) -> Bool {
        if box.get().profiles.profile(id: id) != nil { return true }
        guard !testSetHeld, let file = profilesStore.load(), file.profile(id: id) != nil else { return false }
        hasFile.update { $0 = true }
        box.update { $0.profiles = file }
        announce()
        return true
    }

    /// Switches to profile `id` (`ProfileSwitcher`'s one call): the composer's active id, and `state/profiles-state.json` with `id` as the one last
    /// used in the app `appKey` names, or, with `other`, in the apps with no list of their own (neither: nothing is remembered). Writes no other
    /// file. Does nothing while there is no profiles file (the in-memory Default is the only profile) or when `id` names none. Says "changed"
    /// through `onChange` as any change does. Any queue but the pad's.
    func select(id: String, appKey: String?, other: Bool = false) {
        guard hasFile.get() else { return }
        var known = false
        box.update { c in
            guard c.profiles.profile(id: id) != nil else { return }
            known = true
            c.activeID = id
        }
        guard known else { return }
        persist { s in
            s.active = id
            if let appKey { s.lastUsed[appKey] = id } else if other { s.lastOther = id }
        }
        announce()
    }

    /// Starts both watchers and says what is in force (`onChange`, once). Call after `onChange` is set.
    func start() {
        let composer = box.get()
        let m = MappingWatcher(store: mappingStore, initial: composer.shared, queue: queue, debounce: debounce) { [weak self] shared in
            self?.box.update { $0.shared = shared }
            self?.announce()
        }
        let p = ProfilesWatcher(store: profilesStore, initial: hasFile.get() ? composer.profiles : nil, queue: queue, debounce: debounce) { [weak self] file in
            guard let self else { return }
            // While a test set is held the owner's file is not what is composed from; a change to it waits for the end of the run.
            if self.keepForTheEnd(file) { return }
            self.hasFile.update { $0 = true }
            self.box.update { $0.profiles = file }
            self.announce()
        }
        m.start()
        p.start()
        mappingWatcher = m
        profilesWatcher = p
        announce()
    }

    func stop() {
        mappingWatcher?.stop(); mappingWatcher = nil
        profilesWatcher?.stop(); profilesWatcher = nil
    }

    /// Changes the state and writes the file when it differs (under one lock, so two queues never lose each other's update).
    private func persist(_ change: (inout ProfilesState) -> Void) {
        savedState.update { saved in
            var next = saved
            change(&next)
            guard next != saved else { return }
            saved = next
            if !testActive.get() { stateStore.save(next) }               // a test set's choices are never written to the owner's state file
        }
    }

    // MARK: The test set

    /// True while a test set is held.
    var testSetHeld: Bool { testActive.get() }

    /// Developer mode's rows 22-24: composes from `TestProfileSet` until `endTestSet()`. The owner's profiles, active profile and state are copied
    /// first (the state into the marker file, before anything changes), the owner's profiles file is never written, and the state file is not
    /// written while the set is held. Begun again while held, the set is replaced (the owner's copy stays the first one). Returns nil when it
    /// began, else why not. Any queue but the pad's.
    func beginTestSet(app bundleID: String?) -> String? {
        holdLock.lock()
        let file = TestProfileSet.file(app: bundleID)
        let first = file.otherApps.first
        if held == nil {
            let composer = box.get()
            let owner = HeldOwnerState(profiles: composer.profiles, activeID: composer.activeID, hadFile: hasFile.get(), state: savedState.get())
            markerStore.save(TestSetMarkerStore.Marker(state: owner.state, hadProfilesFile: owner.hadFile))
            held = owner
        }
        testActive.update { $0 = true }
        hasFile.update { $0 = true }
        box.update { $0.profiles = file; $0.activeID = first }
        savedState.update { $0 = ProfilesState(active: first) }          // in memory only: `persist` writes nothing while the set is held
        holdLock.unlock()
        Self.log.notice("test profile set begun (\(bundleID ?? "no app", privacy: .public)); the owner's profiles are kept aside")
        announce()
        onTestSetChange?(true)
        return nil
    }

    /// Puts the owner's profiles, active profile and state back, removes the marker and says what is in force again. Does nothing when no set is
    /// held. Any queue but the pad's.
    func endTestSet() {
        holdLock.lock()
        guard let owner = held else { holdLock.unlock(); return }
        held = nil
        box.update { $0.profiles = owner.profiles; $0.activeID = owner.activeID }
        hasFile.update { $0 = owner.hadFile }
        savedState.update { $0 = owner.state }
        testActive.update { $0 = false }
        if stateStore.load() != owner.state { stateStore.save(owner.state) }
        markerStore.remove()
        holdLock.unlock()
        Self.log.notice("test profile set ended; the owner's profiles are back")
        announce()
        onTestSetChange?(false)
    }

    /// While a set is held: keeps the owner's file for the end and returns true. False when none is held.
    private func keepForTheEnd(_ file: ProfilesFile) -> Bool {
        holdLock.lock(); defer { holdLock.unlock() }
        guard held != nil else { return false }
        held?.profiles = file
        held?.hadFile = true
        return true
    }

    /// Writes the state file when the active profile is not the one it names (only once there is a profiles file: an in-memory Default is
    /// nobody's choice), and tells `onChange` when what is in force differs from what it was last told.
    private func announce() {
        let composer = box.get()
        let profile = composer.active.readout
        let composed = composer.composed()
        if hasFile.get() {
            let id = composer.resolvedActiveID
            persist { $0.active = id }
        }
        let changed = announced.update { last -> Bool in
            if let last, last.mapping == composed, last.profile == profile { return false }
            last = (composed, profile)
            return true
        }
        if changed { onChange?(composed, profile) }
    }
}

extension EngineProfiles: TestProfileSetting {
    static let testSetScopeKey = "testProfiles"

    /// The link's command: the set is held for the connection (it ends when the connection does), or given back now.
    func setTestProfiles(on: Bool, app: String?, context: EngineCallContext) -> String? {
        if on {
            if let why = beginTestSet(app: app) { return why }
            context.scope.hold(Self.testSetScopeKey) { [weak self] in self?.endTestSet() }
        } else {
            context.scope.drop(Self.testSetScopeKey)
            endTestSet()
        }
        return nil
    }
}
