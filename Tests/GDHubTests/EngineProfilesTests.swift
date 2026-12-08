import XCTest
@testable import GDHub

/// P4: the engine's end of the profiles (`EngineProfiles`): what it drives with and without a profiles file, how it follows both files, and
/// what it keeps in `state/profiles-state.json`. A throw-away folder and the engine's own watcher mechanism; nothing touches the real folder.
final class EngineProfilesTests: XCTestCase {
    private var dir: URL!
    private var mappingStore: MappingStore!
    private var profilesStore: ProfilesStore!
    private var stateURL: URL!
    private let queue = DispatchQueue(label: "test.engineprofiles")
    private let lock = NSLock()
    private var changes: [(ControlMapping, ProfileReadout)] = []
    private var engine: EngineProfiles?

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-engprof-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        mappingStore = MappingStore(url: dir.appendingPathComponent("envision-pro-mapping.json"))
        profilesStore = ProfilesStore(besides: mappingStore, files: .envision)
        stateURL = dir.appendingPathComponent(ProfilesState.fileName)
        changes = []
    }

    override func tearDown() {
        engine?.stop()
        try? FileManager.default.removeItem(at: dir)
    }

    private func make(shared: ControlMapping) -> EngineProfiles {
        let e = EngineProfiles(shared: shared, device: DeviceRegistry.envisionID, mapping: mappingStore, profiles: profilesStore, state: ProfilesStateStore(url: stateURL),
                               marker: .forDevice(.envision), queue: queue, debounce: 0.03)
        e.onChange = { [self] m, p in lock.lock(); changes.append((m, p)); lock.unlock() }
        engine = e
        return e
    }

    private func count() -> Int { lock.lock(); defer { lock.unlock() }; return changes.count }

    private func waitFor(count n: Int, timeout: TimeInterval = 3) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if count() >= n { return true }; Thread.sleep(forTimeInterval: 0.02) }
        return count() >= n
    }

    private func owner() -> ControlMapping {
        var m = ControlMapping.default
        m.setOutput(.pad(.y), for: "g1")
        m.setOutput(.pad(.dpad_down), for: "paddle_inner_right")
        return m
    }

    func testWithNoProfilesFileTheEngineDrivesTodaysMappingAndWritesNoState() {
        let m = owner()
        let e = make(shared: m)
        XCTAssertEqual(e.composed(holdEngaged: false), m)
        XCTAssertEqual(e.composed(holdEngaged: true), m.composedForHold())
        XCTAssertEqual(e.activeProfile.name, "Default")
        XCTAssertEqual(e.activeProfile.colour, "#00FF00")
        e.start()
        XCTAssertEqual(count(), 1, "start says what is in force, once")
        XCTAssertEqual(changes[0].0, m)
        XCTAssertEqual(changes[0].1.id, EngineProfiles.inMemoryDefaultID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path), "an in-memory Default is nobody's choice")
        XCTAssertFalse(profilesStore.exists, "the engine never writes the profiles file")
    }

    func testWithAProfilesFileItDrivesTheActiveProfileAndKeepsItsIdInTheStateFile() throws {
        let m = owner()
        let file = ProfilesFile.migrated(from: m, id: "A")
        profilesStore.save(file)
        let e = make(shared: m)
        e.start()
        XCTAssertEqual(e.composed(holdEngaged: false), m, "with only Default the mapping is today's, exactly")
        XCTAssertEqual(e.activeProfile, ProfileReadout(id: "A", name: "Default", colour: "#00FF00"))
        XCTAssertEqual(ProfilesStateStore(url: stateURL).load().active, "A")
    }

    func testTheEngineFollowsTheProfilesFileAndTheMappingFile() throws {
        let m = owner()
        profilesStore.save(ProfilesFile.migrated(from: m, id: "A"))
        let e = make(shared: m)
        e.start()
        XCTAssertEqual(count(), 1)

        // An edit of the active profile's outputs (what the app does for a remap).
        var file = try XCTUnwrap(profilesStore.load())
        file.profiles[0].outputs["view"] = .nothing
        profilesStore.save(file)
        XCTAssertTrue(waitFor(count: 2), "the profiles file is watched")
        XCTAssertEqual(changes[1].0.effectiveOutput("view"), .nothing)
        XCTAssertEqual(changes[1].0.buttons, m.buttons, "the shared bindings stay")

        // A learned binding in the mapping file.
        var learned = m
        learned.buttons["x"] = .button(9)
        mappingStore.save(learned)
        XCTAssertTrue(waitFor(count: 3), "the mapping file is watched")
        XCTAssertEqual(changes[2].0.buttons["x"], .button(9))
        XCTAssertEqual(changes[2].0.effectiveOutput("view"), .nothing, "with the profile's outputs still in force")

        // A rename of a profile that is not active changes nothing the engine drives or reports.
        var again = try XCTUnwrap(profilesStore.load())
        again.profiles.append(Profile(id: "B", name: "Racing", colour: "#0000FF"))
        profilesStore.save(again)
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(count(), 3, "another profile added: nothing in force changed")
    }

    func testTheActiveProfileStaysUntilItsFileSaysItIsGoneThenTheDefaultTakesOver() throws {
        let m = owner()
        let a = Profile(id: "A", name: "Default", colour: "#00FF00", outputs: m.outputs)
        let b = Profile(id: "B", name: "Racing", colour: "#0000FF", outputs: ["g1": .pad(.x)])
        profilesStore.save(ProfilesFile(profiles: [a, b], apps: [], otherApps: ["A"]))
        ProfilesStateStore(url: stateURL).save(ProfilesState(active: "B"))      // the engine was on Racing when it last ran
        let e = make(shared: m)
        e.start()
        XCTAssertEqual(e.activeProfile.id, "B", "the state file's choice is kept across a restart")
        XCTAssertEqual(e.composed(holdEngaged: false).effectiveOutput("g1"), .pad(.x))
        XCTAssertEqual(changes[0].1, ProfileReadout(id: "B", name: "Racing", colour: "#0000FF"))

        profilesStore.save(ProfilesFile(profiles: [a], apps: [], otherApps: ["A"]))   // Racing deleted
        XCTAssertTrue(waitFor(count: 2))
        XCTAssertEqual(changes[1].1.id, "A")
        XCTAssertEqual(changes[1].0, m)
        XCTAssertEqual(ProfilesStateStore(url: stateURL).load().active, "A", "the state file never names a profile that is gone")
    }

    func testAnUnreadableProfilesFileKeepsTheLastGoodOne() throws {
        let m = owner()
        profilesStore.save(ProfilesFile.migrated(from: m, id: "A"))
        let e = make(shared: m)
        e.start()
        try Data("{ broken".utf8).write(to: profilesStore.url)
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(count(), 1)
        XCTAssertEqual(e.composed(holdEngaged: false), m)
    }

    func testTheProfilesFileAppearingAfterTheEngineStartedIsAdopted() throws {
        let m = owner()
        let e = make(shared: m)
        e.start()
        let a = Profile(id: "A", name: "Default", colour: "#00FF00", outputs: m.outputs)
        profilesStore.save(ProfilesFile(profiles: [a], apps: [], otherApps: ["A"]))
        XCTAssertTrue(waitFor(count: 2), "the in-memory Default gives way to the file's (the id differs)")
        XCTAssertEqual(changes[1].1.id, "A")
        XCTAssertEqual(changes[1].0, m)
        XCTAssertEqual(ProfilesStateStore(url: stateURL).load().active, "A")
    }
}
