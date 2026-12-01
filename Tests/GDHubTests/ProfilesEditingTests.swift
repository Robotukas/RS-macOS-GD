import XCTest
@testable import GDHub

/// P6: what the profile screens do to the profiles file (`ProfilesFile`'s editing functions): new profiles, rename, colour, delete and when it is
/// offered, a list's order and members, apps, and the G2-G4 volume tick. Only values in memory.
final class ProfilesEditingTests: XCTestCase {
    private let game = AppMatch(bundleID: "com.example.game", path: "/Applications/Game.app", name: "Game")
    private let sim = AppMatch(bundleID: nil, path: "/Applications/Sim.app", name: "Sim")

    /// Default (A), Racing (B), Shooter (C), Quiet (D); Game has [B, C], Sim has [D]; every other app has [A].
    private func file() -> ProfilesFile {
        ProfilesFile(profiles: [Profile(id: "A", name: "Default", colour: "#00FF00"),
                                Profile(id: "B", name: "Racing", colour: "#FF0000", outputs: ["g1": .pad(.y)]),
                                Profile(id: "C", name: "Shooter", colour: "#0000FF"),
                                Profile(id: "D", name: "Quiet", colour: "#FFFF00")],
                     apps: [ProfileApp(match: game, profiles: ["B", "C"]), ProfileApp(match: sim, profiles: ["D"])],
                     otherApps: ["A"])
    }

    func testTheNextFreeColourIsTheFirstOfThePaletteNoProfileHas() {
        var f = file()
        XCTAssertEqual(f.nextFreeColour(), "#FF00FF", "Green, Blue, Red and Yellow are taken; the next in the palette is Magenta")
        for (i, c) in ProfileColours.palette.enumerated() where f.profile(id: "X\(i)") == nil {
            f.profiles.append(Profile(id: "X\(i)", name: "x", colour: c.hex))
        }
        XCTAssertTrue(ProfileColours.palette.map(\.hex).contains(f.nextFreeColour()), "with every colour taken it goes round the palette")
    }

    func testTheNextNameIsTheFirstFreeProfileN() {
        var f = file()
        XCTAssertEqual(f.nextProfileName(), "Profile 5")
        f.profiles.append(Profile(id: "E", name: "Profile 5"))
        XCTAssertEqual(f.nextProfileName(), "Profile 6", "five profiles: the first free from 6")
        f.profiles.append(Profile(id: "F", name: "Profile 6"))
        XCTAssertEqual(f.nextProfileName(), "Profile 7", "six profiles: the first free from 7")
        f.profiles.append(Profile(id: "G", name: "Profile 7"))
        XCTAssertEqual(f.nextProfileName(), "Profile 8")
    }

    func testANewProfileIsACopyWithTheNextFreeColourAndJoinsTheList() throws {
        var f = file()
        let made = try XCTUnwrap(f.addProfile(copyOf: "B", name: "  Wet  ", folder: nil, to: .app(ProfileApp(match: game, profiles: []).key), id: "N"))
        XCTAssertEqual(made.name, "Wet")
        XCTAssertEqual(made.outputs, ["g1": .pad(.y)], "a copy of the current profile's outputs")
        XCTAssertEqual(made.colour, "#FF00FF")
        XCTAssertEqual(f.ids(in: .app("com.example.game")), ["B", "C", "N"])
        XCTAssertNil(f.addProfile(copyOf: "B", name: "   ", folder: nil), "an empty name makes nothing")
        XCTAssertNil(f.addProfile(copyOf: "B", name: "x", folder: "NOFOLDER"))
        XCTAssertNil(f.addProfile(copyOf: "B", name: "x", folder: nil, to: .app("nobody")))
        XCTAssertEqual(f.profiles.count, 5)
    }

