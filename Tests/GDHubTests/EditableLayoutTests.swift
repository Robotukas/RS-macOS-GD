import XCTest
@testable import GDHub

/// O7i-3 S1: the layout-editing model (`EditableLayout`) works for any controller's store. Every test uses a throw-away folder of its own (the Omega's store
/// is `devices/omega/...` in it); nothing here touches the real data folder, and the shared per-process test folder must never get an Omega layout file
/// (the frozen drawing tests read the bundled Omega drawing because it has none).
@MainActor
final class EditableLayoutTests: XCTestCase {
    private var root: URL!
    private var omega: LayoutStore!
    private var envision: LayoutStore!
    private var fm: FileManager { .default }

    override func setUp() {
        root = fm.temporaryDirectory.appendingPathComponent("gdhub-editable-layout-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        omega = LayoutStore(files: DeviceFiles.device("omega").inFolder(root))
        envision = LayoutStore(files: DeviceFiles.envision.inFolder(root), lights: .bundled)
    }

    override func tearDown() {
        try? fm.removeItem(at: root)
        // The shared test folder (the one the frozen drawing tests use) must hold no Omega layout.
        let shared = LayoutStore(files: DeviceFiles.device("omega"))
        XCTAssertFalse(fm.fileExists(atPath: shared.userLayoutURL.path), "a test wrote the Omega's layout into the shared test folder")
    }

    private func omegaDrawing() throws -> ControlLayout { try XCTUnwrap(omega.loadFromBundle()) }

    private func edit(_ store: LayoutStore, layout: ControlLayout? = nil) throws -> EditableLayout {
        EditableLayout(layout: try layout ?? XCTUnwrap(store.loadFromBundle()), store: store)
    }

    private func labelX(_ e: EditableLayout, _ id: String) -> Double? { e.layout?.control(id: id)?.labelX }

    /// Every file under the folder with its bytes, by path relative to the folder.
    private func snapshotOfFolder() -> [String: Data] {
        var out: [String: Data] = [:]
        let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        while let u = e?.nextObject() as? URL {
            guard (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, let data = try? Data(contentsOf: u) else { continue }
            out[u.path.components(separatedBy: root.lastPathComponent + "/").last ?? u.path] = data
        }
        return out
    }

    // MARK: The session

    /// A restore ends the edit session as Done does (found while building O7i-3 S4, 2026-12-09): the before-edit snapshot is gone once the restored
    /// layout is on disk, and the pending autosave does not write the edited layout over it — so the next start keeps the restored layout instead of
    /// taking the snapshot for an interrupted edit and putting the old layout back.
    func testARestoreDuringAnEditIsWhatTheNextStartKeeps() throws {
        let drawing = try omegaDrawing()
        let id = try XCTUnwrap(drawing.controls.first(where: { $0.labelX != nil })?.id)
        let e = try edit(omega, layout: drawing)
        XCTAssertTrue(omega.save(drawing))
        e.begin()
        e.updateControl(id) { $0.labelX = ($0.labelX ?? 0) + 0.1 }
        e.autosaveNow()                                                     // the session's first write keeps a backup of the drawing
        let backup = try XCTUnwrap(omega.backups().first)
        e.updateControl(id) { $0.labelX = ($0.labelX ?? 0) + 0.1 }         // another edit: an autosave is pending
        e.restore(from: backup)
        XCTAssertFalse(e.editor.isEditing)
        XCTAssertFalse(fm.fileExists(atPath: omega.preEditSnapshotURL.path), "the before-edit snapshot is gone after a restore")
        let restored = try XCTUnwrap(e.layout)
        RunLoop.current.run(until: Date().addingTimeInterval(0.7))         // past the autosave's delay
        XCTAssertEqual(omega.load(from: omega.userLayoutURL), restored, "no pending autosave wrote the edited layout over the restore")
        // The next start: a new editing model over the same files.
        let next = EditableLayout(layout: omega.load(from: omega.userLayoutURL), store: omega)
        next.recoverInterruptedEditIfNeeded()
        XCTAssertEqual(next.layout, restored, "the next start keeps the restored layout")
    }

    func testBeginWritesTheSnapshotEvenWithNoOmegaFolderYet() throws {
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("devices").path), "nothing of the Omega exists yet")
        let e = try edit(omega)
        e.begin()
        XCTAssertTrue(e.editor.isEditing)
        XCTAssertTrue(fm.fileExists(atPath: omega.preEditSnapshotURL.path), "the snapshot is there although devices/omega/ was not")
        XCTAssertEqual(omega.load(from: omega.preEditSnapshotURL), try omegaDrawing())
        XCTAssertFalse(fm.fileExists(atPath: envision.preEditSnapshotURL.path))
        e.cancel()
        XCTAssertFalse(fm.fileExists(atPath: omega.preEditSnapshotURL.path))
    }

