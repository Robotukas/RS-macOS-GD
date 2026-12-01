import XCTest
@testable import GDHub

/// P6: Profiles mode's model (`ProfilesPanelModel`): the folder tree and its counts, what the right panel shows for each selection, the search with
/// folder paths, drag and drop, the menus (chip, loose profile, game, folder, "+", "+ Add app") with what each hides, and a long library.
final class ProfilesPanelModelTests: XCTestCase {
    private func app(_ id: String, _ name: String) -> AppMatch { AppMatch(bundleID: id, path: "/Applications/\(name).app", name: name) }

    /// The mockup's library: Racing ▸ (Sim, Arcade), Shooters ▸ (Tactical, Arena), Streaming, Desktop.
    private func library() -> ProfilesFile {
        var f = ProfilesFile(profiles: [Profile(id: "def", name: "Default", colour: "#00FF00"), Profile(id: "pad", name: "Paddles as buttons", colour: "#FFFFFF"),
                                        Profile(id: "racing", name: "Racing", colour: "#FF0000"), Profile(id: "wheel", name: "Wheel feel", colour: "#FFFF00"),
                                        Profile(id: "kart", name: "Kart", colour: "#FF8000"), Profile(id: "shooter", name: "Shooter", colour: "#0000FF"),
                                        Profile(id: "quiet", name: "Quiet steps", colour: "#FF00FF"), Profile(id: "aim", name: "Fast aim", colour: "#00FFFF"),
                                        Profile(id: "night", name: "Night drive", colour: "#0000FF")],
                             apps: [ProfileApp(match: app("circuit", "Circuit Pro 26"), profiles: ["wheel", "racing"]),
                                    ProfileApp(match: app("rally", "Rally Ridge"), profiles: ["racing"]),
                                    ProfileApp(match: app("neon", "Neon Drift"), profiles: ["kart"]),
                                    ProfileApp(match: app("breach", "Breach Team"), profiles: ["shooter"]),
                                    ProfileApp(match: app("silent", "Silent Sector"), profiles: ["quiet", "shooter"]),
                                    ProfileApp(match: app("gfn", "GeForce NOW"), profiles: ["racing", "shooter"]),
                                    ProfileApp(match: app("finder", "Finder"), profiles: ["def"])],
                     otherApps: ["def", "pad"])
        f.createFolder(name: "Racing", id: "f1"); f.createFolder(name: "Sim", in: "f1", id: "f2"); f.createFolder(name: "Arcade", in: "f1", id: "f3")
        f.createFolder(name: "Shooters", id: "f4"); f.createFolder(name: "Tactical", in: "f4", id: "f5")
        f.createFolder(name: "Streaming", id: "f7"); f.createFolder(name: "Desktop", id: "f8")
        for (id, fo) in [("racing", "f1"), ("wheel", "f2"), ("night", "f2"), ("kart", "f3"), ("shooter", "f4"), ("quiet", "f5")] { f.moveProfile(id: id, to: fo) }
        for (k, fo) in [("circuit", "f2"), ("rally", "f2"), ("neon", "f3"), ("breach", "f5"), ("silent", "f5"), ("gfn", "f7"), ("finder", "f8")] { f.moveApp(key: k, to: fo) }
        return f
    }

    private func panel(_ s: ProfilesPanelModel.Selection = .anyOtherApp, file f: ProfilesFile? = nil, query: String = "", open: Set<String> = [],
                       active: String? = "def", front: ProfileList = .otherApps) -> ProfilesPanelModel {
        ProfilesPanelModel(file: f ?? library(), selection: s, query: query, open: open, activeID: active, front: front)
    }

    // MARK: The tree

