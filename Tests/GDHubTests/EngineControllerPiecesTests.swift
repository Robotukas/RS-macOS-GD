import XCTest
@testable import GDHub

/// The smaller parts of C3a (docs/plans/controller-in-engine-plan.md): fast user switching, the Profile release edge, the order of
/// SIGTERM, the sleep budgets, what the HID monitor drops, the wire of the new commands, the plist and script numbers, and the source
/// rules that keep "the engine is the only sender" true.

// MARK: Fast user switching

private final class FakeConsole: ConsoleUserSource, @unchecked Sendable {
    var uid: UInt32? = 501
    private var onChange: (() -> Void)?
    func consoleUID() -> UInt32? { uid }
    func start(onChange: @escaping () -> Void) { self.onChange = onChange }
    func stop() { onChange = nil }
    func switchTo(_ new: UInt32?) { uid = new; onChange?() }
}

final class ConsoleUserGateTests: XCTestCase {
    private let source = FakeConsole()
    private let clock = FakeIPCClock()
    private let changes = Locked<[Bool]>([])

    private func gate(console: UInt32?) -> ConsoleUserGate {
        source.uid = console
        let g = ConsoleUserGate(source: source, myUID: 501, clock: clock, settle: 5)
        let log = changes
        g.onChange = { allowed in log.update { $0.append(allowed) } }
        g.start()
        return g
    }

    func testTheEngineOfTheConsoleUserSendsFromTheStartWithoutWaiting() {
        let g = gate(console: 501)
        XCTAssertTrue(g.allowed)
        XCTAssertEqual(changes.get(), [])
    }

    func testAnEngineStartedWhileAnotherUserHasTheConsoleStaysQuiet() {
        let g = gate(console: 502)
        XCTAssertFalse(g.allowed)
    }

    func testTheLoginWindowIsNobodysConsole() {
        let g = gate(console: 0)
        XCTAssertFalse(g.allowed, "uid 0 is the login window: no engine sends")
    }

    func testAnUnreadableConsoleCountsAsThisUsersSoTheEngineKeepsWorking() {
        let g = gate(console: nil)
        XCTAssertTrue(g.allowed)
    }

    func testSwitchingOutStopsSendingAtOnce() {
        let g = gate(console: 501)
        source.switchTo(502); g.waitIdle()
        XCTAssertFalse(g.allowed)
        XCTAssertEqual(changes.get(), [false])
    }

    func testSwitchingInWaitsFiveSecondsBeforeTheFirstRequest() {
        let g = gate(console: 502)
        source.switchTo(501); g.waitIdle()
        XCTAssertFalse(g.allowed, "switched in, settling")
        clock.advance(by: 4.9); g.waitIdle()
        XCTAssertFalse(g.allowed)
        XCTAssertEqual(changes.get(), [])
        clock.advance(by: 0.2); g.waitIdle()
        XCTAssertTrue(g.allowed)
        XCTAssertEqual(changes.get(), [true])
    }

    func testSwitchingOutAgainDuringTheWaitCancelsIt() {
        let g = gate(console: 502)
        source.switchTo(501); g.waitIdle()
        clock.advance(by: 2); g.waitIdle()
        source.switchTo(502); g.waitIdle()
        clock.advance(by: 10); g.waitIdle()
        XCTAssertFalse(g.allowed)
        XCTAssertEqual(changes.get(), [])
        XCTAssertEqual(clock.pendingCount, 0, "the wait was cancelled")
    }

    func testRepeatedNotificationsForTheSameUserChangeNothing() {
        let g = gate(console: 501)
        for _ in 0..<5 { source.switchTo(501) }
        g.waitIdle()
        XCTAssertTrue(g.allowed)
        XCTAssertEqual(changes.get(), [])
    }

    func testTheConsoleKeyHoldsTheUidAsANumber() {
        XCTAssertEqual(SCConsoleUserSource.uid(from: ["Name": "me", "UID": NSNumber(value: 501)]), 501)
        XCTAssertEqual(SCConsoleUserSource.uid(from: ["Name": "loginwindow", "UID": NSNumber(value: 0)]), 0)
        XCTAssertNil(SCConsoleUserSource.uid(from: ["Name": "x"]))
        XCTAssertEqual(SCConsoleUserSource.key, "State:/Users/ConsoleUser")
    }

