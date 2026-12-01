import XCTest
@testable import GDHub

/// P6: the profile chip (`ProfileChipModel`): its text, its menu in the mockup's order, Delete hidden where it would leave a list with no profile,
/// Other profiles ▸ following the folders with "Add to <app> ▸", and the swatches.
final class ProfileChipModelTests: XCTestCase {
    private let game = AppMatch(bundleID: "com.example.game", path: "/Applications/Game.app", name: "Circuit Pro 26")

    /// Default (A, top level), Racing (B, in Racing), Wheel feel (C, in Racing ▸ Sim), Night (D, in Racing ▸ Sim), Shooter (E, in Shooters).
    /// Circuit Pro has [C, B]; every other app has [A].
    private func file() -> ProfilesFile {
        var f = ProfilesFile(profiles: [Profile(id: "A", name: "Default", colour: "#00FF00"), Profile(id: "B", name: "Racing", colour: "#FF0000"),
                                        Profile(id: "C", name: "Wheel feel", colour: "#FFFF00"), Profile(id: "D", name: "Night drive", colour: "#0000FF"),
                                        Profile(id: "E", name: "Shooter", colour: "#00FFFF")],
                             apps: [ProfileApp(match: game, profiles: ["C", "B"])], otherApps: ["A"])
        f.createFolder(name: "Racing", id: "F1")
        f.createFolder(name: "Sim", in: "F1", id: "F2")
        f.createFolder(name: "Shooters", id: "F3")
        f.createFolder(name: "Empty", id: "F4")
        f.moveProfile(id: "B", to: "F1")
        f.moveProfile(id: "C", to: "F2")
        f.moveProfile(id: "D", to: "F2")
        f.moveProfile(id: "E", to: "F3")
        return f
    }

    private func model(active: String? = "C", front: FrontAppReadout? = FrontAppReadout(bundleID: "com.example.game", name: "Circuit Pro 26"),
                       file: ProfilesFile? = nil) -> ProfileChipModel {
        ProfileChipModel(file: file ?? self.file(), activeID: active, front: front)
    }

    private func titles(_ specs: [ProfileMenuSpec]) -> [String] {
        specs.map { $0.kind == .separator ? "-" : $0.title }
    }

    func testTheChipSaysTheProfileAndTheAppInFrontOrAnyOtherApp() {
        XCTAssertEqual(model().chipText, "Wheel feel · Circuit Pro 26")
        XCTAssertEqual(model(active: "A", front: FrontAppReadout(bundleID: "com.apple.finder", name: "Finder")).chipText, "Default · Any other app")
        XCTAssertEqual(model(active: "A", front: nil).chipText, "Default · Any other app")
        XCTAssertEqual(model(active: "GONE", front: nil).active.id, "A", "an id that names no profile reads as the default profile")
    }

    func testTheMenuIsInTheMockupsOrder() {
        let m = model().menu()
        XCTAssertEqual(titles(m), ["Circuit Pro 26", "1   Wheel feel", "2   Racing", "Other profiles", "-", "New profile…", "Rename \"Wheel feel\"…",
                                   "Colour", "Delete \"Wheel feel\"…", "-", "Edit profiles…"])
        XCTAssertEqual(m[0].kind, .header)
        XCTAssertEqual(m[1].action, .switchTo("C"))
        XCTAssertTrue(m[1].isOn)
        XCTAssertFalse(m[2].isOn)
        XCTAssertEqual(m[1].dot, "#FFFF00")
        XCTAssertEqual(m.last?.action, .editProfiles)
        XCTAssertEqual(m[5].action, .newProfile(from: "C", folder: "F2", list: .app("com.example.game")))
        XCTAssertEqual(m[6].action, .renameProfile("C"))
    }

    func testOnlyFivePlacesAreNumbered() {
        var f = file()
        for i in 0..<6 { f.addProfile(copyOf: "A", name: "Extra \(i)", folder: nil, to: .app("com.example.game"), id: "X\(i)") }
        let t = titles(model(file: f).menu())
        XCTAssertEqual(Array(t[1...7]), ["1   Wheel feel", "2   Racing", "3   Extra 0", "4   Extra 1", "5   Extra 2", "Extra 3", "Extra 4"],
                       "Profile + G1…G5 reach places 1 to 5 only")
    }

    func testDeleteIsHiddenWhenItWouldLeaveAListWithNoProfile() {
        // Any other app has only Default: it cannot be deleted from the chip.
        let any = model(active: "A", front: nil).menu()
        XCTAssertFalse(titles(any).contains { $0.hasPrefix("Delete") })
        XCTAssertTrue(titles(model(active: "A", front: nil, file: nil).menu()).contains("Rename \"Default\"…"))
        // The app in front has only one profile: hidden too.
        var f = file()
        f.removeProfile("B", from: .app("com.example.game"))
        XCTAssertFalse(titles(model(file: f).menu()).contains { $0.hasPrefix("Delete") })
        // A profile used by Any other app and others, with two in each list: shown.
        f.addProfile("B", to: .app("com.example.game"))
        XCTAssertTrue(titles(model(file: f).menu()).contains("Delete \"Wheel feel\"…"))
        XCTAssertEqual(model(file: f).menu().first { $0.title.hasPrefix("Delete") }?.isDestructive, true)
    }

    func testAProfilePickedFromOtherProfilesIsTickedThereAndNamedOnTheRow() {
        let away = model(active: "E").menu()
        let other = away.first { $0.title == "Other profiles" }!
        XCTAssertTrue(other.isOn)
        XCTAssertEqual(other.detail, "Shooter")
        XCTAssertFalse(away.dropFirst().prefix(2).contains { $0.isOn }, "none of the app's own profiles is ticked")
        let own = model().menu().first { $0.title == "Other profiles" }!
        XCTAssertFalse(own.isOn)
        XCTAssertNil(own.detail)
    }

