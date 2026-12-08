import XCTest
@testable import GDHub

/// 2026-12-08 16:16: the Omega's first profile ("WoW") wiped the shared library's folders and took both Envision profiles out of their folder. The
/// Omega owned no profile, so its view was its Default made in memory, built with no folders, and `replacingView` took every folder missing from
/// the edited view as "taken away". Made-up ids and names; every file is in a throw-away folder.
@MainActor
final class OmegaFirstProfileFoldersTests: XCTestCase {
    private var dir: URL!
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private let layout = ControlLayout.loadBundled(forDevice: "omega")!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-omega-folders-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private var files: DeviceFiles { DeviceFiles.device("omega").inFolder(dir) }
    private var library: ProfilesStore { ProfilesStore(url: dir.appendingPathComponent("envision-pro-profiles.json")) }
    private func stores() -> ListedMappingStores {
        ListedMappingStores(files: files, mapping: MappingStore(files: files), profiles: library, state: .forDevice(files))
    }
    private func model() -> ListedMappingModel { ListedMappingModel(description: omega, layout: layout, stores: stores()) }

    /// The owner's library at the time: a folder, two Envision profiles in it, nothing of the Omega's.
    private func ownersLibrary() -> ProfilesFile {
        ProfilesFile(profiles: [Profile(id: "E1", name: "Default", colour: "#00FF00", folder: "F1"),
                                Profile(id: "E2", name: "Racing", colour: "#FF0000", folder: "F1")],
                     otherApps: ["E1", "E2"], folders: [ProfileFolder(id: "F1", name: "Group")])
    }

    private func assertEnvisionPartUnchanged(_ saved: ProfilesFile, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(saved.folders, ownersLibrary().folders, "every folder is still there", file: file, line: line)
        XCTAssertEqual(saved.profile(id: "E1")?.folder, "F1", file: file, line: line)
        XCTAssertEqual(saved.profile(id: "E2")?.folder, "F1", file: file, line: line)
        XCTAssertEqual(saved.view(for: "envision-pro")?.profiles.map(\.name), ["Default", "Racing"], file: file, line: line)
    }

    // MARK: The incident

    func testTheOmegasFirstNewProfileKeepsTheLibrarysFoldersAndTheEnvisionsPlaces() throws {
        library.save(ownersLibrary())
        let m = model()
        m.profileScreens.confirmNewProfile(name: "WoW", folder: nil, from: EngineProfiles.inMemoryDefaultID, list: nil)
        let saved = try XCTUnwrap(try library.loadStrict())
        assertEnvisionPartUnchanged(saved)
        XCTAssertEqual(saved.profiles.filter { $0.device == "omega" }.map(\.name), ["Default", "WoW"])
    }

    func testTheOmegasFirstPickKeepsTheLibrarysFolders() throws {
        library.save(ownersLibrary())
        let m = model()
        m.setOutput(.pad(.y), for: "g1")
        let saved = try XCTUnwrap(try library.loadStrict())
        assertEnvisionPartUnchanged(saved)
        XCTAssertEqual(saved.view(for: "omega")?.profiles.count, 1)
    }

    func testTheOmegasInMemoryViewCarriesTheFoldersAndAnExternalChangeKeepsThem() throws {
        library.save(ownersLibrary())
        let m = model()
        XCTAssertEqual(m.profiles.folders, ownersLibrary().folders)
        XCTAssertEqual(m.profiles.profiles.map(\.name), ["Default"])
        XCTAssertTrue(m.profiles.profiles.allSatisfy { $0.folder == nil })
    }