    /// The real source can be asked on this Mac (no assertion on who is at the console: only that nothing breaks).
    func testTheRealSourceAnswersOrSaysItCannot() {
        let real = SCConsoleUserSource()
        if let uid = real.consoleUID() { XCTAssertGreaterThanOrEqual(uid, 0) }
    }
}

// MARK: The "on" signal

final class ControllerOnGateTests: XCTestCase {
    func testOnNeedsAllThreeAndTheControlIsToldInOrder() {
        let told = Locked<[Bool]>([])
        let gate = ControllerOnGate { on in told.update { $0.append(on) } }
        gate.setPresence(active: true)
        XCTAssertFalse(gate.isOn)
        gate.setInterfaceFour(present: true)
        XCTAssertTrue(gate.isOn)
        gate.setConsole(allowed: false)
        XCTAssertFalse(gate.isOn)
        XCTAssertFalse(gate.consoleAllowed)
        gate.setConsole(allowed: true)
        gate.setPresence(active: false)
        gate.setPresence(active: false)
        XCTAssertEqual(told.get(), [true, false, true, false], "once per change, in the order they happened")
    }
}

// MARK: The Profile release edge

final class ProfileReleaseEdgeTests: XCTestCase {
    private struct Rng { var s: UInt64; mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s >> 33 } }

    /// The engine's cheap edge says what the app's `wasReleased` said, on a long run of frames, for every kind of binding.
    func testItAgreesWithTheMappingsOwnReleaseRule() {
        var mappings: [ControlMapping] = [.default]
        var hat = ControlMapping.default; hat.buttons["profile"] = .hat(2); mappings.append(hat)
        var trigger = ControlMapping.default; trigger.buttons["profile"] = .trigger("rt"); mappings.append(trigger)
        var physical = ControlMapping.default; physical.physicalBits["profile"] = 0b101; mappings.append(physical)
        var moved = ControlMapping.default; moved.buttons["profile"] = .button(5); mappings.append(moved)
        var unbound = ControlMapping.default; unbound.buttons["profile"] = nil; mappings.append(unbound)
        var paddle = ControlMapping.default
        paddle.buttons["profile"] = .button(17)
        mappings.append(paddle)
        for (i, mapping) in mappings.enumerated() {
            var rng = Rng(s: UInt64(1234 + i))
            var edge = ProfileReleaseEdge(controlId: "profile")
            edge.bind(mapping, revision: 1)
            var previous = GamepadFrame()
            var releases = 0
            for _ in 0..<4000 {
                var f = GamepadFrame()
                let r = rng.next()
                f.buttons = UInt32(truncatingIfNeeded: rng.next()) & 0x7FFFF
                f.extra = UInt16(truncatingIfNeeded: rng.next()) & 0x1FFF
                f.hat = UInt8(r % 9)
                f.rt = UInt16(truncatingIfNeeded: rng.next() % 1024)
                if r % 3 == 0 { f.buttons &= ~UInt32(1 << 16) }                 // make releases of button 17 likely
                let expected = mapping.wasReleased("profile", from: previous, to: f)
                XCTAssertEqual(edge.step(f), expected, "mapping #\(i)")
                if expected { releases += 1 }
                previous = f
            }
            if i == 0 { XCTAssertGreaterThan(releases, 100, "the run really contains releases") }
        }
    }

    func testAPressAndAReleaseGiveOneEdge() {
        var edge = ProfileReleaseEdge(controlId: "profile")
        edge.bind(.default, revision: 3)
        var down = GamepadFrame(); down.buttons = 1 << 16
        XCTAssertFalse(edge.step(GamepadFrame()))
        XCTAssertFalse(edge.step(down))
        XCTAssertFalse(edge.step(down), "held")
        XCTAssertTrue(edge.step(GamepadFrame()), "released")
        XCTAssertFalse(edge.step(GamepadFrame()), "and only once")
        XCTAssertEqual(edge.revision, 3)
    }

    func testNoProfileButtonMeansNothingToWatch() {
        var edge = ProfileReleaseEdge(controlId: nil)
        XCTAssertFalse(edge.isArmed)
        edge.bind(.default, revision: 1)
        XCTAssertFalse(edge.step(GamepadFrame()))
    }

    func testRebindingKeepsAPressInTheMiddleOfItsRelease() {
        var edge = ProfileReleaseEdge(controlId: "profile")
        edge.bind(.default, revision: 1)
        var down = GamepadFrame(); down.buttons = 1 << 16
        _ = edge.step(down)
        edge.bind(.default, revision: 2)                    // the mapping reloaded while the button was down
        XCTAssertTrue(edge.step(GamepadFrame()))
    }

    func testTheDescriptionsProfileButtonIsWatchedByTheEngine() {
        XCTAssertEqual(LightsDescription.bundled.profile?.button, "profile")
        let text = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GDHub/Engine/EngineService.swift"), encoding: .utf8)) ?? ""
        XCTAssertTrue(text.contains("ProfileReleaseEdge(controlId: profileButton)"))
        XCTAssertTrue(text.contains("reader.onProfileReleased"))
    }
}

