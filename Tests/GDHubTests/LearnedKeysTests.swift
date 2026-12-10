import XCTest
@testable import GDHub

/// O7b of docs/plans/omega-plan.md (mockup D v2): the controls that may learn a key come from the description in groups, the keys learned are kept in
/// the controller's own file (never in the Envision's), and a plan gives each learned group a frame button after the G-keys.
final class LearnedKeysTests: XCTestCase {
    private let omega: DeviceDescription = DeviceRegistry.all.first { $0.id == "omega" }!
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-learned-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private var groups: [[String]] { omega.learnableGroups }
    /// The Omega's groups with a two-control group added: the mechanism is generic (the touchpad's halves are left out of the Omega's description,
    /// docs/plans/omega-plan.md O7b scope change), so the shared-key rules are tested on a group of two.
    private var sharedGroups: [[String]] { groups + [["touchpad_left", "touchpad_right"]] }
    /// The groups that are given a frame button (O7n: the G-keys' groups are not: a G-key keeps its place in the canonical frame), with the two-control one.
    private var sharedFrameGroups: [[String]] { omega.frameGroups + [["touchpad_left", "touchpad_right"]] }
    private var files: DeviceFiles { DeviceFiles.device("omega").inFolder(dir) }
    private var store: LearnedKeysStore { LearnedKeysStore(files: files, groups: groups) }

    // MARK: The description

    func testTheDescriptionListsTheLearnableControlsInGroupsAndTheTouchpadsHalvesShareOne() throws {
        XCTAssertEqual(groups, [["paddle_outer_left"], ["paddle_inner_left"], ["paddle_inner_right"], ["paddle_outer_right"],
                                ["sax_left"], ["sax_right"], ["g1"], ["g2"], ["g3"], ["g4"], ["g5"]],
                       "the four paddles, the two side buttons, then G1-G5 (O7n); the touchpad is not learnable (its halves come from report 0x02)")
        XCTAssertEqual(omega.frameGroups, [["paddle_outer_left"], ["paddle_inner_left"], ["paddle_inner_right"], ["paddle_outer_right"], ["sax_left"], ["sax_right"]],
                       "the G-keys take no frame button after the learnable groups': they keep their own place in the frame")
        XCTAssertNil(omega.learnableGroup(of: "touchpad_right"))
        var shared = omega
        shared.learnableControls = sharedGroups
        XCTAssertNotNil(shared.problem, "O7c: the touchpad's halves are the touch report's, so they cannot also be learned")
        var read = try XCTUnwrap(shared.engineRead)
        read.keyList.touch = nil                                 // the mechanism is generic: a description without the touch report may learn a pair
        shared.engineRead = read
        XCTAssertNil(shared.problem)
        XCTAssertEqual(shared.learnableGroup(of: "touchpad_right"), ["touchpad_left", "touchpad_right"], "a group of two shares a key")
        XCTAssertEqual(shared.learnableExtraControls, ["touchpad_left", "touchpad_right"])
        XCTAssertEqual(omega.learnableGroup(of: "paddle_inner_left"), ["paddle_inner_left"])
        XCTAssertEqual(omega.learnableGroup(of: "g1"), ["g1"], "O7n: a G-key's key is the owner's setting in SCUF's app, and GDHub learns it")
        XCTAssertEqual(omega.learnableGKey(of: "g3"), 3)
        XCTAssertNil(omega.learnableGKey(of: "paddle_inner_left"))
        XCTAssertEqual(omega.learnableGKeyControls, [1: "g1", 2: "g2", 3: "g3", 4: "g4", 5: "g5"])
        XCTAssertEqual(omega.touchButtons, ["touchpad_left": 26, "touchpad_right": 27], "the touchpad's buttons are where they were: the G-keys' groups take none")
        XCTAssertNil(omega.problem)
        XCTAssertTrue(omega.keyControls.isSuperset(of: ["g1", "g5", "paddle_outer_left", "sax_right"]))
        XCTAssertFalse(omega.keyControls.contains("touchpad_left"))
        XCTAssertEqual(omega.learnableExtraControls, [], "the paddles and side buttons are the Envision's ids already")
    }

