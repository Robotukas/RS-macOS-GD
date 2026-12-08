import XCTest
@testable import GDHub

/// K: how the pieces are hung together in the engine: GDHub in front (from the front-app source), the editing level, the stop reasons, the
/// shutdown order, and the app's permission helper. The engine itself is not started here; what runs is each piece, and the source is read for
/// the rest, as the neighbouring engine tests do.
final class KeyboardMouseWiringTests: XCTestCase {
    private func source(_ rel: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GDHub").appendingPathComponent(rel)
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: GDHub in front

    private final class Listing: WindowListing, @unchecked Sendable {
        var owner: Int32?
        func frontWindowOwner() -> Int32? { owner }
    }
    private final class Resolver: FrontAppResolving, @unchecked Sendable {
        var apps: [Int32: FrontApp] = [:]
        func app(forPID pid: Int32) -> FrontApp? { apps[pid] }
    }

    func testTheFrontAppSourceSaysWhenGDHubItselfComesAndGoes() {
        let listing = Listing(), resolver = Resolver()
        resolver.apps = [10: FrontApp(bundleID: "com.example.game", path: "/Applications/Game.app", name: "Game"),
                         30: FrontApp(bundleID: GDHubID.appBundleID, path: "/Applications/GDHub.app", name: "GDHub")]
        let q = DispatchQueue(label: "test.selffront")
        let w = FrontAppWatcher(listing: listing, resolver: resolver, queue: q)
        var apps: [Int32] = [], front: [Bool] = []
        w.onChange = { _ in apps.append(0) }
        w.onSelfFrontChange = { front.append($0) }
        func poll(_ owner: Int32?) { listing.owner = owner; q.sync { w.poll() } }
        poll(10); XCTAssertEqual(front, [], "another app first: nothing to say")
        poll(30); XCTAssertEqual(front, [true])
        poll(30); XCTAssertEqual(front, [true], "only changes")
        poll(nil); XCTAssertEqual(front, [true], "no answer: what it was")
        poll(10); XCTAssertEqual(front, [true, false])
        XCTAssertEqual(apps.count, 1, "GDHub is still never reported as the app in front")
        poll(30); poll(10); XCTAssertEqual(front, [true, false, true, false])
    }

    // MARK: The editing level

    func testTheEditingLevelTellsEveryObserver() {
        let level = EditingLevel()
        let seen = Locked<[Bool]>([])
        let profiles = Locked<[Bool]>([])
        level.onChange = { on in profiles.update { $0.append(on) } }
        level.addObserver { on in seen.update { $0.append(on) } }
        let a = ConnectionScopedState(), b = ConnectionScopedState()
        level.set(true, scope: a); level.set(true, scope: b)
        XCTAssertEqual(seen.get(), [true], "once, while any connection holds it")
        level.set(false, scope: a); XCTAssertEqual(seen.get(), [true])
        level.set(false, scope: b)
        XCTAssertEqual(seen.get(), [true, false])
        XCTAssertEqual(profiles.get(), [true, false], "the profile switcher's own listener is unchanged")
    }

    // MARK: The stop reasons, as hung in the engine

    func testTheEngineLetsGoOnEveryStopReason() throws {
        let t = try source("Engine/EngineService.swift")
        // the controller goes away
        // (O3a: that moved behind the pad arbiter, for the driving controller only; its effect is the same two calls in the same order.)
        XCTAssertTrue(t.contains("self?.arbiter.presence(DeviceRegistry.envisionID, status)"))
        let effects = try source("Engine/Omega/EnginePadEffects.swift")
        XCTAssertTrue(effects.contains("router.reset()\n        poster.releaseAll(.controllerGone, wait: false)"))
        // the Mac sleeps (and waits for the key-ups)
        XCTAssertTrue(t.contains("self?.router.reset(); self?.poster.releaseAll(.sleep, wait: true)"))
        // the hold ends
        XCTAssertTrue(t.contains("if !on { self.router.reset(); self.poster.releaseAll(.holdEnded, wait: false) }"))
        // the mapping changes (a profile switch too: `applyMapping` is what both call)
        XCTAssertTrue(t.contains("router.setMapping(core.mapping)"))
        // GDHub in front, the editing level
        XCTAssertTrue(t.contains("watcher.onSelfFrontChange = { [weak self] front in self?.poster.setGUIFront(front) }"))
        XCTAssertTrue(t.contains("switcher.editing.addObserver { [poster] on in poster.setEditing(on) }"))
        // the engine stops, first of all
        XCTAssertTrue(t.contains("releaseOutputs: { [self] in poster.shutdown() }"))
        // the journal of the last run is read when the poster starts, before the first frame
        XCTAssertTrue(t.contains("poster.start()"))
        XCTAssertTrue(t.contains("HeldJournalFile()"))
        // the frame path
        XCTAssertTrue(try source("Engine/GamepadHIDReader.swift").contains("if let router = outputRouter, router.isActive { router.step(padFrame) }"))
        // the status
        XCTAssertTrue(t.contains("r.keysAllowed = posting.canSend"))
        XCTAssertTrue(t.contains("r.keysNeeded = posting.needed"))
    }

    func testTheShutdownLetsGoOfTheKeysBeforeTheControllerRestore() {
        let log = Locked<[String]>([])
        EngineShutdownSequence(
            releaseOutputs: { log.update { $0.append("keys") } },
            restoreController: { _ in log.update { $0.append("restore") } },
            clearVolumeKeys: { log.update { $0.append("volume") } },
            stopEndpoints: { log.update { $0.append("endpoints") } },
            destroyPad: { log.update { $0.append("pad") } }).run()
        XCTAssertEqual(log.get(), ["keys", "restore", "volume", "endpoints", "pad"])
    }

    func testThePosterRunsOnItsOwnUserInteractiveQueueAndNeverTheFrameQueue() throws {
        let t = try source("Engine/Keys/OutputPoster.swift")
        XCTAssertTrue(t.contains("label: \"com.interlinked.gdhub.poster\", qos: .userInteractive"))
        XCTAssertFalse(t.contains("vhidQueue"))
        XCTAssertTrue(try source("Engine/Keys/CGEventSink.swift").contains("tap: .cghidEventTap"))
        XCTAssertTrue(try source("Engine/Keys/CGEventSink.swift").contains("CGEventSource(stateID: .hidSystemState)"))
        XCTAssertTrue(try source("Engine/Keys/OutputEventSink.swift").contains("CGPreflightPostEventAccess()"))
    }

    // MARK: Nothing asks for the permission on its own

    func testNothingCallsTheRequestButTheAppsHelper() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        var callers: [String] = []
        for case let url as URL in e! where url.pathExtension == "swift" {
            let code = try String(contentsOf: url, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.components(separatedBy: "//").first ?? "" }
            if code.contains(where: { $0.contains("CGRequestPostEventAccess") }) { callers.append(url.lastPathComponent) }
            if url.lastPathComponent != "PostEventPermission.swift", code.contains(where: { $0.contains("PostEventPermission.request") }) {
                callers.append(url.lastPathComponent)
            }
        }
        // The helper, and the Mapping menu's pick (`RemapMenuPresenter.apply`), which is the one place that asks: when the owner picks the
        // first key or mouse output, never at launch.
        XCTAssertEqual(callers.sorted(), ["PostEventPermission.swift", "RemapMenuPresenter.swift"])
    }