// MARK: SIGTERM and sleep

final class EngineShutdownTests: XCTestCase {
    func testTheControllerIsGivenBackFirstThenTheVolumeKeysThenTheEndpointsThenThePad() {
        let log = Locked<[String]>([])
        let seq = EngineShutdownSequence(
            restoreController: { budget in log.update { $0.append("restore \(budget)") } },
            clearVolumeKeys: { log.update { $0.append("volumeKeys") } },
            stopEndpoints: { log.update { $0.append("endpoints") } },
            destroyPad: { log.update { $0.append("pad") } })
        seq.run()
        XCTAssertEqual(log.get(), ["restore 4.0", "volumeKeys", "endpoints", "pad"])
    }

    func testTheBudgetsFitInsideExitTimeOut() {
        let rest = Double(EngineAgent.exitTimeOut) - EngineShutdownSequence.controllerRestoreBudget
        XCTAssertGreaterThanOrEqual(rest, 5, "the volume keys (1 s), interface 4, the link and the pad have the rest of ExitTimeOut")
        XCTAssertEqual(EngineShutdownSequence.controllerRestoreBudget, 4)
    }

    func testTheSignalHandlerRunsTheSequenceOnTheControlQueueNotTheActor() throws {
        let t = try source("Engine/EngineService.swift")
        XCTAssertTrue(t.contains("self.shutdownSequence().run()"))
        XCTAssertTrue(t.contains("DispatchSource.makeSignalSource(signal: sig, queue: controlQueue)"))
        let at = try XCTUnwrap(t.range(of: "func shutdownSequence()"))
        let body = String(t[at.lowerBound...])
        let restore = try XCTUnwrap(body.range(of: "restoreBeforeExit"))
        let keys = try XCTUnwrap(body.range(of: "volumeKeys.stop()"))
        let endpoints = try XCTUnwrap(body.range(of: "interfaceFour.stop()"))
        let pad = try XCTUnwrap(body.range(of: "core.shutdown()"))
        XCTAssertLessThan(restore.lowerBound, keys.lowerBound)
        XCTAssertLessThan(keys.lowerBound, endpoints.lowerBound)
        XCTAssertLessThan(endpoints.lowerBound, pad.lowerBound)
        let run = try source("Engine/EngineControllerHost.swift")
        let r = try XCTUnwrap(run.range(of: "restoreController(Self.controllerRestoreBudget)"))
        let c = try XCTUnwrap(run.range(of: "clearVolumeKeys()"))
        XCTAssertLessThan(r.lowerBound, c.lowerBound)
    }

    func testMacSleepStartsTheControllerRestoreFirstAndWaitsForItWithinItsOwnBudget() {
        let q = DispatchQueue(label: "test.sleep.vhid")
        let order = Locked<[String]>([])
        let outcome = PowerObserver.runSleepWork(
            padWait: 0.5, controllerBudget: 1.0, vhidQueue: q,
            padWork: { order.update { $0.append("pad") } },
            startController: { finished in order.update { $0.append("controller started") }; finished() })
        XCTAssertEqual(outcome, PowerObserver.SleepOutcome(padInTime: true, controllerInTime: true))
        XCTAssertEqual(order.get(), ["controller started", "pad"])
    }

    func testAControllerThatDoesNotFinishCostsItsBudgetAndNoMore() {
        let q = DispatchQueue(label: "test.sleep.vhid2")
        let t0 = Date()
        let outcome = PowerObserver.runSleepWork(padWait: 0.5, controllerBudget: 0.3, vhidQueue: q, padWork: {},
                                                 startController: { _ in })
        let took = Date().timeIntervalSince(t0)
        XCTAssertEqual(outcome, PowerObserver.SleepOutcome(padInTime: true, controllerInTime: false))
        XCTAssertGreaterThanOrEqual(took, 0.29)
        XCTAssertLessThan(took, 0.9)
    }