    func testANewProfileCanGoInAFolderAndIntoAnyOtherApp() throws {
        var f = file()
        let folder = try XCTUnwrap(f.createFolder(name: "Racing", id: "F"))
        let made = try XCTUnwrap(f.addProfile(copyOf: nil, name: "Slick", folder: folder.id, to: .otherApps, id: "N"))
        XCTAssertEqual(made.folder, "F")
        XCTAssertEqual(f.otherApps, ["A", "N"])
        XCTAssertEqual(made.outputs, f.defaultProfile.outputs, "with no source it copies the default profile")
    }

    func testRenameAndColour() {
        var f = file()
        XCTAssertTrue(f.renameProfile(id: "B", to: " Wet "))
        XCTAssertEqual(f.profile(id: "B")?.name, "Wet")
        XCTAssertFalse(f.renameProfile(id: "B", to: "  "))
        XCTAssertFalse(f.renameProfile(id: "Z", to: "x"))
        XCTAssertTrue(f.setColour(id: "B", to: "#00ffff"))
        XCTAssertEqual(f.profile(id: "B")?.colour, "#00FFFF")
        XCTAssertFalse(f.setColour(id: "B", to: "teal"))
        XCTAssertFalse(f.setColour(id: "Z", to: "#00FFFF"))
    }

    func testDeleteIsOfferedOnlyWhereNoListIsLeftEmpty() {
        let f = file()
        XCTAssertFalse(f.canDeleteProfile("A"), "A is the only profile of Any other app")
        XCTAssertTrue(f.canDeleteProfile("B", front: .app("com.example.game")))
        XCTAssertFalse(f.canDeleteProfile("D", front: .app(f.apps[1].key)), "D is the only profile of the app in front")
        XCTAssertTrue(f.canDeleteProfile("D", front: .app("com.example.game")),
                      "the app in front is Game: Sim would lose its list and use Any other app's, which is allowed")
        XCTAssertFalse(f.canDeleteProfile("Z"))
    }

    func testDeletingTakesTheProfileOutOfEveryList() {
        var f = file()
        XCTAssertEqual(f.appsLeftWithoutProfiles(deleting: "D"), ["Sim"])
        XCTAssertTrue(f.deleteProfile(id: "D"))
        XCTAssertNil(f.profile(id: "D"))
        XCTAssertEqual(f.apps.map(\.displayName), ["Game"], "an app left with no profile of its own has no entry any more")
        XCTAssertTrue(f.deleteProfile(id: "B"))
        XCTAssertEqual(f.ids(in: .app("com.example.game")), ["C"])
        XCTAssertFalse(f.deleteProfile(id: "A"), "Any other app must keep a profile")
        XCTAssertFalse(f.deleteProfile(id: "Z"))
    }

    func testAProfileMovesLeftAndRightAndLeavesAList() {
        var f = file()
        let g = ProfileList.app("com.example.game")
        XCTAssertFalse(f.moveProfile("B", in: g, by: -1), "at the left end")
        XCTAssertTrue(f.moveProfile("B", in: g, by: 1))
        XCTAssertEqual(f.ids(in: g), ["C", "B"])
        XCTAssertFalse(f.moveProfile("B", in: g, by: 1), "at the right end")
        XCTAssertFalse(f.moveProfile("Z", in: g, by: 1))
        XCTAssertTrue(f.canRemoveProfile("B", from: g))
        XCTAssertTrue(f.removeProfile("B", from: g))
        XCTAssertEqual(f.ids(in: g), ["C"])
        XCTAssertFalse(f.canRemoveProfile("C", from: g), "the last one stays")
        XCTAssertFalse(f.removeProfile("C", from: g))
        XCTAssertFalse(f.canRemoveProfile("A", from: g), "not in the list")
    }

    func testAddingToAListSkipsWhatIsThereAndWhatIsNot() {
        var f = file()
        XCTAssertTrue(f.addProfile("A", to: .app("com.example.game")))
        XCTAssertFalse(f.addProfile("A", to: .app("com.example.game")), "it is there already")
        XCTAssertFalse(f.addProfile("Z", to: .otherApps))
        XCTAssertFalse(f.addProfile("B", to: .app("nobody")))
        XCTAssertEqual(f.ids(in: .app("com.example.game")), ["B", "C", "A"])
    }

