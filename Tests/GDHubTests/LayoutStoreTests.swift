import XCTest
@testable import GDHub

/// O5a of docs/plans/omega-plan.md §5: `ControlLayout`'s statics are a per-device store (`LayoutStore`), and the pre-edit recovery works per device.
/// The 2026-11-10 incident: with the Envision's fixed names, a test that began a layout edit left a pre-edit snapshot in the data folder, and the next
/// start replaced the owner's layout with it; with two devices on the same names, one device's recovery would "recover" the other's snapshot. Every file
/// lives in a throw-away folder of its own; nothing here touches the real data folder.
@MainActor
final class LayoutStoreTests: XCTestCase {
    private var root: URL!
    private var envision: LayoutStore!
    private var omega: LayoutStore!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-layoutstore-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        envision = LayoutStore(files: DeviceFiles.envision.inFolder(root), lights: .bundled)
        omega = LayoutStore(files: DeviceFiles.device("omega").inFolder(root))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func bundled() throws -> ControlLayout { try XCTUnwrap(ControlLayout.loadFromBundle()) }

    /// A layout that is recognisably "this device's": its `device` text and a moved label.
    private func marked(_ text: String) throws -> ControlLayout {
        var l = try bundled()
        l.device = text
        return l
    }

    /// `/devices/omega/layout.json` for a file of the throw-away folder (the enumerator lists resolved paths, `/private/var` for `/var`).
    private func relative(_ u: URL) -> String { "/" + (u.path.components(separatedBy: root.lastPathComponent + "/").last ?? u.path) }