    func testTheTreeIsByNameAndOpensOneLevelAtATimeWithDeepCounts() {
        let closed = panel().treeRows()
        XCTAssertEqual(closed.map(\.name), ["Desktop", "Racing", "Shooters", "Streaming"])
        XCTAssertEqual(closed.map(\.count), [1, 7, 4, 1], "Racing: Circuit, Rally, Neon + Racing, Wheel, Night, Kart profiles; counts go deep")
        XCTAssertEqual(closed.map(\.hasSubfolders), [false, true, true, false])
        let open = panel(open: ["f1"]).treeRows()
        XCTAssertEqual(open.map(\.name), ["Desktop", "Racing", "Arcade", "Sim", "Shooters", "Streaming"])
        XCTAssertEqual(open.map(\.depth), [0, 0, 1, 1, 0, 0])
        XCTAssertEqual(panel(open: ["f1", "f4"]).treeRows().map(\.name), ["Desktop", "Racing", "Arcade", "Sim", "Shooters", "Tactical", "Streaming"])
        XCTAssertEqual(panel(.folder("f2")).treeRows().filter(\.isSelected).map(\.name), [], "Sim is not visible until Racing is open")
        XCTAssertEqual(panel(.folder("f2"), open: ["f1"]).treeRows().filter(\.isSelected).map(\.name), ["Sim"])
    }

    func testTheCountsHoldGamesAndProfilesAndTheTopLevel() {
        let p = panel()
        XCTAssertEqual(p.count(of: "f2"), 4, "Circuit, Rally, Wheel feel, Night drive")
        XCTAssertEqual(p.count(of: "f8"), 1)
        XCTAssertEqual(p.topLevelCount, 3, "Default, Paddles and Fast aim are at the top level")
        XCTAssertEqual(p.ancestors(of: "f2"), ["f1"])
        XCTAssertEqual(p.folderPath("f2"), "Racing ▸ Sim")
        XCTAssertEqual(p.folderPath(nil), "Not in a folder")
    }

    // MARK: The right panel

    func testAnyOtherAppShowsItsOneRowAndNoAddButtons() {
        let c = panel().content()
        XCTAssertEqual(c.title, "Any other app")
        XCTAssertEqual(c.games.map(\.name), ["Any other app"])
        XCTAssertEqual(c.games[0].chips.map(\.name), ["Default", "Paddles as buttons"])
        XCTAssertEqual(c.games[0].chips.map(\.number), [1, 2])
        XCTAssertTrue(c.games[0].isAnyOtherApp)
        XCTAssertFalse(c.showsAddButtons)
        XCTAssertNil(panel().emptyText())
        XCTAssertEqual(c.games[0].subtitle, "used for every app that has no list of its own")
    }

    func testAFolderShowsItsSubfoldersThenItsGamesThenTheProfilesNoGameUses() {
        let c = panel(.folder("f2")).content()
        XCTAssertEqual(c.title, "Sim")
        XCTAssertEqual(c.parentPath, "Racing ▸")
        XCTAssertEqual(c.games.map(\.name), ["Circuit Pro 26", "Rally Ridge"])
        XCTAssertEqual(c.games[0].chips.map(\.name), ["Wheel feel", "Racing"])
        XCTAssertEqual(c.loose.map(\.name), ["Night drive"], "Wheel feel is used by Circuit Pro; Night drive by none")
        XCTAssertEqual(c.looseTitle, "Profiles here that these games do not use")
        XCTAssertEqual(c.folderMenuFor, "f2")
        XCTAssertTrue(c.showsAddButtons)
        let racing = panel(.folder("f1")).content()
        XCTAssertEqual(racing.subfolders.map(\.name), ["Arcade", "Sim"])
        XCTAssertEqual(racing.subfolders.map(\.count), [2, 4])
        XCTAssertNil(racing.parentPath)
        XCTAssertEqual(racing.games, [])
        XCTAssertEqual(racing.looseTitle, "Profiles here", "no game here: plain title")
        XCTAssertEqual(racing.loose.map(\.name), ["Racing"])
    }

    func testNotInAFolderShowsTheTopLevelOnly() {
        let c = panel(.notInFolder).content()
        XCTAssertEqual(c.title, "Not in a folder")
        XCTAssertEqual(c.subfolders, [])
        XCTAssertEqual(c.loose.map(\.name), ["Default", "Paddles as buttons", "Fast aim"])
    }

