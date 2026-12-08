import XCTest
@testable import GDHub

/// P4 of docs/plans/app-profiles-plan.md: the profiles model, its file and backups, the migration from the mapping file, and the composer.
/// Every file lives in a throw-away folder; nothing here touches the real data folder.
final class ProfilesTests: XCTestCase {
    private var dir: URL!
    private var mappingStore: MappingStore!
    private var store: ProfilesStore!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-profiles-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        mappingStore = MappingStore(url: dir.appendingPathComponent("envision-pro-mapping.json"))
        store = ProfilesStore(besides: mappingStore, files: .envision)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    /// The owner's kind of mapping: learned bindings, remaps, a paddle left on the controller's profile.
    private func ownerMapping() -> ControlMapping {
        var m = ControlMapping.default
        m.setOutput(.pad(.y), for: "g1")
        m.setOutput(.nothing, for: "view")
        m.setOutput(.pad(.dpad_down), for: "paddle_inner_right")
        m.physicalBits["g1"] = 0x40
        return m
    }

    private func two() -> ProfilesFile {
        let a = Profile(id: "A", name: "Default", colour: "#00FF00", outputs: ["g1": .pad(.y)])
        let b = Profile(id: "B", name: "Racing", colour: "#0000ff", outputs: ["g1": .pad(.x), "view": .nothing])
        return ProfilesFile(profiles: [a, b],
                            apps: [ProfileApp(match: AppMatch(bundleID: "com.example.game", path: "/Applications/Game.app", name: "Game"), profiles: ["B", "A"])],
                            otherApps: ["A"])
    }

    // MARK: The file

