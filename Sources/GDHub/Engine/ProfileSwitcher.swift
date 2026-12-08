import Foundation

/// The "editing" level of docs/plans/app-profiles-plan.md, P5: the app says over the link that Mapping mode, a learn, Edit layout or a Developer
/// run is open, and the engine switches nothing while any connection holds it. It is bound to the connection (`ConnectionScopedState`): when the
/// app quits or crashes, its level ends with the connection.
final class EditingLevel: EditingLevelSetting, DeveloperRunSetting, @unchecked Sendable {
    static let scopeKey = "editing"
    /// The key the level is held under on a connection's scope: another level of the same kind (the Developer run's, O7d) has its own.
    private let key: String
    init(key: String = EditingLevel.scopeKey) { self.key = key }
    private let holders = Locked(Set<ObjectIdentifier>())
    /// Called (on whichever queue changed it) with the new state when the level goes on or off.
    var onChange: (@Sendable (Bool) -> Void)?
    private let observers = Locked<[@Sendable (Bool) -> Void]>([])

    /// Another listener for the same change (the keys and mouse poster sends nothing while the level is set). Called on whichever queue changed it.
    func addObserver(_ body: @escaping @Sendable (Bool) -> Void) { observers.update { $0.append(body) } }

    /// True while any connection holds the level.
    var isSet: Bool { !holders.get().isEmpty }

    func setEditing(_ on: Bool, context: EngineCallContext) {
        set(on, scope: context.scope)
    }

    func set(_ on: Bool, scope: ConnectionScopedState) {
        let id = ObjectIdentifier(scope)
        if on {
            change { $0.insert(id) }
            scope.hold(key) { [weak self] in self?.change { $0.remove(id) } }
        } else {
            scope.drop(key)
            change { $0.remove(id) }
        }
    }

    private func change(_ body: (inout Set<ObjectIdentifier>) -> Void) {
        let (before, after) = holders.update { set -> (Bool, Bool) in
            let b = !set.isEmpty
            body(&set)
            return (b, !set.isEmpty)
        }
        if before != after {
            onChange?(after)
            for o in observers.get() { o(after) }
        }
    }
}

/// Switching profiles in the engine (docs/plans/app-profiles-plan.md, "P5"): Profile's short press, Profile + G1...G5, and the app in front.
/// The decisions are `ProfileSwitching`'s; this holds the engine's memory (which app is in front, which list it entered) and does the one thing a
/// switch does: `EngineProfiles.select`, which writes `state/profiles-state.json` and nothing else, and says "changed" so the mapping the pad
/// uses, the bar's colour and the status follow.
///
/// Everything runs on its own serial queue, off the pad's: `ControllerFrameEdges` says "Profile pressed" on the pad's queue and the call lands
/// here. While the editing level is set, key presses are dropped and a change of the app in front waits (it is acted on when the level clears).
/// The app in front is never GDHub itself (`FrontAppWatcher` does not report it), so a key press while GDHub is in front acts on the app that was
/// in front before.
final class ProfileSwitcher: @unchecked Sendable {
    private let profiles: EngineProfiles
    private let queue: DispatchQueue
    let editing: EditingLevel
    // queue-confined
    private var frontApp: FrontApp?
    /// Whether a list was entered yet, and which (`Bucket.appKey`; nil is the list of every other app).
    private var hasEntered = false
    private var enteredKey: String?