    func testAnEmptyFolderSaysSo() {
        var f = library()
        f.createFolder(name: "Nothing", id: "n")
        let p = panel(.folder("n"), file: f)
        XCTAssertTrue(p.content().isEmpty)
        XCTAssertEqual(p.emptyText(), "This folder is empty.")
        XCTAssertNil(panel(.folder("f2"), file: f).emptyText())
        XCTAssertEqual(panel(.folder("gone"), file: f).content().title, "Not in a folder", "a folder that is gone reads as the top level")
    }

    func testTheProfileInUseIsMarkedOnTheRowOfTheAppInFrontOnly() {
        let rows = ProfilesPanelModel(file: library(), selection: .folder("f2"), activeID: "racing", front: .app("circuit")).content().games
        XCTAssertEqual(rows[0].chips.map(\.isActive), [false, true])
        XCTAssertEqual(rows[1].chips.map(\.isActive), [false], "Rally Ridge also has Racing, but it is not the app in front")
    }

    // MARK: Search

    func testSearchLooksInEveryFolderAndTrimsTheText() {
        let c = panel(query: "  ra ").content()
        XCTAssertEqual(c.title, "Search: \"ra\"")
        XCTAssertEqual(c.games.map(\.name), ["Rally Ridge"], "the games whose name has \"ra\", in every folder")
        XCTAssertEqual(c.loose.map(\.name), ["Racing"], "the profiles whose name has it")
    }

    func testSearchResultsCarryTheFolderPathInGrey() {
        let p = panel(query: "circuit")
        XCTAssertEqual(p.content().games.map(\.name), ["Circuit Pro 26"])
        XCTAssertEqual(p.content().games.first?.subtitle, "Racing ▸ Sim")
        let q = panel(query: "KART")
        XCTAssertEqual(q.content().loose.map(\.path), ["Racing ▸ Arcade"])
        XCTAssertEqual(q.content().looseTitle, "Profiles")
        XCTAssertEqual(panel(query: "default").content().loose.first?.path, "Not in a folder")
        XCTAssertFalse(q.content().showsAddButtons)
        XCTAssertNil(q.content().folderMenuFor)
        XCTAssertEqual(panel(query: "zzz").emptyText(), "Nothing matches \"zzz\".")
        XCTAssertFalse(panel(query: " ").isSearching, "blank text is no search")
        XCTAssertEqual(panel(query: " ").content().games.map(\.name), ["Any other app"])
    }

    // MARK: Moving

    func testADropMovesAGameAProfileOrAFolderAndSaysSo() {
        var f = library()
        var r = ProfilesPanelModel.drop(.game("gfn"), onto: "f8", in: &f)
        XCTAssertTrue(r.moved)
        XCTAssertEqual(r.message, "GeForce NOW moved to Desktop.")
        XCTAssertEqual(f.app(key: "gfn")?.folder, "f8")
        r = ProfilesPanelModel.drop(.profile("kart"), onto: "f2", in: &f)
        XCTAssertEqual(r.message, "\"Kart\" moved to Racing ▸ Sim.")
        XCTAssertEqual(f.profile(id: "kart")?.folder, "f2")
        r = ProfilesPanelModel.drop(.folder("f3"), onto: nil, in: &f)
        XCTAssertEqual(r.message, "Folder \"Arcade\" moved to the top level.")
        XCTAssertNil(f.folder(id: "f3")?.parent)
        r = ProfilesPanelModel.drop(.profile("kart"), onto: nil, in: &f)
        XCTAssertEqual(r.message, "\"Kart\" moved to Not in a folder.")
    }

    func testAFolderCannotBeDroppedOnItselfOrBelow() {
        var f = library()
        let before = f
        var r = ProfilesPanelModel.drop(.folder("f1"), onto: "f2", in: &f)
        XCTAssertFalse(r.moved)
        XCTAssertEqual(r.message, "A folder cannot go inside itself.")
        r = ProfilesPanelModel.drop(.folder("f1"), onto: "f1", in: &f)
        XCTAssertFalse(r.moved)
        XCTAssertEqual(f, before)
        XCTAssertFalse(ProfilesPanelModel.drop(.game("nobody"), onto: nil, in: &f).moved)
        XCTAssertFalse(ProfilesPanelModel.drop(.profile("nobody"), onto: nil, in: &f).moved)
        XCTAssertFalse(ProfilesPanelModel.drop(.profile("kart"), onto: "gone", in: &f).moved)
    }

