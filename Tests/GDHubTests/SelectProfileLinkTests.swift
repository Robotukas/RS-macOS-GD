import XCTest
@testable import GDHub

/// P6: the link command `selectProfile(id:)` (the chip's menu, "Edit mapping", a deleted profile's replacement): it travels the wire as a read, reaches
/// the engine's switcher, switches whatever the editing level, writes only the state file, is refused for an unknown id, an engine that does not
/// switch, and a copy that may not change the controller. Throw-away folders only.
@MainActor
final class SelectProfileLinkTests: XCTestCase {
    private var dir: URL!
    private var mappingStore: MappingStore!
    private var profilesStore: ProfilesStore!
    private var stateURL: URL!
    private var profiles: EngineProfiles!
    private var switcher: ProfileSwitcher!
    private let queue = DispatchQueue(label: "test.select.watch")
    private let switchQueue = DispatchQueue(label: "test.select.switch")
    private let hostQueue = DispatchQueue(label: "test.select.host")
    private let linkQueue = DispatchQueue(label: "test.select.link")
    private let clock = FakeIPCClock()
    private let instance = EngineInstanceID(pid: 100, startedAtMs: 1000)
    private let failures = Locked<[String]>([])
    private var launchd: FakeLaunchd!
    private var link: EngineLink!
    private var remote: EngineControllerRemote!

