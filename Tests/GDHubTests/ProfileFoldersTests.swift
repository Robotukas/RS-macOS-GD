import XCTest
@testable import GDHub

/// The profiles library's folders (docs/plans/app-profiles-plan.md, "UI": folders and subfolders, any depth; the owner, 2026-12-01): the
/// file's additive `folders` and each profile's optional `folder`, how a file without them (or with bad ones) reads, and the helpers that
/// create, rename, move and delete a folder and move a profile. The engine ignores folders. Only values in memory and throw-away data.
final class ProfileFoldersTests: XCTestCase {
    private func file() -> ProfilesFile {
        ProfilesFile(profiles: [Profile(id: "A", name: "Default"), Profile(id: "B", name: "Racing"), Profile(id: "C", name: "Shooter")],
                     otherApps: ["A"])
    }

    private func decode(_ json: String) throws -> ProfilesFile {
        try JSONDecoder().decode(ProfilesFile.self, from: Data(json.utf8))
    }

    private func encoded(_ f: ProfilesFile) throws -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return String(decoding: try e.encode(f), as: UTF8.self)
    }

    // MARK: The file

    func testAnOlderFileReadsAsAllAtTheTopLevelAndKeepsItsBytes() throws {
        let json = ##"{"schema":1,"profiles":[{"id":"A","name":"Default","colour":"#00FF00","outputs":{}},{"id":"B","name":"Racing","colour":"#0000FF","outputs":{}}],"apps":[],"otherApps":["A"]}"##
        let f = try decode(json)
        XCTAssertEqual(f.folders, [])
        XCTAssertEqual(f.profiles.map(\.folder), [nil, nil])
        XCTAssertEqual(f.children(of: nil), f.profiles.map(ProfileTreeItem.profile))
        let text = try encoded(f)
        XCTAssertFalse(text.contains("folder"), "a file with no folders is written without the key: \(text)")
    }

    func testFoldersAndTheirProfilesRoundTrip() throws {
        var f = file()
        let games = try XCTUnwrap(f.createFolder(name: "Games", id: "F1"))
        let fps = try XCTUnwrap(f.createFolder(name: "Shooters", in: games.id, id: "F2"))
        XCTAssertTrue(f.moveProfile(id: "C", to: fps.id))
        XCTAssertTrue(f.moveProfile(id: "B", to: games.id))
        let back = try decode(try encoded(f))
        XCTAssertEqual(back, f)
        XCTAssertEqual(back.folders, [ProfileFolder(id: "F1", name: "Games", parent: nil), ProfileFolder(id: "F2", name: "Shooters", parent: "F1")])
        XCTAssertEqual(back.profile(id: "C")?.folder, "F2")
        XCTAssertEqual(back.profile(id: "A")?.folder, nil)
    }

    func testUnknownFolderIdsReadAsTheTopLevel() throws {
        let json = """
        {"schema":1,"profiles":[{"id":"A","name":"Default","colour":"#00FF00","outputs":{},"folder":"GONE"},
                                {"id":"B","name":"Racing","colour":"#0000FF","outputs":{},"folder":"F1"}],
         "apps":[],"otherApps":["A"],
         "folders":[{"id":"F1","name":"Games","parent":"MISSING"},{"id":"F2","name":"Sub","parent":"F1"}]}
        """
        let f = try decode(json)
        XCTAssertEqual(f.profile(id: "A")?.folder, nil, "a profile in a folder that is not there is at the top level")
        XCTAssertEqual(f.profile(id: "B")?.folder, "F1")
        XCTAssertEqual(f.folder(id: "F1")?.parent, nil, "a folder whose parent is not there is at the top level")
        XCTAssertEqual(f.folder(id: "F2")?.parent, "F1")
    }

    func testABadFolderEntryIsSkippedAndTheRestIsKept() throws {
        let json = """
        {"schema":1,"profiles":[{"id":"A","name":"Default","colour":"#00FF00","outputs":{}}],"apps":[],"otherApps":["A"],
         "folders":[{"id":"F1","name":"Games"},"junk",{"name":"no id"},{"id":"","name":"empty id"},{"id":"F1","name":"twice"},{"id":"F3"}]}
        """
        let f = try decode(json)
        XCTAssertEqual(f.folders.map(\.id), ["F1", "F3"], "the first F1 stays, the junk, the one with no id, the empty id and the second F1 go")
        XCTAssertEqual(f.folder(id: "F3")?.name, "Folder")
    }

    func testAFolderLoopInAHandWrittenFileGoesToTheTopLevel() throws {
        let json = """
        {"schema":1,"profiles":[{"id":"A","name":"Default","colour":"#00FF00","outputs":{}}],"apps":[],"otherApps":["A"],
         "folders":[{"id":"X","name":"X","parent":"Y"},{"id":"Y","name":"Y","parent":"X"},{"id":"Z","name":"Z","parent":"Z"}]}
        """
        let f = try decode(json)
        for folder in f.folders { XCTAssertLessThanOrEqual(f.path(to: folder.id).count, f.folders.count, "no endless path") }
        XCTAssertNil(f.folder(id: "Z")?.parent)
        XCTAssertTrue(f.folders.contains { $0.parent == nil }, "a loop is broken: at least one of the two is at the top level")
    }

    func testAFileWithFoldersStillNeedsAProfile() {
        let json = #"{"schema":1,"profiles":[],"apps":[],"otherApps":[],"folders":[{"id":"F1","name":"Games"}]}"#
        XCTAssertThrowsError(try decode(json), "folders alone do not make a profiles file")
    }

    func testTheEngineAndTheComposerNeverSeeFolders() throws {
        var f = file()
        f.createFolder(name: "Games", id: "F1")
        f.moveProfile(id: "B", to: "F1")
        var plain = file()
        plain.profiles[1].folder = nil
        let a = ProfileComposer(shared: .default, profiles: f, activeID: "B")
        let b = ProfileComposer(shared: .default, profiles: plain, activeID: "B")
        XCTAssertEqual(a.composed(), b.composed())
        XCTAssertEqual(a.active.readout, b.active.readout)
        XCTAssertEqual(ProfileSwitching.bucket(for: nil, in: f), ProfileSwitching.bucket(for: nil, in: plain))
    }

    // MARK: The helpers

    func testCreateAFolderAtTheTopLevelAndInsideAnother() throws {
        var f = file()
        let a = try XCTUnwrap(f.createFolder(name: "  Games  ", id: "F1"))
        XCTAssertEqual(a.name, "Games", "the name is trimmed")
        XCTAssertNil(a.parent)
        let b = try XCTUnwrap(f.createFolder(name: "Racing", in: "F1", id: "F2"))
        XCTAssertEqual(b.parent, "F1")
        XCTAssertNil(f.createFolder(name: "   ", id: "F3"), "no empty name")
        XCTAssertNil(f.createFolder(name: "Lost", in: "NOPE", id: "F4"), "a parent that is not there")
        XCTAssertNil(f.createFolder(name: "Again", id: "F1"), "an id that is taken")
        XCTAssertEqual(f.folders.map(\.id), ["F1", "F2"])
        // Without an id one is made.
        let c = try XCTUnwrap(f.createFolder(name: "Made"))
        XCTAssertFalse(c.id.isEmpty)
        XCTAssertEqual(f.folders.count, 3)
    }

    func testRenameAFolder() {
        var f = file()
        f.createFolder(name: "Games", id: "F1")
        XCTAssertTrue(f.renameFolder(id: "F1", to: " Play "))
        XCTAssertEqual(f.folder(id: "F1")?.name, "Play")
        XCTAssertFalse(f.renameFolder(id: "F1", to: ""))
        XCTAssertFalse(f.renameFolder(id: "NOPE", to: "x"))
        XCTAssertEqual(f.folder(id: "F1")?.name, "Play")
    }

    func testMoveAFolderWithEverythingInIt() {
        var f = file()
        f.createFolder(name: "Games", id: "F1")
        f.createFolder(name: "Work", id: "F2")
        f.createFolder(name: "Racing", in: "F1", id: "F3")
        f.moveProfile(id: "B", to: "F3")
        XCTAssertTrue(f.moveFolder(id: "F1", to: "F2"))
        XCTAssertEqual(f.path(to: "F3").map(\.id), ["F2", "F1", "F3"])
        XCTAssertEqual(f.profile(id: "B")?.folder, "F3", "the profile goes with its folder")
        XCTAssertTrue(f.moveFolder(id: "F1", to: nil), "back to the top level")
        XCTAssertEqual(f.path(to: "F3").map(\.id), ["F1", "F3"])
    }

    func testAFolderCannotGoIntoItselfOrItsOwnSubfolder() {
        var f = file()
        f.createFolder(name: "Games", id: "F1")
        f.createFolder(name: "Racing", in: "F1", id: "F2")
        f.createFolder(name: "Rally", in: "F2", id: "F3")
        let before = f
        XCTAssertFalse(f.moveFolder(id: "F1", to: "F1"))
        XCTAssertFalse(f.moveFolder(id: "F1", to: "F2"))
        XCTAssertFalse(f.moveFolder(id: "F1", to: "F3"))
        XCTAssertFalse(f.moveFolder(id: "F1", to: "NOPE"))
        XCTAssertFalse(f.moveFolder(id: "NOPE", to: nil))
        XCTAssertEqual(f, before, "a refused move changes nothing")
    }

    func testDeleteAFolderMovesItsContentsUpAndDeletesNoProfile() {
        var f = file()
        f.createFolder(name: "Games", id: "F1")
        f.createFolder(name: "Racing", in: "F1", id: "F2")
        f.createFolder(name: "Rally", in: "F2", id: "F3")
        f.moveProfile(id: "A", to: "F2")
        f.moveProfile(id: "B", to: "F3")
        f.moveProfile(id: "C", to: "F1")
        XCTAssertTrue(f.deleteFolder(id: "F2"))
        XCTAssertNil(f.folder(id: "F2"))
        XCTAssertEqual(f.folder(id: "F3")?.parent, "F1", "its subfolder moves up into its parent")
        XCTAssertEqual(f.profile(id: "A")?.folder, "F1", "its profile moves up into its parent")
        XCTAssertEqual(f.profile(id: "B")?.folder, "F3")
        XCTAssertEqual(f.profiles.map(\.id), ["A", "B", "C"], "no profile is deleted")
        // A top-level folder: its contents land at the top level.
        XCTAssertTrue(f.deleteFolder(id: "F1"))
        XCTAssertEqual(f.folders.map(\.id), ["F3"])
        XCTAssertNil(f.folder(id: "F3")?.parent)
        XCTAssertEqual(f.profile(id: "A")?.folder, nil)
        XCTAssertEqual(f.profile(id: "C")?.folder, nil)
        XCTAssertEqual(f.profiles.count, 3)
        XCTAssertFalse(f.deleteFolder(id: "F1"), "already gone")
    }

    func testDeletingTheLastFolderLeavesAFileThatKeepsItsOldBytes() throws {
        var f = file()
        let before = try encoded(f)
        f.createFolder(name: "Games", id: "F1")
        f.moveProfile(id: "B", to: "F1")
        XCTAssertNotEqual(try encoded(f), before)
        f.deleteFolder(id: "F1")
        XCTAssertEqual(try encoded(f), before)
    }

    func testMoveAProfile() {
        var f = file()
        f.createFolder(name: "Games", id: "F1")
        XCTAssertTrue(f.moveProfile(id: "B", to: "F1"))
        XCTAssertEqual(f.profile(id: "B")?.folder, "F1")
        XCTAssertFalse(f.moveProfile(id: "B", to: "NOPE"), "a folder that is not there")
        XCTAssertFalse(f.moveProfile(id: "NOPE", to: "F1"), "a profile that is not there")
        XCTAssertEqual(f.profile(id: "B")?.folder, "F1")
        XCTAssertTrue(f.moveProfile(id: "B", to: nil))
        XCTAssertNil(f.profile(id: "B")?.folder)
    }

    func testAFolderListsItsChildrenInOrder() {
        var f = file()
        f.createFolder(name: "Games", id: "F1")
        f.createFolder(name: "Work", id: "F2")
        f.createFolder(name: "Racing", in: "F1", id: "F3")
        f.createFolder(name: "Rally", in: "F1", id: "F4")
        f.moveProfile(id: "C", to: "F1")
        f.moveProfile(id: "A", to: "F1")
        XCTAssertEqual(f.children(of: nil), [.folder(f.folder(id: "F1")!), .folder(f.folder(id: "F2")!), .profile(f.profile(id: "B")!)],
                       "the top level: folders in the order made, then its profiles in file order")
        XCTAssertEqual(f.children(of: "F1"), [.folder(f.folder(id: "F3")!), .folder(f.folder(id: "F4")!),
                                              .profile(f.profile(id: "A")!), .profile(f.profile(id: "C")!)],
                       "profiles keep the file's order, not the order they were moved in")
        XCTAssertEqual(f.children(of: "F2"), [])
        XCTAssertEqual(f.children(of: "NOPE"), [])
        XCTAssertEqual(f.folders(in: "F1").map(\.id), ["F3", "F4"])
        XCTAssertEqual(f.profiles(in: nil).map(\.id), ["B"])
    }

    // MARK: Games in folders

    private func withApps() -> ProfilesFile {
        ProfilesFile(profiles: [Profile(id: "A", name: "Default"), Profile(id: "B", name: "Racing")],
                     apps: [ProfileApp(match: AppMatch(bundleID: "com.example.game", path: nil, name: "Game"), profiles: ["B", "A"]),
                            ProfileApp(match: AppMatch(bundleID: nil, path: "/Applications/Sim.app", name: "Sim"), profiles: ["A"])],
                     otherApps: ["A"])
    }

    func testAnAppEntrySitsInAFolderLikeAProfileDoesAndRoundTrips() throws {
        var f = withApps()
        f.createFolder(name: "Racing games", id: "F1")
        XCTAssertTrue(f.moveApp(key: "com.example.game", to: "F1"))
        XCTAssertTrue(f.moveApp(key: "/Applications/Sim.app", to: "F1"), "an app with no bundle id is told by its path")
        XCTAssertFalse(f.moveApp(key: "com.example.nothing", to: "F1"))
        XCTAssertFalse(f.moveApp(key: "com.example.game", to: "NOPE"))
        XCTAssertEqual(f.apps(in: "F1").map(\.key), ["com.example.game", "/Applications/Sim.app"])
        XCTAssertEqual(f.children(of: "F1").count, 2)
        XCTAssertEqual(f.children(of: nil), [.folder(f.folder(id: "F1")!), .profile(f.profile(id: "A")!), .profile(f.profile(id: "B")!)])
        let back = try decode(try encoded(f))
        XCTAssertEqual(back, f)
        XCTAssertEqual(back.apps.map(\.folder), ["F1", "F1"])
        XCTAssertEqual(back.apps[0].profiles, ["B", "A"], "the list of an app is not touched by where it sits")
        XCTAssertTrue(f.moveApp(key: "com.example.game", to: nil))
        XCTAssertNil(f.apps[0].folder)
    }

    func testAnAppEntryInAFolderThatIsNotThereReadsAsTheTopLevelAndAFolderDeleteMovesItUp() throws {
        let json = """
        {"schema":1,"profiles":[{"id":"A","name":"Default","colour":"#00FF00","outputs":{}}],"otherApps":["A"],
         "apps":[{"match":{"bundleID":"com.example.game"},"profiles":["A"],"folder":"GONE"},
                 {"match":{"bundleID":"com.example.sim"},"profiles":["A"],"folder":"F1"},
                 {"match":{"bundleID":"com.example.x"},"profiles":["A"],"folder":7}],
         "folders":[{"id":"F1","name":"Games"}]}
        """
        var f = try decode(json)
        XCTAssertEqual(f.apps.map(\.folder), [nil, "F1", nil], "a wrong id or a wrong kind of value is the top level")
        f.createFolder(name: "Racing", in: "F1", id: "F2")
        f.moveApp(key: "com.example.game", to: "F2")
        XCTAssertTrue(f.deleteFolder(id: "F2"))
        XCTAssertEqual(f.apps.first { $0.key == "com.example.game" }?.folder, "F1", "moves up into the parent")
        XCTAssertTrue(f.deleteFolder(id: "F1"))
        XCTAssertEqual(f.apps.map(\.folder), [nil, nil, nil])
        XCTAssertEqual(f.apps.count, 3, "no app entry is deleted with a folder")
    }

    func testAnOlderFileWithAppsKeepsItsBytes() throws {
        let f = withApps()
        XCTAssertFalse(try encoded(f).contains("folder"))
    }

    func testTheHelpersNeverTouchTheAppsOrTheDefault() {
        var f = ProfilesFile(profiles: [Profile(id: "A", name: "Default"), Profile(id: "B", name: "Racing")],
                             apps: [ProfileApp(match: AppMatch(bundleID: "com.example.game", path: nil, name: "Game"), profiles: ["B", "A"])],
                             otherApps: ["A"])
        let apps = f.apps, others = f.otherApps
        f.createFolder(name: "Games", id: "F1")
        f.moveProfile(id: "A", to: "F1")
        f.moveProfile(id: "B", to: "F1")
        f.deleteFolder(id: "F1")
        XCTAssertEqual(f.apps, apps, "no app's list or match changes")
        XCTAssertEqual(f.otherApps, others)
        XCTAssertEqual(f.profiles.map(\.id), ["A", "B"])
    }
}
