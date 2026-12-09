import XCTest
@testable import GDHub

/// O5a of docs/plans/omega-plan.md §4 and §5, V3-Q2 and V3-Q8: the engine applies the Omega's own profiles. One library file, an `EngineProfiles` for
/// each controller over it: each sees only its own profiles, has its own active profile and state file, and follows the game in front through its own
/// switcher. With no Omega profile in the file everything is exactly O3a: the Omega runs its factory mapping and the engine writes nothing of it.
/// A throw-away folder; nothing here touches the owner's data folder.
final class OmegaProfilesEngineTests: XCTestCase {
    private var root: URL!
    private var library: ProfilesStore!
    private let envisionFiles = DeviceFiles.envision
    private let omegaFiles = DeviceFiles.device("omega")
    private let queue = DispatchQueue(label: "test.omega-profiles.watch")
    private let lock = NSLock()
    private var engines: [EngineProfiles] = []
    private var heard: [String: [ProfileReadout]] = [:]

    private let game = FrontApp(bundleID: "com.example.game", path: nil, name: "Game")
    private let other = FrontApp(bundleID: "com.example.browser", path: nil, name: "Browser")

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-omegaprof-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        library = ProfilesStore(url: envisionFiles.inFolder(root).profilesURL)
        engines = []
        heard = [:]
    }

    override func tearDown() {
        engines.forEach { $0.stop() }
        try? FileManager.default.removeItem(at: root)
    }

    /// Every file under the folder, relative.
    private func filesOnDisk() -> [String] {
        var out: [String] = []
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        while let u = e?.nextObject() as? URL {
            if (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                out.append("/" + (u.path.components(separatedBy: root.lastPathComponent + "/").last ?? u.path))      // the enumerator lists resolved paths
            }
        }
        return out.sorted()
    }

    private func make(_ id: String, shared: ControlMapping = .default, startWatch: Bool = true) -> EngineProfiles {
        let files = DeviceFiles.device(id).inFolder(root)
        let store = MappingStore(url: files.mappingURL)
        let e = EngineProfiles(shared: shared, device: id, mapping: store, profiles: library, state: ProfilesStateStore(url: files.profilesStateURL),
                               marker: TestSetMarkerStore(url: files.profilesTestSetURL), watchesMapping: id == DeviceRegistry.envisionID,
                               queue: queue, debounce: 0.03)
        e.onChange = { [self] _, p in lock.lock(); heard[id, default: []].append(p); lock.unlock() }
        engines.append(e)
        if startWatch { e.start() }
        return e
    }

    private func said(_ id: String) -> [ProfileReadout] { lock.lock(); defer { lock.unlock() }; return heard[id] ?? [] }

    private func waitFor(_ what: String, timeout: TimeInterval = 3, _ condition: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if condition() { return }; Thread.sleep(forTimeInterval: 0.02) }
        XCTFail("timed out: \(what)")
    }

    /// The Envision's Default (E1: G1 sends Y), Racing (E2); the Omega's Default (O1: G1 sends D-pad up), Racing (O2: G3 sends B). The game lists [E2, O2, E1, O1].
    private func library2() -> ProfilesFile {
        let e1 = Profile(id: "E1", name: "Default", outputs: ["g1": .pad(.y)])
        let e2 = Profile(id: "E2", name: "Racing", colour: "#FF8000", outputs: ["g2": .pad(.x)])
        let o1 = Profile(id: "O1", name: "Omega Default", outputs: ["g1": .pad(.dpad_up)], device: "omega")
        let o2 = Profile(id: "O2", name: "Omega Racing", colour: "#0000FF", outputs: ["g3": .pad(.b)], device: "omega")
        return ProfilesFile(profiles: [e1, o1, e2, o2],
                            apps: [ProfileApp(match: AppMatch(bundleID: "com.example.game", path: nil, name: "Game"), profiles: ["E2", "O2", "E1", "O1"])],
                            otherApps: ["E1", "O1"])
    }

    // MARK: Learned keys hold in every profile

    /// The owner, 2026-12-09: "make sure you don't ask to learn buttons for every new profile". The engine's learned controls belong to the controller,
    /// not to a profile: a profile made after the keys were learned (the app writes it, then asks for it) composes with every learned control's frame
    /// button, so a paddle works there at once, with nothing learned again.
    func testLearnedControlsKeepTheirButtonsInAProfileMadeAfterwards() {
        library.save(ProfilesFile(profiles: [Profile(id: "O1", name: "Omega Default", device: "omega")], otherApps: ["O1"]))
        let omega = make("omega")
        let buttons = ["paddle_outer_left": 20, "paddle_outer_right": 21, "sax_left": 24]
        omega.setKeyControls(ownButtons: buttons, extra: [])
        XCTAssertEqual(omega.composed().ownButtons, buttons)
        var file = library.load()!
        file.profiles.append(Profile(id: "O9", name: "Brand new", device: "omega"))
        library.save(file)
        XCTAssertTrue(omega.knows(id: "O9"), "the new profile is found in the file at once")
        omega.select(id: "O9", appKey: nil, other: true)
        XCTAssertEqual(omega.activeProfile.id, "O9")
        XCTAssertEqual(omega.composed().ownButtons, buttons, "the new profile knows every learned control")
    }

    // MARK: With no Omega profile everything is O3a

    func testWithNoOmegaProfileTheOmegaRunsItsFactoryMappingAndNothingOfItsIsWritten() {
        var env = Profile(id: "E1", name: "Default", outputs: ["g1": .pad(.y)])
        env.colour = "#00FF00"
        library.save(ProfilesFile(profiles: [env], otherApps: ["E1"]))
        let before = filesOnDisk()
        let libraryBytes = try? Data(contentsOf: library.url)
        let omega = make("omega")
        let envision = make(DeviceRegistry.envisionID, shared: .default)
        XCTAssertEqual(omega.composed(), .default, "its Default is its factory mapping, as a whole")
        XCTAssertEqual(omega.composed(), omega.composed(bindings: .default), "exactly what O3a composed")
        XCTAssertEqual(omega.activeProfile.name, "Default")
        XCTAssertEqual(omega.activeProfile.colour, "#00FF00")
        XCTAssertNotEqual(envision.composed(holdEngaged: false), .default, "the Envision's own profile is in force there")
        XCTAssertEqual(envision.composed(holdEngaged: false).outputs["g1"], .pad(.y))
        // A switch has nowhere to go: nothing is written, no `devices/` folder is made.
        omega.select(id: "O1", appKey: nil)
        omega.select(id: "E1", appKey: nil)
        XCTAssertEqual(omega.activeProfile.name, "Default")
        waitFor("the watchers are up") { !said("omega").isEmpty }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(filesOnDisk().filter { $0.hasPrefix("/devices") }, [], "nothing of the Omega's was written")
        XCTAssertEqual(try? Data(contentsOf: library.url), libraryBytes, "the library is as it was")
        XCTAssertEqual(Set(filesOnDisk()).subtracting(before), ["/state/profiles-state.json"], "only the Envision's own state: it has its own profile")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("devices").path))
    }

    func testTheOmegaWithAMissingLibraryAlsoRunsItsFactoryMapping() {
        let omega = make("omega")
        XCTAssertEqual(omega.composed(), .default)
        XCTAssertTrue(filesOnDisk().isEmpty)
    }

    // MARK: Each controller composes its own active profile

    func testTheEngineComposesTheOmegasActiveProfileOverItsOwnBindingsAndTheEnvisionsStaysItsOwn() {
        library.save(library2())
        let omega = make("omega")
        let envision = make(DeviceRegistry.envisionID)
        XCTAssertEqual(omega.activeProfile.id, "O1", "its own Default: the first of its otherApps")
        XCTAssertEqual(envision.activeProfile.id, "E1")
        let o = omega.composed()
        XCTAssertEqual(o.outputs, ["g1": .pad(.dpad_up)], "the Omega's profile on its bindings")
        XCTAssertEqual(o.buttons, ControlMapping.default.buttons)
        XCTAssertEqual(envision.composed(holdEngaged: false).outputs, ["g1": .pad(.y)], "the Envision's profile is never the Omega's")
        XCTAssertEqual(omega.profilesFile.profiles.map(\.id), ["O1", "O2"])
        XCTAssertEqual(envision.profilesFile.profiles.map(\.id), ["E1", "E2"])
        XCTAssertNil(omega.profilesFile.profile(id: "E1"))
        XCTAssertFalse(omega.knows(id: "E1"), "the Envision's profile is no profile of the Omega's")
        XCTAssertTrue(omega.knows(id: "O2"))
        XCTAssertFalse(envision.knows(id: "O2"))
    }

    func testEachControllerHasItsOwnActiveProfileAndItsOwnStateFile() {
        library.save(library2())
        let omega = make("omega")
        let envision = make(DeviceRegistry.envisionID)
        omega.select(id: "O2", appKey: nil)
        XCTAssertEqual(omega.activeProfile.id, "O2")
        XCTAssertEqual(envision.activeProfile.id, "E1", "the Envision's profile did not move")
        envision.select(id: "E2", appKey: nil)
        XCTAssertEqual(envision.activeProfile.id, "E2")
        XCTAssertEqual(omega.activeProfile.id, "O2")
        let omegaState = ProfilesStateStore(url: omegaFiles.inFolder(root).profilesStateURL).load()
        let envisionState = ProfilesStateStore(url: envisionFiles.inFolder(root).profilesStateURL).load()
        XCTAssertEqual(omegaState.active, "O2")
        XCTAssertEqual(envisionState.active, "E2")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("devices/omega/state/profiles-state.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("state/profiles-state.json").path))
        // A new engine for each starts where it left off.
        let omega2 = make("omega", startWatch: false)
        XCTAssertEqual(omega2.activeProfile.id, "O2")
        XCTAssertEqual(omega2.composed().outputs, ["g3": .pad(.b)])
    }

    func testAChangeToTheLibraryReachesTheOmegaWhenItsOwnProfilesChangeAndNeverWhenOnlyTheEnvisionsDid() {
        library.save(library2())
        let omega = make("omega")
        let envision = make(DeviceRegistry.envisionID)
        waitFor("both announce") { !said("omega").isEmpty && !said(DeviceRegistry.envisionID).isEmpty }
        var changedMappings: [ControlMapping] = []
        omega.onChange = { [self] m, p in lock.lock(); changedMappings.append(m); heard["omega", default: []].append(p); lock.unlock() }
        let omegaBefore = said("omega").count

        // The Envision's profile changes: the Omega hears nothing.
        var lib = library2()
        XCTAssertTrue(lib.setOutputs(["g1": .pad(.x)], for: "E1"))
        library.save(lib)
        waitFor("the Envision follows") { envision.composed(holdEngaged: false).outputs["g1"] == .pad(.x) }
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(said("omega").count, omegaBefore, "an Envision profile changed: nothing for the Omega")
        lock.lock(); XCTAssertTrue(changedMappings.isEmpty); lock.unlock()

        // The Omega's own profile changes: its mapping follows, the Envision's does not move.
        let envisionBefore = envision.composed(holdEngaged: false)
        XCTAssertTrue(lib.setOutputs(["g1": .pad(.dpad_left), "g4": .pad(.a)], for: "O1"))
        library.save(lib)
        waitFor("the Omega follows") { omega.composed().outputs["g4"] == .pad(.a) }
        XCTAssertEqual(omega.composed().outputs["g1"], .pad(.dpad_left))
        XCTAssertEqual(envision.composed(holdEngaged: false), envisionBefore)
    }

    func testTheFirstProfileTheOwnerMakesForTheOmegaTakesTheOmegaOverFromItsFactoryDefault() {
        var envisionOnly = library2()
        envisionOnly.profiles.removeAll { $0.device == "omega" }
        envisionOnly = ProfilesFile(profiles: envisionOnly.profiles, otherApps: ["E1"])
        library.save(envisionOnly)
        let omega = make("omega")
        XCTAssertEqual(omega.composed(), .default)
        waitFor("announced") { !said("omega").isEmpty }
        // The owner makes one (the app writes the library with the Omega's profile in it).
        library.save(library2())
        waitFor("the Omega's profile is in force") { omega.activeProfile.id == "O1" }
        XCTAssertEqual(omega.composed().outputs, ["g1": .pad(.dpad_up)])
        // And is removed again: back to its factory mapping.
        library.save(envisionOnly)
        waitFor("back to the factory mapping") { omega.composed() == .default }
        XCTAssertEqual(omega.activeProfile.name, "Default")
    }

    // MARK: Front-app switching per controller

    func testTheGameInFrontSelectsEachControllersOwnProfileForThatGame() {
        library.save(library2())
        let omega = make("omega")
        let envision = make(DeviceRegistry.envisionID)
        let omegaSwitcher = ProfileSwitcher(profiles: omega, queue: DispatchQueue(label: "test.omega-switch"))
        let envisionSwitcher = ProfileSwitcher(profiles: envision, queue: DispatchQueue(label: "test.envision-switch"))
        func front(_ app: FrontApp) {
            envisionSwitcher.frontAppChanged(app); omegaSwitcher.frontAppChanged(app)
            envisionSwitcher.waitUntilIdle(); omegaSwitcher.waitUntilIdle()
        }
        front(other)
        XCTAssertEqual(envision.activeProfile.id, "E1")
        XCTAssertEqual(omega.activeProfile.id, "O1")
        front(game)                                          // the game's list is [E2, O2, E1, O1]: each controller's own first
        XCTAssertEqual(envision.activeProfile.id, "E2", "the Envision starts on its first profile in the game's list")
        XCTAssertEqual(omega.activeProfile.id, "O2", "the Omega starts on its own first")
        omegaSwitcher.profileStep(); omegaSwitcher.waitUntilIdle()
        XCTAssertEqual(omega.activeProfile.id, "O1", "the Omega's list is [O2, O1]")
        XCTAssertEqual(envision.activeProfile.id, "E2", "the Envision's is not moved by the Omega's step")
        omegaSwitcher.profileJump(position: 1); omegaSwitcher.waitUntilIdle()
        XCTAssertEqual(omega.activeProfile.id, "O2")
        omegaSwitcher.profileJump(position: 3); omegaSwitcher.waitUntilIdle()
        XCTAssertEqual(omega.activeProfile.id, "O2", "the Omega has two profiles for the game: position 3 is empty")
        front(other)                                         // any other app: each controller's own Default
        XCTAssertEqual(envision.activeProfile.id, "E1")
        XCTAssertEqual(omega.activeProfile.id, "O1")
        front(game)                                          // back in the game: the one last used there, per controller
        XCTAssertEqual(omega.activeProfile.id, "O2")
        XCTAssertEqual(envision.activeProfile.id, "E2")
        let omegaState = ProfilesStateStore(url: omegaFiles.inFolder(root).profilesStateURL).load()
        XCTAssertEqual(omegaState.lastUsed, ["com.example.game": "O2"])
        XCTAssertEqual(ProfilesStateStore(url: envisionFiles.inFolder(root).profilesStateURL).load().lastUsed, ["com.example.game": "E2"])
    }

    func testAControllerWithNoProfileOfItsOwnIsNeverSwitchedByTheGameInFront() {
        var lib = library2()
        lib.profiles.removeAll { $0.device == "omega" }
        library.save(ProfilesFile(profiles: lib.profiles, apps: [ProfileApp(match: AppMatch(bundleID: "com.example.game", path: nil, name: "Game"), profiles: ["E2", "E1"])],
                                  otherApps: ["E1"]))
        let omega = make("omega")
        let omegaSwitcher = ProfileSwitcher(profiles: omega, queue: DispatchQueue(label: "test.omega-switch2"))
        omegaSwitcher.frontAppChanged(game); omegaSwitcher.waitUntilIdle()
        XCTAssertEqual(omega.composed(), .default)
        XCTAssertEqual(omega.activeProfile.name, "Default")
        XCTAssertTrue(filesOnDisk().contains("/envision-pro-profiles.json"))
        XCTAssertFalse(filesOnDisk().contains { $0.hasPrefix("/devices/") }, "no file of the Omega's")
    }

    // MARK: The wiring in the engine (source scan: EngineService is the real engine and cannot be built in a test)

    func testTheEngineServiceWiresTheOmegasOwnProfilesAndTheirSwitcher() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GDHub/Engine/EngineService.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("EngineProfiles(shared: omegaStore.load(), device: omegaPlan.id"), "the Omega's own view of the library")
        XCTAssertTrue(text.contains("profiles: .envisionPro"), "the one library")
        XCTAssertTrue(text.contains("state: .forDevice(omegaFiles)"), "its own state file")
        XCTAssertTrue(text.contains("watchesMapping: true"), "O7 adds the watching of devices/omega/mapping.json (the watcher makes the folder)")
        XCTAssertTrue(text.contains("return self.omegaProfiles?.composed() ?? self.omega?.mapping ?? .default"), "the arbiter hands the pad the Omega's active profile")
        XCTAssertTrue(text.contains("self?.omegaSwitcher?.frontAppChanged(app)"), "the game in front picks the Omega's profile")
        XCTAssertFalse(text.contains("profiles.composed(bindings:"), "O3a's factory-only composition is gone from the engine")
        XCTAssertTrue(text.contains("device: DeviceRegistry.envisionID, mapping: store, profiles: .envisionPro"), "the Envision's own is as it was, named")
    }
}