    func testAddingAnAppGivesItACopyOfTheDefaultProfileInTheFolder() throws {
        var f = file()
        f.createFolder(name: "Streaming", id: "F")
        let steam = AppMatch(bundleID: "com.valvesoftware.steam", path: "/Applications/Steam.app", name: "Steam")
        XCTAssertTrue(f.addApp(steam, in: "F", copyID: "N"))
        let entry = try XCTUnwrap(f.app(key: "com.valvesoftware.steam"))
        XCTAssertEqual(entry.profiles, ["N"])
        XCTAssertEqual(entry.folder, "F")
        XCTAssertEqual(f.profile(id: "N")?.name, "Default")
        XCTAssertEqual(f.profile(id: "N")?.folder, "F")
        XCTAssertFalse(f.addApp(steam, in: "F"), "an app that has an entry is not added twice")
        XCTAssertFalse(f.addApp(AppMatch(bundleID: "x", path: nil, name: "X"), in: "NOFOLDER"))
        XCTAssertTrue(f.removeApp(key: "com.valvesoftware.steam"))
        XCTAssertNotNil(f.profile(id: "N"), "the profile stays in the library")
        XCTAssertFalse(f.removeApp(key: "com.valvesoftware.steam"))
    }

    func testTheVolumeTickIsOnUntilAKeyIsSilencedAndSwitchesWhatIsNotRemapped() throws {
        var f = file()
        XCTAssertTrue(f.volumeKeysOn(in: "A"))
        XCTAssertTrue(f.setVolumeKeys(on: false, in: "A"))
        XCTAssertEqual(f.profile(id: "A")?.outputs, ["g2": .nothing, "g3": .nothing, "g4": .nothing])
        XCTAssertFalse(f.volumeKeysOn(in: "A"))
        XCTAssertTrue(f.setVolumeKeys(on: true, in: "A"))
        XCTAssertEqual(f.profile(id: "A")?.outputs, [:], "the built-in volume is the default, so nothing is kept")
        XCTAssertTrue(f.volumeKeysOn(in: "A"))
        // A key the owner remapped to something else is left alone.
        f.profiles[0].outputs = Profile.normalised(["g3": .pad(.x)])
        XCTAssertEqual(f.volumeKeysSwitchable(in: "A"), ["g2", "g4"])
        XCTAssertTrue(f.setVolumeKeys(on: false, in: "A"))
        XCTAssertEqual(f.profile(id: "A")?.outputs, ["g2": .nothing, "g3": .pad(.x), "g4": .nothing])
        XCTAssertTrue(f.setVolumeKeys(on: true, in: "A"))
        XCTAssertEqual(f.profile(id: "A")?.outputs, ["g3": .pad(.x)])
        // Nothing to switch: the item is not offered and does nothing.
        f.profiles[0].outputs = Profile.normalised(["g2": .pad(.a), "g3": .pad(.x), "g4": .pad(.y)])
        XCTAssertEqual(f.volumeKeysSwitchable(in: "A"), [])
        XCTAssertFalse(f.setVolumeKeys(on: false, in: "A"))
        XCTAssertFalse(f.setVolumeKeys(on: false, in: "Z"))
    }

    func testTheFrontAppPicksItsOwnListOrAnyOtherApps() {
        let f = file()
        XCTAssertEqual(f.list(for: FrontApp(bundleID: "com.example.game", path: nil, name: "Game")), .app("com.example.game"))
        XCTAssertEqual(f.list(for: FrontApp(bundleID: "com.apple.finder", path: nil, name: "Finder")), .otherApps)
        XCTAssertEqual(f.list(for: nil), .otherApps)
    }
}