    func testTheWaitsRunAtOnceNotOneAfterTheOther() {
        let q = DispatchQueue(label: "test.sleep.vhid3")
        q.async { Thread.sleep(forTimeInterval: 0.5) }                      // a pad queue that is busy
        let t0 = Date()
        let outcome = PowerObserver.runSleepWork(padWait: 0.2, controllerBudget: 0.4, vhidQueue: q, padWork: {},
                                                 startController: { _ in })
        let took = Date().timeIntervalSince(t0)
        XCTAssertEqual(outcome.padInTime, false)
        XCTAssertEqual(outcome.controllerInTime, false)
        XCTAssertLessThan(took, 0.55, "0.4 s from the start, not 0.2 + 0.4")
    }

    func testNoControllerSideMeansOnlyThePadIsWaitedFor() {
        let q = DispatchQueue(label: "test.sleep.vhid4")
        let outcome = PowerObserver.runSleepWork(padWait: 0.5, controllerBudget: 2, vhidQueue: q, padWork: {}, startController: nil)
        XCTAssertEqual(outcome, PowerObserver.SleepOutcome(padInTime: true, controllerInTime: nil))
        XCTAssertEqual(PowerObserver.controllerSleepBudget, 2)
    }

    private func source(_ rel: String) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GDHub/\(rel)"), encoding: .utf8)
    }
}

// MARK: The app in engine mode

@MainActor
final class EngineModeAppTests: XCTestCase {
    func testTheMonitorDropsBragiRepliesOnlyWhenTheEngineIsTheSender() {
        XCTAssertTrue(HIDMonitor.shouldDrop(reportID: 0x01, hasControlChannel: true, dropsControlReplies: true))
        XCTAssertFalse(HIDMonitor.shouldDrop(reportID: 0x01, hasControlChannel: true, dropsControlReplies: false), "in-app mode")
        XCTAssertFalse(HIDMonitor.shouldDrop(reportID: 0x03, hasControlChannel: true, dropsControlReplies: true), "software events stay")
        XCTAssertFalse(HIDMonitor.shouldDrop(reportID: 0x11, hasControlChannel: true, dropsControlReplies: true), "consumer reports stay")
        XCTAssertFalse(HIDMonitor.shouldDrop(reportID: 0x01, hasControlChannel: false, dropsControlReplies: true), "another interface")
        XCTAssertFalse(HIDMonitor(matchList: []).dropsControlReplies, "the default is today's behaviour")
    }

    /// The app builds a control, a takeover and a sender only in in-app mode (and after the fall-back to it), at run time.
    func testTheAppBuildsTheLocalControllerOnlyInTheInAppBranch() throws {
        let app = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GDHub/App.swift"), encoding: .utf8)
        let code = app.split(separator: "\n", omittingEmptySubsequences: false).map { ($0.components(separatedBy: "//").first ?? "") }.joined(separator: "\n")
        let start = try XCTUnwrap(code.range(of: "private func startLocalController()"))
        let end = try XCTUnwrap(code.range(of: "private func startEngineControllerFeed()"))
        let outside = String(code[..<start.lowerBound]) + String(code[end.lowerBound...])
        for token in ["EnvisionProControl(", "ControllerTakeover(", "ControlInterfaceLink(", "ControllerTerminationGate(", "macWillSleep", "macDidWake",
                      "control.send", "takeoverForDeveloper = "] {
            XCTAssertFalse(outside.contains(token), "\(token) outside startLocalController: the app has no sender in engine mode")
            XCTAssertTrue(code[start.lowerBound..<end.lowerBound].contains(token), "\(token) is in startLocalController")
        }
        XCTAssertTrue(code.contains("if mode == .inApp { startLocalController() }"))
        XCTAssertTrue(code.contains("monitor.dropsControlReplies = mode != .inApp"))
        // the E1 fall-back builds it too, and stops listening to the engine
        let fallback = try XCTUnwrap(code.range(of: "driver.onFallbackToInApp"))
        let tail = String(code[fallback.lowerBound...].prefix(500))
        XCTAssertTrue(tail.contains("startLocalController()"))
        XCTAssertTrue(tail.contains("dropsControlReplies = false"))
        XCTAssertTrue(tail.contains("stopEngineControllerFeed()"))
    }