    /// Every file under the folder with its bytes, by relative path.
    private func snapshotOfFolder() -> [String: Data] {
        var out: [String: Data] = [:]
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        while let u = e?.nextObject() as? URL {
            guard (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, let data = try? Data(contentsOf: u) else { continue }
            out[relative(u)] = data
        }
        return out
    }

    // MARK: Paths

    func testTheEnvisionsStoreHasTodaysPathsAndTheStaticFormsAreItsWrappers() {
        XCTAssertEqual(envision.userLayoutURL, root.appendingPathComponent("envision-pro-layout.json"))
        XCTAssertEqual(envision.preEditSnapshotURL, root.appendingPathComponent("envision-pro-layout.before-edit.json"))
        XCTAssertEqual(envision.backupsDirectory, root.appendingPathComponent("layout-backups"))
        XCTAssertEqual(envision.beforeZonesURL, root.appendingPathComponent("layout-backups/layout before zones.json"))
        XCTAssertEqual(ControlLayout.userLayoutURL, LayoutStore.envision.userLayoutURL)
        XCTAssertEqual(ControlLayout.preEditSnapshotURL, LayoutStore.envision.preEditSnapshotURL)
        XCTAssertEqual(ControlLayout.backupsDirectory, LayoutStore.envision.backupsDirectory)
        XCTAssertEqual(ControlLayout.beforeZonesURL, LayoutStore.envision.beforeZonesURL)
        XCTAssertEqual(ControlLayout.loadFromBundle(), LayoutStore.envision.loadFromBundle())
    }

    func testAnotherDevicesStoreIsUnderItsOwnFolder() {
        XCTAssertEqual(omega.userLayoutURL, root.appendingPathComponent("devices/omega/layout.json"))
        XCTAssertEqual(omega.preEditSnapshotURL, root.appendingPathComponent("devices/omega/layout.before-edit.json"))
        XCTAssertEqual(omega.backupsDirectory, root.appendingPathComponent("devices/omega/layout-backups"))
        XCTAssertEqual(omega.beforeZonesURL, root.appendingPathComponent("devices/omega/layout-backups/layout before zones.json"))
    }

    // MARK: Bundled resources

    func testEachStoreLoadsItsOwnBundledDrawing() throws {
        let e = try XCTUnwrap(envision.loadFromBundle())
        XCTAssertEqual(e, try bundled(), "the Envision's drawing, merged with its lights, as always")
        XCTAssertFalse((e.lights ?? []).isEmpty, "merged with the Envision's lights")
        let o = try XCTUnwrap(omega.loadFromBundle())
        XCTAssertEqual(o, ControlLayout.loadBundled(forDevice: "omega"), "the Omega's drawing as the file holds it: no Envision lights merged in")
        XCTAssertTrue((o.lights ?? []).isEmpty)
        XCTAssertNotEqual(o, e)
        XCTAssertNil(LayoutStore(files: DeviceFiles.device("no-such-device").inFolder(root)).loadFromBundle(), "no drawing: nil, not the Envision's")
    }

    func testALayoutIsLoadedFromItsOwnFileAndFallsBackToItsOwnBundledDrawing() throws {
        XCTAssertEqual(try XCTUnwrap(omega.load()), ControlLayout.loadBundled(forDevice: "omega"))
        let mine = try marked("the Omega's file")
        XCTAssertTrue(omega.save(mine))
        XCTAssertEqual(omega.load()?.device, "the Omega's file")
        XCTAssertEqual(try XCTUnwrap(envision.load()), try bundled(), "the Envision's own file is not there: its bundled drawing, not the Omega's file")
        XCTAssertFalse(FileManager.default.fileExists(atPath: envision.userLayoutURL.path))
    }

    // MARK: Writes, backups, the restore list

    func testSavesBackupsAndTheRestoreListAreEachStoresOwn() throws {
        XCTAssertTrue(envision.save(try marked("E one")))
        XCTAssertTrue(envision.save(try marked("E two")))
        XCTAssertTrue(omega.save(try marked("O one")))
        XCTAssertTrue(omega.save(try marked("O two")))
        XCTAssertTrue(omega.save(try marked("O three")))
        XCTAssertEqual(envision.backups().count, 1)
        XCTAssertEqual(omega.backups().count, 2)
        XCTAssertTrue(envision.backups().allSatisfy { relative($0).hasPrefix("/layout-backups/") })
        XCTAssertTrue(omega.backups().allSatisfy { relative($0).hasPrefix("/devices/omega/layout-backups/") })
        for u in omega.backups() { XCTAssertEqual(omega.load(from: u)?.device.hasPrefix("O"), true, u.lastPathComponent) }
        for u in envision.backups() { XCTAssertEqual(envision.load(from: u)?.device.hasPrefix("E"), true, u.lastPathComponent) }
        // The pinned "layout before zones" copy of each is written once, in its own folder.
        XCTAssertTrue(FileManager.default.fileExists(atPath: envision.beforeZonesURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: omega.beforeZonesURL.path))
        XCTAssertEqual(envision.restorableBackups().first, envision.beforeZonesURL)
        XCTAssertEqual(omega.restorableBackups().first, omega.beforeZonesURL)
    }

    func testAnUnreadableLayoutIsKeptInItsOwnBackupsFolderOnly() throws {
        try FileManager.default.createDirectory(at: omega.userLayoutURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not a layout".utf8).write(to: omega.userLayoutURL)
        var note: String?
        XCTAssertEqual(omega.load { note = $0 }, ControlLayout.loadBundled(forDevice: "omega"))
        XCTAssertNotNil(note)
        let kept = try FileManager.default.contentsOfDirectory(atPath: omega.backupsDirectory.path)
        XCTAssertEqual(kept.count, 1)
        XCTAssertTrue(kept[0].hasPrefix("unreadable "))
        XCTAssertFalse(FileManager.default.fileExists(atPath: envision.backupsDirectory.path), "nothing in the Envision's folder")
        XCTAssertTrue(omega.backups().isEmpty, "an unreadable copy is not a rotating backup")
    }

    func testResetAndTheSnapshotCostOnlyTheirOwnFiles() throws {
        XCTAssertTrue(envision.save(try marked("E")))
        XCTAssertTrue(omega.save(try marked("O")))
        omega.writePreEditSnapshot(try marked("O before"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: omega.preEditSnapshotURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: envision.preEditSnapshotURL.path))
        omega.deleteUserLayout()
        omega.clearPreEditSnapshot()
        XCTAssertFalse(FileManager.default.fileExists(atPath: omega.userLayoutURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: omega.preEditSnapshotURL.path))
        XCTAssertEqual(envision.load()?.device, "E", "the Envision's layout is where it was")
    }

    // MARK: The 2026-11-10 incident

    /// Two devices; the Omega's edit session was interrupted (its snapshot is on disk, its autosaved in-progress layout is in its file). The Envision starts
    /// up and runs its own recovery: it must change nothing, in either device's files.
    func testTheEnvisionsRecoveryNeverTouchesTheOmegasSnapshotOrLayout() throws {
        XCTAssertTrue(envision.save(try marked("Envision layout")))
        XCTAssertTrue(omega.save(try marked("Omega autosaved in progress")))
        omega.writePreEditSnapshot(try marked("Omega before the edit"))
        let before = snapshotOfFolder()
        XCTAssertTrue(before.keys.contains("/devices/omega/layout.before-edit.json"))

        XCTAssertNil(envision.recoverInterruptedEdit(current: envision.load()), "the Envision has no snapshot: nothing to recover")
        XCTAssertEqual(snapshotOfFolder(), before, "not one byte of any file changed, none added, none removed")
        XCTAssertEqual(envision.load()?.device, "Envision layout")

        // The same through the device the app builds, as the app does at startup.
        let device = EnvisionProDevice(layout: envision.load(), store: MappingStore(url: root.appendingPathComponent("envision-pro-mapping.json")), layoutStore: envision)
        device.recoverInterruptedEditIfNeeded()
        XCTAssertEqual(device.layout?.device, "Envision layout", "the Envision keeps its own layout")
        XCTAssertEqual(snapshotOfFolder().filter { !$0.key.contains("mapping") && !$0.key.contains("profiles") && !$0.key.contains("state/") },
                       before, "and the Omega's files are exactly as they were")
    }

    /// The reverse: the Envision's snapshot is on disk; the Omega's recovery must leave it and the Envision's layout alone, and recovers its own.
    func testTheOmegasRecoveryNeverTouchesTheEnvisionsFiles() throws {
        XCTAssertTrue(envision.save(try marked("Envision autosaved in progress")))
        envision.writePreEditSnapshot(try marked("Envision before the edit"))
        XCTAssertTrue(omega.save(try marked("Omega layout")))
        let envisionFiles = snapshotOfFolder().filter { !$0.key.hasPrefix("/devices/") }

        XCTAssertNil(omega.recoverInterruptedEdit(current: omega.load()))
        XCTAssertEqual(snapshotOfFolder().filter { !$0.key.hasPrefix("/devices/") }, envisionFiles)
        XCTAssertEqual(omega.load()?.device, "Omega layout")

        // Its own interrupted edit is recovered, and only that.
        omega.writePreEditSnapshot(try marked("Omega before the edit"))
        XCTAssertTrue(omega.save(try marked("Omega in progress")))
        let recovered = try XCTUnwrap(omega.recoverInterruptedEdit(current: omega.load()))
        XCTAssertEqual(recovered.device, "Omega before the edit")
        XCTAssertEqual(omega.load()?.device, "Omega before the edit")
        XCTAssertFalse(FileManager.default.fileExists(atPath: omega.preEditSnapshotURL.path), "its snapshot is cleared")
        XCTAssertEqual(omega.backups().compactMap { omega.load(from: $0)?.device }.contains("Omega in progress"), true, "the in-progress one is kept as a backup")
        XCTAssertEqual(snapshotOfFolder().filter { !$0.key.hasPrefix("/devices/") }, envisionFiles, "the Envision's snapshot and layout were not touched")
        XCTAssertTrue(FileManager.default.fileExists(atPath: envision.preEditSnapshotURL.path))
        XCTAssertEqual(envision.load()?.device, "Envision autosaved in progress")
    }

    /// The Envision's own recovery is what it always was.
    func testTheEnvisionsOwnRecoveryIsUnchanged() throws {
        XCTAssertTrue(envision.save(try marked("before")))
        let device = EnvisionProDevice(layout: envision.load(), store: MappingStore(url: root.appendingPathComponent("envision-pro-mapping.json")), layoutStore: envision)
        device.beginEditingLayout()
        XCTAssertTrue(FileManager.default.fileExists(atPath: envision.preEditSnapshotURL.path), "Edit layout wrote its snapshot through its own store")
        device.updateControl("a") { $0.label = "Changed" }
        device.autosaveLayoutNow()
        XCTAssertEqual(envision.load()?.control(id: "a")?.label, "Changed")
        // Quit while editing, and start again with a new device object.
        let next = EnvisionProDevice(layout: envision.load(), store: MappingStore(url: root.appendingPathComponent("envision-pro-mapping.json")), layoutStore: envision)
        next.recoverInterruptedEditIfNeeded()
        XCTAssertEqual(next.layout?.device, "before")
        XCTAssertNotEqual(next.layout?.control(id: "a")?.label, "Changed")
        XCTAssertEqual(envision.load()?.device, "before")
        XCTAssertFalse(FileManager.default.fileExists(atPath: envision.preEditSnapshotURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: omega.userLayoutURL.path), "nothing of any other device was made")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("devices").path))
        device.cancelEditingLayout()
    }
}
