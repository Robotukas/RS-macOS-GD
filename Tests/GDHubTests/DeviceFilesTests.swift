import XCTest
@testable import GDHub

/// O5a of docs/plans/omega-plan.md §5, "Files per device": `DeviceFiles` is the one source of every path a controller owns. The Envision's names
/// are pinned here as literal strings (the owner's files, byte for byte); any other controller's are under `devices/<id>/`; no path is shared
/// between controllers except the one profile library. Nothing here touches the real data folder.
final class DeviceFilesTests: XCTestCase {
    private let envision = DeviceFiles.envision
    private let omega = DeviceFiles.device("omega")

    func testTheEnvisionsNamesAreTodaysLiteralStrings() {
        XCTAssertEqual(envision.deviceID, "envision-pro")
        XCTAssertEqual(envision.layout, "envision-pro-layout.json")
        XCTAssertEqual(envision.layoutBeforeEdit, "envision-pro-layout.before-edit.json")
        XCTAssertEqual(envision.layoutBackups, "layout-backups")
        XCTAssertEqual(envision.mapping, "envision-pro-mapping.json")
        XCTAssertEqual(envision.mappingBackups, "mapping-backups")
        XCTAssertEqual(envision.profiles, "envision-pro-profiles.json")
        XCTAssertEqual(envision.profileBackups, "profile-backups")
        XCTAssertEqual(envision.profilesState, "state/profiles-state.json")
        XCTAssertEqual(envision.profilesTestSet, "state/profiles-testset.json")
        XCTAssertEqual(envision.holdSetting, "state/controller-hold.json")
        XCTAssertEqual(envision.holdSetUps, "state/controller-hold-setups.json")
        XCTAssertEqual(envision.inflight, "dev-runs/.controller-inflight")
        // O7b: a name the Envision never writes (it has no learnable controls); no other controller's keys can land in one of its files.
        XCTAssertEqual(envision.learnedKeys, "envision-pro-learned-keys.json")
        XCTAssertEqual(envision.learnedKeysBackups, "learned-keys-backups")
    }

    func testEveryExistingNameIsDerivedFromDeviceFilesAndStillTheSameString() {
        XCTAssertEqual(ProfilesState.fileName, "state/profiles-state.json")
        XCTAssertEqual(HoldStore.settingFileName, "state/controller-hold.json")
        XCTAssertEqual(HoldStore.setUpsFileName, "state/controller-hold-setups.json")
        XCTAssertEqual(TestSetMarkerStore.fileName, "state/profiles-testset.json")
        XCTAssertEqual(ControllerInflightStore.defaultURL, MappingStore.defaultURL(fileName: "dev-runs/.controller-inflight"))
        XCTAssertEqual(ControlLayout.userLayoutURL, MappingStore.defaultURL(fileName: "envision-pro-layout.json"))
        XCTAssertEqual(ControlLayout.preEditSnapshotURL, MappingStore.defaultURL(fileName: "envision-pro-layout.before-edit.json"))
        XCTAssertEqual(ControlLayout.backupsDirectory, MappingStore.defaultURL(fileName: "layout-backups"))
        XCTAssertEqual(ControlLayout.beforeZonesURL, MappingStore.defaultURL(fileName: "layout-backups/layout before zones.json"))
        XCTAssertEqual(MappingStore.envisionPro.url, MappingStore.defaultURL(fileName: "envision-pro-mapping.json"))
        XCTAssertEqual(MappingStore.envisionPro.backupsDirectory.path, MappingStore.defaultURL(fileName: "mapping-backups").path)
        XCTAssertEqual(ProfilesStore.envisionPro.url, MappingStore.defaultURL(fileName: "envision-pro-profiles.json"))
        XCTAssertEqual(ProfilesStore.envisionPro.backupsDirectory.path, MappingStore.defaultURL(fileName: "profile-backups").path)
    }

    func testAnotherControllerKeepsEverythingUnderItsOwnFolder() {
        XCTAssertEqual(omega.layout, "devices/omega/layout.json")
        XCTAssertEqual(omega.layoutBeforeEdit, "devices/omega/layout.before-edit.json")
        XCTAssertEqual(omega.layoutBackups, "devices/omega/layout-backups")
        XCTAssertEqual(omega.mapping, "devices/omega/mapping.json")
        XCTAssertEqual(omega.mappingBackups, "devices/omega/mapping-backups")
        XCTAssertEqual(omega.profilesState, "devices/omega/state/profiles-state.json")
        XCTAssertEqual(omega.profilesTestSet, "devices/omega/state/profiles-testset.json")
        XCTAssertEqual(omega.holdSetting, "devices/omega/state/controller-hold.json")
        XCTAssertEqual(omega.holdSetUps, "devices/omega/state/controller-hold-setups.json")
        XCTAssertEqual(omega.inflight, "devices/omega/state/controller-inflight")
        XCTAssertEqual(omega.learnedKeys, "devices/omega/learned-keys.json")
        XCTAssertEqual(omega.learnedKeysBackups, "devices/omega/learned-keys-backups")
        for p in omega.ownPaths { XCTAssertTrue(p.hasPrefix("devices/omega/"), p) }
    }