    func testOtherProfilesFollowsTheFoldersAndEndsEachListWithAddTo() throws {
        let other = try XCTUnwrap(model().menu().first { $0.title == "Other profiles" })
        // Top level: Racing ▸, Shooters ▸ (Empty has no profile, so it is not shown), then Default, then "Add to Circuit Pro 26 ▸".
        XCTAssertEqual(titles(other.children), ["Racing", "Shooters", "-", "Default", "-", "Add to Circuit Pro 26"])
        XCTAssertEqual(other.children[0].kind, .submenu)
        XCTAssertTrue(other.children[0].isFolder)
        let racing = other.children[0]
        XCTAssertEqual(titles(racing.children), ["Sim", "-", "Racing"], "Racing ▸ holds Sim ▸ and the profile Racing, which the app has: no Add to")
        let sim = racing.children[0]
        XCTAssertEqual(titles(sim.children), ["Wheel feel", "Night drive", "-", "Add to Circuit Pro 26"])
        XCTAssertTrue(sim.children[0].isOn, "the profile in use is ticked where it is")
        XCTAssertEqual(sim.children[1].action, .switchTo("D"))
        // Add to ▸ lists only what the app does not have.
        let add = try XCTUnwrap(sim.children.last)
        XCTAssertEqual(titles(add.children), ["Night drive"])
        XCTAssertEqual(add.children[0].action, .addToList(profile: "D", list: .app("com.example.game")))
    }

    func testAddToIsForAnyOtherAppWhenTheAppInFrontHasNoList() throws {
        let m = model(active: "A", front: FrontAppReadout(bundleID: "com.apple.finder", name: "Finder"))
        let other = try XCTUnwrap(m.menu().first { $0.title == "Other profiles" })
        XCTAssertEqual(titles(other.children), ["Racing", "Shooters", "-", "Default"], "Default is Any other app's already: no Add to at the top")
        XCTAssertEqual(other.children[0].children.last?.title, "Add to Any other app")
        XCTAssertEqual(other.allActions.filter { if case .addToList = $0 { return true } else { return false } }.count, 4)
    }

    func testNoFolderWithNoProfileIsListedAndAnEmptyLibraryLevelSaysSo() throws {
        var f = ProfilesFile(profiles: [Profile(id: "A", name: "Default")], otherApps: ["A"])
        f.createFolder(name: "Nothing in it", id: "F")
        let other = try XCTUnwrap(ProfileChipModel(file: f, activeID: "A", front: nil).menu().first { $0.title == "Other profiles" })
        XCTAssertEqual(titles(other.children), ["Default"], "the profile is in the list already, so there is no Add to")
        XCTAssertEqual(ProfileFolderMenus.rows(.other(addTo: .otherApps, appLabel: "x", active: nil), folder: "F", in: f).map(\.title), ["No profiles here"])
    }

    func testColourHasASwatchPerPaletteColourAndTicksTheCurrentOne() throws {
        let colour = try XCTUnwrap(model().menu().first { $0.title == "Colour" })
        XCTAssertEqual(colour.children.map(\.title), ProfileColours.palette.map(\.name))
        XCTAssertEqual(colour.children.map(\.dot), ProfileColours.palette.map(\.hex))
        XCTAssertEqual(colour.children.filter(\.isOn).map(\.title), ["Yellow"])
        XCTAssertEqual(colour.detail, "Yellow")
        XCTAssertEqual(colour.children[1].action, .recolour(profile: "C", hex: "#0000FF"))
    }

    func testTheReplacementAfterDeletingIsTheFirstProfileOfTheListThatIsLeft() {
        XCTAssertEqual(model().replacementAfterDeleting("C"), "B")
        XCTAssertEqual(model(active: "A", front: nil).replacementAfterDeleting("A"), nil, "Default cannot go")
    }

    func testTheSheetsSpeakInTheOwnersWords() {
        XCTAssertEqual(ProfileSheetText.deleteProfileTitle("Racing"), "Delete \"Racing\"?")
        XCTAssertEqual(ProfileSheetText.deleteProfileBody, "It is removed from every app that uses it. A copy is kept in the profile backups.")
        XCTAssertNil(ProfileSheetText.deleteProfileExtra(apps: []))
        XCTAssertEqual(ProfileSheetText.deleteProfileExtra(apps: ["Sim"]), "Sim has no other profile and will use \"Any other app\" instead.")
        XCTAssertEqual(ProfileSheetText.deleteProfileExtra(apps: ["A", "B", "C", "D"]),
                       "A, B, C and 1 more have no other profile and will use \"Any other app\" instead.")
        XCTAssertEqual(ProfileSheetText.deleteFolderBody, "Its games, profiles and subfolders move up to the folder it was in.")
        XCTAssertEqual(ProfileSheetText.newProfileNote(copyOf: "Racing", addedTo: "Circuit"), "A copy of \"Racing\", with the next free colour, added to Circuit.")
    }

    func testTheFolderPickerListsEveryFolderIndentedByName() {
        let o = ProfileFolderMenus.options(in: file())
        XCTAssertEqual(o.map { $0.id }, [nil, "F4", "F1", "F2", "F3"], "by name: Empty, Racing, Sim (under Racing), Shooters")
        XCTAssertEqual(o.map(\.title), ["Not in a folder", "Empty", "Racing", "\u{00A0}\u{00A0}\u{00A0}Sim", "Shooters"])
    }
}