    func testTheEnvisionHasNothingToLearnAndADescriptionWithoutTheFieldStillDecodes() throws {
        XCTAssertTrue(DeviceRegistry.envision.learnableGroups.isEmpty)
        XCTAssertTrue(DeviceRegistry.envision.learnableExtraControls.isEmpty)
        let json = #"{"id":"x1","displayName":"X","identities":[{"vendorId":1,"productId":2,"role":"linked"}]}"#
        let d = try JSONDecoder().decode(DeviceDescription.self, from: Data(json.utf8))
        XCTAssertNil(d.learnableControls)
        XCTAssertTrue(d.learnableGroups.isEmpty)
        let withGroups = #"{"id":"x1","displayName":"X","identities":[{"vendorId":1,"productId":2,"role":"linked"}],"learnableControls":[["a"],["b","c"]]}"#
        XCTAssertEqual(try JSONDecoder().decode(DeviceDescription.self, from: Data(withGroups.utf8)).learnableGroups, [["a"], ["b", "c"]])
    }

    func testABadGroupListMakesTheDescriptionUnusable() {
        var d = omega
        d.learnableControls = [["a"], ["a"]]
        XCTAssertNotNil(d.problem, "a control in two groups")
        d.learnableControls = [[]]
        XCTAssertNotNil(d.problem, "an empty group")
        d.learnableControls = [["g1", "paddle_inner_left"]]
        XCTAssertNotNil(d.problem, "an own-function control is learned alone (O7n), never in a group with another")
        d.learnableControls = [["g1"]]
        XCTAssertNil(d.problem, "O7n: a G-key (an own-function control on its own) may learn its key")
        d.learnableControls = [["x1"]]
        d.ownFunctionControls = ["x1"]
        XCTAssertNotNil(d.problem, "an own-function control that is no G-key of the description has no key to learn")
        d.learnableControls = (0..<(LearnedKeyPlan.maxGroups + 1)).map { ["c\($0)"] }
        XCTAssertNotNil(d.problem, "more groups than frame buttons")
    }

    func testNothingNamesTheOmegaOrAControlInTheLearnCode() throws {
        let root = ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub")
        func scan(_ rel: String, words: [String]) throws {
            let text = try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
            for (i, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let code = (raw.components(separatedBy: "//").first ?? "").lowercased()
                for word in words { XCTAssertFalse(code.contains(word), "\(rel):\(i + 1) names \(word)") }
            }
        }
        for rel in ["Mapping/LearnedKeys.swift", "UI/ListedMapping/KeyLearning.swift"] { try scan(rel, words: ["omega", "paddle", "sax_", "touchpad", "scuf"]) }
        for rel in ["Engine/Omega/OmegaPad.swift", "Engine/Omega/InputMirror.swift", "Engine/Omega/OmegaPadParts.swift", "UI/ListedMapping/ListedControlRoles.swift",
                    "UI/ListedMapping/ListedMappingModel.swift", "UI/ListedMapping/ListedRemapMenuModel.swift", "Engine/Omega/KeyMute.swift"] {
            try scan(rel, words: ["paddle", "sax_", "touchpad"])
        }
    }

    // MARK: The keys and the plan

    func testAGroupSharesOneKeyAndAKeyBelongsToOneGroup() {
        let a = LearnedKeys().assigning(0x68, to: ["touchpad_left", "touchpad_right"], in: sharedGroups)
        XCTAssertEqual(a.keys, ["touchpad_left": 0x68, "touchpad_right": 0x68])
        XCTAssertEqual(a.usage(ofGroup: ["touchpad_left", "touchpad_right"]), 0x68)
        let b = a.assigning(0x68, to: ["paddle_inner_left"], in: sharedGroups)
        XCTAssertEqual(b.keys, ["paddle_inner_left": 0x68], "the key moves: the group that had it loses it")
        XCTAssertEqual(b.group(of: 0x68, in: sharedGroups), ["paddle_inner_left"])
        let c = b.assigning(0x69, to: ["paddle_inner_left"], in: sharedGroups)
        XCTAssertEqual(c.keys, ["paddle_inner_left": 0x69], "learned again: replaced")
    }

    func testAFileIsReadAsTheGroupsAllowIt() {
        let raw = LearnedKeys(keys: ["paddle_outer_left": 0x68, "paddle_inner_left": 0x68, "ghost": 0x70, "sax_left": 0xE1, "sax_right": 2,
                                     "touchpad_right": 0x6B])
        let n = raw.normalised(groups: sharedGroups)
        XCTAssertEqual(n.keys, ["paddle_outer_left": 0x68, "touchpad_left": 0x6B, "touchpad_right": 0x6B],
                       "an unknown control, a modifier and an error code are dropped; one usage, one group (the first keeps it); a group's halves agree")
    }