    func testWhatADragCarriesSurvivesAsText() {
        for p in [ProfilesPanelModel.Payload.game("com.example.g"), .profile("a-b"), .folder("f1")] {
            XCTAssertEqual(ProfilesPanelModel.Payload(text: p.text), p)
        }
        XCTAssertNil(ProfilesPanelModel.Payload(text: "x:1"))
        XCTAssertNil(ProfilesPanelModel.Payload(text: "g"))
        XCTAssertEqual(ProfilesPanelModel.Payload(text: "g:a:b"), .game("a:b"), "an id may hold a colon")
    }

    func testDeletingAFolderMovesItsContentsUpGamesToo() {
        var f = library()
        XCTAssertTrue(f.deleteFolder(id: "f2"))
        XCTAssertEqual(f.app(key: "circuit")?.folder, "f1")
        XCTAssertEqual(f.profile(id: "wheel")?.folder, "f1")
        XCTAssertNotNil(f.profile(id: "night"), "no profile is deleted with a folder")
        XCTAssertEqual(ProfilesPanelModel(file: f, selection: .folder("f1")).content().games.map(\.name), ["Circuit Pro 26", "Rally Ridge"])
    }

    // MARK: The menus

    private func titles(_ specs: [ProfileMenuSpec]) -> [String] { specs.map { $0.kind == .separator ? "-" : $0.title } }

    func testAGameChipsMenuHidesWhatCannotApply() {
        let p = panel()
        let first = p.chipMenu(profile: "wheel", in: .app("circuit"))
        XCTAssertEqual(titles(first), ["Wheel feel · Circuit Pro 26", "Rename", "Colour", "Edit mapping", "Opens Mapping mode on this profile",
                                      "G2–G4 change the volume", "-", "Move right", "Move to folder", "Remove from this app", "Delete profile…"])
        let last = p.chipMenu(profile: "racing", in: .app("circuit"))
        XCTAssertTrue(titles(last).contains("Move left"))
        XCTAssertFalse(titles(last).contains("Move right"))
        let solo = p.chipMenu(profile: "kart", in: .app("neon"))
        XCTAssertEqual(titles(solo), ["Kart · Neon Drift", "Rename", "Colour", "Edit mapping", "Opens Mapping mode on this profile",
                                      "G2–G4 change the volume", "-", "Move to folder"], "alone in its list: no Remove, no Delete")
        // Any other app's only profile cannot be deleted.
        var f = library()
        f.removeProfile("pad", from: .otherApps)
        XCTAssertFalse(titles(panel(file: f).chipMenu(profile: "def", in: .otherApps)).contains("Delete profile…"))
        XCTAssertEqual(panel(file: f).chipMenu(profile: "def", in: .otherApps).first?.title, "Default · Any other app")
    }

    func testTheVolumeItemIsTickedAndHiddenWhenEveryVolumeKeyIsRemapped() {
        var f = library()
        f.setVolumeKeys(on: false, in: "wheel")
        let item = panel(file: f).chipMenu(profile: "wheel", in: .app("circuit")).first { $0.title == "G2–G4 change the volume" }
        XCTAssertEqual(item?.isOn, false)
        XCTAssertEqual(item?.action, .toggleVolume(profile: "wheel"))
        f.profiles[f.profiles.firstIndex { $0.id == "wheel" }!].outputs = Profile.normalised(["g2": .pad(.a), "g3": .pad(.b), "g4": .pad(.x)])
        XCTAssertNil(panel(file: f).chipMenu(profile: "wheel", in: .app("circuit")).first { $0.title == "G2–G4 change the volume" })
    }

