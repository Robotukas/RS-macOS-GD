import XCTest
@testable import GDHub

/// P5: the app's "editing" level over the link (`EngineCommand.setEditing`): it reaches the engine's `EditingLevel`, ends with the connection,
/// is refused for a copy that may not change the controller, survives the wire, and the app asks again after a reconnect. And the front app in
/// the status the app's model decodes.
@MainActor
final class EditingLevelLinkTests: XCTestCase {
    private let hostQueue = DispatchQueue(label: "test.edit.host")
    private let linkQueue = DispatchQueue(label: "test.edit.link")
    private let clock = FakeIPCClock()
    private let level = EditingLevel()
    private let failures = Locked<[String]>([])
    private let instance = EngineInstanceID(pid: 100, startedAtMs: 1000)
    private var launchd: FakeLaunchd!
    private var link: EngineLink!
    private var remote: EngineControllerRemote!

    private func makeHost(editing: EditingLevelSetting?) -> EngineLinkHost {
        EngineLinkHost(instance: instance, handler: EngineControllerHandler(status: { EngineControllerStatus() }, editing: editing),
                       clock: clock, queue: hostQueue)
    }

    private func connect(host: EngineLinkHost? = nil, path: String = GDHubID.appExecutablePath) {
        launchd = FakeLaunchd(host: host ?? makeHost(editing: level), peer: EnginePeer(pid: 7, executablePath: path))
        link = EngineLink(makeTransport: { [launchd] in launchd!.makeTransport() }, clock: clock, queue: linkQueue)
        remote = EngineControllerRemote(link: link)
        remote.onFailure = { [failures] t in failures.update { $0.append(t) } }
        link.start()
        settle()
    }

    private func settle() { drain([linkQueue, hostQueue]) }

    func testTheLevelReachesTheEngineAndEndsWithTheConnection() {
        connect()
        remote.setEditing(true); settle()
        XCTAssertTrue(level.isSet)
        remote.setEditing(false); settle()
        XCTAssertFalse(level.isSet)
        remote.setEditing(true); settle()
        XCTAssertTrue(level.isSet)
        link.stop(); settle()                                       // the app quit
        XCTAssertFalse(level.isSet, "the level ends with the connection")
    }

    func testTheSameLevelIsSentOnce() {
        let seen = Locked<[String]>([])
        let h = FakeEngineHandler()
        h.onRead = { c, _, reply in seen.update { $0.append("\(c)") }; reply(EngineReply(ok: true)) }
        connect(host: EngineLinkHost(instance: instance, handler: h, clock: clock, queue: hostQueue))
        remote.setEditing(false); remote.setEditing(true); remote.setEditing(true); remote.setEditing(false); remote.setEditing(false)
        settle()
        XCTAssertEqual(seen.get().filter { $0.hasPrefix("setEditing") }, ["setEditing(on: true)", "setEditing(on: false)"])
    }

    func testAfterAReconnectTheAppAsksAgainForALevelItHolds() {
        connect()
        remote.setEditing(true); settle()
        XCTAssertTrue(level.isSet)
        // The engine process dies and another takes its place: its side of the connection is gone.
        let level2 = EditingLevel()
        launchd.restartEngine(with: makeHost(editing: level2))
        settle()
        XCTAssertFalse(level.isSet)
        clock.advance(by: 2); settle()                              // hello again, after the interruption
        remote.editingAgain(); settle()                             // the app does this when the link says "connected"
        XCTAssertTrue(level2.isSet)
        XCTAssertEqual(failures.get(), [])
    }

    func testACopyThatMayNotChangeTheControllerCannotHoldTheLevel() {
        connect(path: "/tmp/build/GDHub.app/Contents/MacOS/GDHub")
        remote.setEditing(true); settle()
        XCTAssertFalse(level.isSet)
        let reply = Locked<EngineReply?>(nil)
        link.send(.setEditing(on: true)) { r in reply.update { $0 = r } }
        settle()
        XCTAssertEqual(reply.get()?.ok, false)
        XCTAssertTrue(reply.get()?.error?.contains("not allowed") == true)
    }

    func testAnEngineWithNoSwitchingSaysSo() {
        connect(host: makeHost(editing: nil))
        let reply = Locked<EngineReply?>(nil)
        link.send(.setEditing(on: true)) { r in reply.update { $0 = r } }
        settle()
        XCTAssertEqual(reply.get()?.ok, false)
        XCTAssertEqual(reply.get()?.error, "this engine does not switch profiles")
    }

    func testTheCommandSurvivesTheWireIsAReadAndTheProtocolVersionIsUnchanged() throws {
        for on in [true, false] {
            let c = EngineCommand.setEditing(on: on)
            XCTAssertEqual(try EngineIPC.decode(EngineCommand.self, from: try EngineIPC.encode(c)), c)
            XCTAssertEqual(c.kind, .read)
            XCTAssertEqual(c.replyDeadline, EngineIPC.readDeadline)
        }
        XCTAssertEqual(EngineIPC.version, 1, "an older app and an older engine still say hello to each other")
    }

    func testTheDeveloperRunLevelIsACommandOfItsOwnThatReachesTheEngineAndEndsWithTheConnection() throws {
        let run = EditingLevel(key: "developerRun")
        let host = EngineLinkHost(instance: instance, handler: EngineControllerHandler(status: { EngineControllerStatus() }, editing: level, developerRun: run),
                                  clock: clock, queue: hostQueue)
        connect(host: host)
        remote.setEditing(true); settle()
        XCTAssertTrue(level.isSet); XCTAssertFalse(run.isSet, "Mapping is not a Developer run")
        remote.setDeveloperRun(true); settle()
        XCTAssertTrue(run.isSet)
        remote.setDeveloperRun(false); settle()
        XCTAssertFalse(run.isSet); XCTAssertTrue(level.isSet)
        remote.setDeveloperRun(true); settle()
        link.stop(); settle()
        XCTAssertFalse(run.isSet, "it ends with the connection")
        for on in [true, false] {
            let c = EngineCommand.setDeveloperRun(on: on)
            XCTAssertEqual(try EngineIPC.decode(EngineCommand.self, from: try EngineIPC.encode(c)), c)
            XCTAssertEqual(c.kind, .read)
        }
        XCTAssertEqual(EngineIPC.version, 1)
    }

    func testAnEngineWithoutTheLevelRefusesItAndTheAppMentionsItOnlyInTheLog() {
        connect(host: makeHost(editing: level))
        remote.setDeveloperRun(true); settle()
        XCTAssertTrue(failures.get().isEmpty, "nothing is shown to the owner")
    }

    func testTheModeGateSaysWhenSomethingIsOpen() {
        XCTAssertFalse(ModeGate().editingLevel)
        XCTAssertTrue(ModeGate(isEditing: true).editingLevel)
        XCTAssertTrue(ModeGate(devOn: true).editingLevel)
        XCTAssertTrue(ModeGate(remapping: true).editingLevel)
        XCTAssertTrue(ModeGate(learning: .single).editingLevel)
        XCTAssertTrue(ModeGate(learning: .guided).editingLevel)
    }

    func testTheModelDecodesTheFrontApp() {
        let model = ControllerStatusModel(lights: .bundled, remote: nil)
        XCTAssertNil(model.frontApp)
        var r = EngineControllerReadout()
        r.frontApp = FrontAppReadout(bundleID: "com.example.game", name: "Game")
        model.receive(r)
        XCTAssertEqual(model.frontApp, FrontAppReadout(bundleID: "com.example.game", name: "Game"))
        model.receive(EngineControllerReadout())
        XCTAssertNil(model.frontApp)
    }
}
