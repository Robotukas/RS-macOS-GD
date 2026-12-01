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
    private var mappingWatcher: MappingWatcher?
    private var profilesWatcher: ProfilesWatcher?

    /// Called on whichever queue noticed (the watchers' `queue`, or the caller of `start()`) when the mapping to drive or the active profile is not
    /// what it was last said to be, and once from `start()`. The first argument is the composed mapping without the hold's composition; the
    /// engine applies `composed(holdEngaged:)` itself.
    var onChange: ((_ composed: ControlMapping, _ profile: ProfileReadout) -> Void)?

    /// - Parameter shared: the mapping file as the engine read it at launch (its learned bindings are what count here).
    init(shared: ControlMapping, mapping: MappingStore = .envisionPro, profiles: ProfilesStore = .envisionPro,
         state: ProfilesStateStore = .standard, queue: DispatchQueue, debounce: TimeInterval = 0.05) {
        mappingStore = mapping
        profilesStore = profiles
        stateStore = state
        self.queue = queue
        self.debounce = debounce
        let loaded = profiles.load()
        let saved = state.load()
        hasFile = Locked(loaded != nil)
        savedState = Locked(saved)
        box = Locked(ProfileComposer(shared: shared, profiles: loaded ?? ProfilesFile.migrated(from: shared, id: Self.inMemoryDefaultID),
                                     activeID: saved.active))
    }

    /// The mapping the engine drives: the shared bindings with the active profile's outputs, and, while the hold is engaged, the paddles and SAX
    /// keys composed.
    func composed(holdEngaged: Bool) -> ControlMapping { box.get().composed(holdEngaged: holdEngaged) }

    /// The active profile: id, name, colour.
    var activeProfile: ProfileReadout { box.get().active.readout }

    /// The profiles file as the engine has it (the one made in memory while there is none).
    var profilesFile: ProfilesFile { box.get().profiles }

    /// The profile last used in each app with a list of its own, by `ProfileApp.key`.
    var lastUsed: [String: String] { savedState.get().lastUsed }

    /// Switches to profile `id` (`ProfileSwitcher`'s one call): the composer's active id, and `state/profiles-state.json` with `id` as the one last
    /// used in the app `appKey` names (nil for any other app: nothing is kept for them). Writes no other file. Does nothing while there is no
    /// profiles file (the in-memory Default is the only profile) or when `id` names none. Says "changed" through `onChange` as any change does.
    /// Any queue but the pad's.
    func select(id: String, appKey: String?) {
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
            if let appKey { s.lastUsed[appKey] = id }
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
            self?.hasFile.update { $0 = true }
            self?.box.update { $0.profiles = file }
            self?.announce()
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
            stateStore.save(next)
        }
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