    func testALooseProfilesMenuAddsToAnyAppThatLacksIt() {
        let m = panel().looseMenu(profile: "night")
        XCTAssertEqual(titles(m), ["Night drive", "Rename…", "Colour", "Edit mapping", "Move to folder", "Add to app", "-", "Delete profile…"])
        let add = m.first { $0.title == "Add to app" }!
        XCTAssertEqual(add.children.first?.title, "Any other app")
        XCTAssertEqual(add.children.count, 8, "Any other app and the seven games, none of which has it")
        let defaultMenu = panel().looseMenu(profile: "def")
        XCTAssertFalse(defaultMenu.first { $0.title == "Add to app" }!.children.contains { $0.title == "Any other app" })
    }

    func testAGamesNameMenuMovesItOrRemovesIt() {
        let m = panel().gameMenu(key: "circuit")
        XCTAssertEqual(titles(m), ["Circuit Pro 26", "Move to folder", "-", "Remove app", "Its profiles stay; the app then uses \"Any other app\"."])
        XCTAssertEqual(m[1].detail, "Sim")
        XCTAssertEqual(m[3].action, .removeApp(key: "circuit"))
        XCTAssertTrue(panel().gameMenu(key: "nobody").isEmpty)
    }

    func testThePlusMenuFollowsTheFoldersAndOffersOnlyWhatTheGameLacks() {
        let m = panel().plusMenu(for: .app("circuit"))
        XCTAssertEqual(m.first?.title, "Add a profile to Circuit Pro 26")
        XCTAssertEqual(m.last?.title, "New profile…")
        XCTAssertEqual(m.last?.action, .newProfile(from: "wheel", folder: "f2", list: .app("circuit")))
        let added = m.flatMap(\.allActions).compactMap { a -> String? in if case .addToList(let id, _) = a { return id } else { return nil } }
        XCTAssertFalse(added.contains("wheel") || added.contains("racing"), "the game has these two")
        XCTAssertEqual(Set(added), ["night", "kart", "shooter", "quiet", "def", "pad", "aim"])
        // A game that has everything in a folder says so there.
        var f = library()
        f.addProfile("night", to: .app("circuit"))
        let sim = panel(file: f).plusMenu(for: .app("circuit")).flatMap(\.allActions)
        XCTAssertFalse(sim.contains(.addToList(profile: "night", list: .app("circuit"))))
    }

    func testAFoldersMenuIsNewSubfolderNewProfileRenameMoveToDelete() {
        let m = panel().folderMenu("f2")
        XCTAssertEqual(titles(m), ["Sim", "New subfolder…", "New profile here…", "Rename…", "Move to", "-", "Delete folder…"])
        XCTAssertEqual(m[1].action, .newFolder(parent: "f2"))
        XCTAssertEqual(m[2].action, .newProfile(from: "def", folder: "f2", list: nil))
        // Move to ▸ never offers the folder itself or anything below it.
        let move = m[4]
        XCTAssertEqual(titles(move.children), ["Top level", "-", "Desktop", "Racing", "Shooters", "Streaming"])
        let racing = move.children.first { $0.title == "Racing" }
        XCTAssertEqual(racing?.kind, .submenu, "Racing has another subfolder (Arcade) to offer, so it opens")
        XCTAssertEqual(titles(racing!.children), ["In \"Racing\"", "-", "Arcade"])
        XCTAssertTrue(racing!.children[0].isOn, "Sim is in Racing now")
        XCTAssertFalse(move.allActions.contains(.moveFolder(id: "f2", parent: "f2")))
        let f1 = panel().folderMenu("f1")[4]
        let all = f1.allActions
        XCTAssertFalse(all.contains(.moveFolder(id: "f1", parent: "f2")), "a folder cannot go into its own subfolder")
        XCTAssertFalse(all.contains(.moveFolder(id: "f1", parent: "f1")))
        XCTAssertTrue(all.contains(.moveFolder(id: "f1", parent: "f4")))
    }

