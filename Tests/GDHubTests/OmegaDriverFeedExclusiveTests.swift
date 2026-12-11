import XCTest
@testable import GDHub

/// K2c: O7l and O7m of docs/plans/omega-plan.md through the driver's feed. With the feed open there is no key silence (the pad is not armed) and GDHub types
/// every key, exactly as the exclusive IOHID path was tested in OmegaExclusiveTests: the same pad, router and poster, the feed in the reader's place, and the
/// reports are K1's, decoded from the pinned descriptor.
final class OmegaDriverFeedExclusiveTests: XCTestCase {
    private let f13 = 0x68, f15 = 0x6A
    private var desc: DeviceDescription = {
        var d = KeysFixtures.omega
        d.engineRead?.keyList.touch = nil
        return d
    }()

    private final class Recorder: PadArbiterEffects {
        var onRelease: () -> Void = {}
        func releaseHeldOutputs() { onRelease() }
        func padNeutral() {}
        func resetEchoState() {}
        func setMapping(forDevice id: String) {}
        func controllerStatus(_ status: ControllerStatus) {}
        func invalidateMapping() {}
        func driverChanged(from: String?, to: String?) {}
    }

    private final class RecPoster: OutputPosting {
        let pointerInput = PointerInput()
        var events: [String] = []
        func press(source: String, output: PostedOutput, down: Bool) { events.append("\(down ? "down" : "up") \(source) \(output.controlOutput.string)") }
        func pointerWake() {}
        func releaseAll(_ reason: ReleaseReason, wait: Bool) { events.append("release \(reason.rawValue)") }
        func setNeeded(_ needed: Bool) {}
        func take() -> [String] { defer { events = [] }; return events }
    }

    private final class Rig {
        let env = ManualScheduler()
        let arbiter: PadArbiter
        let pad: OmegaPad
        let router: OutputRouter
        let poster = RecPoster()
        var mux: KeyboardSourceMux!
        var feed: DriverKeyboardFeed!
        var armed: [Bool] = []
        var exclusive: [Bool] = []
        private let effects = Recorder()
        private var seq: UInt64 = 0