    func testAutosaveBacksUpOncePerSession() throws {
        let drawing = try omegaDrawing()
        let id = try XCTUnwrap(drawing.controls.first?.id)
        XCTAssertTrue(omega.save(drawing))
        let e = try edit(omega, layout: drawing)
        e.begin()
        let before = try Data(contentsOf: omega.userLayoutURL)

        e.updateControl(id) { $0.labelX = 0.11 }
        e.autosaveNow()
        XCTAssertEqual(omega.backups().count, 1, "the first write of the session keeps the state before the edit")
        XCTAssertEqual(try Data(contentsOf: omega.backups()[0]), before)
        e.updateControl(id) { $0.labelX = 0.12 }
        e.autosaveNow()
        e.updateControl(id) { $0.labelX = 0.13 }
        e.autosaveNow()
        XCTAssertEqual(omega.backups().count, 1, "later autosaves of the same session write none")

        e.updateControl(id) { $0.labelX = 0.14 }
        e.lock()
        XCTAssertEqual(omega.backups().count, 2, "Done keeps one more")
        XCTAssertEqual(omega.load()?.control(id: id)?.labelX, 0.14)

        e.begin()                                           // a second session starts afresh
        e.updateControl(id) { $0.labelX = 0.2 }
        e.autosaveNow()
        XCTAssertEqual(omega.backups().count, 3)
        e.cancel()
    }

    func testDoneRemovesTheSnapshotOnlyAfterAGoodWrite() throws {
        let drawing = try omegaDrawing()
        let id = try XCTUnwrap(drawing.controls.first?.id)
        let e = try edit(omega, layout: drawing)
        e.begin()
        e.updateControl(id) { $0.labelX = 0.31 }
        // A file the layout cannot be written over: a folder in its place.
        let blocker = omega.userLayoutURL
        try fm.createDirectory(at: blocker.appendingPathComponent("in the way"), withIntermediateDirectories: true)
        var logged: [String] = []
        e.log = { logged.append($0) }
        e.lock()
        XCTAssertFalse(e.editor.isEditing, "Done leaves edit mode either way")
        XCTAssertTrue(fm.fileExists(atPath: omega.preEditSnapshotURL.path), "the write failed, so the snapshot is kept")
        XCTAssertEqual(logged, ["Layout could not be saved"])

        try fm.removeItem(at: blocker)
        e.lock()
        XCTAssertFalse(fm.fileExists(atPath: omega.preEditSnapshotURL.path), "the file holds the layout now, so the snapshot is gone")
        XCTAssertEqual(logged.last, "layout saved")
        XCTAssertEqual(omega.load()?.control(id: id)?.labelX, 0.31)
    }