    func testTheWatcherPathAlsoCarriesTheFolders() async throws {
        let m = model()                                             // no file yet: nothing to carry
        XCTAssertEqual(m.profiles.folders, [])
        m.startWatching(debounce: 0.03)
        defer { m.stopWatching() }
        library.save(ownersLibrary())                               // another page saves the library
        let end = Date().addingTimeInterval(4)
        while m.profiles.folders.isEmpty, Date() < end { try await Task.sleep(nanoseconds: 30_000_000) }
        XCTAssertEqual(m.profiles.folders, ownersLibrary().folders)
        m.profileScreens.confirmNewProfile(name: "WoW", folder: nil, from: EngineProfiles.inMemoryDefaultID, list: nil)
        assertEnvisionPartUnchanged(try XCTUnwrap(try library.loadStrict()))
    }

    // MARK: The engine's side

    func testTheEnginesInMemoryViewOfAControllerWithNoProfileCarriesTheFolders() {
        library.save(ownersLibrary())
        let e = EngineProfiles(shared: .default, device: "omega", mapping: MappingStore(files: files), profiles: library, state: .forDevice(files),
                               marker: .forDevice(files), queue: DispatchQueue(label: "test.omega.folders"), debounce: 0.03)
        XCTAssertEqual(e.profilesFile.folders, ownersLibrary().folders)
        XCTAssertEqual(e.profilesFile.profiles.map(\.name), ["Default"])
    }

    // MARK: The guard in replacingView

    func testAViewThatNeverHadAFolderCannotRemoveIt() {
        var lib = ownersLibrary()
        lib.folders.append(ProfileFolder(id: "F2", name: "Inner", parent: "F1"))
        lib.folders.append(ProfileFolder(id: "F3", name: "Empty"))
        lib.profiles[0].folder = "F2"
        let mine = ProfilesFile.migrated(from: .default, id: "O1", device: "omega")      // made with no folders at all
        let merged = lib.replacingView(of: "omega", with: mine, from: mine)
        XCTAssertEqual(merged.folders.map(\.id), ["F1", "F2", "F3"], "none of them was the Omega's view's to take away")
        XCTAssertEqual(merged.profile(id: "E1")?.folder, "F2")
        XCTAssertEqual(merged.profile(id: "E2")?.folder, "F1")
        XCTAssertEqual(merged.folder(id: "F2")?.parent, "F1")
        XCTAssertEqual(merged.profile(id: "O1")?.device, "omega")
    }

    func testAViewReadBeforeAnotherPageMadeAFolderDoesNotRemoveIt() throws {
        var lib = ownersLibrary()
        let stale = try XCTUnwrap(lib.view(for: "envision-pro"))
        lib.folders.append(ProfileFolder(id: "F4", name: "Made since"))
        lib.profiles.append(Profile(id: "O1", name: "Default", folder: "F4", device: "omega"))
        let merged = lib.replacingView(of: "envision-pro", with: stale, from: stale)
        XCTAssertEqual(merged.folders.map(\.id), ["F1", "F4"])
        XCTAssertEqual(merged.profile(id: "O1")?.folder, "F4")
    }

    func testAFolderTheViewHadAndTookAwayStaysGoneAndItsOthersMoveUp() throws {
        var lib = ownersLibrary()
        lib.folders.append(ProfileFolder(id: "F3", name: "Empty"))
        // With no other controller in the file the edited view is the file.
        var edited = lib
        XCTAssertTrue(edited.deleteFolder(id: "F3"))
        XCTAssertEqual(lib.replacingView(of: "envision-pro", with: edited, from: lib), edited)
        // With an Omega profile in the folder the controller removed on purpose, what was in it moves up (no profile is lost), as before.
        lib.profiles.append(Profile(id: "O1", name: "Default", folder: "F3", device: "omega"))
        let base = try XCTUnwrap(lib.view(for: "envision-pro"))
        var view = base
        XCTAssertTrue(view.deleteFolder(id: "F3"))
        for merged in [lib.replacingView(of: "envision-pro", with: view, from: base), lib.replacingView(of: "envision-pro", with: view)] {
            XCTAssertNil(merged.folder(id: "F3"))
            XCTAssertNil(merged.profile(id: "O1")?.folder)
            XCTAssertEqual(merged.profile(id: "E1")?.folder, "F1")
        }
    }
}