    private let game = FrontApp(bundleID: "com.example.game", path: "/Applications/Game.app", name: "Game")

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-select-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        mappingStore = MappingStore(url: dir.appendingPathComponent("envision-pro-mapping.json"))
        profilesStore = ProfilesStore(besides: mappingStore, files: .envision)
        stateURL = dir.appendingPathComponent(ProfilesState.fileName)
    }

    override func tearDown() {
        profiles?.stop()
        try? FileManager.default.removeItem(at: dir)
    }

    /// Default (A), Blue (B), Red (C), Yellow (D): "Game" has [C, D]; every other app has [A, B].
    private func make() {
        let file = ProfilesFile(profiles: [Profile(id: "A", name: "Default", colour: "#00FF00"), Profile(id: "B", name: "Blue", colour: "#0000FF"),
                                           Profile(id: "C", name: "Red", colour: "#FF0000"), Profile(id: "D", name: "Yellow", colour: "#FFFF00")],
                                apps: [ProfileApp(match: AppMatch(bundleID: "com.example.game", path: nil, name: "Game"), profiles: ["C", "D"])],
                                otherApps: ["A", "B"])
        profilesStore.save(file)
        profiles = EngineProfiles(shared: .default, device: DeviceRegistry.envisionID, mapping: mappingStore, profiles: profilesStore, state: ProfilesStateStore(url: stateURL),
                                  marker: .forDevice(.envision), queue: queue, debounce: 0.03)
        switcher = ProfileSwitcher(profiles: profiles, queue: switchQueue)
    }

    private func connect(selecting: ProfileSelecting?, path: String = GDHubID.appExecutablePath) {
        let host = EngineLinkHost(instance: instance, handler: EngineControllerHandler(status: { EngineControllerStatus() }, selecting: selecting),
                                  clock: clock, queue: hostQueue)
        launchd = FakeLaunchd(host: host, peer: EnginePeer(pid: 7, executablePath: path))
        link = EngineLink(makeTransport: { [launchd] in launchd!.makeTransport() }, clock: clock, queue: linkQueue)
        remote = EngineControllerRemote(link: link)
        remote.onFailure = { [failures] t in failures.update { $0.append(t) } }
        link.start()
        settle()
    }

    private func settle() { drain([linkQueue, hostQueue, switchQueue, linkQueue]) }
    private var active: String { profiles.activeProfile.id }
    private func state() -> ProfilesState { ProfilesStateStore(url: stateURL).load() }

    func testTheCommandTravelsTheWireAsAReadAndTheVersionStays() throws {
        let c = EngineCommand.selectProfile(id: "abc-1")
        XCTAssertEqual(try EngineIPC.decode(EngineCommand.self, from: try EngineIPC.encode(c)), c)
        XCTAssertEqual(c.kind, .read)
        XCTAssertEqual(c.replyDeadline, EngineIPC.readDeadline)
        XCTAssertEqual(EngineIPC.version, 1)
    }

    func testTheEngineSwitchesAndWritesOnlyTheStateFile() throws {
        make()
        let before = try Data(contentsOf: profilesStore.url)
        connect(selecting: switcher)
        switcher.frontAppChanged(game); settle()
        XCTAssertEqual(active, "C")
        remote.selectProfile(id: "D"); settle()
        XCTAssertEqual(active, "D")
        XCTAssertEqual(state().active, "D")
        XCTAssertEqual(state().lastUsed["com.example.game"], "D", "D is in Game's list, so it is the one last used there")
        XCTAssertEqual(try Data(contentsOf: profilesStore.url), before, "a switch writes no profiles file")
        XCTAssertEqual(failures.get(), [])
    }

    func testAProfileOutsideTheAppsListSwitchesWithoutBecomingItsLastUsed() {
        make()
        connect(selecting: switcher)
        switcher.frontAppChanged(game); settle()
        remote.selectProfile(id: "B"); settle()                     // Blue is not in Game's list
        XCTAssertEqual(active, "B")
        XCTAssertEqual(state().lastUsed["com.example.game"], "C", "still what it entered on: Blue is not Game's")
        switcher.profileStep(); settle()                            // Profile steps through Game's list: B is not in it, so its first
        XCTAssertEqual(active, "C")
    }

    func testTheEditingLevelDoesNotStopIt() {
        make()
        connect(selecting: switcher)
        switcher.frontAppChanged(game); settle()
        let scope = ConnectionScopedState()
        switcher.editing.set(true, scope: scope)
        switcher.profileStep(); settle()
        XCTAssertEqual(active, "C", "a press of Profile is dropped while editing")
        remote.selectProfile(id: "D"); settle()
        XCTAssertEqual(active, "D", "the app's own request is not")
        switcher.editing.set(false, scope: scope); settle()
        XCTAssertEqual(active, "D", "ending the level does not undo it: the list entered is the same")
    }

    func testAnUnknownProfileIsRefusedInWords() {
        make()
        connect(selecting: switcher)
        remote.selectProfile(id: "NOPE"); settle()
        XCTAssertEqual(active, "A")
        XCTAssertEqual(failures.get(), ["The engine did not switch the profile: no such profile"])
    }

    func testAnEngineThatDoesNotSwitchAndACopyThatMayNotChangeTheController() {
        connect(selecting: nil)
        remote.selectProfile(id: "A"); settle()
        XCTAssertEqual(failures.get(), ["The engine did not switch the profile: this engine does not switch profiles"])
        failures.update { $0 = [] }
        make()
        connect(selecting: switcher, path: "/tmp/build/GDHub.app/Contents/MacOS/GDHub")
        remote.selectProfile(id: "B"); settle()
        XCTAssertEqual(active, "A")
        XCTAssertTrue(failures.get().first?.contains("not allowed") == true, "\(failures.get())")
    }

    func testTheModelAsksOnlyWhereTheEngineHoldsTheController() {
        final class Spy: ControllerRemote, @unchecked Sendable {
            var picked: [String] = []
            func apply(_ setting: SleepSetting) {}
            func giveBack() {}
            func refreshProfileSoon() {}
            func selectProfile(id: String) { picked.append(id) }
        }
        let spy = Spy()
        let engine = ControllerStatusModel(lights: .bundled, remote: spy)
        engine.selectProfile(id: "B")
        XCTAssertEqual(spy.picked, ["B"])
        let displayOnly = ControllerStatusModel(lights: .bundled, remote: nil)
        displayOnly.selectProfile(id: "B")
        XCTAssertEqual(spy.picked, ["B"], "a display-only copy asks nothing")
    }
}
