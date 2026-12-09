import XCTest
@testable import GDHub

/// The engine's input mirror (docs/plans/omega-plan.md V3-Q5, O3c): nothing is sent without a subscriber, every edge is sent with the engine's time
/// and in order, stick and trigger movement is capped at 100 a second without losing where the stick rests, a G-key from the key list arrives as
/// g1 ... g5, and the subscription ends on request and with the connection. Pure: a fake clock and a recording subscriber.
final class InputMirrorTests: XCTestCase {
    private let envision = "envision-pro", omega = "omega"

    private final class Recorder: PadArbiterEffects {
        func releaseHeldOutputs() {}
        func padNeutral() {}
        func resetEchoState() {}
        func setMapping(forDevice id: String) {}
        func controllerStatus(_ status: ControllerStatus) {}
        func invalidateMapping() {}
        func driverChanged(from: String?, to: String?) {}
    }
    private final class Clock: @unchecked Sendable { var ns: UInt64 = 10_000_000_000 }

    private var env = ManualScheduler()
    private var clock = Clock()
    private var arbiter: PadArbiter!
    private var pad: OmegaPad!
    private var mirror: InputMirror!
    private var got: [EngineInputEntry] = []
    private var batches = 0

    override func setUp() {
        env = ManualScheduler(); clock = Clock(); got = []; batches = 0
        arbiter = PadArbiter(devices: [.init(id: envision, displayName: "SCUF Envision Pro", hasDriverPath: true),
                                       .init(id: omega, displayName: "SCUF Omega", hasDriverPath: false)], scheduler: env, effects: Recorder())
        let c = clock
        pad = OmegaPad(id: omega, displayName: "SCUF Omega", queue: nil, arbiter: arbiter, clock: { c.ns })
        mirror = InputMirror(device: omega, clock: { c.ns })
        pad.attach(mirror)
        pad.xinputOpenChanged(true)
        pad.keyboardOpenChanged(true)
    }

    private func subscribe(_ token: String = "t") {
        mirror.add(token: token) { [unowned self] in got += $0; batches += 1 }
    }

    private func frame(buttons: UInt32 = 0, hat: UInt8 = 8, lt: UInt16 = 0, rt: UInt16 = 0, x: Int16 = 0, y: Int16 = 0, z: Int16 = 0, rz: Int16 = 0) -> GamepadFrame {
        var f = GamepadFrame(); f.buttons = buttons; f.hat = hat; f.lt = lt; f.rt = rt; f.x = x; f.y = y; f.z = z; f.rz = rz; return f
    }

    /// One packet `ms` after the last.
    @discardableResult
    private func packet(_ f: GamepadFrame, after ms: UInt64 = 2) -> UInt64 {
        clock.ns += ms * 1_000_000
        pad.xinput(frame: f, atNs: clock.ns)
        return clock.ns
    }

    private var edges: [EngineInputEntry] { got.filter(\.isEdge) }
    private var analog: [EngineInputEntry] { got.filter { !$0.isEdge } }

    // MARK: Nothing without a subscriber

    func testNothingIsDoneWhileNobodySubscribes() {
        XCTAssertNil(pad.mirrorSink, "the pad's hook is not set")
        for i in 0..<500 { packet(frame(buttons: i % 2 == 0 ? 1 : 0, x: Int16(i * 50)), after: 2) }
        pad.keys(reportID: 1, bits: 0b11)
        XCTAssertEqual(mirror.stepsRun, 0, "the mirror was never asked")
        XCTAssertEqual(mirror.entriesSent, 0)
        XCTAssertTrue(got.isEmpty)
        XCTAssertFalse(mirror.isOn)
    }