    init(profiles: EngineProfiles, queue: DispatchQueue, editing: EditingLevel = EditingLevel()) {
        self.profiles = profiles
        self.queue = queue
        self.editing = editing
        // An observer, not `onChange`: one editing level serves the Envision's switcher and every other controller's (the app's Mapping mode on any
        // page holds it), so more than one switcher listens to it.
        editing.addObserver { [weak self] on in
            guard !on else { return }
            self?.queue.async { self?.enterFrontList() }               // what waited while editing
        }
        // Developer mode's rows 22-24: a test set begun starts the lists again (the first profile of the app in front's list of the set); a set
        // ended leaves the owner's profile as it was put back (nothing is entered again, so a profile the owner chose by hand stays).
        profiles.onTestSetChange = { [weak self] began in
            self?.queue.async {
                guard let self else { return }
                if began {
                    self.hasEntered = false
                    self.enterFrontList()
                } else {
                    self.hasEntered = self.frontApp != nil
                    self.enteredKey = self.frontApp != nil ? self.currentList().appKey : nil
                }
            }
        }
    }

    /// The app's editing level stops a switch, except while a test set is held: the Developer run that holds it is the editing level, and it is
    /// the very thing that has to switch (rows 22-24 are Developer-mode templates).
    private var blocked: Bool { editing.isSet && !profiles.testSetHeld }

    /// The app in front is now `app` (any thread).
    func frontAppChanged(_ app: FrontApp) {
        queue.async { [self] in
            frontApp = app
            enterFrontList()
        }
    }

    /// Profile was pressed and let go with no G key between: the next profile of the app in front (any thread).
    func profileStep() {
        queue.async { [self] in
            guard !blocked else { return }
            let list = currentList()
            guard let id = ProfileSwitching.next(after: profiles.activeProfile.id, in: list.profiles) else { return }
            switchTo(id, in: list)
        }
    }

    /// Profile + G`position` (1...5): that place in the app in front's list; an empty place does nothing (any thread).
    func profileJump(position: Int) {
        queue.async { [self] in
            guard !blocked else { return }
            let list = currentList()
            guard let id = ProfileSwitching.profile(atPosition: position, in: list.profiles) else { return }
            switchTo(id, in: list)
        }
    }

    /// The app asked for profile `id` (the chip's menu, "Edit mapping"): switches now, whatever the editing level, and remembers it as the one last used in the
    /// app in front's list when the profile is in that list (any thread; `ProfileSelecting`).
    func select(profileID id: String) {
        queue.async { [self] in
            guard profiles.profilesFile.profile(id: id) != nil else { return }
            let list = currentList()
            hasEntered = true
            enteredKey = list.appKey                                 // the list stays the one entered, so leaving the editing level does not undo the pick
            let listed = list.profiles.contains(id)
            profiles.select(id: id, appKey: listed ? list.appKey : nil, other: listed && list.appKey == nil)
        }
    }

    /// Waits until everything asked so far has run (tests).
    func waitUntilIdle() { queue.sync {} }

    // MARK: On `queue`

    private func currentList() -> ProfileSwitching.Bucket {
        ProfileSwitching.bucket(for: frontApp, in: profiles.profilesFile)
    }

    private func switchTo(_ id: String, in list: ProfileSwitching.Bucket) {
        hasEntered = true
        enteredKey = list.appKey
        profiles.select(id: id, appKey: list.appKey, other: list.appKey == nil)
    }

    /// The front app is in another list than the one last entered: start on the profile that list gives (the one last used there, else its
    /// first). The same list again changes nothing: a profile chosen by hand stays while the owner moves between apps that share it.
    private func enterFrontList() {
        guard !blocked, frontApp != nil else { return }
        let list = currentList()
        if hasEntered, enteredKey == list.appKey { return }
        hasEntered = true
        enteredKey = list.appKey
        guard let id = ProfileSwitching.entering(list, lastUsed: profiles.lastUsed, lastOther: profiles.lastOther) else { return }
        profiles.select(id: id, appKey: list.appKey, other: list.appKey == nil)
    }
}

extension ProfileSwitcher: ProfileSelecting {
    /// Refuses an id the engine does not know (a stale menu); the switch itself runs on the switcher's queue.
    func selectProfile(id: String) -> String? {
        guard profiles.knows(id: id) else { return "no such profile" }
        select(profileID: id)
        return nil
    }
}
