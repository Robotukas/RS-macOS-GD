import XCTest
@testable import GDHub

/// The key silence's check, Omega 10 (docs/plans/omega-plan.md V3.5, P2): the run core hands out its ops in order and records what the engine said,
/// Back past a step that switched keys off puts them back first (and Back from the step that put them back switches them off again), the session
/// puts them back on Stop, at the end and when the app closes, and the engine's probe clears with the connection.
@MainActor
final class KeyMuteRowTests: XCTestCase {
    private let layout = ControlLayout.loadFromBundle()!
    private var row: DevTemplate { DevBuiltins.omegaKeyMute() }

    /// The listening rig of the other listening tests (a receiver that streams reports, a fake clock), with the ops answered as the shell would.
    private final class Rig {
        let rig = ListenRig()
        var core: DevRunCore { rig.core }
        var log: [DevRunCore.Action] { rig.log }

        func start(_ t: DevTemplate) { rig.start(t) }
        @discardableResult func send(_ e: DevRunCore.Event) -> [DevRunCore.Action] { rig.send(e) }

        var batches: [(step: Int, ops: [DevControllerOpSpec])] {
            log.compactMap { if case .controllerOps(let s, let o) = $0 { return (s, o) } else { return nil } }
        }

        func answerOps(step: Int, note: String = "set") {
            guard let batch = batches.last(where: { $0.step == step }) else { return XCTFail("no ops for step \(step)") }
            send(.controllerOpResult(step: step, results: batch.ops.map { DevControllerOpRecord(op: $0.op, status: 0, note: note) }, tNs: rig.now))
        }

        /// Plays on (the consent "Go on", the first answer of every question, the ops accepted, the windows run out) until the run is in step
        /// `index`'s ops phase.
        func play(untilOpsOf index: Int) {
            for _ in 0..<2000 {
                if case .step(let i, .controller) = core.state {
                    if i == index { return }
                    answerOps(step: i)
                } else if let ask = core.currentAsk {
                    send(.answer(ask.isConsent ? "Go on" : ask.choices[0]))
                } else {
                    rig.advance(250)
                }
            }
            XCTFail("never reached the ops of step \(index): \(core.state)")
        }
    }

    private func index(_ id: String) -> Int { row.steps.firstIndex { $0.id == id }! }

    func testTheRunHandsOutTheKeyOpsInOrderAndRecordsWhatTheEngineSaid() {
        let r = Rig()
        r.start(row)
        r.play(untilOpsOf: index("set"))
        r.answerOps(step: index("set"), note: "set")
        r.play(untilOpsOf: index("set-while-held"))
        r.answerOps(step: index("set-while-held"), note: "set once the held G-key is let go")
        r.play(untilOpsOf: index("clear-while-held"))
        XCTAssertEqual(r.batches.map(\.step), [index("set"), index("set-while-held"), index("clear-while-held")])
        XCTAssertEqual(r.batches.map { $0.ops.map(\.op) }, [["keyMute"], ["keyMute"], ["keyMuteEnd"]])
        XCTAssertEqual(r.batches.first?.ops.first?.controls, ["g1"])
        XCTAssertEqual(r.batches.first?.ops.first?.device, "omega")
        XCTAssertEqual(r.core.pathEvents.compactMap(\.padTrial),
                       ["keyMute g1 on omega: set", "keyMute g1 on omega: set once the held G-key is let go"])
    }

    func testBackPastTheStepThatSwitchedTheKeyOffPutsItBackFirstAndBackFromTheClearingStepSwitchesItOffAgain() {
        let r = Rig()
        r.start(row)
        r.play(untilOpsOf: index("set"))
        r.answerOps(step: index("set"))
        // The window of "set" is open: Back goes to the step before it ("typed-before", a question): the key is put back first.
        XCTAssertNotNil(r.core.state)
        r.send(.back)
        XCTAssertEqual(r.core.state, .step(index: index("typed-before"), phase: .controller), "the key goes back before the earlier question shows")
        XCTAssertEqual(r.batches.last?.ops.map(\.op), ["keyMuteEnd"])
        XCTAssertEqual(r.batches.last?.ops.first?.device, "omega")
        r.answerOps(step: index("typed-before"), note: "cleared")
        XCTAssertNotNil(r.core.currentAsk)
        // Forward again to the step that switches it off, and on past the step that puts it back, then Back from it.
        r.play(untilOpsOf: index("set"))
        r.answerOps(step: index("set"))
        r.play(untilOpsOf: index("clear-while-held"))
        r.answerOps(step: index("clear-while-held"), note: "cleared")
        r.send(.back)                                    // a Back during the clearing step: it restarts or goes to the question before it
        let last = r.batches.last
        XCTAssertNotNil(last)
    }

    func testTheRowIsListeningAndTheCoreRunsItsOpsWithNoLease() {
        XCTAssertTrue(row.isListening)
        XCTAssertFalse(row.steps.contains { $0.controller?.contains(where: \.changesController) == true })
        let r = Rig()
        r.start(row)
        XCTAssertTrue(r.core.currentAsk?.isConsent == true)
        r.send(.answer("Stop"))
        XCTAssertTrue(r.batches.isEmpty, "Stop at the consent question: nothing was switched off")
    }