    func testTheHotPathHasOnlyANilCheckForTheMirror() throws {
        // Every use of the hook in the pad is the nil check (`if let mirrorSink`), its declaration, or the attach that sets it.
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GDHub/Engine/Omega/OmegaPad.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        var uses = 0
        for raw in text.split(separator: "\n") {
            let code = raw.components(separatedBy: "//").first ?? ""
            guard code.contains("mirrorSink") else { continue }
            uses += 1
            XCTAssertTrue(code.contains("if let mirrorSink") || code.contains("var mirrorSink") || code.contains("self.mirrorSink = on"),
                          "unexpected use of the mirror's hook on the pad's path: \(raw)")
        }
        XCTAssertEqual(uses, 8, "the packet, the presence change, the key report, a change of the learned keys, the touch report, the touch going away, the declaration and the attach")
    }

    func testTheEngineBuildsTheMirrorWithTheOmegaAndHandsItToTheLink() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/GDHub/Engine")
        let parts = try String(contentsOf: root.appendingPathComponent("Omega/OmegaPadParts.swift"), encoding: .utf8)
        XCTAssertTrue(parts.contains("pad.attach(mirror)") && parts.contains("EngineInputMirrors(queue: queue, targets: [description.id: mirror])"))
        let service = try String(contentsOf: root.appendingPathComponent("EngineService.swift"), encoding: .utf8)
        XCTAssertTrue(service.contains("inputMirrors: omega?.mirrors"), "no Omega, no mirror: the engine then answers the subscription in words")
    }

    // MARK: Sent while subscribed

    func testAPressAndARelease() {
        subscribe()
        let t1 = packet(frame(buttons: 1))
        let t2 = packet(frame())
        XCTAssertEqual(got, [.edge("a", down: true, tNs: t1), .edge("a", down: false, tNs: t2)], "each edge with the engine's time")
        XCTAssertNotNil(pad.mirrorSink)
    }

    func testTheDpadHatAndItsDiagonals() {
        subscribe()
        let t1 = packet(frame(hat: 1))                                // up and right
        let t2 = packet(frame(hat: 2))                                // right
        let t3 = packet(frame())
        XCTAssertEqual(got, [.edge("dpad_up", down: true, tNs: t1), .edge("dpad_right", down: true, tNs: t1),
                             .edge("dpad_up", down: false, tNs: t2), .edge("dpad_right", down: false, tNs: t3)])
    }

    func testEveryButtonOfTheXboxPacketHasItsControlId() {
        subscribe()
        let ids = ["a", "b", "x", "y", "lb", "rb", "view", "menu", "l3", "r3", "start"]            // canonical buttons 1-11
        for (i, id) in ids.enumerated() {
            got = []
            let t = packet(frame(buttons: 1 << UInt32(i)))
            XCTAssertEqual(got, [.edge(id, down: true, tNs: t)], id)
            packet(frame())
        }
    }

    func testATriggerPastHalfIsAnEdgeAndItsMovementBelowIsCapped() {
        subscribe()
        let t0 = packet(frame(lt: 300))                                // moving, short of half: a trigger entry without an edge
        XCTAssertEqual(got, [.trigger("lt", down: nil, value: 300, tNs: t0)])
        got = []
        let t1 = packet(frame(lt: 520), after: 1)                      // past half 1 ms later: the edge goes at once, the cap notwithstanding
        XCTAssertEqual(got, [.trigger("lt", down: true, value: 520, tNs: t1)])
        got = []
        let t2 = packet(frame(lt: 400), after: 1)
        XCTAssertEqual(got, [.trigger("lt", down: false, value: 400, tNs: t2)], "and the way back")
        XCTAssertTrue(got.allSatisfy { $0.isEdge })
    }

    func testAStickIsSentInTheFramesAxisUnitsWithTheBindingsSign() {
        subscribe()
        let t = packet(frame(x: 12000, y: -8000, z: -3000, rz: 20000))
        XCTAssertEqual(got, [.stick("left_stick", x: 12000, y: -8000, tNs: t), .stick("right_stick", x: -3000, y: 20000, tNs: t)])
    }

    func testAStickAtRestIsSentWhenItComesBackAndSmallJitterIsNot() {
        subscribe()
        packet(frame(x: 10000))
        got = []
        packet(frame(x: 10100), after: 11)                             // 100 off: inside the band
        XCTAssertTrue(got.isEmpty)
        let t = packet(frame(x: 0), after: 11)
        XCTAssertEqual(got, [.stick("left_stick", x: 0, y: 0, tNs: t)])
    }

    // MARK: G-keys

    func testGKeyEdgesFromTheKeyListArriveAsG1ToG5() {
        subscribe()
        packet(frame())
        for n in 0..<5 {
            got = []
            clock.ns += 1_000_000
            pad.keys(reportID: 1, bits: UInt8(1 << n))
            XCTAssertEqual(got, [.edge("g\(n + 1)", down: true, tNs: clock.ns)], "G\(n + 1)")
            pad.keys(reportID: 1, bits: 0)
            XCTAssertEqual(got.last, .edge("g\(n + 1)", down: false, tNs: clock.ns))
        }
    }

    func testAGKeyArrivesWhileTheEnvisionDrivesThePad() {
        arbiter.presence(envision, .active)
        subscribe()
        packet(frame())
        arbiter.activity(envision)
        XCTAssertEqual(arbiter.driver, envision)
        got = []
        pad.keys(reportID: 1, bits: 0b00100)
        XCTAssertEqual(got.map(\.control), ["g3"], "the mirror shows the controller, not what reaches the pad")
    }

    func testTheKeyboardInterfaceGoingAwayReleasesTheGKeysInTheMirror() {
        subscribe()
        packet(frame())
        pad.keys(reportID: 1, bits: 0b10)
        got = []
        pad.keyboardOpenChanged(false)
        XCTAssertEqual(got.map(\.control), ["g2"]); XCTAssertEqual(got.first?.down, false)
    }

    func testPresenceLeavingActiveReleasesWhatWasHeld() {
        subscribe()
        packet(frame(buttons: 1, x: 20000))
        got = []
        clock.ns += 300_000_000
        pad.presence.tick()
        XCTAssertEqual(pad.presence.status, .asleep)
        XCTAssertTrue(got.contains { $0.control == "a" && $0.down == false })
        XCTAssertTrue(got.contains { $0.control == "left_stick" && $0.x == 0 && $0.y == 0 })
    }

    // MARK: A flood

    func testAFloodOfStickOnlyChangesIsCappedAt100ASecondAndEveryEdgeStillArrivesInOrder() {
        subscribe()
        packet(frame())
        got = []
        var expectedEdges: [(String, Bool, UInt64)] = []
        var a = false, hat: UInt8 = 8
        var lastX: Int16 = 0
        var times: [UInt64] = []
        // One second of packets, one a millisecond: the stick moves in every one; a button and the D-pad change now and then.
        for i in 1...1000 {
            lastX = Int16(truncatingIfNeeded: 1000 + (i % 40) * 600)
            var f = frame(x: lastX, y: Int16(truncatingIfNeeded: -(i % 30) * 700))
            if i % 37 == 0 { a.toggle() }
            if i % 91 == 0 { hat = hat == 8 ? 0 : 8 }
            f.buttons = a ? 1 : 0; f.hat = hat
            let t = packet(f, after: 1)
            times.append(t)
            if i % 37 == 0 { expectedEdges.append(("a", a, t)) }
            if i % 91 == 0 { expectedEdges.append(("dpad_up", hat == 0, t)) }
        }
        let sticks = analog.filter { $0.control == "left_stick" }
        XCTAssertEqual(sticks.count, 100, "a hundred in the second, no more")
        for (earlier, later) in zip(sticks, sticks.dropFirst()) { XCTAssertGreaterThanOrEqual(later.tNs - earlier.tNs, 10_000_000) }
        let seen = edges.map { ($0.control, $0.down ?? false, $0.tNs) }
        XCTAssertEqual(seen.count, expectedEdges.count)
        // The order of the edges is the order the engine saw them, each with the time of its own packet.
        for (s, e) in zip(seen, expectedEdges) { XCTAssertTrue(s.0 == e.0 && s.1 == e.1 && s.2 == e.2, "\(s) is not \(e)") }
        // Whatever the cap held back, the position the stick comes to rest at is the last thing said.
        for _ in 0..<20 { packet(frame(x: lastX, y: 0), after: 1) }
        XCTAssertEqual(got.last { $0.control == "left_stick" }?.x, Int(lastX))
        XCTAssertEqual(got.last { $0.control == "left_stick" }?.y, 0)
    }

    func testTriggerCrossingsAndKeyListEdgesInAFloodAreNeverCapped() {
        subscribe()
        packet(frame())
        got = []
        var crossings = 0
        for i in 1...200 {
            let high = i % 2 == 0
            packet(frame(lt: high ? 900 : 100, x: Int16(i * 100)), after: 1)
            crossings += 1
            if i % 10 == 0 { pad.keys(reportID: 1, bits: UInt8(i / 10 % 2)) }
        }
        let lt = got.filter { $0.control == "lt" && $0.down != nil }
        XCTAssertEqual(lt.count, crossings - 1, "every crossing of half (the first packet's 100 is already below it)")
        XCTAssertEqual(got.filter { $0.control == "g1" }.count, 20)
        XCTAssertLessThanOrEqual(analog.filter { $0.control == "left_stick" }.count, 20, "the sticks of 200 ms are capped at 100 a second")
    }

    // MARK: Who gets it, and when it ends

    func testAFirstMessageSaysWhatIsHeldWhenAClientSubscribes() {
        packet(frame(buttons: 0b101, hat: 4, lt: 700, x: 9000))
        pad.keys(reportID: 1, bits: 0b00010)
        subscribe()
        let held = Set(got.map(\.control))
        XCTAssertEqual(held, ["a", "x", "dpad_down", "g2", "lt", "left_stick"])
        XCTAssertEqual(batches, 1, "in one message")
        XCTAssertEqual(got.first { $0.control == "lt" }?.value, 700)
        // And nothing more until something changes.
        let n = got.count
        packet(frame(buttons: 0b101, hat: 4, lt: 700, x: 9000))
        XCTAssertEqual(got.count, n)
    }

    func testNothingHeldMeansNoFirstMessage() {
        packet(frame())
        subscribe()
        XCTAssertTrue(got.isEmpty); XCTAssertEqual(batches, 0)
    }

    func testASecondClientGetsWhatIsHeldAndBothGetWhatFollows() {
        var second: [EngineInputEntry] = []
        subscribe("one")
        packet(frame(buttons: 1))
        mirror.add(token: "two") { second += $0 }
        XCTAssertEqual(second.map(\.control), ["a"])
        let t = packet(frame())
        XCTAssertEqual(second.last, .edge("a", down: false, tNs: t))
        XCTAssertEqual(got.last, .edge("a", down: false, tNs: t))
        mirror.remove(token: "one")
        XCTAssertNotNil(pad.mirrorSink, "one client is still there")
        packet(frame(buttons: 2))
        XCTAssertEqual(second.last?.control, "b")
        mirror.remove(token: "two")
        XCTAssertNil(pad.mirrorSink, "the last one out switches the hook off")
    }

    func testUnsubscribingEndsItAndTheHookGoes() {
        subscribe()
        packet(frame(buttons: 1))
        mirror.remove(token: "t")
        XCTAssertNil(pad.mirrorSink)
        let n = got.count, steps = mirror.stepsRun
        packet(frame()); pad.keys(reportID: 1, bits: 1)
        XCTAssertEqual(got.count, n); XCTAssertEqual(mirror.stepsRun, steps)
        subscribe()                                                      // and a new subscription starts from what is held then
        XCTAssertEqual(got.last?.control, "g1")
    }

    func testTheWireRoundTripsAndAnOlderAppIgnoresWhatItDoesNotKnow() throws {
        let entries = [EngineInputEntry.edge("a", down: true, tNs: 5), .trigger("lt", down: nil, value: 40, tNs: 6), .stick("left_stick", x: -3, y: 4, tNs: 7)]
        let event = EngineEvent.inputChanges(device: "omega", entries: entries)
        XCTAssertEqual(try EngineIPC.decode(EngineEvent.self, from: EngineIPC.encode(event)), event)
        for c in [EngineCommand.subscribeInput(device: "omega"), .unsubscribeInput(device: "omega")] {
            XCTAssertEqual(try EngineIPC.decode(EngineCommand.self, from: EngineIPC.encode(c)), c)
            XCTAssertEqual(c.kind, .read, "answered like a read, for any peer")
        }
        XCTAssertThrowsError(try EngineIPC.decode(EngineEvent.self, from: Data(#"{"someFutureEvent":{"x":1}}"#.utf8)))
        XCTAssertEqual(EngineIPC.version, 1, "additive: the protocol version stays")
    }
}

/// The subscription over the link, against an engine in the same process: a read for any peer, events only to the subscriber, ended by the request,
/// and by the connection ending.
final class InputMirrorLinkTests: XCTestCase {
    private let hostQueue = DispatchQueue(label: "test.mirror.host")
    private let linkQueue = DispatchQueue(label: "test.mirror.link")
    private let vhid = DispatchQueue(label: "test.mirror.vhid")
    private let clock = FakeIPCClock()
    private let events = Locked<[EngineEvent]>([])
    private let nowNs = Locked<UInt64>(50_000_000_000)

    private final class Quiet: PadArbiterEffects {
        func releaseHeldOutputs() {}
        func padNeutral() {}
        func resetEchoState() {}
        func setMapping(forDevice id: String) {}
        func controllerStatus(_ status: ControllerStatus) {}
        func invalidateMapping() {}
        func driverChanged(from: String?, to: String?) {}
    }

    private var pad: OmegaPad!
    private var mirror: InputMirror!
    private var host: EngineLinkHost!
    private var launchd: FakeLaunchd!
    private var link: EngineLink!

    override func setUp() {
        let arbiter = PadArbiter(devices: [.init(id: "omega", displayName: "SCUF Omega", hasDriverPath: false)], scheduler: ManualScheduler(), effects: Quiet())
        let clockNs = nowNs
        pad = OmegaPad(id: "omega", displayName: "SCUF Omega", queue: nil, arbiter: arbiter, clock: { clockNs.get() })
        mirror = InputMirror(device: "omega", clock: { clockNs.get() })
        pad.attach(mirror)
        vhid.sync { pad.xinputOpenChanged(true); pad.keyboardOpenChanged(true) }
        let mirrors = EngineInputMirrors(queue: vhid, targets: ["omega": mirror])
        host = EngineLinkHost(handler: EngineControllerHandler(status: { EngineControllerStatus() }, inputMirrors: mirrors), clock: clock, queue: hostQueue)
        launchd = FakeLaunchd(host: host)
        link = makeLink()
        link.start(); settle()
    }

    private func makeLink() -> EngineLink {
        let l = EngineLink(makeTransport: { [launchd] in launchd!.makeTransport() }, clock: clock, queue: linkQueue)
        l.onEvent = { [events] e in events.update { $0.append(e) } }
        return l
    }

    private var extraQueues: [DispatchQueue] = []
    private func settle() { drain([linkQueue, hostQueue, vhid] + extraQueues) }

    /// A second app copy on its own link queue.
    private func makeOther(on launchd: FakeLaunchd? = nil, events sink: Locked<[EngineEvent]>? = nil) -> EngineLink {
        let q = DispatchQueue(label: "test.mirror.other.\(extraQueues.count)")
        extraQueues.append(q)
        let d = launchd ?? self.launchd!
        let l = EngineLink(makeTransport: { d.makeTransport() }, clock: clock, queue: q)
        if let sink { l.onEvent = { e in sink.update { $0.append(e) } } }
        return l
    }

    private func ask(_ c: EngineCommand, on l: EngineLink? = nil) -> EngineReply? {
        let box = Locked<EngineReply?>(nil)
        (l ?? link).send(c) { r in box.update { $0 = r } }
        settle()
        return box.get()
    }

    private func press(_ buttons: UInt32) {
        nowNs.update { $0 += 2_000_000 }
        vhid.sync {
            var f = GamepadFrame(); f.buttons = buttons
            pad.xinput(frame: f, atNs: nowNs.get())
        }
        settle()
    }

    private var changes: [EngineInputEntry] {
        events.get().flatMap { e -> [EngineInputEntry] in if case .inputChanges("omega", let entries) = e { return entries }; return [] }
    }

    func testNothingIsSentBeforeASubscriptionAndTheEngineDoesNothingForIt() {
        press(1); press(0)
        XCTAssertTrue(changes.isEmpty)
        XCTAssertNil(vhid.sync { pad.mirrorSink }); XCTAssertEqual(mirror.stepsRun, 0)
    }

    func testAPressIsSentToTheSubscriberAndEndsWithTheUnsubscribe() {
        XCTAssertEqual(ask(.subscribeInput(device: "omega"))?.ok, true)
        XCTAssertNotNil(vhid.sync { pad.mirrorSink })
        press(1); press(0)
        XCTAssertEqual(changes.map(\.control), ["a", "a"]); XCTAssertEqual(changes.map(\.down), [true, false])
        XCTAssertEqual(ask(.unsubscribeInput(device: "omega"))?.ok, true)
        XCTAssertNil(vhid.sync { pad.mirrorSink })
        let n = changes.count
        press(2)
        XCTAssertEqual(changes.count, n, "nothing after it ended")
        XCTAssertEqual(ask(.unsubscribeInput(device: "omega"))?.ok, true, "ending it twice is fine")
    }

    func testSubscribingTwiceFromOneConnectionIsOneSubscription() {
        XCTAssertEqual(ask(.subscribeInput(device: "omega"))?.ok, true)
        XCTAssertEqual(ask(.subscribeInput(device: "omega"))?.ok, true)
        XCTAssertEqual(mirror.subscriberCount, 1)
        press(1)
        XCTAssertEqual(changes.count, 1, "one message, not two")
    }

    func testTheConnectionEndingEndsTheSubscription() {
        XCTAssertEqual(ask(.subscribeInput(device: "omega"))?.ok, true)
        link.stop(); settle()
        XCTAssertEqual(mirror.subscriberCount, 0)
        XCTAssertNil(vhid.sync { pad.mirrorSink }, "the pad's hook is off again")
        XCTAssertEqual(host.connectionCount, 0)
    }

    func testTheEngineAndTheAppGoingAwayWithTheConnectionAlsoEndsIt() {
        XCTAssertEqual(ask(.subscribeInput(device: "omega"))?.ok, true)
        launchd.restartEngine(with: nil); settle()
        XCTAssertEqual(mirror.subscriberCount, 0)
        XCTAssertNil(vhid.sync { pad.mirrorSink })
    }

    func testTwoConnectionsAreServedSeparatelyAndOneEndingKeepsTheOther() {
        let otherEvents = Locked<[EngineEvent]>([])
        let other = makeOther(events: otherEvents)
        other.start(); settle()
        XCTAssertEqual(ask(.subscribeInput(device: "omega"))?.ok, true)
        XCTAssertEqual(ask(.subscribeInput(device: "omega"), on: other)?.ok, true)
        XCTAssertEqual(mirror.subscriberCount, 2)
        press(1)
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(otherEvents.get().count, 1)
        link.stop(); settle()
        XCTAssertEqual(mirror.subscriberCount, 1); XCTAssertNotNil(vhid.sync { pad.mirrorSink })
        press(0)
        XCTAssertEqual(otherEvents.get().count, 2); XCTAssertEqual(changes.count, 1, "the one that ended hears nothing more")
    }

    func testAPeerThatMayOnlyReadMayStillSubscribe() {
        launchd.peer = EnginePeer(pid: 7, executablePath: "/tmp/another-copy")
        let read = makeOther()
        read.start(); settle()
        XCTAssertEqual(ask(.subscribeInput(device: "omega"), on: read)?.ok, true)
        XCTAssertEqual(mirror.subscriberCount, 1)
    }

    func testADeviceTheEngineDoesNotReadAndAnEngineWithoutAMirrorAreRefusedInWords() {
        XCTAssertEqual(ask(.subscribeInput(device: "envision-pro")), .failure("the engine does not read envision-pro"))
        let bare = EngineLinkHost(handler: EngineControllerHandler(status: { EngineControllerStatus() }), clock: clock, queue: hostQueue)
        let l = FakeLaunchd(host: bare)
        let old = makeOther(on: l)
        old.start(); settle()
        let reply = ask(.subscribeInput(device: "omega"), on: old)
        XCTAssertEqual(reply?.ok, false); XCTAssertNotNil(reply?.error)
        XCTAssertEqual(ask(.unsubscribeInput(device: "omega"), on: old)?.ok, true)
    }

    // MARK: The zones-only subscription (O7h)

    private func zoneEvent(_ event: TrackpadZoneEvent) {
        nowNs.update { $0 += 1_000 }
        vhid.sync { mirror.zone(event, atNs: nowNs.get()) }
        settle()
    }

    func testTheZonesOnlySubscriptionTurnsOnTheZoneHookAndNeverTheFrameHook() {
        XCTAssertEqual(ask(.subscribeZones(device: "omega"))?.ok, true)
        XCTAssertNil(vhid.sync { pad.mirrorSink }, "no frame is made for it")
        XCTAssertNil(vhid.sync { pad.mirrorUsageSink })
        XCTAssertNotNil(vhid.sync { pad.mirrorZoneSink })
        XCTAssertEqual(mirror.zoneSubscriberCount, 1); XCTAssertEqual(mirror.fullSubscriberCount, 0)
        press(1); press(0); press(2)
        XCTAssertTrue(changes.isEmpty, "buttons are not its business")
        XCTAssertEqual(mirror.stepsRun, 0, "and the pad's hot path never stepped the mirror")
        zoneEvent(.engaged("y"))
        zoneEvent(.zone(shifter: "y", zone: 1, down: true))
        zoneEvent(.engaged(nil))
        XCTAssertEqual(changes.map { "\($0.zoneShifter ?? "-") \($0.zone ?? -1) \($0.down == true ? "down" : "up")" }, ["y 0 down", "y 2 down", " 0 up"])
        XCTAssertEqual(ask(.unsubscribeZones(device: "omega"))?.ok, true)
        XCTAssertNil(vhid.sync { pad.mirrorZoneSink })
        let n = changes.count
        zoneEvent(.engaged("y"))
        XCTAssertEqual(changes.count, n, "nothing after it ended")
        XCTAssertEqual(ask(.unsubscribeZones(device: "omega"))?.ok, true, "ending it twice is fine")
    }

    func testOneConnectionMayHoldBothSubscriptionsAndEachEndsOnItsOwn() {
        XCTAssertEqual(ask(.subscribeZones(device: "omega"))?.ok, true)
        XCTAssertEqual(ask(.subscribeInput(device: "omega"))?.ok, true)
        XCTAssertEqual(ask(.subscribeZones(device: "omega"))?.ok, true, "twice is one")
        XCTAssertEqual(mirror.subscriberCount, 2)
        XCTAssertNotNil(vhid.sync { pad.mirrorSink })
        XCTAssertEqual(ask(.unsubscribeInput(device: "omega"))?.ok, true)
        XCTAssertNil(vhid.sync { pad.mirrorSink }); XCTAssertNotNil(vhid.sync { pad.mirrorZoneSink }, "the zones are still wanted")
        XCTAssertEqual(ask(.subscribeInput(device: "omega"))?.ok, true)
        XCTAssertEqual(ask(.unsubscribeZones(device: "omega"))?.ok, true)
        XCTAssertNotNil(vhid.sync { pad.mirrorSink }); XCTAssertNotNil(vhid.sync { pad.mirrorZoneSink }, "the full subscription hears zones too")
        XCTAssertEqual(mirror.subscriberCount, 1)
    }

    func testTheConnectionEndingEndsTheZonesSubscriptionToo() {
        XCTAssertEqual(ask(.subscribeZones(device: "omega"))?.ok, true)
        link.stop(); settle()
        XCTAssertEqual(mirror.subscriberCount, 0)
        XCTAssertNil(vhid.sync { pad.mirrorZoneSink })
        let other = makeOther()
        other.start(); settle()
        XCTAssertEqual(ask(.subscribeZones(device: "omega"), on: other)?.ok, true)
        launchd.restartEngine(with: nil); settle()
        XCTAssertEqual(mirror.subscriberCount, 0, "the engine going away ends it with the connection")
    }

    func testAZonesSubscriberIsServedSeparatelyFromAFullOne() {
        let stripEvents = Locked<[EngineEvent]>([])
        let strip = makeOther(events: stripEvents)
        strip.start(); settle()
        XCTAssertEqual(ask(.subscribeZones(device: "omega"), on: strip)?.ok, true)
        XCTAssertEqual(ask(.subscribeInput(device: "omega"))?.ok, true)
        press(1)
        XCTAssertEqual(changes.count, 1)
        XCTAssertTrue(stripEvents.get().isEmpty, "the strip hears no button")
        zoneEvent(.engaged("y"))
        XCTAssertEqual(changes.count, 2)
        XCTAssertEqual(stripEvents.get().count, 1)
        link.stop(); settle()
        XCTAssertNil(vhid.sync { pad.mirrorSink }); XCTAssertNotNil(vhid.sync { pad.mirrorZoneSink }, "the strip is still subscribed")
    }

    func testAPeerThatMayOnlyReadMayStillSubscribeToTheZonesAndTheWireRoundTrips() throws {
        launchd.peer = EnginePeer(pid: 7, executablePath: "/tmp/another-copy")
        let read = makeOther()
        read.start(); settle()
        XCTAssertEqual(ask(.subscribeZones(device: "omega"), on: read)?.ok, true)
        XCTAssertEqual(ask(.subscribeZones(device: "envision-pro"), on: read), .failure("the engine does not read envision-pro"))
        for c in [EngineCommand.subscribeZones(device: "omega"), .unsubscribeZones(device: "omega")] {
            XCTAssertEqual(try EngineIPC.decode(EngineCommand.self, from: EngineIPC.encode(c)), c)
            XCTAssertEqual(c.kind, .read, "answered like a read, for any peer")
        }
        XCTAssertEqual(EngineIPC.version, 1)
        // An engine of before this change does not know it, in words.
        let bare = EngineLinkHost(handler: EngineControllerHandler(status: { EngineControllerStatus() }), clock: clock, queue: hostQueue)
        let old = makeOther(on: FakeLaunchd(host: bare))
        old.start(); settle()
        let reply = ask(.subscribeZones(device: "omega"), on: old)
        XCTAssertEqual(reply?.ok, false); XCTAssertNotNil(reply?.error)
    }

    func testAnEventTheAppDoesNotKnowIsIgnoredByTheLink() {
        final class Chatty: EngineTransport, @unchecked Sendable {
            var onEvent: ((Data) -> Void)?; var onInterrupted: (() -> Void)?; var onInvalidated: (() -> Void)?
            func resume() {}
            func send(_ payload: Data, reply: @escaping (Data?) -> Void) {
                let hello = EngineReply(ok: true, hello: EngineHello(ipcVersion: EngineIPC.version, instance: EngineInstanceID(pid: 1, startedAtMs: 1), mayChangeController: true))
                reply(try? EngineIPC.encode(hello))
                onEvent?(Data(#"{"inputChangesV2":{"device":"omega"}}"#.utf8))
            }
            func invalidate() {}
        }
        let got = Locked(0)
        let l = EngineLink(makeTransport: { Chatty() }, clock: clock, queue: DispatchQueue(label: "test.mirror.link5"))
        l.onEvent = { _ in got.update { $0 += 1 } }
        l.start(); drain([DispatchQueue(label: "x")])
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(got.get(), 0)
    }
}
