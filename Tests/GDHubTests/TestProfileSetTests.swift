import XCTest
@testable import GDHub

/// Developer mode's test set of profiles (docs/plans/app-profiles-plan.md, "Templates": "Test profiles never touch the owner's files for good"):
/// the set itself, what the engine does while it is held (composes from it, writes neither the owner's profiles file nor its state file), that
/// everything is put back at the run's end, with the run's connection and, after a crash, at the engine's next start, and the link command that
/// asks for it. Everything lives in a throw-away folder; nothing here touches the real data folder.
@MainActor
final class TestProfileSetTests: XCTestCase {
    private var dir: URL!
    private var mappingStore: MappingStore!
    private var profilesStore: ProfilesStore!
    private var stateURL: URL!
    private var markerURL: URL!
    private var profiles: EngineProfiles!
    private var switcher: ProfileSwitcher!
    private let queue = DispatchQueue(label: "test.testset.watch")
    private let switchQueue = DispatchQueue(label: "test.testset.switch")
    private let lock = NSLock()
    private var announced: [ProfileReadout] = []

    private let finder = FrontApp(bundleID: "com.apple.finder", path: "/System/Library/CoreServices/Finder.app", name: "Finder")
    private let browser = FrontApp(bundleID: "com.example.browser", path: "/Applications/Browser.app", name: "Browser")

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-testset-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        mappingStore = MappingStore(url: dir.appendingPathComponent("envision-pro-mapping.json"))
        profilesStore = ProfilesStore(besides: mappingStore, files: .envision)
        stateURL = dir.appendingPathComponent(ProfilesState.fileName)
        markerURL = dir.appendingPathComponent(TestSetMarkerStore.fileName)
        announced = []
    }

    override func tearDown() {
        profiles?.stop()
        try? FileManager.default.removeItem(at: dir)
    }

    /// The owner's own profiles: Default (A) and Racing (B, G1 sends Y), Racing used by "Game".
    private func ownerFile() -> ProfilesFile {
        let a = Profile(id: "A", name: "Default", colour: "#00FF00")
        let b = Profile(id: "B", name: "Racing", colour: "#FFFF00", outputs: ["g1": .pad(.y)])
        return ProfilesFile(profiles: [a, b],
                            apps: [ProfileApp(match: AppMatch(bundleID: "com.example.game", path: nil, name: "Game"), profiles: ["B"])],
                            otherApps: ["A"])
    }

    private func make(file: ProfilesFile? = nil, state: ProfilesState? = nil, withMarkerAlready: TestSetMarkerStore.Marker? = nil) {
        if let file { profilesStore.save(file) }
        let stateStore = ProfilesStateStore(url: stateURL)
        if let state { stateStore.save(state) }
        let marker = TestSetMarkerStore(url: markerURL)
        if let withMarkerAlready { marker.save(withMarkerAlready) }
        profiles = EngineProfiles(shared: .default, device: DeviceRegistry.envisionID, mapping: mappingStore, profiles: profilesStore, state: stateStore, marker: marker,
                                  queue: queue, debounce: 0.03)
        profiles.onChange = { [self] _, p in lock.lock(); announced.append(p); lock.unlock() }
        switcher = ProfileSwitcher(profiles: profiles, queue: switchQueue)
    }

    private var active: String { profiles.activeProfile.id }
    private func bytes(_ url: URL) -> Data? { try? Data(contentsOf: url) }
    private func state() -> ProfilesState { ProfilesStateStore(url: stateURL).load() }
    private func settle() { switcher.waitUntilIdle() }

    // MARK: The set

    func testTheSetIsRedBlueWhiteAndBSendsAInBlueOnly() {
        let set = TestProfileSet.profiles
        XCTAssertEqual(set.map(\.name), ["Test Red", "Test Blue", "Test White"])
        XCTAssertEqual(set.map(\.colour), ["#FF0000", "#0000FF", "#FFFFFF"])
        XCTAssertEqual(set.map(\.outputs.count), [0, 1, 0])
        XCTAssertEqual(set[1].outputs["b"], .pad(.a), "B sends A in Blue")
        XCTAssertTrue(set.allSatisfy { $0.id.hasPrefix(TestProfileSet.idPrefix) })
        XCTAssertNil(set.first { $0.id == TestProfileSet.red }?.folder)
        let plain = TestProfileSet.file()
        XCTAssertEqual(plain.otherApps, [TestProfileSet.red, TestProfileSet.blue, TestProfileSet.white])
        XCTAssertEqual(plain.apps, [])
    }

    func testTheSetBoundToAnAppGivesThatAppItsOwnList() {
        let bound = TestProfileSet.file(app: "com.apple.finder")
        XCTAssertEqual(bound.otherApps, [TestProfileSet.red])
        XCTAssertEqual(bound.apps.count, 1)
        XCTAssertEqual(bound.apps[0].match.bundleID, "com.apple.finder")
        XCTAssertEqual(bound.apps[0].profiles, [TestProfileSet.blue, TestProfileSet.white])
        XCTAssertEqual(ProfileSwitching.bucket(for: finder, in: bound).profiles, [TestProfileSet.blue, TestProfileSet.white])
        XCTAssertEqual(ProfileSwitching.bucket(for: browser, in: bound).profiles, [TestProfileSet.red])
        XCTAssertEqual(TestProfileSet.file(app: "").apps, [], "an empty bundle id is no app")
    }

    // MARK: Holding it

    func testWhileHeldTheEngineComposesFromTheSetAndTheOwnersFilesAreNotWritten() throws {
        let owner = ownerFile()
        make(file: owner, state: ProfilesState(active: "B", lastUsed: ["com.example.game": "B"]))
        profiles.start()
        let fileBefore = try XCTUnwrap(bytes(profilesStore.url)), stateBefore = try XCTUnwrap(bytes(stateURL))
        XCTAssertEqual(active, "B")
        XCTAssertEqual(profiles.composed(holdEngaged: false).effectiveOutput("g1"), .pad(.y))

        XCTAssertNil(profiles.beginTestSet(app: nil))
        XCTAssertTrue(profiles.testSetHeld)
        XCTAssertEqual(active, TestProfileSet.red, "the first profile of the set is in force")
        XCTAssertEqual(profiles.activeProfile.colour, "#FF0000")
        XCTAssertEqual(profiles.profilesFile, TestProfileSet.file())
        XCTAssertEqual(profiles.composed(holdEngaged: false).effectiveOutput("g1"), ControlMapping.default.effectiveOutput("g1"),
                       "the owner's G1 remap is not in the set")
        XCTAssertEqual(try XCTUnwrap(bytes(profilesStore.url)), fileBefore, "the owner's profiles file is never written")
        XCTAssertEqual(try XCTUnwrap(bytes(stateURL)), stateBefore, "nor is the state file")
        XCTAssertTrue(TestSetMarkerStore(url: markerURL).exists, "the marker is left")
        XCTAssertEqual(TestSetMarkerStore(url: markerURL).load()?.state, ProfilesState(active: "B", lastUsed: ["com.example.game": "B"]),
                       "with a copy of the state as the owner had it")
    }

    func testSwitchingInsideTheSetWritesNothingOfTheOwners() throws {
        make(file: ownerFile(), state: ProfilesState(active: "A"))
        profiles.start()
        let stateBefore = try XCTUnwrap(bytes(stateURL)), fileBefore = try XCTUnwrap(bytes(profilesStore.url))
        _ = profiles.beginTestSet(app: nil)
        profiles.select(id: TestProfileSet.blue, appKey: nil)
        XCTAssertEqual(active, TestProfileSet.blue)
        XCTAssertEqual(profiles.composed(holdEngaged: false).effectiveOutput("b"), .pad(.a), "B sends A in Blue")
        profiles.select(id: TestProfileSet.white, appKey: "com.apple.finder")
        XCTAssertEqual(active, TestProfileSet.white)
        XCTAssertEqual(profiles.lastUsed["com.apple.finder"], TestProfileSet.white, "remembered inside the set, in memory")
        XCTAssertEqual(try XCTUnwrap(bytes(stateURL)), stateBefore)
        XCTAssertEqual(try XCTUnwrap(bytes(profilesStore.url)), fileBefore)
        XCTAssertFalse(TestProfileSet.isNamedBy(state()))
    }

    func testTheEndPutsBackTheProfilesTheActiveOneAndTheStateAndRemovesTheMarker() throws {
        let owner = ownerFile()
        make(file: owner, state: ProfilesState(active: "B", lastUsed: ["com.example.game": "B"]))
        profiles.start()
        let composedBefore = profiles.composed(holdEngaged: false)
        _ = profiles.beginTestSet(app: "com.apple.finder")
        profiles.select(id: TestProfileSet.white, appKey: nil)
        profiles.endTestSet()
        XCTAssertFalse(profiles.testSetHeld)
        XCTAssertEqual(active, "B")
        XCTAssertEqual(profiles.profilesFile, owner)
        XCTAssertEqual(profiles.composed(holdEngaged: false), composedBefore)
        XCTAssertEqual(profiles.lastUsed, ["com.example.game": "B"])
        XCTAssertEqual(state(), ProfilesState(active: "B", lastUsed: ["com.example.game": "B"]))
        XCTAssertFalse(TestSetMarkerStore(url: markerURL).exists)
        XCTAssertEqual(lastAnnounced()?.id, "B", "the bar's colour follows: the end is announced")
        profiles.endTestSet()                                       // twice is harmless
        XCTAssertEqual(active, "B")
    }

    func testAnOwnersEditDuringTheRunIsKeptForTheEnd() throws {
        make(file: ownerFile(), state: ProfilesState(active: "A"))
        profiles.start()
        _ = profiles.beginTestSet(app: nil)
        var edited = ownerFile()
        edited.profiles.append(Profile(id: "C", name: "New one", colour: "#FF00FF"))
        profilesStore.save(edited)
        Thread.sleep(forTimeInterval: 0.4)                          // the watcher's debounce and its look
        XCTAssertEqual(profiles.profilesFile, TestProfileSet.file(), "not composed from while the set is held")
        profiles.endTestSet()
        let end = Date().addingTimeInterval(3)                      // the watcher may still be on its way when the run ends
        while Date() < end, profiles.profilesFile.profiles.count < 3 { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertEqual(profiles.profilesFile.profiles.map(\.id), ["A", "B", "C"], "the owner's edit is there after the run")
    }

    func testNoProfilesFileAtAllComesBackAsTheInMemoryDefault() throws {
        make()
        profiles.start()
        let before = profiles.composed(holdEngaged: false)
        XCTAssertEqual(active, EngineProfiles.inMemoryDefaultID)
        _ = profiles.beginTestSet(app: nil)
        XCTAssertEqual(active, TestProfileSet.red, "a switch works inside the set although the owner has no file yet")
        profiles.select(id: TestProfileSet.blue, appKey: nil)
        XCTAssertEqual(active, TestProfileSet.blue)
        profiles.endTestSet()
        XCTAssertEqual(active, EngineProfiles.inMemoryDefaultID)
        XCTAssertEqual(profiles.composed(holdEngaged: false), before)
        XCTAssertFalse(profilesStore.exists, "no profiles file was made")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path), "no state file was made")
        profiles.select(id: "anything", appKey: nil)                // still no file: nothing to switch (as before)
        XCTAssertEqual(active, EngineProfiles.inMemoryDefaultID)
    }

    func testBeginningAgainReplacesTheSetAndKeepsTheFirstCopyOfTheOwners() throws {
        let owner = ownerFile()
        make(file: owner, state: ProfilesState(active: "B"))
        profiles.start()
        _ = profiles.beginTestSet(app: nil)
        _ = profiles.beginTestSet(app: "com.apple.finder")
        XCTAssertEqual(profiles.profilesFile, TestProfileSet.file(app: "com.apple.finder"))
        XCTAssertEqual(TestSetMarkerStore(url: markerURL).load()?.state, ProfilesState(active: "B", lastOther: "B"), "the copy is of the owner's, not of the first set")
        profiles.endTestSet()
        XCTAssertEqual(profiles.profilesFile, owner)
        XCTAssertEqual(active, "B")
    }

    // MARK: After a crash

    func testAfterACrashTheNextStartPutsTheStateBackAndRemovesTheMarker() throws {
        let owner = ownerFile()
        let ownersState = ProfilesState(active: "B", lastUsed: ["com.example.game": "B"])
        // What a dead engine left: the marker, and a state file that names a test profile (it should not, but must be put right if it does).
        let marker = TestSetMarkerStore.Marker(state: ownersState, hadProfilesFile: true)
        make(file: owner, state: ProfilesState(active: TestProfileSet.blue, lastUsed: ["com.apple.finder": TestProfileSet.white]),
             withMarkerAlready: marker)
        XCTAssertFalse(TestSetMarkerStore(url: markerURL).exists, "the marker is gone")
        XCTAssertEqual(state(), ownersState)
        XCTAssertFalse(TestProfileSet.isNamedBy(state()))
        XCTAssertEqual(active, "B")
        profiles.start()
        XCTAssertEqual(profiles.profilesFile, owner)
        XCTAssertFalse(profiles.testSetHeld)
    }

    func testAMarkerThatCannotBeReadChangesNothing() throws {
        try FileManager.default.createDirectory(at: markerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: markerURL)
        make(file: ownerFile(), state: ProfilesState(active: "A"))
        XCTAssertEqual(state(), ProfilesState(active: "A", lastOther: "A"))
        XCTAssertEqual(active, "A")
    }

    func testAStartWithNoMarkerLeavesTheStateAlone() throws {
        make(file: ownerFile(), state: ProfilesState(active: "B"))
        profiles.start()
        let before = try XCTUnwrap(bytes(stateURL))
        XCTAssertEqual(try XCTUnwrap(bytes(stateURL)), before)
        XCTAssertEqual(active, "B")
    }

    // MARK: Switching inside the set

    func testTheEditingLevelDoesNotStopTheSwitchesOfARunThatHoldsTheSet() {
        make(file: ownerFile(), state: ProfilesState(active: "A"))
        profiles.start()
        let scope = ConnectionScopedState()
        switcher.editing.set(true, scope: scope)                    // Developer mode is open: the app says "editing"
        switcher.frontAppChanged(browser); settle()
        switcher.profileStep(); settle()
        XCTAssertEqual(active, "A", "without a test set the editing level stops a switch, as before")

        _ = profiles.beginTestSet(app: nil); settle()
        XCTAssertEqual(active, TestProfileSet.red)
        for expected in [TestProfileSet.blue, TestProfileSet.white, TestProfileSet.red] {
            switcher.profileStep(); settle()
            XCTAssertEqual(active, expected, "short presses step and wrap")
        }
        switcher.profileJump(position: 3); settle()
        XCTAssertEqual(active, TestProfileSet.white)
        switcher.profileJump(position: 2); settle()
        XCTAssertEqual(active, TestProfileSet.blue)
        switcher.profileJump(position: 4); settle()
        XCTAssertEqual(active, TestProfileSet.blue, "a place with no profile does nothing")

        profiles.endTestSet(); settle()
        XCTAssertEqual(active, "A", "the owner's profile is back")
        switcher.profileStep(); settle()
        XCTAssertEqual(active, "A", "and the editing level stops switches again")
    }

    func testTheSetBoundToFinderFollowsTheAppInFront() {
        make(file: ownerFile(), state: ProfilesState(active: "A"))
        profiles.start()
        switcher.frontAppChanged(browser); settle()
        _ = profiles.beginTestSet(app: "com.apple.finder"); settle()
        XCTAssertEqual(active, TestProfileSet.red, "the browser is not Finder")
        switcher.frontAppChanged(finder); settle()
        XCTAssertEqual(active, TestProfileSet.blue, "Finder has its own list: Blue first")
        XCTAssertEqual(profiles.composed(holdEngaged: false).effectiveOutput("b"), .pad(.a))
        switcher.profileStep(); settle()
        XCTAssertEqual(active, TestProfileSet.white)
        switcher.frontAppChanged(browser); settle()
        XCTAssertEqual(active, TestProfileSet.red)
        switcher.frontAppChanged(finder); settle()
        XCTAssertEqual(active, TestProfileSet.white, "last used there")
        profiles.endTestSet(); settle()
        XCTAssertEqual(active, "A", "the owner's profile is back, and nothing is entered again")
    }

    func testTheSetBeginsOnTheFirstProfileOfTheAppAlreadyInFront() {
        make(file: ownerFile(), state: ProfilesState(active: "A"))
        profiles.start()
        switcher.frontAppChanged(finder); settle()
        _ = profiles.beginTestSet(app: "com.apple.finder"); settle()
        XCTAssertEqual(active, TestProfileSet.blue)
    }

    // MARK: The link

    private let hostQueue = DispatchQueue(label: "test.testset.host")
    private let linkQueue = DispatchQueue(label: "test.testset.link")
    private let clock = FakeIPCClock()
    private let instance = EngineInstanceID(pid: 100, startedAtMs: 1000)
    private var launchd: FakeLaunchd!
    private var link: EngineLink!
    private var remote: EngineControllerRemote!

    private func connect(setting: TestProfileSetting?, path: String = GDHubID.appExecutablePath) {
        let host = EngineLinkHost(instance: instance, handler: EngineControllerHandler(status: { EngineControllerStatus() }, testProfiles: setting),
                                  clock: clock, queue: hostQueue)
        launchd = FakeLaunchd(host: host, peer: EnginePeer(pid: 7, executablePath: path))
        link = EngineLink(makeTransport: { [launchd] in launchd!.makeTransport() }, clock: clock, queue: linkQueue)
        remote = EngineControllerRemote(link: link)
        link.start()
        drain([linkQueue, hostQueue])
    }

    private func ask(on: Bool, app: String? = nil) -> (ok: Bool, why: String?) {
        let out = Locked<(Bool, String?)?>(nil)
        remote.setTestProfiles(on: on, app: app) { ok, why in out.update { $0 = (ok, why) } }
        drain([linkQueue, hostQueue, linkQueue])
        return out.get().map { (ok: $0.0, why: $0.1) } ?? (ok: false, why: "no completion")
    }

    func testTheCommandReachesTheEngineAndTheSetEndsWithTheConnection() {
        make(file: ownerFile(), state: ProfilesState(active: "B"))
        profiles.start()
        connect(setting: profiles)
        XCTAssertTrue(ask(on: true).ok)
        XCTAssertTrue(profiles.testSetHeld)
        XCTAssertEqual(active, TestProfileSet.red)
        XCTAssertTrue(ask(on: false).ok)
        XCTAssertFalse(profiles.testSetHeld)
        XCTAssertEqual(active, "B")
        XCTAssertTrue(ask(on: true, app: "com.apple.finder").ok)
        XCTAssertEqual(profiles.profilesFile, TestProfileSet.file(app: "com.apple.finder"))
        link.stop(); drain([linkQueue, hostQueue])                  // the app quit
        XCTAssertFalse(profiles.testSetHeld, "the set ends with the connection")
        XCTAssertEqual(active, "B")
        XCTAssertFalse(TestSetMarkerStore(url: markerURL).exists)
    }

    func testACopyThatMayNotChangeTheControllerCannotHoldTheSet() {
        make(file: ownerFile(), state: ProfilesState(active: "B"))
        profiles.start()
        connect(setting: profiles, path: "/tmp/build/GDHub.app/Contents/MacOS/GDHub")
        let r = ask(on: true)
        XCTAssertFalse(r.ok)
        XCTAssertTrue(r.why?.contains("not allowed") == true, r.why ?? "")
        XCTAssertFalse(profiles.testSetHeld)
    }

    func testAnEngineWithNoSwitchingSaysSo() {
        connect(setting: nil)
        let r = ask(on: true)
        XCTAssertFalse(r.ok)
        XCTAssertEqual(r.why, "this engine does not switch profiles")
    }

    func testTheCommandSurvivesTheWireIsAReadAndTheProtocolVersionIsUnchanged() throws {
        for c in [EngineCommand.setTestProfiles(on: true, app: nil), .setTestProfiles(on: true, app: "com.apple.finder"), .setTestProfiles(on: false, app: nil)] {
            XCTAssertEqual(try EngineIPC.decode(EngineCommand.self, from: try EngineIPC.encode(c)), c)
            XCTAssertEqual(c.kind, .read)
            XCTAssertEqual(c.replyDeadline, EngineIPC.readDeadline)
        }
        XCTAssertEqual(EngineIPC.version, 1, "an older app and an older engine still say hello to each other")
    }

    // MARK: Helpers

    private func lastAnnounced() -> ProfileReadout? { lock.lock(); defer { lock.unlock() }; return announced.last }
}