    func testCancelRestoresTheLayoutAndTheFile() throws {
        let drawing = try omegaDrawing()
        let id = try XCTUnwrap(drawing.controls.first?.id)
        XCTAssertTrue(omega.save(drawing))
        let saved = try Data(contentsOf: omega.userLayoutURL)
        let e = try edit(omega, layout: drawing)
        e.begin()
        e.updateControl(id) { $0.labelX = 0.42 }
        e.autosaveNow()
        XCTAssertNotEqual(try Data(contentsOf: omega.userLayoutURL), saved, "the autosave wrote the edit")
        e.editor.zoom = 2
        e.cancel()
        XCTAssertEqual(e.layout, drawing)
        XCTAssertEqual(try Data(contentsOf: omega.userLayoutURL), saved)
        XCTAssertFalse(fm.fileExists(atPath: omega.preEditSnapshotURL.path))
        XCTAssertFalse(e.editor.isEditing)
        XCTAssertEqual(e.editor.zoom, 1)
    }

    func testUndoPutsTheLayoutBack() throws {
        let drawing = try omegaDrawing()
        let id = try XCTUnwrap(drawing.controls.first?.id)
        let e = try edit(omega, layout: drawing)
        XCTAssertFalse(e.canUndoEdit, "not while it is not editing")
        e.begin()
        e.updateControl(id) { $0.labelX = 0.5 }
        XCTAssertEqual(labelX(e, id), 0.5)
        XCTAssertTrue(e.canUndoEdit)
        e.undoEdit()
        XCTAssertEqual(e.layout, drawing)
        e.cancel()
    }

    func testResetGivesTheOmegasBundledDrawing() throws {
        let drawing = try omegaDrawing()
        let id = try XCTUnwrap(drawing.controls.first?.id)
        var changed = drawing
        _ = changed.updateZoneItem(id) { $0.labelX = 0.77 }
        XCTAssertTrue(omega.save(changed))
        let e = try edit(omega, layout: changed)
        e.begin()
        e.reset()
        XCTAssertEqual(e.layout, drawing, "the Omega's own drawing, not the Envision's")
        XCTAssertEqual(e.zoneGeometry.count, 34)
        XCTAssertFalse(fm.fileExists(atPath: omega.userLayoutURL.path), "the saved layout is gone")
        e.undoEdit()
        XCTAssertEqual(e.layout, changed, "Undo puts the layout back")
        e.cancel()
    }

    func testTheHooksSeeEveryLayoutChange() throws {
        let drawing = try omegaDrawing()
        let id = try XCTUnwrap(drawing.controls.first?.id)
        let e = try edit(omega, layout: drawing)
        var changes = 0, willChanges = 0
        e.onChange = { changes += 1 }
        let c = e.objectWillChange.sink { willChanges += 1 }
        e.updateControl(id) { $0.labelX = 0.6 }
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(willChanges, 1)
        e.setFont { $0.size = 9 }
        e.setGutters(for: .front, left: 20)
        XCTAssertEqual(changes, 3)
        XCTAssertEqual(e.layout?.font.size, 9)
        XCTAssertEqual(e.layout?.gutters(for: .front).left, 20)
        c.cancel()
    }

    // MARK: The 2026-11-10 incident, with two EditableLayouts

    func testAnotherControllersEditNeverWritesTheOmegasFiles() throws {
        let odrawing = try omegaDrawing()
        let oid = try XCTUnwrap(odrawing.controls.first?.id)
        let o = try edit(omega, layout: odrawing)
        o.begin()
        o.updateControl(oid) { $0.labelX = 0.9 }
        o.autosaveNow()
        let omegaFiles = snapshotOfFolder()
        XCTAssertTrue(omegaFiles.keys.contains("devices/omega/layout.before-edit.json"))

        // The Envision's whole session (begin, edits, autosave, Done, Cancel, recovery, reset) changes nothing of the Omega's.
        let e = try edit(envision)
        let eid = try XCTUnwrap(e.layout?.controls.first?.id)
        e.recoverInterruptedEditIfNeeded()
        XCTAssertEqual(snapshotOfFolder(), omegaFiles, "its recovery found no snapshot of its own and changed nothing")
        e.begin()
        e.updateControl(eid) { $0.labelX = 0.1 }
        e.autosaveNow()
        e.lock()
        e.begin()
        e.reset()
        e.cancel()
        XCTAssertEqual(snapshotOfFolder().filter { $0.key.hasPrefix("devices/") }, omegaFiles, "not one byte of devices/omega changed")
        XCTAssertEqual(omega.load()?.control(id: oid)?.labelX, 0.9)
        o.cancel()
    }