    func testThePlanGivesEachLearnedGroupAFrameButtonAfterTheGKeysByItsPlaceInTheList() {
        let keys = LearnedKeys().assigning(0x68, to: ["paddle_inner_left"], in: sharedGroups)
            .assigning(0x6B, to: ["touchpad_left", "touchpad_right"], in: sharedGroups)
        let plan = LearnedKeyPlan(groups: sharedFrameGroups, keys: keys)
        XCTAssertEqual(LearnedKeyPlan.firstButton, 20)
        XCTAssertGreaterThan(LearnedKeyPlan.firstButton, GKeySources.firstButton + GKeySources.count, "after the G-keys (and Profile's button)")
        XCTAssertEqual(plan.ownButtons, ["paddle_inner_left": 21, "touchpad_left": 26, "touchpad_right": 26],
                       "a group's button is its index in the list: another key learned later moves nobody's button")
        XCTAssertEqual(plan.buttonsByUsage, [0x68: 21, 0x6B: 26])
        XCTAssertEqual(plan.usages, [0x68, 0x6B])
        XCTAssertEqual(plan.controlUsages.map(\.control).sorted(), ["paddle_inner_left", "touchpad_left", "touchpad_right"])
        XCTAssertEqual(LearnedKeyPlan(groups: sharedFrameGroups, keys: .empty), .none)
        // The same two keys in the other order of learning give the same plan.
        let other = LearnedKeys().assigning(0x6B, to: ["touchpad_left", "touchpad_right"], in: sharedGroups).assigning(0x68, to: ["paddle_inner_left"], in: sharedGroups)
        XCTAssertEqual(LearnedKeyPlan(groups: sharedFrameGroups, keys: other), plan)
    }

    func testAFrameButtonOfThePlanIsAFrameButton() {
        var f = GamepadFrame()
        f.buttons = 1 << 20                                           // button 21
        XCTAssertTrue(f.isButtonDown(21))
        XCTAssertFalse(f.isButtonDown(20))
        XCTAssertFalse(f.isButtonDown(33))
        let plan = LearnedKeyPlan(groups: omega.frameGroups, keys: LearnedKeys().assigning(0x68, to: ["paddle_inner_left"], in: groups))
        let m = plan.applying(to: .default, extraControls: omega.learnableExtraControls)
        XCTAssertTrue(m.isActive("paddle_inner_left", f), "a learned paddle is its own frame button, not its identity bits")
        XCTAssertFalse(m.isActive("paddle_inner_right", f))
        XCTAssertFalse(ControlMapping.default.isActive("paddle_inner_left", f), "without the plan the paddle is told by its extra bits, as on the Envision")
    }

    // MARK: The file

    func testTheFileIsTheControllersOwnAndNeverTheEnvisions() {
        XCTAssertEqual(files.learnedKeys, "devices/omega/learned-keys.json")
        XCTAssertEqual(files.learnedKeysBackups, "devices/omega/learned-keys-backups")
        XCTAssertEqual(DeviceFiles.envision.learnedKeys, "envision-pro-learned-keys.json")
        XCTAssertEqual(DeviceFiles.envision.learnedKeysBackups, "learned-keys-backups")
        XCTAssertEqual(store.url, files.learnedKeysURL)
        XCTAssertEqual(store.backupsDirectory, files.learnedKeysBackupsURL)
        for p in [files.learnedKeys, files.learnedKeysBackups] { XCTAssertTrue(files.ownPaths.contains(p)); XCTAssertTrue(p.hasPrefix("devices/omega/")) }
        for p in [DeviceFiles.envision.learnedKeys, DeviceFiles.envision.learnedKeysBackups] { XCTAssertFalse(p.hasPrefix("devices/")) }
        XCTAssertTrue(Set(files.allPaths).intersection(DeviceFiles.envision.allPaths) == DeviceFiles.sharedPaths)
    }

