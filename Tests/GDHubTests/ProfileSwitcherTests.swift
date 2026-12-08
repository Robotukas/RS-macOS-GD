import XCTest
@testable import GDHub

/// P5: switching in the engine (`ProfileSwitcher` over a real `EngineProfiles` in a throw-away folder): the short press, Profile + G, the app in
/// front, what is remembered per app, the editing level, and that a switch writes the state file and nothing else. Nothing here touches the
/// owner's data folder.
final class ProfileSwitcherTests: XCTestCase {
    private var dir: URL!
    private var mappingStore: MappingStore!
    private var profilesStore: ProfilesStore!
    private var stateURL: URL!
    private var profiles: EngineProfiles!
    private var switcher: ProfileSwitcher!
    private let queue = DispatchQueue(label: "test.switcher.watch")
    private let switchQueue = DispatchQueue(label: "test.switcher.switch")
    private let lock = NSLock()
    private var announced: [ProfileReadout] = []

    private let game = FrontApp(bundleID: "com.example.game", path: "/Applications/Game.app", name: "Game")
    private let other = FrontApp(bundleID: "com.example.sim", path: "/Applications/Sim.app", name: "Sim")
    private let browser = FrontApp(bundleID: "com.example.browser", path: "/Applications/Browser.app", name: "Browser")
    private let terminal = FrontApp(bundleID: "com.example.term", path: "/Applications/Term.app", name: "Term")

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-switch-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        mappingStore = MappingStore(url: dir.appendingPathComponent("envision-pro-mapping.json"))
        profilesStore = ProfilesStore(besides: mappingStore, files: .envision)
        stateURL = dir.appendingPathComponent(ProfilesState.fileName)
        announced = []
    }

    override func tearDown() {
        profiles?.stop()
        try? FileManager.default.removeItem(at: dir)
    }

    /// Default (A), Blue (B), Red (C), Yellow (D): "Game" has [C, D, B]; "Sim" has just [D]; every other app has [A, B].
    private func setUpProfiles(writeFile: Bool = true) -> ProfilesFile {
        let a = Profile(id: "A", name: "Default", colour: "#00FF00", outputs: [:])
        var b = Profile(id: "B", name: "Blue", colour: "#0000FF"); b.outputs = Profile.normalised(["g1": .pad(.y)])
        let c = Profile(id: "C", name: "Red", colour: "#FF0000")
        let d = Profile(id: "D", name: "Yellow", colour: "#FFFF00")
        let file = ProfilesFile(profiles: [a, b, c, d],
                                apps: [ProfileApp(match: AppMatch(bundleID: "com.example.game", path: nil, name: "Game"), profiles: ["C", "D", "B"]),
                                       ProfileApp(match: AppMatch(bundleID: nil, path: "/Applications/Sim.app", name: "Sim"), profiles: ["D"])],
                                otherApps: ["A", "B"])
        if writeFile { profilesStore.save(file) }
        return file
    }

    private func make(active: String? = nil, lastUsed: [String: String] = [:], lastOther: String? = nil) {
        let stateStore = ProfilesStateStore(url: stateURL)
        if active != nil || !lastUsed.isEmpty { stateStore.save(ProfilesState(active: active, lastUsed: lastUsed, lastOther: lastOther)) }
        profiles = EngineProfiles(shared: .default, device: DeviceRegistry.envisionID, mapping: mappingStore, profiles: profilesStore, state: stateStore, marker: .forDevice(.envision), queue: queue, debounce: 0.03)
        profiles.onChange = { [self] _, p in lock.lock(); announced.append(p); lock.unlock() }
        switcher = ProfileSwitcher(profiles: profiles, queue: switchQueue)
    }

    private var active: String { profiles.activeProfile.id }
    private func settle() { switcher.waitUntilIdle() }
    private func front(_ app: FrontApp) { switcher.frontAppChanged(app); settle() }
    private func state() -> ProfilesState { ProfilesStateStore(url: stateURL).load() }

    // MARK: Short press

    func testAShortPressStepsThroughTheListAndWraps() {
        _ = setUpProfiles(); make()
        front(browser)                                              // other apps: [A, B]
        XCTAssertEqual(active, "A")
        switcher.profileStep(); settle(); XCTAssertEqual(active, "B")
        switcher.profileStep(); settle(); XCTAssertEqual(active, "A", "wraps")
        front(game)                                                 // [C, D, B]: starts on its first
        XCTAssertEqual(active, "C")
        for expected in ["D", "B", "C"] { switcher.profileStep(); settle(); XCTAssertEqual(active, expected) }
    }

    func testAShortPressInAListOfOneDoesNothing() {
        _ = setUpProfiles(); make()
        front(other)
        XCTAssertEqual(active, "D")
        let before = lockedAnnounced()
        switcher.profileStep(); settle()
        XCTAssertEqual(active, "D")
        XCTAssertEqual(lockedAnnounced(), before, "nothing changed, nothing said")
    }

    func testAShortPressWhenTheActiveProfileIsNotInTheListGoesToItsFirst() {
        _ = setUpProfiles(); make(active: "C")                      // C is not in other apps' list; no app seen yet
        switcher.profileStep(); settle()
        XCTAssertEqual(active, "A")
    }

    // MARK: Profile + G

    func testAJumpGoesToThatPositionOfTheAppInFrontAndAnEmptyPositionDoesNothing() {
        _ = setUpProfiles(); make()
        front(game)                                                 // [C, D, B]
        switcher.profileJump(position: 3); settle(); XCTAssertEqual(active, "B")
        switcher.profileJump(position: 2); settle(); XCTAssertEqual(active, "D")
        let before = lockedAnnounced()
        switcher.profileJump(position: 4); settle(); XCTAssertEqual(active, "D", "an empty position does nothing")
        switcher.profileJump(position: 5); settle(); XCTAssertEqual(active, "D")
        XCTAssertEqual(lockedAnnounced(), before)
        front(browser)                                              // [A, B]
        switcher.profileJump(position: 2); settle(); XCTAssertEqual(active, "B")
        switcher.profileJump(position: 3); settle(); XCTAssertEqual(active, "B")
    }

    // MARK: The app in front

    func testAnAppWithItsOwnListGoesToTheProfileLastUsedThereElseItsFirst() {
        _ = setUpProfiles(); make()
        front(game)
        XCTAssertEqual(active, "C", "first visit: its first")
        switcher.profileJump(position: 3); settle()                 // B in the game
        front(browser)
        XCTAssertEqual(active, "A", "any other app, nothing used there yet: its first")
        front(game)
        XCTAssertEqual(active, "B", "back in the game: the one last used there")
        XCTAssertEqual(state().lastUsed, ["com.example.game": "B"])
    }

    func testTheLastUsedProfilesAreRestoredAfterTheEngineRestarts() {
        _ = setUpProfiles()
        make()
        front(game); switcher.profileJump(position: 2); settle()
        XCTAssertEqual(active, "D")
        front(other)
        profiles.stop()
        // A new engine: the state file is all it has.
        make(active: state().active, lastUsed: state().lastUsed)
        front(game)
        XCTAssertEqual(active, "D")
        XCTAssertEqual(state().lastUsed["com.example.game"], "D")
        front(other)                                                // matched by path: it has no bundle id in its entry
        XCTAssertEqual(active, "D")
    }

    func testALastUsedProfileThatLeftTheListIsNotUsed() {
        _ = setUpProfiles(); make(lastUsed: ["com.example.game": "A"])      // A is not in the game's list
        front(game)
        XCTAssertEqual(active, "C")
    }

    /// The owner, 2026-12-02: "It suppsoe to remember last state if app is not assigned".
    func testOtherAppsRememberTheProfileLastUsedInAnyOfThem() {
        _ = setUpProfiles(); make()
        front(browser)
        switcher.profileStep(); settle(); XCTAssertEqual(active, "B")
        XCTAssertEqual(state().lastUsed, [:], "no app with a list of its own was used")
        XCTAssertEqual(state().lastOther, "B")
        front(terminal)                                             // another app with no list: the same list, nothing entered
        XCTAssertEqual(active, "B", "a profile chosen by hand stays while the owner moves between such apps")
        front(game)
        XCTAssertEqual(active, "C")
        front(terminal)
        XCTAssertEqual(active, "B", "back from a game: the one last used, not Default")
    }

    func testOtherAppsKeepTheirProfileAfterTheEngineRestarts() {
        _ = setUpProfiles(); make()
        front(browser); switcher.profileStep(); settle()
        XCTAssertEqual(active, "B")
        profiles.stop()
        make()                                                      // a new engine: the state file is all it has
        XCTAssertEqual(active, "B", "before any app was seen")
        front(terminal)
        XCTAssertEqual(active, "B")
    }

    func testAnUnassignedAppsPickByTheChipIsRememberedButOneOutsideTheListIsNot() {
        _ = setUpProfiles(); make()
        front(browser)
        XCTAssertNil(switcher.selectProfile(id: "B")); settle()
        XCTAssertEqual(state().lastOther, "B")
        XCTAssertNil(switcher.selectProfile(id: "D")); settle()     // Yellow is not in the other apps' list
        XCTAssertEqual(active, "D")
        XCTAssertEqual(state().lastOther, "B")
    }

    func testARememberedProfileThatLeftTheOtherAppsListIsNotUsed() {
        _ = setUpProfiles(); make(active: "C", lastUsed: ["com.example.game": "C"], lastOther: "D")
        front(browser)
        XCTAssertEqual(active, "A")
    }

    func testAnOlderStateFileKeepsItsActiveProfileForTheOtherApps() throws {
        let old = try JSONDecoder().decode(ProfilesState.self, from: Data(#"{"schema":1,"active":"B","lastUsed":{}}"#.utf8))
        XCTAssertEqual(old.lastOther, "B")
        let used = try JSONDecoder().decode(ProfilesState.self, from: Data(#"{"schema":1,"active":"C","lastUsed":{"com.example.game":"C"}}"#.utf8))
        XCTAssertNil(used.lastOther, "the active profile may be the game's")
    }

    /// 2026-12-02 15:30: the app made a profile, said "in use now", and the engine, whose file watcher had not fired yet, refused it.
    func testAProfileMadeAMomentAgoIsFoundInTheFileAndSwitchedTo() {
        var file = setUpProfiles(); make()
        profiles.start()
        front(browser)
        file.profiles.append(Profile(id: "E", name: "WoW", colour: "#0000FF"))
        file.otherApps.append("E")
        profilesStore.save(file)
        XCTAssertNil(switcher.selectProfile(id: "E"), "asked for before the watcher could say the file changed"); settle()
        XCTAssertEqual(active, "E")
        XCTAssertEqual(state().lastOther, "E")
        XCTAssertEqual(switcher.selectProfile(id: "NOPE"), "no such profile")
    }

    func testTheFirstAppSeenSetsTheProfileEvenWhenTheSavedOneIsAnother() {
        _ = setUpProfiles(); make(active: "D")
        front(browser)
        XCTAssertEqual(active, "A")
    }

    func testAMatchingAppIsFoundByPathWhenItsEntryHasNoBundleId() {
        _ = setUpProfiles(); make()
        front(other)
        XCTAssertEqual(active, "D")
        XCTAssertEqual(state().lastUsed, ["/Applications/Sim.app": "D"], "the state's key is the entry's bundle id, else its path")
    }

    func testSwitchingChangesTheMappingTheEngineDrivesAndSaysWhatIsActive() {
        _ = setUpProfiles(); make()
        profiles.start()
        let first = lockedAnnounced().count
        front(browser); switcher.profileStep(); settle()            // B: Blue, g1 -> Y
        XCTAssertEqual(profiles.composed(holdEngaged: false).effectiveOutput("g1"), .pad(.y))
        XCTAssertEqual(profiles.activeProfile, ProfileReadout(id: "B", name: "Blue", colour: "#0000FF"))
        XCTAssertGreaterThan(lockedAnnounced().count, first)
        XCTAssertEqual(lockedAnnounced().last?.colour, "#0000FF", "the bar's colour follows through the same call")
    }

    func testWithNoProfilesFileNothingSwitchesAndNothingIsWritten() {
        make()                                                      // the in-memory Default only
        front(game); switcher.profileStep(); switcher.profileJump(position: 2); settle()
        XCTAssertEqual(active, EngineProfiles.inMemoryDefaultID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path))
    }

    // MARK: Editing

    func testNothingSwitchesWhileTheEditingLevelIsSetAndTheFrontAppWaits() {
        _ = setUpProfiles(); make()
        front(browser)
        let scope = ConnectionScopedState()
        switcher.editing.set(true, scope: scope)
        XCTAssertTrue(switcher.editing.isSet)
        switcher.profileStep(); switcher.profileJump(position: 2); settle()
        XCTAssertEqual(active, "A", "key presses are dropped")
        front(game)                                                 // the owner goes to the game while editing
        XCTAssertEqual(active, "A", "the front-app switch waits")
        switcher.editing.set(false, scope: scope)
        settle()
        XCTAssertEqual(active, "C", "and is made when the level clears")
        switcher.profileStep(); settle()
        XCTAssertEqual(active, "D")
    }

    func testTheLevelClearsWhenTheConnectionEnds() {
        _ = setUpProfiles(); make()
        front(game)
        let scope = ConnectionScopedState()
        switcher.editing.set(true, scope: scope)
        switcher.profileStep(); settle()
        XCTAssertEqual(active, "C")
        scope.invalidate()                                          // the app quit or crashed
        XCTAssertFalse(switcher.editing.isSet)
        settle()
        switcher.profileStep(); settle()
        XCTAssertEqual(active, "D")
    }

    func testTwoConnectionsHoldTheLevelTogether() {
        let level = EditingLevel()
        let seen = Locked<[Bool]>([])
        level.onChange = { on in seen.update { $0.append(on) } }
        let a = ConnectionScopedState(), b = ConnectionScopedState()
        level.set(true, scope: a); level.set(true, scope: b); level.set(true, scope: b)
        XCTAssertEqual(seen.get(), [true])
        a.invalidate()
        XCTAssertTrue(level.isSet, "the other connection still holds it")
        level.set(false, scope: b)
        XCTAssertFalse(level.isSet)
        XCTAssertEqual(seen.get(), [true, false])
        level.set(false, scope: b)
        XCTAssertEqual(seen.get(), [true, false], "once")
    }

    func testALevelSetAfterTheConnectionEndedHoldsNothing() {
        let level = EditingLevel()
        let scope = ConnectionScopedState()
        scope.invalidate()
        level.set(true, scope: scope)                               // a command that was in flight while the app quit
        XCTAssertFalse(level.isSet)
    }

    // MARK: A switch writes the state file and nothing else

    func testASwitchWritesOnlyTheStateFile() throws {
        _ = setUpProfiles()
        var shared = ControlMapping.default
        shared.setOutput(.pad(.x), for: "g5")
        mappingStore.save(shared)
        make()
        profiles.start()
        func snapshot() throws -> [String: Data] {
            var out: [String: Data] = [:]
            let root = dir.resolvingSymlinksInPath()
            let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
            while let url = e?.nextObject() as? URL {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                out[String(url.resolvingSymlinksInPath().path.dropFirst(root.path.count))] = try Data(contentsOf: url)
            }
            return out
        }
        let before = try snapshot()
        let mappingBytes = before.first { $0.key.hasSuffix("envision-pro-mapping.json") }?.value
        XCTAssertNotNil(mappingBytes)
        front(game); switcher.profileJump(position: 2); switcher.profileStep(); front(browser); front(game)
        settle()
        Thread.sleep(forTimeInterval: 0.2)                           // a watcher that wrote anything would have by now
        let after = try snapshot()
        let changed = Set(after.keys).symmetricDifference(Set(before.keys)).union(after.filter { before[$0.key] != $0.value }.keys)
        XCTAssertEqual(changed, ["/" + ProfilesState.fileName], "only the state file: \(changed)")
        XCTAssertFalse(after.keys.contains { $0.contains("profile-backups") }, "no backup is pushed out by a switch")
        XCTAssertEqual(state().active, active)
    }

    private func lockedAnnounced() -> [ProfileReadout] { lock.lock(); defer { lock.unlock() }; return announced }
}
