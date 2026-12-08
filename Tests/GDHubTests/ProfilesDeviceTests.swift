import XCTest
@testable import GDHub

/// P4, the app's end: `EnvisionProDevice.mapping` is the composed mapping for display; an output edit goes to the active profile's file, a
/// learned-binding edit to the mapping file; an adopted change saves nothing. Throw-away folder, no layout (nothing here edits a layout).
@MainActor
final class ProfilesDeviceTests: XCTestCase {
    private var dir: URL!
    private var store: MappingStore!
    private var profilesStore: ProfilesStore!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-profdev-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        store = MappingStore(url: dir.appendingPathComponent("envision-pro-mapping.json"))
        profilesStore = ProfilesStore(besides: store, files: .envision)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func wait(_ cond: () -> Bool, timeout: TimeInterval = 3) async {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end, !cond() { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    private func mappingFileOutputs() throws -> [String: String]? {
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [String: Any]
        return obj?["outputs"] as? [String: String]
    }

    func testTheFirstLaunchMigratesAndShowsTodaysMappingUnchanged() throws {
        var today = ControlMapping.default
        today.setOutput(.pad(.y), for: "g1")
        today.setOutput(.nothing, for: "view")
        store.save(today)
        let d = EnvisionProDevice(layout: nil, store: store)
        XCTAssertEqual(d.mapping, today)
        let file = try XCTUnwrap(try profilesStore.loadStrict())
        XCTAssertEqual(file.profiles.map(\.name), ["Default"])
        XCTAssertEqual(file.profiles[0].outputs, today.outputs)
        XCTAssertEqual(profilesStore.migrationCopies().count, 1)
        // A second launch does not migrate again.
        _ = EnvisionProDevice(layout: nil, store: store)
        XCTAssertEqual(profilesStore.migrationCopies().count, 1)
    }

    func testAnOutputEditGoesToTheActiveProfileAndNotToTheMappingFile() throws {
        store.save(.default)
        let before = try Data(contentsOf: store.url)
        let d = EnvisionProDevice(layout: nil, store: store)
        d.setOutput(.pad(.y), for: "g1")
        XCTAssertEqual(d.mapping.effectiveOutput("g1"), .pad(.y))
        XCTAssertEqual(try profilesStore.loadStrict()?.profiles[0].outputs, ["g1": .pad(.y)])
        XCTAssertEqual(try Data(contentsOf: store.url), before, "the mapping file is not written for an output edit")
        XCTAssertNil(try mappingFileOutputs())
        d.resetOutput(for: "g1")
        XCTAssertEqual(try profilesStore.loadStrict()?.profiles[0].outputs, [:])
        d.setOutput(.nothing, for: "view")
        d.resetAllRemaps()
        XCTAssertEqual(try profilesStore.loadStrict()?.profiles[0].outputs, [:])
        XCTAssertEqual(try Data(contentsOf: store.url), before)
    }

    func testAnOutputEditWithNoMappingFileCreatesNoMappingFile() {
        let d = EnvisionProDevice(layout: nil, store: store)
        d.setOutput(.pad(.y), for: "g1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
        XCTAssertTrue(profilesStore.exists)
    }

    func testALearnedBindingGoesToTheMappingFileAndLeavesTheProfileAlone() throws {
        let d = EnvisionProDevice(layout: nil, store: store)
        d.setOutput(.pad(.y), for: "g1")
        let profileBefore = try Data(contentsOf: profilesStore.url)
        var m = d.mapping
        m.buttons["x"] = .button(9)                            // what a learn does
        d.mapping = m
        XCTAssertEqual(try store.loadStrict().buttons["x"], .button(9))
        XCTAssertEqual(try store.loadStrict().outputs, [:], "the mapping file keeps no outputs of the profile")
        XCTAssertEqual(try Data(contentsOf: profilesStore.url), profileBefore, "the profiles file is not written for a learn")
        XCTAssertEqual(d.mapping.effectiveOutput("g1"), .pad(.y))
    }

    func testTheMappingFilesOwnOutputsStayAsTheFileHasThem() throws {
        var today = ControlMapping.default
        today.setOutput(.pad(.y), for: "g1")
        store.save(today)
        let d = EnvisionProDevice(layout: nil, store: store)
        d.setOutput(.pad(.x), for: "g1")                       // the profile's output now; the file's own stay
        var m = d.mapping
        m.buttons["x"] = .button(9)
        d.mapping = m                                          // a learn saves the mapping file
        XCTAssertEqual(try mappingFileOutputs(), ["g1": "y"], "the file keeps its meaning: its outputs are not rewritten")
        XCTAssertEqual(d.mapping.effectiveOutput("g1"), .pad(.x))
    }

    func testAnotherActiveProfileIsShownWithoutSavingAnything() throws {
        let a = Profile(id: "A", name: "Default", colour: "#00FF00", outputs: ["g1": .pad(.y)])
        let b = Profile(id: "B", name: "Racing", colour: "#0000FF", outputs: ["g1": .pad(.x)])
        profilesStore.save(ProfilesFile(profiles: [a, b], apps: [], otherApps: ["A"]))
        let d = EnvisionProDevice(layout: nil, store: store)
        XCTAssertEqual(d.mapping.effectiveOutput("g1"), .pad(.y))
        let bytes = try Data(contentsOf: profilesStore.url)
        d.adoptActiveProfile(id: "B")
        XCTAssertEqual(d.mapping.effectiveOutput("g1"), .pad(.x))
        XCTAssertEqual(try Data(contentsOf: profilesStore.url), bytes, "a switch writes no file")
        XCTAssertTrue(profilesStore.backups().isEmpty)
        d.setOutput(.pad(.b), for: "g1")                       // an edit now goes to the active profile, B
        XCTAssertEqual(try profilesStore.loadStrict()?.profile(id: "B")?.outputs, ["g1": .pad(.b)])
        XCTAssertEqual(try profilesStore.loadStrict()?.profile(id: "A")?.outputs, ["g1": .pad(.y)])
        d.adoptActiveProfile(id: nil)
        XCTAssertEqual(d.mapping.effectiveOutput("g1"), .pad(.b), "no id: nothing changes")
    }

    func testAnExternalChangeToTheProfilesFileIsAdoptedAndNotWrittenBack() async throws {
        let d = EnvisionProDevice(layout: nil, store: store)
        d.startMappingWatch(debounce: 0.03)
        var file = try XCTUnwrap(try profilesStore.loadStrict())
        file.profiles[0].outputs = ["g1": .pad(.y)]
        profilesStore.save(file)                               // an outside writer
        await wait { d.mapping.effectiveOutput("g1") == .pad(.y) }
        XCTAssertEqual(d.mapping.effectiveOutput("g1"), .pad(.y))
        let bytes = try Data(contentsOf: profilesStore.url)
        let backups = profilesStore.backups().count
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(try Data(contentsOf: profilesStore.url), bytes)
        XCTAssertEqual(profilesStore.backups().count, backups, "adopting wrote nothing back")
        d.stopMappingWatch()
    }

    func testDeveloperModeSeesTheComposedMapping() throws {
        let a = Profile(id: "A", name: "Default", colour: "#00FF00", outputs: ["g1": .pad(.y)])
        profilesStore.save(ProfilesFile(profiles: [a], apps: [], otherApps: ["A"]))
        var shared = ControlMapping.default
        shared.buttons["x"] = .button(9)
        store.save(shared)
        let d = EnvisionProDevice(layout: nil, store: store)
        // `DevSession` reads `device.mapping` for `requires.mapping` and the run header: it is the shared bindings with the profile's outputs.
        XCTAssertEqual(d.mapping, ProfileComposer.compose(shared: shared, profile: a))
        XCTAssertEqual(d.mapping.effectiveOutput("g1"), .pad(.y))
        XCTAssertEqual(d.mapping.buttons["x"], .button(9))
    }
}