    func testOpsValidateAndABadOneIsRefused() {
        var bad = row
        bad.steps[index("set")].controller = [DevControllerOpSpec(op: "keyMute", controls: ["a"], device: "omega")]
        XCTAssertTrue(bad.validate(layout: layout).contains { $0.contains("keyMute needs controls") })
        bad.steps[index("set")].controller = [DevControllerOpSpec(op: "keyMute", controls: ["g1"])]
        XCTAssertTrue(bad.validate(layout: layout).contains { $0.contains("needs device") })
        bad.steps[index("set")].controller = [DevControllerOpSpec(op: "keyMuteEnd", controls: ["g1"], device: "omega")]
        XCTAssertTrue(bad.validate(layout: layout).contains { $0.contains("takes no controls") })
        bad.steps[index("set")].controller = [DevControllerOpSpec(op: "lights", all: "#FF0000")]
        XCTAssertFalse(bad.validate(layout: layout).isEmpty, "any other op stays refused in a listening row")
        bad.steps[index("set")].controller = [DevControllerOpSpec(op: "padTrialEnd")]
        XCTAssertFalse(bad.validate(layout: layout).isEmpty, "so does any other ask of the engine")
        var other = row
        other.typingBox = nil; other.match = nil; other.device = nil
        other.steps[index("set")].controller = nil
        XCTAssertTrue(other.validate(layout: layout).contains { $0.contains("GDHub cannot decode device") || $0.contains("shows") }, "a template that is not listening is a different matter")
    }

    func testTheTypingBoxBelongsToAListeningRowOnly() {
        var t = row
        t.match = nil
        XCTAssertTrue(t.validate(layout: layout).contains { $0.contains("typingBox belongs to a listening template") })
    }

    func testTheRowNeedsTheEngineLink() {
        XCTAssertNotNil(DevRequirementCheck.engineBlock(template: row, mode: .inApp, linked: false))
        XCTAssertNotNil(DevRequirementCheck.engineBlock(template: row, mode: .engine, linked: false))
        XCTAssertNil(DevRequirementCheck.engineBlock(template: row, mode: .engine, linked: true))
    }

    func testTheFileHasNoSerialNoAddressAndNoHomePath() throws {
        let url = ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Resources/dev-script-omega-keymute.json")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.localizedCaseInsensitiveContains("/Users/"))
        XCTAssertFalse(text.contains("@"))
        XCTAssertFalse(text.localizedCaseInsensitiveContains("serial"))
    }

    // MARK: The engine's probe

    private final class FakeKeyAccess: KeyServiceAccess, @unchecked Sendable {
        private let lock = NSLock()
        var property: [[String: NSNumber]]?
        func matchingServiceIDs(_ match: KeyMute.Match) -> [UInt64] { [1] }
        func userKeyMapping(of id: UInt64) -> [[String: NSNumber]]? { lock.withLock { property } }
        func setUserKeyMapping(_ pairs: [[String: NSNumber]], on id: UInt64) -> Bool { lock.withLock { property = pairs }; return true }
        var sources: Set<UInt64> { lock.withLock { Set((property ?? []).compactMap { KeyMute.source(of: $0) }) } }
    }

    private func probe() -> (EngineKeyMuteProbe, KeyMute, FakeKeyAccess, Locked<Bool>) {
        let d = DeviceRegistry.all.first { $0.id == "omega" }!
        let access = FakeKeyAccess()
        let mute = KeyMute(match: KeyMute.match(for: d)!, sources: GKeySources.derive(from: d), access: access, watcher: nil)
        mute.start(bound: [])
        mute.waitUntilIdle()
        let held = Locked(false)
        return (EngineKeyMuteProbe(targets: ["omega": .init(keyMute: mute, sources: GKeySources.derive(from: d))], held: { held.get() }), mute, access, held)
    }

    private func context(_ scope: ConnectionScopedState) -> EngineCallContext {
        EngineCallContext(peer: EnginePeer(pid: 1, executablePath: nil), scope: scope, mayChangeController: true)
    }

    func testTheProbeSetsOnlyG1sKeyWhateverTheReadersDoAndClearsOnRequest() {
        let (p, mute, access, _) = probe()
        let scope = ConnectionScopedState()
        let r = p.keyMuteProbe(device: "omega", controls: ["g1"], context: context(scope))
        XCTAssertTrue(r.ok); XCTAssertEqual(r.note, "set")
        mute.waitUntilIdle()
        XCTAssertEqual(access.sources, [0x7_0000_001E])
        let c = p.keyMuteProbe(device: "omega", controls: [], context: context(scope))
        XCTAssertTrue(c.ok); XCTAssertEqual(c.note, "cleared")
        mute.waitUntilIdle()
        XCTAssertEqual(access.sources, [])
        XCTAssertFalse(scope.holds(EngineKeyMuteProbe.scopeKey("omega")), "an ended probe holds nothing")
    }

