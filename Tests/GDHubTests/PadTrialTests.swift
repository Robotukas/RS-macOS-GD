import XCTest
import IOKit
@testable import GDHub

/// D4 of docs/plans/ps-pad-identity-plan.md: the engine's pad trial (`EngineCommand.padTrial`), the identity event and status, the refused-publish
/// fallback and the conflict watch, with the engine's fakes.
final class PadTrialTests: XCTestCase {
    private var queue: DispatchQueue!
    private var env: ManualScheduler!
    private var transport: FakeTransport!
    private var dext: FakeDext!
    private var defaults: UserDefaults!
    private var suite = ""
    private var other: String?                                  // another device with the PlayStation IDs
    private let connected = DextClient.State.connected(dextBuild: 25)
    private let ps = PadIdentity.dualSenseUSB.id

    private final class FakeWatcher: PadConflictWatching, @unchecked Sendable {
        var watching: [String?] = []
        var onConflict: (@Sendable (String) -> Void)?
        func watch(identity: PadIdentity?, onConflict: @escaping @Sendable (String) -> Void) {
            watching.append(identity?.id)
            self.onConflict = identity == nil ? nil : onConflict
        }
    }
    private var watcher: FakeWatcher!

    override func setUp() {
        queue = DispatchQueue(label: "test.padtrial")
        env = ManualScheduler()
        transport = FakeTransport(env: env)
        dext = FakeDext()
        suite = "gdhub.tests.padtrial.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        other = nil
        watcher = FakeWatcher()
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func makeCore(watcher: PadConflictWatching? = nil) -> EngineCore {
        let sink = VirtualPadSink(queue: queue, transport: transport, clock: { [env] in env!.now }, scheduler: env, defaults: defaults,
                                  duplicateCheck: { [unowned self] id in id.vendorID == 0x054C ? self.other : nil })
        return EngineCore(queue: queue, dext: dext, sink: sink, scheduler: env, defaults: defaults, mapping: .default, conflictWatcher: watcher ?? self.watcher)
    }

    private func context(_ scope: ConnectionScopedState = ConnectionScopedState()) -> EngineCallContext {
        EngineCallContext(peer: EnginePeer(pid: 1, executablePath: nil), scope: scope, mayChangeController: true)
    }

    /// A trial command; the reply is collected. The queue is flushed after the call.
    private func trial(_ t: PadTrialController, _ identity: String?, _ pattern: PadTrialPattern = .off, _ scope: ConnectionScopedState,
                       _ replies: Replies) {
        t.padTrial(identity: identity, pattern: pattern, context: context(scope)) { replies.all.append($0) }
        queue.sync {}
    }
    private final class Replies: @unchecked Sendable { var all: [EngineReply] = [] }

    private func running(stored: PadIdentity? = nil, active: Bool = true) -> (core: EngineCore, trial: PadTrialController) {
        if let stored {
            defaults.set(true, forKey: VirtualPadSink.enabledKey)
            defaults.set(stored.id, forKey: VirtualPadSink.identityKey)
        }
        let core = makeCore()
        let t = PadTrialController(core: core, scheduler: env)
        queue.sync { core.handleDextState(connected); if active { core.controllerStatus(.active) } }
        return (core, t)
    }

    // MARK: A trial saves nothing and puts the earlier pad back

    func testATrialPublishesWithoutSavingAndAnswersWithTheIdentity() {
        let (core, t) = running(stored: .xboxBT16)
        XCTAssertEqual(core.padState, .published("xbox-bt16"))
        let scope = ConnectionScopedState(), replies = Replies()
        trial(t, ps, .off, scope, replies)
        XCTAssertTrue(replies.all.isEmpty, "the pad is not up yet: the identity switch takes a destroy and a gap")
        queue.sync { env.advance(by: 301) }
        XCTAssertEqual(core.padState, .published(ps))
        XCTAssertEqual(replies.all.count, 1)
        XCTAssertEqual(replies.all[0].ok, true); XCTAssertEqual(replies.all[0].padIdentity, ps); XCTAssertNil(replies.all[0].padNote)
        XCTAssertEqual(defaults.string(forKey: VirtualPadSink.identityKey), "xbox-bt16", "vhid.pad.identity is not written")
        XCTAssertEqual(defaults.object(forKey: VirtualPadSink.enabledKey) as? Bool, true, "vhid.pad.enabled is not written")
        XCTAssertTrue(t.isActive)
    }

    func testPuttingBackRestoresTheEarlierIdentityNotAnXboxAssumption() {
        let (core, t) = running(stored: .xboxBT16)
        let scope = ConnectionScopedState(), replies = Replies()
        trial(t, ps, .off, scope, replies); queue.sync { env.advance(by: 301) }
        trial(t, nil, .off, scope, replies); queue.sync { env.advance(by: 301) }
        XCTAssertEqual(core.padState, .published("xbox-bt16"), "that identity, not the default")
        XCTAssertFalse(t.isActive)
        XCTAssertEqual(defaults.string(forKey: VirtualPadSink.identityKey), "xbox-bt16")
        XCTAssertFalse(scope.holds(PadTrialController.scopeKey))
        XCTAssertEqual(replies.all.last?.padIdentity, "xbox-bt16")
    }

    func testTheConnectionEndingPutsTheEarlierPadBack() {
        let (core, t) = running()
        let scope = ConnectionScopedState(), replies = Replies()
        trial(t, ps, .off, scope, replies); queue.sync { env.advance(by: 301) }
        XCTAssertEqual(core.padState, .published(ps))
        XCTAssertTrue(scope.holds(PadTrialController.scopeKey))
        scope.invalidate()
        queue.sync { env.advance(by: 301) }
        XCTAssertEqual(core.padState, .published(PadIdentity.default.id))
        XCTAssertFalse(t.isActive)
    }

    func testNoPadBeforeMeansNoPadAfterAndAutoPublishIsAsItWas() {
        let (core, t) = running(active: false)                     // the controller is not on: no pad wanted
        XCTAssertEqual(core.padState, .off)
        let scope = ConnectionScopedState(), replies = Replies()
        trial(t, ps, .off, scope, replies)
        XCTAssertEqual(core.padState, .published(ps))
        XCTAssertNil(defaults.object(forKey: VirtualPadSink.identityKey), "nothing saved")
        trial(t, nil, .off, scope, replies)
        XCTAssertEqual(core.padState, .off, "no pad was published before")
        XCTAssertFalse(core.autoPublishHeldOff, "auto-publish is as it was: the controller coming on still publishes")
        queue.sync { core.controllerStatus(.active) }
        XCTAssertEqual(core.padState, .published(PadIdentity.default.id))
    }

    func testAnEngineRestartMidTrialPublishesThePreTrialIdentityAndSavesNothing() {
        let first = running(stored: .xboxBT16)
        let scope = ConnectionScopedState(), replies = Replies()
        trial(first.trial, ps, .off, scope, replies); queue.sync { env.advance(by: 301) }
        XCTAssertEqual(first.core.padState, .published(ps))
        // The engine dies; launchd starts another one with the same saved settings and a fresh dext connection.
        let transport2 = FakeTransport(env: env)
        let dext2 = FakeDext()
        let sink2 = VirtualPadSink(queue: queue, transport: transport2, clock: { [env] in env!.now }, scheduler: env, defaults: defaults,
                                   duplicateCheck: { _ in nil })
        let core2 = EngineCore(queue: queue, dext: dext2, sink: sink2, scheduler: env, defaults: defaults, mapping: .default)
        queue.sync { core2.handleDextState(connected); core2.controllerStatus(.active) }
        XCTAssertEqual(core2.padState, .published("xbox-bt16"), "the stored identity, the one from before the trial")
        XCTAssertEqual(defaults.string(forKey: VirtualPadSink.identityKey), "xbox-bt16", "vhid.pad.identity is unchanged after a trial")
        XCTAssertEqual(defaults.object(forKey: VirtualPadSink.enabledKey) as? Bool, true)
    }

    func testAnotherConnectionMayNotTakeOrEndTheTrial() {
        let (core, t) = running()
        let mine = ConnectionScopedState(), theirs = ConnectionScopedState(), replies = Replies()
        trial(t, ps, .off, mine, replies); queue.sync { env.advance(by: 301) }
        trial(t, ps, .off, theirs, replies)
        XCTAssertEqual(replies.all.last?.ok, false)
        XCTAssertEqual(replies.all.last?.error, "another connection is running a pad trial")
        trial(t, nil, .off, theirs, replies)
        XCTAssertEqual(core.padState, .published(ps), "it is not theirs to end")
        XCTAssertTrue(t.isActive)
        trial(t, "no-such-pad", .off, mine, replies)
        XCTAssertEqual(replies.all.last?.ok, false)
    }

    // MARK: The pattern

    func testThePatternRunsOnlyOnceThePadIsPublishedAndLeavesGuideOut() {
        let (core, t) = running(stored: .xboxBT16)
        let scope = ConnectionScopedState(), replies = Replies()
        trial(t, ps, .once, scope, replies)
        queue.sync {}
        XCTAssertFalse(core.sink.isPatternRunning, "not before the pad is published")
        queue.sync { env.advance(by: 301) }
        XCTAssertTrue(queue.sync { core.sink.isPatternRunning })
        queue.sync { env.advance(by: VirtualPadSink.testPatternDurationMs(guide: false) + 200) }
        XCTAssertFalse(queue.sync { core.sink.isPatternRunning }, "once")
        let pressed = transport.posts.filter { $0.count == 64 && $0[10] & 1 == 1 }
        XCTAssertTrue(pressed.isEmpty, "no PS press in the trial pattern")
        XCTAssertTrue(transport.posts.contains { $0.count == 64 && $0[8] & 0x20 != 0 }, "the pattern did press ✕")
    }

    func testLoopRepeatsAndOffStopsAndGuideOnceIsSeparate() {
        let (core, t) = running(stored: .xboxBT16)
        let scope = ConnectionScopedState(), replies = Replies()
        trial(t, ps, .off, scope, replies); queue.sync { env.advance(by: 301) }
        trial(t, ps, .loop, scope, replies)
        queue.sync { env.advance(by: VirtualPadSink.testPatternDurationMs(guide: false) + 3500) }
        XCTAssertTrue(queue.sync { core.sink.isPatternRunning }, "a loop goes on")
        trial(t, ps, .off, scope, replies)
        XCTAssertFalse(queue.sync { core.sink.isPatternRunning })
        transport.clear()
        trial(t, ps, .guideOnce, scope, replies)
        queue.sync { env.advance(by: 100) }
        XCTAssertTrue(transport.posts.contains { $0.count == 64 && $0[10] & 1 == 1 }, "one PS press")
        queue.sync { env.advance(by: 400) }
        XCTAssertEqual(transport.posts.last.map { $0[10] & 1 }, 0)
    }

    func testPuttingBackStopsThePattern() {
        let (core, t) = running()
        let scope = ConnectionScopedState(), replies = Replies()
        trial(t, ps, .loop, scope, replies); queue.sync { env.advance(by: 301) }
        XCTAssertTrue(queue.sync { core.sink.isPatternRunning })
        trial(t, nil, .off, scope, replies)
        XCTAssertFalse(queue.sync { core.sink.isPatternRunning })
    }

    // MARK: The identity event and the status

    func testEveryPublishedIdentityChangeIsReportedOnce() {
        let core = makeCore()
        let t = PadTrialController(core: core, scheduler: env)
        var seen: [(String?, String?)] = []
        core.onPadIdentity = { seen.append(($0, $1)) }
        queue.sync { core.handleDextState(connected); core.controllerStatus(.active) }
        let scope = ConnectionScopedState(), replies = Replies()
        trial(t, ps, .off, scope, replies); queue.sync { env.advance(by: 301) }
        trial(t, nil, .off, scope, replies); queue.sync { env.advance(by: 301) }
        queue.sync { core.unpublish() }
        XCTAssertEqual(seen.map { $0.0 }, [PadIdentity.default.id, ps, PadIdentity.default.id, nil],
                       "the default, the trial pad (no event while it is being made), the default again, none")
        XCTAssertEqual(core.publishedIdentityID, nil)
    }

    // MARK: A refused publish falls back to Xbox, and a later duplicate is watched

    func testARefusedPlayStationPadPublishesXboxInsteadAndSaysWhy() {
        other = "DualSense Wireless Controller (serial SECRET)"
        let (core, t) = running(stored: .xboxBT16)
        var seen: [(String?, String?)] = []
        core.onPadIdentity = { seen.append(($0, $1)) }
        let scope = ConnectionScopedState(), replies = Replies()
        trial(t, ps, .once, scope, replies); queue.sync { env.advance(by: 301) }
        XCTAssertEqual(core.padState, .published(PadIdentity.default.id), "the Xbox default, not the earlier xbox-bt16")
        let reply = replies.all.last
        XCTAssertEqual(reply?.ok, true)
        XCTAssertEqual(reply?.padIdentity, PadIdentity.default.id)
        XCTAssertTrue(reply?.padNote?.contains("not published") == true, reply?.padNote ?? "")
        XCTAssertTrue(reply?.padNote?.contains("054C:0CE6") == true)
        XCTAssertEqual(core.padNote, reply?.padNote, "the status carries it")
        XCTAssertEqual(seen.last?.1, core.padNote)
        XCTAssertFalse(queue.sync { core.sink.isPatternRunning }, "a pattern on the Xbox pad is not what was asked for")
        // Putting back restores the earlier identity and clears the note.
        trial(t, nil, .off, scope, replies); queue.sync { env.advance(by: 301) }
        XCTAssertEqual(core.padState, .published("xbox-bt16"))
        XCTAssertNil(core.padNote)
    }

    func testTheRefusalFallbackIsForThePlayStationIdentityOnly() {
        duplicateXbox()
    }

    private func duplicateXbox() {
        // An Xbox identity that is blocked stays blocked, as before: nothing falls back to anything.
        let sink = VirtualPadSink(queue: queue, transport: transport, clock: { [env] in env!.now }, scheduler: env, defaults: defaults,
                                  duplicateCheck: { _ in "Xbox Wireless Controller (serial X)" })
        let core = EngineCore(queue: queue, dext: dext, sink: sink, scheduler: env, defaults: defaults, mapping: .default)
        queue.sync { core.handleDextState(connected); core.controllerStatus(.active) }
        XCTAssertEqual(core.padState, .blockedDuplicate("Xbox Wireless Controller (serial X)"))
        XCTAssertNil(core.padNote)
    }

    func testAnotherPadAppearingAfterwardsIsLoggedAsANoteAndNeverUnpublishes() {
        let (core, t) = running()
        XCTAssertEqual(watcher.watching.last ?? "x", nil, "no watch for the Xbox pad")
        let scope = ConnectionScopedState(), replies = Replies()
        trial(t, ps, .off, scope, replies); queue.sync { env.advance(by: 301) }
        XCTAssertEqual(watcher.watching.last ?? nil, ps, "watching 054C:0CE6 after the PlayStation publish")
        watcher.onConflict?("DualSense Wireless Controller, serial another")
        queue.sync {}
        XCTAssertEqual(core.padState, .published(ps), "never unpublishes by itself")
        XCTAssertTrue(core.padNote?.contains("appeared") == true, core.padNote ?? "")
        XCTAssertFalse(core.padNote?.contains("SECRET") == true)
        trial(t, nil, .off, scope, replies); queue.sync { env.advance(by: 301) }
        XCTAssertNil(watcher.watching.last ?? "x", "the watch ends with the PlayStation pad")
        XCTAssertNil(core.padNote)
    }

    func testTheMaskedDescriptionNeverCarriesAnotherDevicesSerial() {
        XCTAssertEqual(PadConflictWatcher.maskedSerial("ABC123", own: "GDHub-1"), "another")
        XCTAssertEqual(PadConflictWatcher.maskedSerial("GDHub-1", own: "GDHub-1"), "GDHub-1")
        XCTAssertTrue(PadConflictWatcher.isConflict(serial: nil, own: "GDHub-1"))
        XCTAssertTrue(PadConflictWatcher.isConflict(serial: "X", own: "GDHub-1"))
        XCTAssertFalse(PadConflictWatcher.isConflict(serial: "GDHub-1", own: "GDHub-1"))
    }

    // MARK: The no-hands check's command, and the app's feed

    func testThePublishPadLaunchSwitchPublishesTheDualSenseWithoutSavingAndItsKeepAliveRuns() {
        var options = EngineOptions(arguments: ["--engine", "--engine-foreground", "--publish-pad", "dualsense-usb"])
        XCTAssertEqual(options.publishPad, "dualsense-usb")
        options.foreground = true
        let sink = VirtualPadSink(queue: queue, transport: transport, clock: { [env] in env!.now }, scheduler: env, defaults: defaults,
                                  duplicateCheck: { _ in nil })
        let core = EngineCore(queue: queue, dext: dext, sink: sink, scheduler: env, defaults: defaults, mapping: .default, options: options)
        queue.sync { core.start(); core.handleDextState(connected) }
        XCTAssertEqual(core.padState, .published(ps), "idle, no controller needed")
        XCTAssertNil(defaults.object(forKey: VirtualPadSink.identityKey), "nothing saved")
        queue.sync { env.advance(by: 1000) }
        XCTAssertFalse(queue.sync { core.sink.keepAliveRunning }, "PS5a: no keep-alive until the driving controller is active (PS1-F1)")
        queue.sync { core.controllerStatus(.active) }
        transport.clear()
        queue.sync { env.advance(by: 1000) }
        XCTAssertGreaterThan(transport.posts.count, 100, "about 125 a second while idle")
        XCTAssertLessThan(transport.posts.count, 130)
        XCTAssertTrue(transport.posts.allSatisfy { $0.count == 64 && $0[0] == 1 })
    }

    @MainActor func testTheStatusFeedHandsTheEnginesPadToTheFollowAndTheNoteToTheMenu() {
        PadIdentityFollow.shared.engineGone()
        defer { PadIdentityFollow.shared.engineGone() }
        let remote = EngineControllerRemote(link: EngineLink(makeTransport: { FakeLaunchd(host: nil).makeTransport() }))
        let model = ControllerStatusModel(lights: .bundled, remote: remote)
        let now = 1_700_000_000.0
        let feed = EngineControllerFeed(model: model, now: { now })
        var report = EngineControllerStatus()
        report.instanceID = "1-1"; report.updatedAt = now
        report.padIdentity = ps; report.padNote = "the Xbox pad stands in"
        feed.receive(report)
        XCTAssertEqual(PadIdentityFollow.shared.current().id, ps)
        XCTAssertEqual(PadIdentityFollow.shared.note, "the Xbox pad stands in")
        XCTAssertEqual(VirtualPadReader.activeIdentity().id, ps, "the Developer reader follows the engine, not the saved key")
        report.updatedAt = now + 1; report.padIdentity = nil; report.padNote = nil
        feed.receive(report)
        XCTAssertEqual(PadIdentityFollow.shared.current(), PadIdentity.default)
    }

    // MARK: Sleep and wake through the core

    func testTheCoreOnlyForwardsSleepAndWakeToTheSink() {
        let (core, t) = running()
        let scope = ConnectionScopedState(), replies = Replies()
        trial(t, ps, .off, scope, replies); queue.sync { env.advance(by: 301) }
        XCTAssertTrue(queue.sync { core.sink.keepAliveRunning })
        queue.sync { core.macWillSleep() }
        XCTAssertFalse(queue.sync { core.sink.keepAliveRunning })
        queue.sync { core.macDidWake() }
        XCTAssertTrue(queue.sync { core.sink.keepAliveRunning })
    }

    // MARK: The wire

    func testTheCommandTheReplyTheEventAndTheStatusRoundTripAndOldFilesStillDecode() throws {
        for p in PadTrialPattern.allCases {
            let c = EngineCommand.padTrial(identity: ps, pattern: p)
            XCTAssertEqual(try EngineIPC.decode(EngineCommand.self, from: EngineIPC.encode(c)), c)
        }
        let off = EngineCommand.padTrial(identity: nil, pattern: .off)
        XCTAssertEqual(try EngineIPC.decode(EngineCommand.self, from: EngineIPC.encode(off)), off)
        XCTAssertEqual(off.kind, .read)
        XCTAssertGreaterThan(off.replyDeadline, EngineIPC.readDeadline, "an identity switch outlasts a read's 3 s")
        let reply = EngineReply(ok: true, padIdentity: ps, padNote: "n")
        XCTAssertEqual(try EngineIPC.decode(EngineReply.self, from: EngineIPC.encode(reply)), reply)
        let old = try EngineIPC.decode(EngineReply.self, from: Data(#"{"ok":true}"#.utf8))
        XCTAssertNil(old.padIdentity); XCTAssertNil(old.padNote)
        let event = EngineEvent.padIdentity(id: ps, note: nil)
        XCTAssertEqual(try EngineIPC.decode(EngineEvent.self, from: EngineIPC.encode(event)), event)
        var status = EngineControllerStatus()
        status.padIdentity = ps; status.padNote = "n"
        XCTAssertEqual(EngineControllerStatus.decode(status.encoded()!), status)
        var plain = EngineControllerStatus(); plain.pid = 7
        XCTAssertEqual(EngineControllerStatus.decode(plain.encoded()!)?.padIdentity, nil)
        let unsupported = try? EngineIPC.decode(EngineCommand.self, from: Data(#"{"somethingNew":{}}"#.utf8))
        XCTAssertNil(unsupported, "a command this build does not know does not decode: the router answers \"unsupported command\"")
    }

    private final class RecordingTrial: PadTrialing, @unchecked Sendable {
        let log = Locked<[String]>([])
        func padTrial(identity: String?, pattern: PadTrialPattern, context: EngineCallContext, reply: @escaping (EngineReply) -> Void) {
            log.update { $0.append("\(identity ?? "nil") \(pattern.rawValue)") }
            reply(EngineReply(ok: true, padIdentity: identity, padNote: identity == nil ? nil : "a note"))
        }
    }

    /// The app's remote talks to the engine's handler over the in-process link: the command, the answer, and what the app then follows.
    func testTheCommandGoesOverTheLinkAndTheAnswerTellsTheAppWhichPadToRead() {
        let trial = RecordingTrial()
        let hostQ = DispatchQueue(label: "t.host"), linkQ = DispatchQueue(label: "t.link")
        let host = EngineLinkHost(instance: EngineInstanceID(pid: 5, startedAtMs: 5),
                                  handler: EngineControllerHandler(status: { EngineControllerStatus() }, padTrials: trial),
                                  clock: FakeIPCClock(), queue: hostQ)
        let launchd = FakeLaunchd(host: host, peer: EnginePeer(pid: 7, executablePath: GDHubID.appExecutablePath))
        let link = EngineLink(makeTransport: { launchd.makeTransport() }, clock: FakeIPCClock(), queue: linkQ)
        link.start()
        drain([linkQ, hostQ])
        let remote = EngineControllerRemote(link: link)
        let answers = Locked<[(Bool, String?)]>([])
        remote.padTrial(identity: ps, pattern: .once) { ok, why in answers.update { $0.append((ok, why)) } }
        drain([linkQ, hostQ])
        remote.padTrial(identity: nil, pattern: .off) { ok, why in answers.update { $0.append((ok, why)) } }
        drain([linkQ, hostQ])
        XCTAssertEqual(trial.log.get(), ["dualsense-usb once", "nil off"])
        XCTAssertEqual(answers.get().map(\.0), [true, true])
        XCTAssertEqual(answers.get().first?.1, "published dualsense-usb; a note")
        XCTAssertEqual(answers.get().last?.1, "no pad published")
        XCTAssertEqual(PadIdentityFollow.shared.current().id, PadIdentity.default.id, "the last answer said no pad")
        PadIdentityFollow.shared.engineGone()
    }

    func testAnEngineWithNoPadTrialRefusesInWordsAndTheRemoteGivesTheReasonOn() {
        let hostQ = DispatchQueue(label: "t.host2"), linkQ = DispatchQueue(label: "t.link2")
        let host = EngineLinkHost(instance: EngineInstanceID(pid: 5, startedAtMs: 5),
                                  handler: EngineControllerHandler(status: { EngineControllerStatus() }), clock: FakeIPCClock(), queue: hostQ)
        let launchd = FakeLaunchd(host: host, peer: EnginePeer(pid: 7, executablePath: GDHubID.appExecutablePath))
        let link = EngineLink(makeTransport: { launchd.makeTransport() }, clock: FakeIPCClock(), queue: linkQ)
        link.start()
        drain([linkQ, hostQ])
        let remote = EngineControllerRemote(link: link)
        let answer = Locked<(Bool, String?)?>(nil)
        remote.padTrial(identity: ps, pattern: .once) { ok, why in answer.update { $0 = (ok, why) } }
        drain([linkQ, hostQ])
        XCTAssertEqual(answer.get()?.0, false)
        XCTAssertEqual(answer.get()?.1, "this engine has no pad trial")
        XCTAssertEqual(EngineControllerRemote.padTrialWords(EngineReply(ok: true, padIdentity: ps, padNote: "x")), "published dualsense-usb; x")
    }

    func testTheRouterRefusesAPadTrialFromACopyThatMayNotChangeTheController() throws {
        let handler = FakeEngineHandler()
        let clock = FakeIPCClock()
        let router = EngineRouter(peer: EnginePeer(pid: 9, executablePath: "/elsewhere"), policy: EnginePeerPolicy(controllerPath: "/app"),
                                  instance: EngineInstanceID(pid: 1, startedAtMs: 1), handler: handler, clock: clock,
                                  queue: DispatchQueue(label: "test.router"), emit: { _ in })
        let answered = expectation(description: "reply")
        let payload = try EngineIPC.encode(EngineCommand.padTrial(identity: ps, pattern: .off))
        router.receive(payload) { data in
            let r = try? EngineIPC.decode(EngineReply.self, from: data)
            XCTAssertEqual(r?.ok, false)
            XCTAssertTrue(r?.error?.hasPrefix("not allowed") == true)
            answered.fulfill()
        }
        wait(for: [answered], timeout: 2)
        XCTAssertTrue(handler.calls.isEmpty, "the handler never saw it")
    }
}