    /// C3b: Developer mode's lease goes over the link in engine mode, so a controller template starts there; the picker's reason is
    /// the lease source's (the engine lets only the installed app change the controller), and a display-only copy still has no way.
    func testControllerTemplatesRunInEngineModeThroughTheLeaseSource() {
        let source = FakeLeaseSource()
        XCTAssertNil(DevSession.controllerChannelBlock(mode: .inApp, hasTakeover: true))
        XCTAssertEqual(DevSession.controllerChannelBlock(mode: .inApp, hasTakeover: false),
                       "This copy of GDHub has no way to reach the controller's own channel.")
        XCTAssertNil(DevSession.controllerChannelBlock(mode: .engine, hasTakeover: false, leases: source), "no takeover needed: the engine has it")
        source.block = "not the installed app"
        XCTAssertEqual(DevSession.controllerChannelBlock(mode: .engine, hasTakeover: false, leases: source), "not the installed app")
        XCTAssertNotNil(DevSession.controllerChannelBlock(mode: .engine, hasTakeover: false, leases: nil), "no link at all")
        XCTAssertNotNil(DevSession.controllerChannelBlock(mode: .displayOnly, hasTakeover: false, leases: source))
    }

    func testTheCmdQGateOnlyExistsInTheInAppBranch() throws {
        let t = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GDHub/App.swift"), encoding: .utf8)
        XCTAssertEqual(t.components(separatedBy: "GDHubAppDelegate.terminationGate = ").count - 1, 1)
        XCTAssertNil(GDHubAppDelegate.terminationGate, "nothing sets it in this process (no AppModel is built by the tests)")
    }
}

// MARK: The wire and the pins

