import XCTest
import SwiftUI
@testable import GDHub

/// O7i-3 S5: the Layout menu, Undo and the Developer menu's Edit layout act on the controller selected in the sidebar (docs/plans/omega-plan.md; the owner,
/// 2026-12-09: Edit layout is one tool for every controller). The rules are pure (`LayoutMenu`, `LayoutEditingHost`), so they are tested without a menu
/// bar. Every test has throw-away folders; the Envision's files and the Omega's are two folders side by side, and nothing touches the data folder.
@MainActor
final class LayoutMenuTests: XCTestCase {
    private var root: URL!
    private var devices: [ListedDevice] = []
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private var bundledOmega: ControlLayout { ControlLayout.loadBundled(forDevice: "omega")! }
    private var fm: FileManager { .default }

    override func setUp() {
        root = fm.temporaryDirectory.appendingPathComponent("gdhub-layout-menu-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        devices.forEach { $0.endDeveloper() }
        devices = []
        try? fm.removeItem(at: root)
        XCTAssertFalse(fm.fileExists(atPath: LayoutStore(files: DeviceFiles.device("omega")).userLayoutURL.path), "a test wrote the Omega's layout into the shared test folder")
    }

    // MARK: Fixtures

    private var window: WindowLayout { WindowLayout(store: WindowLayoutStore(root: root)) }
    private var omegaStore: LayoutStore { LayoutStore(files: DeviceFiles.device("omega").inFolder(root)) }
    private var envisionStore: LayoutStore { LayoutStore(files: DeviceFiles.envision.inFolder(root), lights: .bundled) }

    private func envision(drawing: Bool = true) throws -> EnvisionProDevice {
        let layout = drawing ? try XCTUnwrap(ControlLayout.loadFromBundle()) : nil
        return EnvisionProDevice(layout: layout, store: MappingStore(url: root.appendingPathComponent("mapping.json")), layoutStore: envisionStore,
                                 windowLayout: window)
    }

    private func driver() -> DriverManager {
        let plist = root.appendingPathComponent("agent-\(UUID().uuidString).plist")
        fm.createFile(atPath: plist.path, contents: Data("x".utf8))
        let shell = FakeShell()
        shell.respond = { _ in (0, LaunchctlSamples.running) }
        return DriverManager(mode: .inApp, dext: RecordingDext(), agent: EngineAgent(shell: shell, installedPlistURL: plist),
                             embeddedBuild: "17", arguments: [])
    }

    private func omegaPage(drawing: Bool = true) -> ListedDevice {
        let files = DeviceFiles.device("omega").inFolder(root)
        let stores = ListedMappingStores(files: files, mapping: MappingStore(files: files),
                                         profiles: ProfilesStore(url: root.appendingPathComponent("envision-pro-profiles.json")), state: .forDevice(files),
                                         learned: LearnedKeysStore(files: files, groups: omega.learnableGroups))
        let d = ListedDevice(description: omega, layout: drawing ? omegaStore.load() : nil, mappingStores: stores, layoutStore: omegaStore, windowLayout: window)
        d.driverForDeveloper = driver()
        d.developerTemplateFolder = root.appendingPathComponent("scripts")
        d.developerReportDirectory = root.appendingPathComponent("reports")
        d.developerDefaults = UserDefaults(suiteName: "gdhub-layout-menu-\(UUID().uuidString)")!
        devices.append(d)
        return d
    }

    private func moveLabel(_ edit: EditableLayout, _ id: String = "a", x: Double = 0.7) {
        edit.updateControl(id) { $0.labelX = x; $0.labelY = 0.1; $0.labelAnchor = .center; $0.leader = nil }
    }

    private func pump(_ seconds: Double = 0.05) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    // MARK: Which controller, and whether the menu is there

    func testTheMenusActOnTheSelectedControllerAndOnlyOnIt() throws {
        let env = try envision()
        let om = omegaPage()
        XCTAssertTrue(LayoutMenu.selectedEdit(selected: nil, envision: env) === env.layoutEdit, "no listed controller selected: the Envision")
        XCTAssertTrue(LayoutMenu.selectedEdit(selected: om, envision: env) === om.layoutEdit, "the Omega selected: the Omega's own edit")
        let bare = ListedDevice(description: DeviceDescription(id: "plain", displayName: "Plain", identities: [DeviceIdentity(vendorId: 1, productId: 2, role: "linked")]),
                                layout: nil)
        XCTAssertNil(LayoutMenu.selectedEdit(selected: bare, envision: env), "a controller with no drawing has none: never the Envision's")
    }

    func testTheLayoutMenuIsHiddenWithoutDeveloperAndWithoutADrawing() throws {
        let env = try envision(), om = omegaPage()
        XCTAssertTrue(LayoutMenu.isShown(developer: true, host: env))
        XCTAssertTrue(LayoutMenu.isShown(developer: true, host: om))
        XCTAssertFalse(LayoutMenu.isShown(developer: false, host: env), "GDHub ▸ Developer is not ticked")
        XCTAssertFalse(LayoutMenu.isShown(developer: false, host: om))
        XCTAssertFalse(LayoutMenu.isShown(developer: true, host: omegaPage(drawing: false)), "no drawing: nothing to edit")
        XCTAssertFalse(LayoutMenu.isShown(developer: true, host: try envision(drawing: false)))
        XCTAssertNil(omegaPage(drawing: false).editableLayout)
        XCTAssertFalse(omegaPage(drawing: false).developerMenuItems.contains(.editLayout), "the Developer menu has no Edit layout either")
    }

    // MARK: Greyed from the mode gate

    func testEditLayoutIsGreyWhileAnotherModeIsOnForEachController() throws {
        let env = try envision()
        XCTAssertTrue(env.canBeginEditingLayout)
        XCTAssertTrue(env.beginRemapping())
        XCTAssertFalse(env.canBeginEditingLayout, "the Envision's Mapping is on")
        env.endRemapping()
        XCTAssertTrue(env.canBeginEditingLayout)

        let om = omegaPage()
        XCTAssertTrue(om.canBeginEditingLayout)
        XCTAssertTrue(om.mapping!.beginRemapping())
        pump()
        XCTAssertFalse(om.canBeginEditingLayout, "the Omega's Mapping is on")
        om.mapping!.endRemapping()
        pump()
        XCTAssertTrue(om.beginDeveloper())
        XCTAssertFalse(om.canBeginEditingLayout, "Developer mode")
        XCTAssertEqual(om.canBeginEditingLayout, om.modeGate.canBeginEditing)
        om.endDeveloper()
        XCTAssertTrue(om.mapping!.beginProfiles())
        pump()
        XCTAssertFalse(om.canBeginEditingLayout, "Profiles")
        om.mapping!.endProfiles()
        pump()
        om.mapping!.setMirror(up: true)
        XCTAssertTrue(om.mapping!.beginRelearn())
        pump()
        XCTAssertFalse(om.canBeginEditingLayout, "Re-learn (it holds Mapping on)")
        om.mapping!.endRelearn(); om.mapping!.endRemapping()
        XCTAssertTrue(om.mapping!.startLearnAll())
        pump()
        XCTAssertFalse(om.canBeginEditingLayout, "Learn all")
        om.mapping!.endLearnAll(); om.mapping!.endRemapping()
        pump()
        XCTAssertTrue(om.canBeginEditingLayout)
    }

    func testBeginEditingLayoutIsRefusedWhenGreyForEveryController() throws {
        let env = try envision()
        XCTAssertTrue(env.beginRemapping())
        env.beginEditingLayout()
        XCTAssertFalse(env.editor.isEditing)
        env.endRemapping()
        env.setEditingLayout(true)
        XCTAssertTrue(env.editor.isEditing, "the shared toggle starts it")
        env.setEditingLayout(false)
        XCTAssertFalse(env.editor.isEditing, "and Done ends it")
    }

    // MARK: Developer ▸ Edit layout on the Omega

    func testDeveloperEditLayoutOnTheOmegaTogglesItsEdit() throws {
        let om = omegaPage()
        XCTAssertTrue(om.developerMenuItems.contains(.editLayout))
        XCTAssertEqual(DeveloperMenuPlan.entries(om.developerMenuItems).prefix(3),
                       [.item(.developerMode), .divider, .item(.editLayout)], "between Developer mode and Learn all")
        let edit = try XCTUnwrap(om.editableLayout)
        XCTAssertFalse(edit.editor.isEditing)
        om.setEditingLayout(true)
        XCTAssertTrue(edit.editor.isEditing, "ticked")
        XCTAssertTrue(om.isEditingLayout)
        moveLabel(edit)
        om.setEditingLayout(false)
        XCTAssertFalse(edit.editor.isEditing, "off is Done: locked")
        XCTAssertEqual(omegaStore.load()?.control(id: "a")?.labelX, 0.7, "and saved in the Omega's own file")
        XCTAssertFalse(fm.fileExists(atPath: envisionStore.userLayoutURL.path))

        // Greyed (and refused) while Developer mode is on.
        XCTAssertTrue(om.beginDeveloper())
        XCTAssertFalse(om.canBeginEditingLayout)
        om.setEditingLayout(true)
        XCTAssertFalse(edit.editor.isEditing)
    }

    func testTheEnvisionsDeveloperMenuStillHasItsOwnEditLayout() throws {
        let env = try envision()
        XCTAssertTrue(env.developerMenuItems.contains(.editLayout))
        env.setEditingLayout(true)
        XCTAssertTrue(env.editor.isEditing)
        env.setEditingLayout(false)
        XCTAssertFalse(env.editor.isEditing)
    }

    // MARK: Restore layout from backup: the selected controller's store

    func testTheRestoreListIsTheSelectedControllersOwn() throws {
        let om = omegaPage()
        let omEdit = try XCTUnwrap(om.layoutEdit)
        // Nothing saved yet: only the built-in drawing, which is what the page draws.
        XCTAssertEqual(LayoutMenu.restoreItems(omEdit), [LayoutMenu.RestoreItem(title: "Built-in layout", url: nil)])

        om.setEditingLayout(true)
        moveLabel(omEdit, x: 0.6)
        omEdit.autosaveNow()
        moveLabel(omEdit, x: 0.65)
        om.setEditingLayout(false)
        let items = LayoutMenu.restoreItems(omEdit)
        XCTAssertEqual(items.first, LayoutMenu.RestoreItem(title: "Built-in layout", url: nil), "Built-in layout first")
        XCTAssertGreaterThanOrEqual(items.count, 2, "then the dated backups: \(items.map(\.title))")
        for item in items.dropFirst() {
            let url = try XCTUnwrap(item.url)
            XCTAssertTrue(url.resolvingSymlinksInPath().path.hasPrefix(omegaStore.backupsDirectory.resolvingSymlinksInPath().path), "an Omega backup lives in the Omega's folder: \(url.path)")
            XCTAssertNotEqual(url, omegaStore.beforeZonesURL, "the pinned copy is the 'Built-in layout' line")
            XCTAssertTrue(item.title.hasPrefix("layout "), item.title)
        }

        // The Envision's list is its own: the pinned copy first by its own name, and none of the Omega's.
        let env = try envision()
        XCTAssertTrue(LayoutMenu.restoreItems(env.layoutEdit).isEmpty, "the Envision has saved nothing in this folder")
        env.setEditingLayout(true)
        env.updateControl("a") { $0.labelX = 0.3; $0.labelY = 0.2; $0.labelAnchor = .center }
        env.layoutEdit.autosaveNow()
        env.setEditingLayout(false)
        let envItems = LayoutMenu.restoreItems(env.layoutEdit)
        XCTAssertEqual(envItems.first?.title, "layout before zones", "the Envision keeps its pinned copy's own name")
        XCTAssertEqual(envItems.first?.url, envisionStore.beforeZonesURL)
        XCTAssertNil(envItems.first { $0.title == "Built-in layout" })
        XCTAssertTrue(envItems.allSatisfy { $0.url.map { $0.resolvingSymlinksInPath().path.hasPrefix(envisionStore.backupsDirectory.resolvingSymlinksInPath().path) } ?? false })
        XCTAssertFalse(envItems.contains { $0.url?.path.contains("devices/omega") ?? false })
    }

    func testRestoringBuiltInAndABackupOnTheOmega() throws {
        let om = omegaPage()
        let edit = try XCTUnwrap(om.layoutEdit)
        om.setEditingLayout(true)
        moveLabel(edit, x: 0.6)
        om.setEditingLayout(false)
        XCTAssertNotEqual(om.layout, bundledOmega)
        edit.restoreBuiltIn()
        XCTAssertEqual(om.layout, bundledOmega, "Built-in layout puts the bundled drawing back")
        XCTAssertEqual(omegaStore.load(), bundledOmega, "and saves it as the Omega's layout")
        XCTAssertEqual(om.mapping?.layout, bundledOmega)
        let backup = try XCTUnwrap(LayoutMenu.restoreItems(edit).dropFirst().compactMap(\.url).first)
        edit.restore(from: backup)
        XCTAssertNotNil(om.layout)
        XCTAssertFalse(fm.fileExists(atPath: envisionStore.userLayoutURL.path))
    }

    // MARK: Undo only for the selected controller

    func testUndoIsForTheSelectedControllerOnly() throws {
        let env = try envision()
        let om = omegaPage()
        // Both are being edited at once: each has its own snapshot, files and steps.
        env.setEditingLayout(true)
        om.setEditingLayout(true)
        XCTAssertFalse(LayoutMenu.undoEnabled(env.layoutEdit), "no step yet")
        XCTAssertFalse(LayoutMenu.undoEnabled(om.layoutEdit))
        env.updateControl("a") { $0.labelX = 0.3; $0.labelY = 0.2; $0.labelAnchor = .center }
        env.layoutEdit.editor.closeUndoBurst()
        XCTAssertTrue(LayoutMenu.undoEnabled(env.layoutEdit))
        XCTAssertFalse(LayoutMenu.undoEnabled(om.layoutEdit), "the Envision's step is not the Omega's")
        XCTAssertTrue(fm.fileExists(atPath: envisionStore.preEditSnapshotURL.path))
        XCTAssertTrue(fm.fileExists(atPath: omegaStore.preEditSnapshotURL.path), "each edit has a snapshot of its own")

        // The Omega is selected: Undo is off, the Envision's step is not reachable from there.
        let target = try XCTUnwrap(LayoutMenu.selectedEdit(selected: om, envision: env))
        XCTAssertFalse(LayoutMenu.undoEnabled(target))
        moveLabel(target)
        target.editor.closeUndoBurst()
        XCTAssertTrue(LayoutMenu.undoEnabled(target))
        let envBefore = env.layout
        target.undoEdit()
        XCTAssertEqual(om.layout, bundledOmega, "the Omega's step is undone")
        XCTAssertEqual(env.layout, envBefore, "the Envision's layout is untouched")
        XCTAssertTrue(LayoutMenu.undoEnabled(env.layoutEdit), "its step is still there for when it is selected")

        // Not editing: nothing to undo; a controller with nothing: off.
        om.setEditingLayout(false)
        XCTAssertFalse(LayoutMenu.undoEnabled(om.layoutEdit))
        XCTAssertFalse(LayoutMenu.undoEnabled(nil))
        env.layoutEdit.cancel()
    }

    // MARK: Leaving the page, unticking Developer

    func testEndingTheEditOfAListedPageKeepsTheLayoutAndLeavesTheEnvisionsEditOpen() throws {
        let env = try envision()
        let om = omegaPage()
        env.setEditingLayout(true)
        om.setEditingLayout(true)
        moveLabel(om.layoutEdit!)
        // What `RootView` calls for every listed controller when the page is left or GDHub ▸ Developer is unticked.
        om.endEditingLayout()
        XCTAssertFalse(om.isEditingLayout)
        XCTAssertEqual(omegaStore.load()?.control(id: "a")?.labelX, 0.7, "the layout is kept, as Done keeps it")
        XCTAssertFalse(fm.fileExists(atPath: omegaStore.preEditSnapshotURL.path), "the Omega's snapshot is gone")
        XCTAssertTrue(env.editor.isEditing, "the Envision's edit stays open (today's behaviour)")
        XCTAssertTrue(fm.fileExists(atPath: envisionStore.preEditSnapshotURL.path))
        om.endEditingLayout()                       // nothing is editing: nothing happens
        XCTAssertFalse(om.isEditingLayout)
        XCTAssertTrue(om.mapping?.canBeginRemapping ?? false, "Mapping may start again")
        env.layoutEdit.cancel()
    }

    func testLeavingTheLayoutMenusBeginAndDoneForAHostWithNoDrawingDoNothing() throws {
        let bare = omegaPage(drawing: false)
        bare.beginEditingLayout()
        bare.setEditingLayout(true)
        XCTAssertFalse(bare.isEditingLayout)
        bare.endEditingLayout()
        XCTAssertNil(bare.layoutEdit)
    }

    // MARK: Mapping model

    func testTheMappingModelHoldsTheEnginesProfileWhileTheLayoutIsEdited() throws {
        let om = omegaPage()
        let m = try XCTUnwrap(om.mapping)
        XCTAssertFalse(m.editingLevel)
        var changes = 0
        let sub = m.objectWillChange.sink { changes += 1 }
        om.beginEditingLayout()
        XCTAssertTrue(m.editingLevel, "the engine switches no profile while Edit layout is on")
        XCTAssertGreaterThan(changes, 0, "AppModel's editing-level watcher is told")
        om.layoutEdit?.cancel()
        sub.cancel()
        XCTAssertFalse(m.editingLevel)
    }
}
