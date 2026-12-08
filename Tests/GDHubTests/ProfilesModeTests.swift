import XCTest
@testable import GDHub

/// P6: Profiles mode on the device and its controller: the mode gate, every edit saved once through `ProfilesStore` (with its backup), what the chip's
/// New profile / Rename / Delete and the panel's moves do to the file, and that a switch is only asked of the engine. Throw-away folder; no layout.
@MainActor
final class ProfilesModeTests: XCTestCase {
    private var dir: URL!
    private var store: MappingStore!
    private var profilesStore: ProfilesStore!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-profmode-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        store = MappingStore(url: dir.appendingPathComponent("envision-pro-mapping.json"))
        profilesStore = ProfilesStore(besides: store, files: .envision)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    /// Records what the controller model asks of the engine.
    private final class Spy: ControllerRemote, @unchecked Sendable {
        let picked = Locked<[String]>([])
        func apply(_ setting: SleepSetting) {}
        func giveBack() {}
        func refreshProfileSoon() {}
        func selectProfile(id: String) { picked.update { $0.append(id) } }
    }

    private func make() -> (device: EnvisionProDevice, control: ControllerStatusModel, spy: Spy, controller: ProfilesController) {
        let game = AppMatch(bundleID: "com.example.game", path: nil, name: "Game")
        profilesStore.save(ProfilesFile(profiles: [Profile(id: "A", name: "Default", colour: "#00FF00"), Profile(id: "B", name: "Racing", colour: "#FF0000"),
                                                  Profile(id: "C", name: "Shooter", colour: "#0000FF")],
                                        apps: [ProfileApp(match: game, profiles: ["B", "C"])], otherApps: ["A"]))
        let device = EnvisionProDevice(layout: nil, store: store)
        let spy = Spy()
        let control = ControllerStatusModel(lights: .bundled, remote: spy)
        var r = EngineControllerReadout()
        r.profile = ProfileReadout(id: "B", name: "Racing", colour: "#FF0000")
        r.frontApp = FrontAppReadout(bundleID: "com.example.game", name: "Game")
        control.receive(r)
        return (device, control, spy, ProfilesController(device: device, control: control))
    }

    private func saved() throws -> ProfilesFile { try XCTUnwrap(try profilesStore.loadStrict()) }

    // MARK: The mode

    func testTheGateAllowsTheModeOnlyWhereNothingElseIsOpenAndSetsTheEditingLevel() {
        XCTAssertTrue(ModeGate().canBeginProfiles)
        XCTAssertTrue(ModeGate(remapping: true).canBeginProfiles, "Mapping is ended by it")
        for blocked in [ModeGate(isEditing: true), ModeGate(devOn: true), ModeGate(relearning: true), ModeGate(learning: .single),
                        ModeGate(displayOnly: true), ModeGate(profiling: true)] {
            XCTAssertFalse(blocked.canBeginProfiles)
        }
        let on = ModeGate(profiling: true)
        XCTAssertTrue(on.editingLevel)
        XCTAssertFalse(on.canBeginRemapping)
        XCTAssertFalse(on.mappingButtonEnabled, "Mapping is not shown while Profiles is on")
        XCTAssertFalse(on.canBeginEditing)
        XCTAssertFalse(on.canBeginDeveloper)
        XCTAssertFalse(on.canBeginRelearn)
        XCTAssertFalse(on.learnAllEnabled)
        XCTAssertEqual(on.clickAction(on: .label), .none)
        XCTAssertEqual(on.clickAction(on: .hotspot), .none)
    }

    func testTheDeviceBeginsAndEndsTheModeAndEndsMapping() {
        let (d, _, _, _) = make()
        XCTAssertTrue(d.beginRemapping())
        XCTAssertTrue(d.beginProfiles())
        XCTAssertTrue(d.isEditingProfiles)
        XCTAssertFalse(d.isRemapping, "Profiles mode ends Mapping")
        XCTAssertTrue(d.modeGate.editingLevel)
        XCTAssertFalse(d.beginRemapping())
        d.endProfiles()
        XCTAssertFalse(d.isEditingProfiles)
        XCTAssertTrue(d.beginRemapping())
        d.displayOnly = true
        d.endRemapping()
        XCTAssertFalse(d.beginProfiles(), "a display-only copy cannot edit profiles")
    }