    func testMoveToFolderFollowsTheFoldersAndTicksTheCurrentOne() {
        let rows = ProfileFolderMenus.rows(.moveProfile("night"), folder: nil, in: library())
        XCTAssertEqual(titles(rows), ["Not in a folder", "-", "Desktop", "Racing", "Shooters", "Streaming"])
        XCTAssertEqual(rows.map(\.kind), [.entry, .separator, .entry, .submenu, .submenu, .entry])
        let racing = rows[3]
        let sim = racing.children.first { $0.title == "Sim" }
        XCTAssertEqual(sim?.kind, .entry, "Sim has no subfolder: a row")
        XCTAssertEqual(sim?.isOn, true, "Night drive is in Sim")
        XCTAssertEqual(sim?.action, .moveProfileToFolder(profile: "night", folder: "f2"))
        XCTAssertEqual(rows[0].action, .moveProfileToFolder(profile: "night", folder: nil))
        let games = ProfileFolderMenus.rows(.moveApp("circuit"), folder: nil, in: library())
        XCTAssertEqual(games[3].children.first { $0.title == "Sim" }?.action, .moveAppToFolder(key: "circuit", folder: "f2"))
    }

    func testAddAppListsTheRunningProgramsThatHaveNoEntryYet() {
        let running = [RunningApp(bundleID: "gfn", path: "/Applications/GeForce NOW.app", name: "GeForce NOW"),
                       RunningApp(bundleID: "com.apple.Safari", path: "/Applications/Safari.app", name: "Safari"),
                       RunningApp(bundleID: "com.apple.Music", path: "/System/Applications/Music.app", name: "Music")]
        let m = panel(.folder("f8")).addAppMenu(running: running)
        XCTAssertEqual(titles(m), ["Running apps", "Music", "Safari", "It goes into \"Desktop\".",
                                   "Apps already in the list are not shown. A new app gets a copy of Default."])
        XCTAssertEqual(m[1].action, .addApp(AppMatch(bundleID: "com.apple.Music", path: "/System/Applications/Music.app", name: "Music")))
        XCTAssertEqual(titles(panel().addAppMenu(running: running)).count, 4, "no folder line when Any other app is selected")
        XCTAssertEqual(titles(panel().addAppMenu(running: [running[0]])), ["Running apps", "Every running app is already in the list"])
        XCTAssertEqual(panel(.folder("f8")).targetFolder, "f8")
        XCTAssertNil(panel(.notInFolder).targetFolder)
    }

    // MARK: A long library

    func testALongLibraryStaysOrderedAndFast() {
        var f = ProfilesFile(profiles: [Profile(id: "def", name: "Default")], otherApps: ["def"])
        for i in 0..<20 {
            f.createFolder(name: "Genre \(i)", id: "g\(i)")
            for j in 0..<5 { f.createFolder(name: "Series \(j)", in: "g\(i)", id: "g\(i)s\(j)") }
        }
        for n in 0..<400 {
            let fo = "g\(n % 20)s\(n % 5)"
            f.addProfile(copyOf: "def", name: "Profile \(n)", folder: fo, id: "p\(n)")
            f.addApp(AppMatch(bundleID: "com.example.game\(n)", path: nil, name: "Game \(n)"), in: fo, copyID: "c\(n)")
        }
        let p = ProfilesPanelModel(file: f, selection: .folder("g3s3"), query: "", open: Set(f.folders.map(\.id)), activeID: "def", front: .otherApps)
        XCTAssertEqual(p.treeRows().count, 120)
        XCTAssertEqual(p.treeRows().first?.name, "Genre 0")
        XCTAssertEqual(p.treeRows()[1].name, "Series 0")
        let c = p.content()
        XCTAssertEqual(c.games.count, 20, "n % 20 and n % 5 go together: genre 3 only ever sees series 3")
        XCTAssertEqual(p.count(of: "g3"), 60, "20 games, their 20 own profiles and 20 more profiles")
        let s = ProfilesPanelModel(file: f, query: "Game 39")
        XCTAssertEqual(s.content().games.map(\.name).sorted(), ["Game 39", "Game 390", "Game 391", "Game 392", "Game 393", "Game 394", "Game 395", "Game 396", "Game 397", "Game 398", "Game 399"])
        XCTAssertEqual(s.content().games.first { $0.name == "Game 39" }?.subtitle, "Genre 19 ▸ Series 4")
        XCTAssertGreaterThan(f.apps.count, 399)
        measure { _ = p.treeRows(); _ = p.content(); _ = s.content() }
    }
}