    func testAMissingOrUnreadableFileIsNothingLearned() throws {
        XCTAssertEqual(store.load(), .empty)
        XCTAssertEqual(try store.loadStrict(), .empty)
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: store.url)
        XCTAssertEqual(store.load(), .empty)
        XCTAssertThrowsError(try store.loadStrict(), "a watcher keeps the last good value when the file cannot be read")
        try Data("{}".utf8).write(to: store.url)
        XCTAssertEqual(store.load(), .empty)
    }

    func testSavingWritesAtomicallyAndKeepsThePreviousFileInTheBackups() throws {
        let first = LearnedKeys().assigning(0x68, to: ["paddle_outer_left"], in: groups)
        XCTAssertTrue(store.save(first))
        XCTAssertEqual(store.load(), first)
        XCTAssertTrue(store.backups().isEmpty, "nothing to back up the first time")
        let text = try String(contentsOf: store.url, encoding: .utf8)
        XCTAssertTrue(text.contains("\"version\" : 1") && text.contains("\"paddle_outer_left\" : 104"), text)
        let second = first.assigning(0x69, to: ["paddle_outer_left"], in: groups)
        XCTAssertTrue(store.save(second, now: Date(timeIntervalSince1970: 1_000_000)))
        XCTAssertEqual(store.load(), second)
        let backups = store.backups()
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try JSONDecoder().decode(LearnedKeys.self, from: Data(contentsOf: backups[0])), first, "the file it replaced")
        XCTAssertTrue(backups[0].resolvingSymlinksInPath().path.hasPrefix(dir.appendingPathComponent("devices/omega/learned-keys-backups").resolvingSymlinksInPath().path))
        // Saving the same content again makes no backup and no change.
        XCTAssertTrue(store.save(second))
        XCTAssertEqual(store.backups().count, 1)
        // A second change in the same second keeps both.
        XCTAssertTrue(store.save(first, now: Date(timeIntervalSince1970: 1_000_000)))
        XCTAssertEqual(store.backups().count, 2)
        // Nothing of it is in a temporary file left behind.
        let left = try FileManager.default.contentsOfDirectory(atPath: store.url.deletingLastPathComponent().path)
        XCTAssertEqual(Set(left), ["learned-keys.json", "learned-keys-backups"])
    }

    func testTheEnvisionsFilesAreNeverWrittenByTheOmegasStore() throws {
        let envisionFiles = DeviceFiles.envision.inFolder(dir)
        XCTAssertTrue(store.save(LearnedKeys().assigning(0x68, to: ["paddle_outer_left"], in: groups)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: envisionFiles.learnedKeysURL.path))
        for p in DeviceFiles.envision.ownPaths { XCTAssertFalse(FileManager.default.fileExists(atPath: envisionFiles.url(p).path), p) }
        let all = try FileManager.default.subpathsOfDirectory(atPath: dir.path)
        XCTAssertTrue(all.allSatisfy { $0 == "devices" || $0 == "devices/omega" || $0.hasPrefix("devices/omega/") }, "\(all)")
    }

    func testTheWatcherDeliversAChangedFileAndNotAnIdenticalOne() throws {
        let q = DispatchQueue(label: "gdhub-test-learned-watch")
        let got = Locked<[LearnedKeys]>([])
        let changed = expectation(description: "delivered")
        changed.assertForOverFulfill = false
        let w = LearnedKeysWatcher(store: store, initial: .empty, queue: q, debounce: 0.02) { keys in got.update { $0.append(keys) }; changed.fulfill() }
        XCTAssertTrue(w.start())
        defer { w.stop() }
        let keys = LearnedKeys().assigning(0x68, to: ["sax_left"], in: groups)
        XCTAssertTrue(store.save(keys))
        wait(for: [changed], timeout: 3)
        XCTAssertEqual(got.get().last, keys)
        let n = got.get().count
        XCTAssertTrue(store.save(keys))
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(got.get().count, n, "identical content: nothing to reload")
    }

    // MARK: Names

    func testKeyNamesAreMacOSsAndAModifierIsItsSymbol() {
        XCTAssertEqual(LearnedKeyNames.name(ofUsage: 0x68), "F13")
        XCTAssertEqual(LearnedKeyNames.name(ofUsage: 0x6B), "F16")
        XCTAssertEqual(LearnedKeyNames.name(ofUsage: 0x6F), "F20")
        XCTAssertEqual(LearnedKeyNames.name(ofUsage: 0x1F), "2")
        XCTAssertEqual(LearnedKeyNames.name(ofUsage: 0x23), "6")
        XCTAssertEqual(LearnedKeyNames.name(ofUsage: 0x2D), "-")
        XCTAssertEqual(LearnedKeyNames.name(ofUsage: 0xE1), "⇧")
        XCTAssertEqual(LearnedKeyNames.name(ofUsage: 0xE5), "⇧")
        XCTAssertEqual(LearnedKeyNames.name(ofUsage: 0xE3), "⌘")
        XCTAssertEqual(LearnedKeyNames.name(ofUsage: 0x75), "key 0x75")
    }
}