    // MARK: Saving

    func testAnEditIsSavedOnceWithItsBackupAndANoChangeSavesNothing() throws {
        let (d, _, _, _) = make()
        let backups = profilesStore.backups().count
        XCTAssertTrue(d.editProfiles { $0.renameProfile(id: "B", to: "Wet") })
        XCTAssertEqual(try saved().profile(id: "B")?.name, "Wet")
        XCTAssertEqual(d.profiles.profile(id: "B")?.name, "Wet")
        XCTAssertEqual(profilesStore.backups().count, backups + 1, "the file as it was is kept")
        XCTAssertFalse(d.editProfiles { $0.renameProfile(id: "B", to: "Wet") }, "nothing changed")
        XCTAssertFalse(d.editProfiles { _ in false })
        XCTAssertEqual(profilesStore.backups().count, backups + 1)
        d.displayOnly = true
        XCTAssertFalse(d.editProfiles { $0.renameProfile(id: "B", to: "No") })
        XCTAssertEqual(try saved().profile(id: "B")?.name, "Wet")
    }

    func testAnEditToTheActiveProfileKeepsTheMappingShownTrue() throws {
        let (d, _, _, _) = make()
        d.adoptActiveProfile(id: "B")
        d.setOutput(.pad(.y), for: "g1")
        XCTAssertTrue(d.editProfiles { $0.setVolumeKeys(on: false, in: "B") })
        XCTAssertEqual(d.mapping.effectiveOutput("g2"), .nothing, "the volume keys of the profile on screen follow the edit")
        XCTAssertEqual(d.mapping.effectiveOutput("g1"), .pad(.y))
        XCTAssertEqual(try saved().profile(id: "B")?.outputs["g2"], .nothing)
    }

    // MARK: What the chip and the panel ask

    func testTheChipIsAvailableOnlyWhereTheEngineHoldsTheControllerAndSaysWhichProfile() {
        let (_, control, _, controller) = make()
        XCTAssertTrue(controller.chipAvailable)
        XCTAssertEqual(controller.chipModel.chipText, "Racing · Game")
        let displayOnly = ControllerStatusModel(lights: .bundled, remote: nil)
        XCTAssertFalse(ProfilesController(device: controller.device, control: displayOnly).chipAvailable)
        let engineWithNoProfile = ControllerStatusModel(lights: .bundled, remote: Spy())
        XCTAssertFalse(ProfilesController(device: controller.device, control: engineWithNoProfile).chipAvailable, "hidden until the engine says a profile")
        _ = control
    }

    func testNewProfileFromTheChipMakesACopyAddsItToTheAppAndSwitchesToIt() throws {
        let (d, _, spy, c) = make()
        d.setOutput(.pad(.y), for: "g1")                           // the active profile (B once adopted)
        d.adoptActiveProfile(id: "B")
        d.setOutput(.pad(.x), for: "g1")
        c.perform(.newProfile(from: "B", folder: nil, list: .app("com.example.game")))
        XCTAssertEqual(c.sheet, .newProfile(from: "B", folder: nil, list: .app("com.example.game")))
        c.confirmNewProfile(name: "Wet", folder: nil, from: "B", list: .app("com.example.game"))
        let f = try saved()
        let made = try XCTUnwrap(f.profiles.first { $0.name == "Wet" })
        XCTAssertEqual(made.outputs, ["g1": .pad(.x)], "a copy of the current profile")
        XCTAssertEqual(made.colour, "#FFFF00", "the next free colour: Green, Red and Blue are taken, so Yellow")
        XCTAssertEqual(f.ids(in: .app("com.example.game")), ["B", "C", made.id])
        XCTAssertEqual(spy.picked.get(), [made.id], "the chip is told to use it now")
        XCTAssertNil(c.sheet)
    }