    func testThePermissionHelperAsksNothingAndNamesTheRightPage() {
        _ = PostEventPermission.isAllowed()                        // a read; never a dialog
        XCTAssertEqual(PostEventPermission.settingsURL().absoluteString,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        XCTAssertEqual(PostEventPermission.settingsURL().scheme, "x-apple.systempreferences")
    }
}

/// Row 24's command over the link: the app asks, the engine's poster refuses with a reason or runs, and the result comes back to the caller.
@MainActor
final class KeysTestInputLinkTests: XCTestCase {
    private final class FakeInput: InputTesting, @unchecked Sendable {
        var refusal: String?
        let pending = Locked<[(Bool, String?) -> Void]>([])
        let asked = Locked(0)
        func runTestInput(completion: @escaping (Bool, String?) -> Void) -> String? {
            asked.update { $0 += 1 }
            if let refusal { return refusal }
            pending.update { $0.append(completion) }
            return nil
        }
        let kinds = Locked<[String]>([])
        func runTestKeys(completion: @escaping (Bool, String?) -> Void) -> String? {
            kinds.update { $0.append("keys") }
            pending.update { $0.append(completion) }
            return nil
        }
        func runTestWheel(completion: @escaping (Bool, String?) -> Void) -> String? {
            kinds.update { $0.append("wheel") }
            pending.update { $0.append(completion) }
            return nil
        }
    }

    private let hostQueue = DispatchQueue(label: "test.keys.host")
    private let linkQueue = DispatchQueue(label: "test.keys.link")
    private let clock = FakeIPCClock()
    private let input = FakeInput()
    private var launchd: FakeLaunchd!
    private var link: EngineLink!
    private var remote: EngineControllerRemote!