    func testTheOmegasEditNeverWritesTheEnvisionsFilesAndItsOwnRecoveryIsItsOwn() throws {
        let e = try edit(envision)
        let eid = try XCTUnwrap(e.layout?.controls.first?.id)
        e.begin()
        e.updateControl(eid) { $0.labelX = 0.15 }
        e.autosaveNow()
        let envisionFiles = snapshotOfFolder()
        XCTAssertTrue(envisionFiles.keys.contains(envision.files.layoutBeforeEdit))

        let drawing = try omegaDrawing()
        let oid = try XCTUnwrap(drawing.controls.first?.id)
        let o = try edit(omega, layout: drawing)
        o.recoverInterruptedEditIfNeeded()
        XCTAssertEqual(snapshotOfFolder(), envisionFiles, "no snapshot of its own: nothing recovered, nothing touched")
        o.begin()
        o.updateControl(oid) { $0.labelX = 0.8 }
        o.autosaveNow()
        XCTAssertEqual(snapshotOfFolder().filter { !$0.key.hasPrefix("devices/") }, envisionFiles, "the Envision's files are exactly as they were")

        // The app is quit while the Omega edits: a new EditableLayout on its store recovers its own snapshot, and only that.
        let next = try edit(omega, layout: omega.load())
        XCTAssertEqual(next.layout?.control(id: oid)?.labelX, 0.8, "the autosaved in-progress layout was loaded")
        next.recoverInterruptedEditIfNeeded()
        XCTAssertEqual(next.layout, drawing)
        XCTAssertEqual(omega.load(), drawing)
        XCTAssertFalse(fm.fileExists(atPath: omega.preEditSnapshotURL.path))
        XCTAssertEqual(snapshotOfFolder().filter { !$0.key.hasPrefix("devices/") }, envisionFiles, "still the Envision's files untouched")
        e.cancel()
    }

    // MARK: The Envision through the forwarders

    func testAnEnvisionSessionThroughTheForwardersWritesTheSameBytesAsEncode() throws {
        let start = try XCTUnwrap(envision.load())
        let id = try XCTUnwrap(start.controls.first?.id)
        let d = EnvisionProDevice(layout: start, store: MappingStore(url: root.appendingPathComponent("envision-pro-mapping.json")), layoutStore: envision)
        XCTAssertTrue(d.layoutEdit.layout == d.layout && d.layout == start)
        var told = 0
        let c = d.objectWillChange.sink { told += 1 }

        d.beginEditingLayout()
        XCTAssertTrue(d.editor.isEditing)
        XCTAssertTrue(d.editor === d.layoutEdit.editor)
        d.updateControl(id) { $0.labelX = 0.25 }
        XCTAssertGreaterThan(told, 0, "the device's views are told when the layout will change")
        d.autosaveLayoutNow()
        var expected = start
        _ = expected.updateZoneItem(id) { $0.labelX = 0.25 }
        XCTAssertEqual(try Data(contentsOf: envision.userLayoutURL), try LayoutStore.encode(expected))
        XCTAssertEqual(d.zoneGeometry, d.layoutEdit.zoneGeometry)

        _ = expected.updateZoneItem(id) { $0.labelX = 0.35 }
        d.layout = expected                                  // the forwarder's setter goes through the same didSet
        d.lockLayout()
        XCTAssertEqual(try Data(contentsOf: envision.userLayoutURL), try LayoutStore.encode(expected))
        XCTAssertFalse(fm.fileExists(atPath: envision.preEditSnapshotURL.path))
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("devices").path), "no other controller's folder was made")
        c.cancel()
    }
}