final class EngineControllerWireTests: XCTestCase {
    private func roundTrip<T: Codable & Equatable>(_ v: T, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try EngineIPC.decode(T.self, from: try EngineIPC.encode(v)), v, file: file, line: line)
    }

    func testTheTypedCommandsRoundTripAndHaveTheirKinds() throws {
        for c in [EngineCommand.applySleep(opID: "a", setting: .minutes(10)), .applySleep(opID: "b", setting: .off),
                  .giveBack(opID: "g"), .refreshProfile] { try roundTrip(c) }
        XCTAssertEqual(EngineCommand.applySleep(opID: "a", setting: .off).kind, .operation)
        XCTAssertEqual(EngineCommand.giveBack(opID: "g").kind, .operation)
        XCTAssertEqual(EngineCommand.refreshProfile.kind, .read, "it changes nothing")
        XCTAssertEqual(EngineIPC.version, 1, "the new commands and events are additive")
    }

    func testTheStatusEventCarriesTheReadout() throws {
        var s = EngineControllerStatus()
        s.pid = 9; s.holdsControlChannel = true; s.controllerOn = true; s.consoleUser = false; s.updatedAt = 12
        s.controller.batteryPercent = 61.5; s.controller.sleepSetting = .minutes(30); s.controller.profileSlot = 2
        s.controller.profileReadings = 7; s.controller.isBusy = true; s.controller.lastError = "e"; s.controller.isChanged = true
        s.controller.externallyChanged = true; s.controller.showsGiveBack = true; s.controller.sleepControlHidden = true
        try roundTrip(EngineEvent.controllerStatus(s))
        try roundTrip(EngineReply(ok: true, status: s))
        XCTAssertEqual(EngineControllerStatus.decode(s.encoded()!), s)
    }

    func testTheFileWithoutTheControllerPartStillReads() throws {
        let r = try XCTUnwrap(EngineControllerStatus.decode(Data(#"{"schema":1,"pid":5,"holdsControlChannel":false}"#.utf8)))
        XCTAssertEqual(r.controller, EngineControllerReadout())
        XCTAssertTrue(r.consoleUser)
        XCTAssertFalse(r.controllerOn)
    }

    func testAChangeOfTheReadoutIsSignificantAndTheWriteTimeIsNot() {
        let a = EngineControllerStatus()
        var b = a; b.updatedAt = 99
        XCTAssertEqual(a.significant, b.significant)
        var c = a; c.controller.batteryPercent = 50
        XCTAssertNotEqual(a.significant, c.significant)
        var d = a; d.controller.profileReadings = 1
        XCTAssertNotEqual(a.significant, d.significant, "a repeated slot reading is seen")
        var e = a; e.controllerOn = true
        XCTAssertNotEqual(a.significant, e.significant)
    }

    func testTheSleepSettingIsOnTheWireAsAWord() throws {
        XCTAssertEqual(String(decoding: try EngineIPC.encode(["s": SleepSetting.minutes(30)]), as: UTF8.self), #"{"s":"minutes:30"}"#)
        XCTAssertEqual(String(decoding: try EngineIPC.encode(["s": SleepSetting.off]), as: UTF8.self), #"{"s":"off"}"#)
        XCTAssertThrowsError(try EngineIPC.decode([String: SleepSetting].self, from: Data(#"{"s":"sometimes"}"#.utf8)))
    }

    func testTheReadoutTakesBothHalvesOfTheLocalStatus() {
        var r = EngineControllerReadout()
        r.apply(ControlStatus(batteryPercent: 30, sleepSetting: .off, profileSlot: 1, profileReadings: 4, isBusy: true, lastError: "x"))
        r.apply(TakeoverStatus(isChanged: true, externallyChanged: false, showsGiveBack: true, sleepControlHidden: true))
        XCTAssertEqual(r.batteryPercent, 30); XCTAssertEqual(r.sleepSetting, .off); XCTAssertEqual(r.profileSlot, 1)
        XCTAssertEqual(r.profileReadings, 4); XCTAssertTrue(r.isBusy); XCTAssertEqual(r.lastError, "x")
        XCTAssertTrue(r.isChanged); XCTAssertTrue(r.showsGiveBack); XCTAssertTrue(r.sleepControlHidden); XCTAssertFalse(r.externallyChanged)
    }

    // MARK: Plist, script, agent

    private var repo: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    func testExitTimeOutIsTenAndTheBootoutWaitsAreExitTimeOutPlusOne() throws {
        let d = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: repo.appendingPathComponent("Xcode/Engine/com.interlinked.gdhub.engine.plist")), format: nil) as? [String: Any])
        XCTAssertEqual(d["ExitTimeOut"] as? Int, 10)
        XCTAssertEqual(EngineAgent.exitTimeOut, 10)
        XCTAssertEqual(EngineAgent.bootoutWaitPolls, 110, "ExitTimeOut + 1 = 11 s in polls of 100 ms")
        let sh = try String(contentsOf: repo.appendingPathComponent("scripts/engine-agent.sh"), encoding: .utf8)
        XCTAssertTrue(sh.contains("for i in {1..\(EngineAgent.bootoutWaitPolls)}; do"), "bootout_wait polls as often as the Swift side")
        XCTAssertTrue(sh.contains("sleep 0.1"))
        XCTAssertTrue(sh.contains("still loaded 11 s after bootout"))
        XCTAssertFalse(sh.contains("{1..60}"))
    }

    func testNoOtherEngineFileWritesToADevice() throws {
        let engine = repo.appendingPathComponent("Sources/GDHub/Engine")
        let files = (FileManager.default.enumerator(at: engine, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 20)
        for url in files where url.lastPathComponent != "InterfaceFourReader.swift" {
            let code = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map { $0.components(separatedBy: "//").first ?? "" }
            for token in ["SetReport", "kIOHIDReportTypeOutput", "kIOHIDReportTypeFeature"] {
                XCTAssertFalse(code.contains { $0.contains(token) }, "\(url.lastPathComponent) contains \(token)")
            }
        }
    }

    func testTheEngineBuildsTheControllerSideOnlyWhenLaunchdStartedIt() throws {
        let t = try String(contentsOf: repo.appendingPathComponent("Sources/GDHub/Engine/EngineService.swift"), encoding: .utf8)
        XCTAssertTrue(t.contains("options.foreground ? nil"), "a --engine-foreground run sends nothing: it can never be a second sender")
        XCTAssertTrue(t.contains("EngineControllerHost(send: { packet in if4.sendOutputReport(packet) })"), "the sender is the interface-4 reader's one call")
        let host = try String(contentsOf: repo.appendingPathComponent("Sources/GDHub/Engine/EngineControllerHost.swift"), encoding: .utf8)
        XCTAssertEqual(host.components(separatedBy: "control.send = ").count - 1, 1)
    }
}


private final class FakeLeaseSource: DevLeaseSource, @unchecked Sendable {
    var block: String?
    var startBlock: String? { block }
    func begin(owner: String, onRestoredEarly: @escaping @Sendable (ControllerRestoreReason, ControllerRestoreResult) -> Void) async -> DevLeaseGrant {
        .refused("not in this test")
    }
}