    func testOneProfileLibraryForEveryController() {
        XCTAssertEqual(omega.profiles, envision.profiles, "one library: the Envision's file")
        XCTAssertEqual(omega.profileBackups, envision.profileBackups)
        XCTAssertEqual(omega.profilesURL, envision.profilesURL)
        XCTAssertEqual(DeviceFiles.sharedPaths, ["envision-pro-profiles.json", "profile-backups"])
        // But each controller's memory of it (the active profile, the profile last used in each app) is its own.
        XCTAssertNotEqual(omega.profilesState, envision.profilesState)
    }

    func testNoPathIsSharedBetweenControllersExceptTheSharedOnes() {
        let third = DeviceFiles.device("third_1")
        for (a, b) in [(envision, omega), (envision, third), (omega, third)] {
            let common = Set(a.allPaths).intersection(b.allPaths)
            XCTAssertEqual(common, DeviceFiles.sharedPaths, "\(a.deviceID) and \(b.deviceID)")
            XCTAssertTrue(Set(a.ownPaths).isDisjoint(with: b.ownPaths))
        }
        // No path is inside another controller's folder either.
        for p in envision.ownPaths { XCTAssertFalse(p.hasPrefix("devices/"), p) }
        XCTAssertEqual(Set(omega.ownPaths).count, omega.ownPaths.count, "no two of one controller's files are the same file")
        XCTAssertEqual(Set(envision.ownPaths).count, envision.ownPaths.count)
    }

    func testTheStoresOfAControllerLandInItsFilesAndTheBackupFoldersFollow() {
        let m = MappingStore(files: omega)
        XCTAssertEqual(m.url, MappingStore.defaultURL(fileName: "devices/omega/mapping.json"))
        XCTAssertEqual(m.backupsDirectory.path, MappingStore.defaultURL(fileName: omega.mappingBackups).path)
        let layout = LayoutStore(files: omega)
        XCTAssertEqual(layout.userLayoutURL, omega.layoutURL)
        XCTAssertEqual(layout.preEditSnapshotURL, omega.layoutBeforeEditURL)
        XCTAssertEqual(layout.backupsDirectory, omega.layoutBackupsURL)
        XCTAssertEqual(HoldStore.forDevice(omega).loadSetting(), false)
        XCTAssertEqual(ControllerInflightStore.forDevice(omega).url, omega.inflightURL)
        XCTAssertEqual(ProfilesStateStore.forDevice(omega).load(), ProfilesState(), "nothing there: an empty state")
        XCTAssertEqual(TestSetMarkerStore.forDevice(omega).load(), nil)
    }

    func testAFolderOfItsOwnMovesEveryPath() {
        let dir = URL(fileURLWithPath: "/nowhere/gdhub-x", isDirectory: true)
        let there = omega.inFolder(dir)
        XCTAssertEqual(there.layoutURL.path, "/nowhere/gdhub-x/devices/omega/layout.json")
        XCTAssertEqual(envision.inFolder(dir).mappingURL.path, "/nowhere/gdhub-x/envision-pro-mapping.json")
    }

    func testAnIdIsAPlainNameOrTheDescriptionIsNotUsed() {
        for ok in ["omega", "envision-pro", "x_1", "A9"] { XCTAssertTrue(DeviceFiles.isPlainID(ok), ok) }
        for bad in ["", "..", "../x", "a/b", "a b", "a.b", ".hidden", "é"] { XCTAssertFalse(DeviceFiles.isPlainID(bad), bad) }
        let d = DeviceDescription(id: "../escape", displayName: "X", identities: [DeviceIdentity(vendorId: 1, productId: 2, role: "linked")])
        XCTAssertNotNil(d.problem)
        XCTAssertTrue(DeviceRegistry.all.allSatisfy { DeviceFiles.isPlainID($0.id) })
    }

    // MARK: A mapping store has a factory mapping of its own

    func testAMissingOrUnreadableFileGivesTheStoresFactoryMapping() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-factory-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var factory = ControlMapping.default
        factory.setOutput(.pad(.y), for: "g1")
        let store = MappingStore(url: dir.appendingPathComponent("devices/omega/mapping.json"), factory: factory)
        XCTAssertEqual(store.load(), factory, "missing")
        XCTAssertEqual(try store.loadStrict(), factory)
        XCTAssertEqual(store.loadMovingUnreadableAside { _ in }, factory)
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: store.url)
        XCTAssertEqual(store.load(), factory, "unreadable")
        var notes: [String] = []
        XCTAssertEqual(store.loadMovingUnreadableAside { notes.append($0) }, factory)
        XCTAssertEqual(notes.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path), "moved aside, in the Omega's own folder")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.url.deletingLastPathComponent().path).count, 1)
        // The Envision's store and the Omega's, with no factory named, give ControlMapping.default as before.
        XCTAssertEqual(MappingStore(url: dir.appendingPathComponent("none.json")).load(), .default)
        XCTAssertEqual(MappingStore(files: omega.inFolder(dir)).load(), .default, "the Omega's factory mapping is ControlMapping.default, as O3a runs it")
    }

    func testTheEnvisionsStoreIsReadAndWrittenAsBefore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-envmap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = MappingStore(files: envision.inFolder(dir))
        var m = ControlMapping.default
        m.setOutput(.pad(.y), for: "g1")
        store.save(m)
        XCTAssertEqual(try store.loadStrict(), m)
        XCTAssertEqual(store.url.lastPathComponent, "envision-pro-mapping.json")
        XCTAssertEqual(store.url.deletingLastPathComponent().standardizedFileURL, dir.standardizedFileURL)
    }
}