    func testNewProfileForAnotherAppIsNotSwitchedToButNewProfileInAFolderIsPlaced() throws {
        let (d, _, spy, c) = make()
        d.editProfiles { $0.createFolder(name: "Racing", id: "F") != nil }
        c.confirmNewProfile(name: "Elsewhere", folder: "F", from: "A", list: .otherApps)
        let made = try XCTUnwrap(try saved().profiles.first { $0.name == "Elsewhere" })
        XCTAssertEqual(made.folder, "F")
        XCTAssertEqual(try saved().otherApps, ["A", made.id])
        XCTAssertEqual(spy.picked.get(), [], "the app in front is Game, so Any other app's list is not in use now")
        c.confirmNewProfile(name: "Loose", folder: "F", from: nil, list: nil)
        XCTAssertNotNil(try saved().profiles.first { $0.name == "Loose" })
        XCTAssertEqual(try saved().otherApps.count, 2, "a profile with no list is only in the library")
        c.confirmNewProfile(name: "  ", folder: nil, from: nil, list: nil)
        XCTAssertEqual(try saved().profiles.count, 5, "an empty name makes nothing")
    }

    func testDeletingTheProfileInUseSwitchesToTheNextOfTheApp() throws {
        let (_, _, spy, c) = make()
        c.confirmDelete(profile: "B")
        XCTAssertNil(try saved().profile(id: "B"))
        XCTAssertEqual(try saved().ids(in: .app("com.example.game")), ["C"])
        XCTAssertEqual(spy.picked.get(), ["C"], "the engine is asked to use what the app now starts on")
        XCTAssertEqual(c.message, "\"Racing\" deleted. The chip is back on Shooter.")
        // A profile that is not in use is deleted without a switch.
        c.confirmDelete(profile: "A")
        XCTAssertNotNil(try saved().profile(id: "A"), "Any other app keeps its only profile")
        XCTAssertEqual(spy.picked.get(), ["C"])
    }

    func testRenameColourAndTheVolumeTick() throws {
        let (_, _, _, c) = make()
        c.confirmRename(profile: "B", name: "Wet")
        c.perform(.recolour(profile: "B", hex: "#FF8000"))
        c.perform(.toggleVolume(profile: "B"))
        XCTAssertEqual(try saved().profile(id: "B")?.name, "Wet")
        XCTAssertEqual(try saved().profile(id: "B")?.colour, "#FF8000")
        XCTAssertEqual(try saved().profile(id: "B")?.outputs, ["g2": .nothing, "g3": .nothing, "g4": .nothing])
        c.perform(.toggleVolume(profile: "B"))
        XCTAssertEqual(try saved().profile(id: "B")?.outputs, [:])
    }

    func testFoldersAreMadeRenamedMovedAndDeletedWithTheirContentsMovingUp() throws {
        let (_, _, _, c) = make()
        c.confirmNewFolder(name: "Racing", parent: nil)
        let racing = try XCTUnwrap(try saved().folders.first)
        XCTAssertEqual(c.selection, .folder(racing.id), "the new folder is selected")
        c.confirmNewFolder(name: "Sim", parent: racing.id)
        let sim = try XCTUnwrap(try saved().folders.first { $0.name == "Sim" })
        XCTAssertTrue(c.open.contains(racing.id))
        c.perform(.moveProfileToFolder(profile: "B", folder: sim.id))
        c.perform(.moveAppToFolder(key: "com.example.game", folder: sim.id))
        XCTAssertEqual(c.message, "Game moved to Racing ▸ Sim.")
        c.confirmRenameFolder(id: sim.id, name: "Simulators")
        XCTAssertEqual(try saved().folder(id: sim.id)?.name, "Simulators")
        c.select(.folder(sim.id))
        c.confirmDeleteFolder(id: sim.id)
        XCTAssertEqual(try saved().profile(id: "B")?.folder, racing.id)
        XCTAssertEqual(try saved().app(key: "com.example.game")?.folder, racing.id, "the game moves up too")
        XCTAssertEqual(c.selection, .folder(racing.id), "the selection goes to the folder above")
        c.perform(.moveFolder(id: racing.id, parent: racing.id))
        XCTAssertEqual(c.message, "A folder cannot go inside itself.")
        XCTAssertTrue(c.messageIsWarning)
    }