        init(desc: DeviceDescription, learned: [(group: Int, usage: Int)], open: Bool = true, mapping edit: (inout ControlMapping) -> Void = { _ in }) {
            let groups = desc.learnableGroups
            var keys = LearnedKeys()
            for l in learned { keys = keys.assigning(l.usage, to: groups[l.group], in: groups) }
            let plan = LearnedKeyPlan(groups: groups, keys: keys)
            let sources = GKeySources.derive(from: desc, learned: keys)
            router = OutputRouter(poster: poster)
            let fx = effects, env = self.env
            arbiter = PadArbiter(devices: [.init(id: "envision-pro", displayName: "SCUF Envision Pro", hasDriverPath: true),
                                           .init(id: "omega", displayName: "SCUF Omega", hasDriverPath: false)], scheduler: env, effects: fx)
            pad = OmegaPad(id: "omega", displayName: "SCUF Omega", queue: nil, arbiter: arbiter, clock: { env.now }, keyScheduler: nil)
            let router = self.router, pad = self.pad, poster = self.poster
            fx.onRelease = { router.reset(); poster.releaseAll(.controllerGone, wait: false) }
            pad.deliver = { f, _ in if router.isActive { router.step(f) } }
            pad.setGKeyUsages(Set(sources.filter { $0.page == 7 }.map(\.usage)))
            pad.setGKeySources(sources)
            pad.setLearned(buttonsByUsage: plan.buttonsByUsage)
            pad.unowned = UnownedKeyForwarder(poster: poster)
            router.ownMediaHeld = { [unowned pad] id in pad.isHeldViaConsumer(control: id) }
            router.ownKeysApply = { _ in true }
            pad.onExclusiveChange = { [unowned self] on in
                self.exclusive.append(on)
                router.setOwnKeys(OwnKeys.make(sources: sources, learned: plan.controlUsages), media: OwnKeys.media(sources: sources), exclusive: on)
            }
            pad.onArmedChange = { [unowned self] a in self.armed.append(a) }
            router.setOwnKeys(OwnKeys.make(sources: sources, learned: plan.controlUsages), media: OwnKeys.media(sources: sources))
            var m = ControlMapping.default
            m.ownButtons = desc.ownButtons(plan: plan)
            m.extraControlIDs = desc.ownExtraControls
            m.ownDefaults = desc.ownDefaultOutputs
            edit(&m)
            router.setMapping(m)
            // The mux and the feed, wired as OmegaPadParts wires them.
            mux = KeyboardSourceMux(.init(keys: { [unowned pad] id, b, u in pad.keys(reportID: id, bits: b, usages: u) },
                                          touch: { [unowned pad] s in pad.touch(s) },
                                          open: { [unowned pad] o, ex in pad.keyboardOpenChanged(o, exclusive: ex) },
                                          layoutKnown: { [unowned pad] k in pad.keyboardLayoutKnown(k) }))
            let mux: KeyboardSourceMux = self.mux
            feed = DriverKeyboardFeed(pin: KeyboardReportDecoding.Pin(descriptorSHA256: KeysFixtures.keyList.descriptorSHA256, keyListReportID: KeysFixtures.keyList.reportID),
                                      sources: sources)
            feed.onKeys = { [unowned mux] id, b, u in mux.keys(from: .driver, reportID: id, bits: b, usages: u) }
            feed.onOpenChanged = { [unowned mux] open in if open { mux.opened(.driver, exclusive: true) } else { mux.closed(.driver) } }
            feed.setDescriptor(KeysFixtures.descriptorData())
            pad.xinputOpenChanged(true)
            if open { feed.setHeld(true) }                                            // the driver holds the interface, as the exclusive reader was open
            env.advance(by: 2)
            pad.xinput(frame: GamepadFrame(), atNs: env.now)
            var a = GamepadFrame(); a.buttons = 1
            env.advance(by: 2); pad.xinput(frame: a, atNs: env.now)
            env.advance(by: 2); pad.xinput(frame: GamepadFrame(), atNs: env.now)
            _ = poster.take()
        }

        func push(_ id: Int, _ bytes: [UInt8]) { seq += 1; feed.receive(KeysFixtures.push(reportID: id, bytes, sequence: seq)) }
        /// What GDHub typed (the router's own releases on a mapping change are not keys).
        var events: [String] { poster.take().filter { !$0.hasPrefix("release") } }
    }

    func testOpeningTheFeedIsAnExclusiveOpenAndNeverArmsTheKeySilence() {
        let r = Rig(desc: desc, learned: [(0, f13)], open: false)
        r.feed.setHeld(true)
        XCTAssertEqual(r.exclusive, [true], "the router types every control's own key now")
        XCTAssertEqual(r.pad.keysExclusive, true)
        XCTAssertFalse(r.armed.contains(true), "no key silence: nothing is held back, GDHub types every key (O7l, O7m)")
        r.feed.setHeld(false)
        XCTAssertEqual(r.exclusive, [true, false]); XCTAssertNil(r.pad.keysExclusive)
    }

    func testAnUnmappedLearnedControlTypesItsOwnKeyAndLetsGo() {
        let r = Rig(desc: desc, learned: [(0, f13)])
        r.push(1, KeysFixtures.keyReport([UInt8(f13)]))
        XCTAssertEqual(r.events, ["down paddle_outer_left key:7:104"])
        r.push(1, KeysFixtures.keyReport())
        XCTAssertEqual(r.events, ["up paddle_outer_left key:7:104"])
    }

    func testTheGKeysTypeTheirDigitsAndG2TheFactoryVolumeKey() {
        let r = Rig(desc: desc, learned: [])
        r.push(1, KeysFixtures.keyReport([0x1E]))
        XCTAssertEqual(r.events, ["down g1 key:7:30"], "G1: its digit, from report 1 as K1 measured it (17 bytes)")
        r.push(1, KeysFixtures.keyReport())
        XCTAssertEqual(r.events, ["up g1 key:7:30"])
        r.push(3, KeysFixtures.consumerReport(0x02))
        XCTAssertEqual(r.events, ["down g2 key:12:234"], "the factory setting: G2 as volume down, typed as the media key")
        r.push(3, KeysFixtures.consumerReport(0))
        XCTAssertEqual(r.events, ["up g2 key:12:234"])
    }