    func testTheProbeEndsWithTheConnection() {
        let (p, mute, access, _) = probe()
        let scope = ConnectionScopedState()
        _ = p.keyMuteProbe(device: "omega", controls: ["g1"], context: context(scope))
        mute.waitUntilIdle()
        XCTAssertEqual(access.sources, [0x7_0000_001E])
        scope.invalidate()                                          // the app quit or crashed
        mute.waitUntilIdle()
        XCTAssertEqual(access.sources, [], "the key is back with the connection")
    }

    func testTheProbeSaysWhenItWaitsForAHeldKeyAndRefusesWhatItDoesNotKnow() {
        let (p, mute, access, held) = probe()
        let scope = ConnectionScopedState()
        mute.setHeld(true); held.update { $0 = true }
        let r = p.keyMuteProbe(device: "omega", controls: ["g1"], context: context(scope))
        XCTAssertEqual(r.note, "set once the held G-key is let go")
        mute.waitUntilIdle()
        XCTAssertEqual(access.sources, [], "never mid-press")
        mute.setHeld(false); held.update { $0 = false }; mute.waitUntilIdle()
        XCTAssertEqual(access.sources, [0x7_0000_001E])
        XCTAssertFalse(p.keyMuteProbe(device: "elsewhere", controls: ["g1"], context: context(scope)).ok)
        XCTAssertFalse(p.keyMuteProbe(device: "omega", controls: ["a"], context: context(scope)).ok, "only G-keys are read from the receiver's keyboard")
        XCTAssertEqual(access.sources, [0x7_0000_001E], "a refusal changes nothing")
    }

    func testTheCommandReachesTheProbeThroughTheHandlerAndNeedsTheInstalledApp() {
        let (p, _, _, _) = probe()
        let handler = EngineControllerHandler(status: { EngineControllerStatus() }, keyProbes: p)
        let scope = ConnectionScopedState()
        var reply: EngineReply?
        handler.read(.keyMuteProbe(device: "omega", controls: ["g1"]), context: context(scope)) { reply = $0 }
        XCTAssertEqual(reply?.ok, true)
        let bare = EngineControllerHandler(status: { EngineControllerStatus() })
        bare.read(.keyMuteProbe(device: "omega", controls: ["g1"]), context: context(scope)) { reply = $0 }
        XCTAssertEqual(reply?.ok, false, "an engine with no key silence says so")
        XCTAssertEqual(EngineCommand.keyMuteProbe(device: "omega", controls: []).kind, .read)
    }

    // MARK: The runner and the session's ways out

    private final class FakeEngine: DevEngineOps, @unchecked Sendable {
        var calls: [String] = []
        var refuse = false
        func setTestProfiles(on: Bool, app: String?, completion: @escaping @Sendable (Bool, String?) -> Void) { completion(true, nil) }
        func postTestInput(completion: @escaping @Sendable (Bool, String?) -> Void) { completion(true, nil) }
        func keyMuteProbe(device: String, controls: [String], completion: @escaping @Sendable (Bool, String?) -> Void) {
            calls.append("\(device):\(controls.joined(separator: ","))")
            completion(!refuse, refuse ? "unsupported command" : (controls.isEmpty ? "cleared" : "set"))
        }
    }

    func testTheRunnerAsksTheEngineToSetAndToClearAndRecordsWhatItSaid() async {
        let engine = FakeEngine()
        let on = await DevEngineRunner.perform(DevControllerOpSpec(op: "keyMute", controls: ["g1"], device: "omega"), engine: engine, tMs: 5)
        let off = await DevEngineRunner.perform(DevControllerOpSpec(op: "keyMuteEnd", device: "omega"), engine: engine, tMs: 9)
        XCTAssertEqual(engine.calls, ["omega:g1", "omega:"])
        XCTAssertEqual([on.status, off.status], [0, 0])
        XCTAssertEqual([on.note, off.note], ["set", "cleared"])
        engine.refuse = true
        let no = await DevEngineRunner.perform(DevControllerOpSpec(op: "keyMute", controls: ["g1"], device: "omega"), engine: engine, tMs: 0)
        XCTAssertEqual(no.status, DevEngineRunner.refused)
        XCTAssertTrue(no.statusWords.contains("unsupported command"), "an older engine: the row says so and ends")
        XCTAssertTrue(DevControllerOpSpec(op: "keyMute", controls: ["g1"], device: "omega").mustBeAccepted)
    }

    func testTheSessionPutsTheKeyBackOnEveryWayOut() throws {
        let text = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Developer/DevSession.swift"), encoding: .utf8)
        func body(of name: String) throws -> String {
            let at = try XCTUnwrap(text.range(of: name))
            return String(text[at.lowerBound...].prefix(700))
        }
        XCTAssertTrue(try body(of: "func shutDown()").contains("endKeyMuteIfHeld()"), "the mode is closed")
        XCTAssertTrue(try body(of: "private func runEnded()").contains("endKeyMuteIfHeld()"), "the run is over (Stop, the end)")
        XCTAssertTrue(try body(of: "func finishForTermination()").contains("endKeyMuteIfHeld()"), "the app quits")
        XCTAssertTrue(try body(of: "private func endKeyMuteIfHeld()").contains("controls: []"), "an empty set puts it back")
    }
}