    /// docs/plans/omega-plan.md §5: the description's `files` is not a source any more. `DeviceFiles` names the file; the Envision's value in the
    /// description's JSON stays and is pinned equal to it; a description without `files` has no profiles name (no silent fallback).
    func testTheFileNameComesFromDeviceFilesAndTheHardwareDescriptionIsOnlyPinnedEqualToIt() {
        XCTAssertEqual(DeviceFiles.envision.profiles, "envision-pro-profiles.json")
        XCTAssertEqual(HardwareDescription.bundled.profilesFileName, DeviceFiles.envision.profiles, "the Envision's value stays in its JSON")
        XCTAssertEqual(store.url.lastPathComponent, "envision-pro-profiles.json")
        XCTAssertEqual(store.url.deletingLastPathComponent(), mappingStore.url.deletingLastPathComponent())
        let other = HardwareDescription.decode(Data(#"{ "files": { "profiles": "other-device-profiles.json" } }"#.utf8))
        XCTAssertEqual(other.profilesFileName, "other-device-profiles.json", "still read, never used for a path")
        XCTAssertEqual(ProfilesStore(besides: mappingStore, files: DeviceFiles(deviceID: "other")).url.lastPathComponent, "envision-pro-profiles.json",
                       "every controller has the one library")
        let bad = HardwareDescription.decode(Data(#"{ "files": { "profiles": "../x.json" } }"#.utf8))
        XCTAssertNil(bad.profilesFileName, "a name with a folder part is left out, and nothing takes its place")
        XCTAssertFalse(bad.problems.isEmpty)
        XCTAssertNil(HardwareDescription.empty.profilesFileName, "a description without files has no profiles name")
    }

    func testRoundTripKeepsEverything() throws {
        let file = two()
        store.save(file)
        XCTAssertEqual(try store.loadStrict(), file)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [String: Any])
        XCTAssertEqual(json["schema"] as? Int, 1)
        XCTAssertEqual((json["otherApps"] as? [String]), ["A"])
        let profiles = try XCTUnwrap(json["profiles"] as? [[String: Any]])
        XCTAssertEqual(profiles[1]["colour"] as? String, "#0000FF", "colours are kept as capital #RRGGBB")
        XCTAssertEqual((profiles[1]["outputs"] as? [String: String])?["g1"], "x", "outputs go through ControlOutput.string")
        let apps = try XCTUnwrap(json["apps"] as? [[String: Any]])
        XCTAssertEqual((apps[0]["match"] as? [String: String])?["bundleID"], "com.example.game")
        XCTAssertEqual(apps[0]["profiles"] as? [String], ["B", "A"])
    }

    func testAMissingFileIsNilAndAnUnreadableOneThrows() throws {
        XCTAssertNil(try store.loadStrict())
        XCTAssertNil(store.load())
        try Data("{ broken".utf8).write(to: store.url)
        XCTAssertThrowsError(try store.loadStrict())
        XCTAssertNil(store.load(), "the engine's read gives nil, and keeps what it had")
        try Data(#"{ "schema": 1, "profiles": [], "apps": [], "otherApps": [] }"#.utf8).write(to: store.url)
        XCTAssertThrowsError(try store.loadStrict(), "a file with no profile is unreadable, not an empty set")
        try Data(#"{ "schema": 2, "profiles": [{ "id": "A", "name": "A" }], "otherApps": ["A"] }"#.utf8).write(to: store.url)
        XCTAssertThrowsError(try store.loadStrict(), "a schema this build does not know")
    }

    func testReadingIsLenientAboutWhatIsAround() throws {
        let text = """
        { "schema": 1,
          "profiles": [ { "id": "A", "name": "One", "colour": "not a colour", "outputs": { "g1": "y", "nope": "a", "a": "bogus", "g1x": "b", "x": "x", "a2": "a", "g2": "built_in", "lb": "built_in" } },
                        { "name": "no id" },
                        { "id": "A", "name": "a duplicate" },
                        { "id": "B", "name": "Two", "colour": "#12ab34" } ],
          "apps": [ { "match": { "bundleID": "com.example.one" }, "profiles": ["B", "ghost"] },
                    { "match": { "name": "Nothing" }, "profiles": ["ghost"] } ],
          "otherApps": ["ghost"] }
        """
        try Data(text.utf8).write(to: store.url)
        let f = try XCTUnwrap(try store.loadStrict())
        XCTAssertEqual(f.profiles.map(\.id), ["A", "B"], "an element that cannot be read, and a duplicate id, are dropped")
        XCTAssertEqual(f.profiles[0].colour, ProfileColours.green, "an unusable colour is Green")
        XCTAssertEqual(f.profiles[0].outputs, ["g1": .pad(.y)],
                       "unknown controls, unknown values, an output equal to the default and a built_in where it is not valid are dropped")
        XCTAssertEqual(f.profiles[1].colour, "#12AB34")
        XCTAssertEqual(f.apps.count, 1, "an app whose list names no profile is dropped")
        XCTAssertEqual(f.apps[0].profiles, ["B"])
        XCTAssertEqual(f.otherApps, ["A"], "no usable list means the first profile")
    }

    func testOutputsTheKeyboardAndMouseWillAddGoThroughTheSameText() {
        // The profile stores `ControlOutput.string` and reads `ControlOutput(string:)`: a case added to the enum needs no change here.
        for o in [ControlOutput.pad(.lb), .nothing, .builtIn] { XCTAssertEqual(ControlOutput(string: o.string), o) }
        let p = Profile(name: "x", outputs: ["g2": .builtIn, "g1": .pad(.guide)])
        XCTAssertEqual(p.outputs, ["g1": .pad(.guide)], "g2 on built_in is its default, so it is not stored")
    }

    // MARK: The migration

    func testMigrationCopiesTheMappingFileAndMakesDefaultFromItsOutputs() throws {
        let m = ownerMapping()
        mappingStore.save(m)
        let before = try Data(contentsOf: mappingStore.url)
        XCTAssertFalse(store.exists)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let file = store.loadOrMigrate(mapping: mappingStore, now: now)

        let copies = store.migrationCopies()
        XCTAssertEqual(copies.count, 1)
        XCTAssertTrue(copies[0].lastPathComponent.range(of: #"^migration-\d{4}-\d{2}-\d{2}-\d{4}\.json$"#, options: .regularExpression) != nil, copies[0].lastPathComponent)
        XCTAssertEqual(copies[0].deletingLastPathComponent().lastPathComponent, "profile-backups")
        XCTAssertEqual(try Data(contentsOf: copies[0]), before, "a byte for byte copy of the mapping file")
        XCTAssertEqual(try Data(contentsOf: mappingStore.url), before, "the mapping file is not touched")

        XCTAssertEqual(file.profiles.count, 1)
        XCTAssertEqual(file.profiles[0].name, "Default")
        XCTAssertEqual(file.profiles[0].colour, "#00FF00", "the LED value, not the screen green #39C16C")
        XCTAssertEqual(file.profiles[0].outputs, m.outputs)
        XCTAssertEqual(file.otherApps, [file.profiles[0].id])
        XCTAssertTrue(file.apps.isEmpty)
        XCTAssertEqual(try store.loadStrict(), file, "and it is on disk")
        XCTAssertTrue(store.backups().isEmpty, "the migration copy is not one of the backups")
    }

    func testMigrationWithNoMappingFileMakesAnEmptyDefaultAndNoCopy() throws {
        let file = store.loadOrMigrate(mapping: mappingStore)
        XCTAssertEqual(file.profiles.map(\.name), ["Default"])
        XCTAssertTrue(file.profiles[0].outputs.isEmpty)
        XCTAssertTrue(store.migrationCopies().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mappingStore.url.path), "the migration never creates the mapping file")
    }

    func testAnExistingProfilesFileIsNotMigratedAgain() throws {
        mappingStore.save(ownerMapping())
        let first = store.loadOrMigrate(mapping: mappingStore)
        let second = store.loadOrMigrate(mapping: mappingStore)
        XCTAssertEqual(first, second)
        XCTAssertEqual(store.migrationCopies().count, 1)
    }

    func testAnUnreadableProfilesFileIsMovedAsideAndMadeAgain() throws {
        mappingStore.save(ownerMapping())
        try Data("{ broken".utf8).write(to: store.url)
        var notes: [String] = []
        let file = store.loadOrMigrate(mapping: mappingStore) { notes.append($0) }
        XCTAssertEqual(file.profiles[0].outputs, ownerMapping().outputs)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("envision-pro-profiles.unreadable-") })
        XCTAssertEqual(notes.count, 1)
    }

    // MARK: Backups

    func testBackupsKeepTheLast40OnContentEditsOnlyAndTheMigrationCopyStaysApart() throws {
        mappingStore.save(ownerMapping())
        var file = store.loadOrMigrate(mapping: mappingStore)
        let migration = try XCTUnwrap(store.migrationCopies().first)
        store.save(file)
        XCTAssertTrue(store.backups().isEmpty, "saving what is already there keeps nothing")
        let id = file.profiles[0].id
        for n in 1...45 {
            file.profiles[0].name = "Default \(n)"
            store.save(file)
        }
        XCTAssertEqual(store.backups().count, ProfilesStore.backupsKept)
        XCTAssertEqual(ProfilesStore.backupsKept, 40)
        XCTAssertEqual(store.migrationCopies(), [migration], "the migration copy is outside the 40 and never pruned")
        XCTAssertTrue(FileManager.default.fileExists(atPath: migration.path))
        // The newest backup is the file as it was before the last edit; the oldest kept is the one 40 edits back.
        let newest = try JSONDecoder().decode(ProfilesFile.self, from: Data(contentsOf: try XCTUnwrap(store.backups().first)))
        XCTAssertEqual(newest.profiles[0].name, "Default 44")
        XCTAssertEqual(newest.profiles[0].id, id)
        let oldest = try JSONDecoder().decode(ProfilesFile.self, from: Data(contentsOf: try XCTUnwrap(store.backups().last)))
        XCTAssertEqual(oldest.profiles[0].name, "Default 5")
        XCTAssertEqual(try store.loadStrict()?.profiles[0].name, "Default 45")
    }

    func testAColourChangeIsAContentEditAndIsKept() throws {
        var file = store.loadOrMigrate(mapping: mappingStore)
        file.profiles[0].colour = "#0000FF"
        store.save(file)
        XCTAssertEqual(store.backups().count, 1)
    }

    // MARK: The composer

    func testWithOnlyDefaultTheComposedMappingIsTodaysMappingExactly() throws {
        var cases: [ControlMapping] = [.default, ownerMapping()]
        var withSticks = ownerMapping()
        withSticks.sticks["left"] = StickBinding(horizontal: .axis("x", sign: 1), vertical: .axis("y", sign: -1))
        withSticks.buttons["a"] = .button(4)
        withSticks.physicalBits["paddle_outer_left"] = 8
        cases.append(withSticks)
        var allEcho = ControlMapping.default
        for id in ControlMapping.echoKeyIDs { allEcho.setOutput(.pad(.x), for: id) }
        cases.append(allEcho)
        for (i, mapping) in cases.enumerated() {
            mappingStore.save(mapping)
            let stored = try mappingStore.loadStrict()                     // today's mapping: what the engine and the app read from the file
            let file = ProfilesFile.migrated(from: stored)
            let composer = ProfileComposer(shared: stored, profiles: file, activeID: nil)
            XCTAssertEqual(composer.composed(), stored, "case \(i)")
            XCTAssertEqual(composer.composed(holdEngaged: false), stored, "case \(i)")
            XCTAssertEqual(composer.composed(holdEngaged: true), stored.composedForHold(), "case \(i): under the hold")
            XCTAssertEqual(ProfileComposer(shared: stored, profiles: file, activeID: file.profiles[0].id).composed(), stored)
            // The same through the files: migration, then a read back.
            try? FileManager.default.removeItem(at: store.url)
            let viaFiles = store.loadOrMigrate(mapping: mappingStore)
            XCTAssertEqual(ProfileComposer(shared: stored, profiles: viaFiles).composed(), stored, "case \(i) through the files")
        }
    }

    func testComposedTakesTheActiveProfilesOutputsAndTheSharedBindings() {
        var shared = ControlMapping.default
        shared.buttons["x"] = .button(9)
        shared.setOutput(.pad(.a), for: "g3")                  // the mapping file's own outputs are not used once there is a profile
        let file = two()
        let a = ProfileComposer(shared: shared, profiles: file, activeID: "A").composed()
        let b = ProfileComposer(shared: shared, profiles: file, activeID: "B").composed()
        XCTAssertEqual(a.outputs, ["g1": .pad(.y)])
        XCTAssertEqual(b.outputs, ["g1": .pad(.x), "view": .nothing])
        XCTAssertEqual(a.buttons, shared.buttons)
        XCTAssertEqual(b.buttons, shared.buttons)
        XCTAssertEqual(b.physicalBits, shared.physicalBits)
        XCTAssertEqual(b.sticks, shared.sticks)
    }

    func testAnActiveIdThatNamesNothingMeansTheDefaultProfile() {
        let file = two()
        let c = ProfileComposer(shared: .default, profiles: file, activeID: "gone")
        XCTAssertEqual(c.resolvedActiveID, "A")
        XCTAssertEqual(c.active.name, "Default")
        XCTAssertEqual(ProfileComposer(shared: .default, profiles: file).resolvedActiveID, "A")
        XCTAssertEqual(ProfileComposer(shared: .default, profiles: file, activeID: "B").active.readout,
                       ProfileReadout(id: "B", name: "Racing", colour: "#0000FF"))
    }

    func testComposedUnderTheHoldComposesThePaddlesOfTheActiveProfile() {
        var shared = ControlMapping.default
        shared.buttons["paddle_inner_right"] = .button(3)
        let file = two()
        let m = ProfileComposer(shared: shared, profiles: file, activeID: "B").composed(holdEngaged: true)
        XCTAssertEqual(m, ProfileComposer(shared: shared, profiles: file, activeID: "B").composed().composedForHold())
        XCTAssertNotEqual(m.effectiveOutput("paddle_inner_right"), .builtIn, "a paddle on the controller's profile sends its echo under the hold")
        XCTAssertEqual(m.effectiveOutput("g1"), .pad(.x), "and the active profile's remaps stay")
    }

    func testEditsToTheCompositionLeaveTheMappingFilesOutputsAlone() {
        var shared = ControlMapping.default
        shared.setOutput(.pad(.y), for: "g1")
        var edited = ProfileComposer(shared: shared, profiles: two(), activeID: "B").composed()
        edited.buttons["a"] = .button(7)
        edited.setOutput(.pad(.b), for: "g4")
        let next = ProfileComposer.shared(applying: edited, to: shared)
        XCTAssertEqual(next.buttons["a"], .button(7))
        XCTAssertEqual(next.outputs, shared.outputs)
    }

    // MARK: The engine's state file

    func testTheStateFileRoundTripsAndIsEmptyWhenMissingOrBroken() throws {
        let url = dir.appendingPathComponent("state/profiles-state.json")
        let s = ProfilesStateStore(url: url)
        XCTAssertEqual(s.load(), ProfilesState())
        s.save(ProfilesState(active: "B", lastUsed: ["com.example.game": "B"]))
        XCTAssertEqual(ProfilesStateStore(url: url).load(), ProfilesState(active: "B", lastUsed: ["com.example.game": "B"]))
        try Data("{ broken".utf8).write(to: url)
        XCTAssertEqual(ProfilesStateStore(url: url).load(), ProfilesState())
        XCTAssertEqual(ProfilesState.fileName, "state/profiles-state.json")
    }

    func testTheColourNames() {
        XCTAssertEqual(ProfileColours.name(forHex: "#00FF00"), "Green")
        XCTAssertEqual(ProfileColours.name(forHex: "#0000ff"), "Blue")
        XCTAssertEqual(ProfileColours.name(forHex: "#123456"), "#123456")
        XCTAssertEqual(ProfileColours.normalised("00ff00"), "#00FF00")
        XCTAssertNil(ProfileColours.normalised("#39c16"))
    }
}