    private func connect(path: String = GDHubID.appExecutablePath, input: InputTesting?) {
        let host = EngineLinkHost(instance: EngineInstanceID(pid: 100, startedAtMs: 1000),
                                  handler: EngineControllerHandler(status: { EngineControllerStatus() }, input: input), clock: clock, queue: hostQueue)
        launchd = FakeLaunchd(host: host, peer: EnginePeer(pid: 7, executablePath: path))
        link = EngineLink(makeTransport: { [launchd] in launchd!.makeTransport() }, clock: clock, queue: linkQueue)
        remote = EngineControllerRemote(link: link)
        let remote = remote!
        // what the app does with the engine's events (App.swift): an operation's result goes to the remote
        link.onEvent = { event in
            if case .operationFinished(let opID, let ok, let detail) = event { remote.noteOperationFinished(opID: opID, ok: ok, detail: detail) }
        }
        link.start()
        settle()
    }

    private func settle() { drain([linkQueue, hostQueue]) }

    func testTheResultOfTheTestComesBackToTheCaller() {
        connect(input: input)
        let result = Locked<(Bool, String?)?>(nil)
        remote.postTestInput { ok, d in result.update { $0 = (ok, d) } }
        settle()
        XCTAssertEqual(input.asked.get(), 1)
        XCTAssertNil(result.get(), "accepted: the result comes when the test has run")
        input.pending.get().first?(true, "typed gdhub, moved the pointer in a 200 px square, right-clicked")
        settle()
        XCTAssertEqual(result.get()?.0, true)
        XCTAssertEqual(result.get()?.1, "typed gdhub, moved the pointer in a 200 px square, right-clicked")
    }

    func testTheKeysAndWheelTestsComeBackLikeTheInputTest() {
        connect(input: input)
        let keys = Locked<(Bool, String?)?>(nil), wheel = Locked<(Bool, String?)?>(nil)
        remote.postTestKeys { ok, d in keys.update { $0 = (ok, d) } }
        remote.postTestWheel { ok, d in wheel.update { $0 = (ok, d) } }
        settle()
        XCTAssertEqual(input.kinds.get(), ["keys", "wheel"])
        XCTAssertNil(keys.get()); XCTAssertNil(wheel.get())
        input.pending.get()[1](true, "turned the wheel")
        input.pending.get()[0](true, "typed the keys")
        settle()
        XCTAssertEqual(keys.get()?.1, "typed the keys")
        XCTAssertEqual(wheel.get()?.1, "turned the wheel")
    }

    func testTheKeysAndWheelTestsAreRefusedByACopyThatMayNotChangeTheController() {
        connect(path: "/tmp/build/GDHub.app/Contents/MacOS/GDHub", input: input)
        let a = Locked<(Bool, String?)?>(nil), b = Locked<(Bool, String?)?>(nil)
        remote.postTestKeys { ok, d in a.update { $0 = (ok, d) } }
        remote.postTestWheel { ok, d in b.update { $0 = (ok, d) } }
        settle()
        XCTAssertEqual(a.get()?.0, false); XCTAssertEqual(b.get()?.0, false)
        XCTAssertTrue(a.get()?.1?.contains("not allowed") == true)
        XCTAssertEqual(input.kinds.get(), [])
    }

    func testAMissingPermissionComesBackAsARefusalWithItsReason() {
        input.refusal = "GDHub is not allowed to type and click yet: turn it on in \(PostEventPermission.settingsPath)"
        connect(input: input)
        let result = Locked<(Bool, String?)?>(nil)
        remote.postTestInput { ok, d in result.update { $0 = (ok, d) } }
        settle()
        XCTAssertEqual(result.get()?.0, false)
        XCTAssertEqual(result.get()?.1, input.refusal)
    }

    func testACopyThatMayNotChangeTheControllerAndAnEngineWithoutKeysAreRefused() {
        connect(path: "/tmp/build/GDHub.app/Contents/MacOS/GDHub", input: input)
        let a = Locked<(Bool, String?)?>(nil)
        remote.postTestInput { ok, d in a.update { $0 = (ok, d) } }
        settle()
        XCTAssertEqual(a.get()?.0, false)
        XCTAssertTrue(a.get()?.1?.contains("not allowed") == true)
        XCTAssertEqual(input.asked.get(), 0)
        connect(input: nil)
        let b = Locked<(Bool, String?)?>(nil)
        remote.postTestInput { ok, d in b.update { $0 = (ok, d) } }
        settle()
        XCTAssertEqual(b.get()?.1, "this engine does not send keys or mouse")
    }

    func testTheCommandIsAnAdditiveOperationAndTheVersionIsUnchanged() throws {
        let c = EngineCommand.postTestInput(opID: "x")
        XCTAssertEqual(try EngineIPC.decode(EngineCommand.self, from: try EngineIPC.encode(c)), c)
        XCTAssertEqual(c.kind, .operation)
        XCTAssertEqual(EngineCommand.postTestInputDeadline, 30)
        XCTAssertEqual(EngineIPC.version, 1)
    }
}