    func testADropOnAFolderMovesAndSaysSo() throws {
        let (d, _, _, c) = make()
        d.editProfiles { $0.createFolder(name: "Games", id: "G") != nil }
        XCTAssertTrue(c.drop(ProfilesPanelModel.Payload.game("com.example.game").text, onto: "G"))
        XCTAssertEqual(try saved().app(key: "com.example.game")?.folder, "G")
        XCTAssertFalse(c.drop("nonsense", onto: "G"))
        XCTAssertFalse(c.drop(ProfilesPanelModel.Payload.folder("G").text, onto: "G"))
        XCTAssertEqual(c.message, "A folder cannot go inside itself.")
    }

    func testAddAppPutsItInTheSelectedFolderWithACopyOfTheDefaultProfile() throws {
        let (d, _, _, c) = make()
        d.editProfiles { $0.createFolder(name: "Desktop", id: "D") != nil }
        c.select(.folder("D"))
        c.perform(.addApp(AppMatch(bundleID: "com.apple.Safari", path: "/Applications/Safari.app", name: "Safari")))
        let entry = try XCTUnwrap(try saved().app(key: "com.apple.Safari"))
        XCTAssertEqual(entry.folder, "D")
        XCTAssertEqual(try saved().profile(id: entry.profiles[0])?.name, "Default")
        XCTAssertEqual(c.message, "Safari added, with a copy of Default.")
        c.perform(.addApp(AppMatch(bundleID: "com.apple.Safari", path: "/Applications/Safari.app", name: "Safari")))
        XCTAssertTrue(c.messageIsWarning, "an app that is there already is not added twice")
        c.perform(.removeApp(key: "com.apple.Safari"))
        XCTAssertNil(try saved().app(key: "com.apple.Safari"))
    }

    func testEditMappingAsksTheEngineThenOpensMappingOnThatProfile() throws {
        let (d, _, spy, c) = make()
        c.perform(.editProfiles)
        XCTAssertTrue(d.isEditingProfiles)
        XCTAssertEqual(c.selection, .anyOtherApp, "Game has no folder")
        c.perform(.editMapping("C"))
        XCTAssertEqual(spy.picked.get(), ["C"])
        XCTAssertFalse(d.isEditingProfiles)
        XCTAssertTrue(d.isRemapping)
        d.setOutput(.pad(.y), for: "g1")
        XCTAssertEqual(try saved().profile(id: "C")?.outputs, ["g1": .pad(.y)], "Mapping edits the profile that was chosen")
        XCTAssertEqual(try saved().profile(id: "B")?.outputs, [:])
    }

    func testEditProfilesOpensOnTheFolderOfTheAppInFront() throws {
        let (d, _, _, c) = make()
        d.editProfiles { f in f.createFolder(name: "Racing", id: "F1"); f.createFolder(name: "Sim", in: "F1", id: "F2"); return f.moveApp(key: "com.example.game", to: "F2") }
        c.perform(.editProfiles)
        XCTAssertEqual(c.selection, .folder("F2"))
        XCTAssertEqual(c.open, ["F1"], "the folders above it are open so it shows in the tree")
        XCTAssertEqual(c.panelModel.treeRows().filter(\.isSelected).map(\.name), ["Sim"])
    }

    func testSwitchingWritesNoProfilesFile() throws {
        let (_, _, spy, c) = make()
        let before = try Data(contentsOf: profilesStore.url)
        let backups = profilesStore.backups().count
        c.perform(.switchTo("C"))
        XCTAssertEqual(spy.picked.get(), ["C"])
        XCTAssertEqual(try Data(contentsOf: profilesStore.url), before)
        XCTAssertEqual(profilesStore.backups().count, backups)
    }
}