    func testAKeyNoControlOwnsIsSentAsItselfAndLetGo() {
        let r = Rig(desc: desc, learned: [(0, f13)])
        r.push(1, KeysFixtures.keyReport([UInt8(f15), 0x04]))
        XCTAssertEqual(Set(r.events), ["down unowned.106 key:7:106", "down unowned.4 key:7:4"])
        r.push(1, KeysFixtures.keyReport())
        XCTAssertEqual(Set(r.events), ["up unowned.106 key:7:106", "up unowned.4 key:7:4"])
    }

    func testAMappedControlTypesOnlyItsPick() {
        let r = Rig(desc: desc, learned: [(0, f13)]) { $0.outputs["paddle_outer_left"] = .key(KeyChord.key(20)!) }
        r.push(1, KeysFixtures.keyReport([UInt8(f13)]))
        XCTAssertEqual(r.events, ["down paddle_outer_left key:7:20"], "its pick, never F13 as well")
    }

    func testTheDriverLettingGoLeavesNoKeyDown() {
        let r = Rig(desc: desc, learned: [(0, f13)])
        r.push(1, KeysFixtures.keyReport([UInt8(f13), UInt8(f15)]))
        _ = r.events
        r.feed.setHeld(false)
        XCTAssertEqual(Set(r.events.filter { $0.hasPrefix("up") }), ["up paddle_outer_left key:7:104", "up unowned.106 key:7:106"],
                       "the controller went off: the feed's close lets go of everything it had told the pad")
    }

    func testASnapshotAfterALostPushLetsGoOfAKeyAndNothingStaysDown() {
        let r = Rig(desc: desc, learned: [(0, f13)])
        r.push(1, KeysFixtures.keyReport([UInt8(f13)]))
        _ = r.events
        r.feed.receive(snapshot: KeysFixtures.snapshot(sequence: 5, reports: [1: KeysFixtures.keyReport()]))
        XCTAssertEqual(r.events, ["up paddle_outer_left key:7:104"], "the up was lost: the driver's own last report says nothing is down")
    }

    // MARK: Switching sources with keys down

    func testSharedToDriverToSharedWithKeysDownLeavesNoStuckKeyAndOneOpenAndCloseEach() {
        let r = Rig(desc: desc, learned: [(0, f13)], open: false)
        // Shared (macOS's reader, not exclusive): the pad is told by the mux; GDHub types only mapped picks, nothing for F15.
        r.mux.opened(.shared, exclusive: false)
        r.mux.keys(from: .shared, reportID: 1, bits: 0, usages: [f13, f15])
        XCTAssertEqual(r.events.filter { $0.hasPrefix("down") }, [], "shared: macOS types them; GDHub types nothing for controls with no pick")
        // The driver takes over with keys still down (the old source's reports were never ended).
        r.push(1, KeysFixtures.keyReport([UInt8(f13), UInt8(f15)]))
        XCTAssertEqual(r.mux.active, .driver)
        XCTAssertEqual(r.exclusive, [true], "the pad is exclusive from the switch on")
        XCTAssertEqual(Set(r.events), ["down unowned.106 key:7:106"], "F15 is typed as itself; F13 was already down when the pad changed hands, which the router leaves to its own release")
        // Back to shared with the keys down: the driver's close lets go of everything the feed typed.
        r.feed.setHeld(false)
        r.mux.opened(.shared, exclusive: false)
        XCTAssertEqual(Set(r.events), ["up unowned.106 key:7:106"], "no key stuck down across the switch")
        XCTAssertEqual(r.exclusive, [true, false])
        XCTAssertEqual(r.mux.opens, 3, "one open for each source change"); XCTAssertEqual(r.mux.closes, 2)
        r.mux.closed(.shared)
        XCTAssertEqual(r.mux.closes, 3)
    }
}
