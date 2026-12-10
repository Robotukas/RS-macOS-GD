import XCTest
import IOKit
import IOKit.hid
@testable import GDHub

/// O7m of docs/plans/omega-plan.md (the owner's word, 2026-12-10 09:09, "Yes, engine first"): the engine opens the Omega receiver's keyboard interface
/// exclusively, so that nothing else receives its raw keys, and GDHub sends every key itself. If macOS refuses the exclusive open the reader opens it
/// shared, exactly as before, and the key silence stays on. Nothing here opens a device: the reader's open is a fake, the pad is driven by synthetic
/// reports, and the poster is a recorder (or the real poster over a recording sink, for the gates).
final class OmegaExclusiveTests: XCTestCase {
    private let envision = "envision-pro", omega = "omega"
    private let desc: DeviceDescription = {
        var d = DeviceRegistry.all.first { $0.id == "omega" }!
        d.engineRead?.keyList.touch = nil
        return d
    }()
    private var groups: [[String]] { desc.learnableGroups }
    private let f13 = 0x68, f14 = 0x69, f15 = 0x6A, f16 = 0x6B
    private let q = KeyChord.key(20)!, e = KeyChord.key(8)!

    // MARK: The reader's open (a fake device-open seam)

    func testTheOptionsAreTheSeizeAndTheNoneOption() {
        XCTAssertEqual(IOOptionBits(kIOHIDOptionsTypeSeizeDevice), 1)
        XCTAssertEqual(IOOptionBits(kIOHIDOptionsTypeNone), 0)
    }

    func testTheExclusiveOpenIsTriedFirstAndHeld() {
        var options: [IOOptionBits] = []
        let r = KeyListReader.openKeyboard(tryExclusive: true) { o in options.append(o); return kIOReturnSuccess }
        XCTAssertEqual(options, [IOOptionBits(kIOHIDOptionsTypeSeizeDevice)], "one open, exclusive")
        XCTAssertTrue(r.isOpen); XCTAssertTrue(r.exclusive); XCTAssertNil(r.refused)
    }

    func testARefusedExclusiveOpenIsFollowedByTheSharedOneExactlyAsBefore() {
        for refusal in [kIOReturnExclusiveAccess, kIOReturnNotPrivileged, kIOReturnNotPermitted, kIOReturnError] {
            var options: [IOOptionBits] = []
            let r = KeyListReader.openKeyboard(tryExclusive: true) { o in
                options.append(o)
                return o == IOOptionBits(kIOHIDOptionsTypeSeizeDevice) ? refusal : kIOReturnSuccess
            }
            XCTAssertEqual(options, [IOOptionBits(kIOHIDOptionsTypeSeizeDevice), IOOptionBits(kIOHIDOptionsTypeNone)],
                           "refused, then the shared open (no option): exactly today's open")
            XCTAssertTrue(r.isOpen); XCTAssertFalse(r.exclusive); XCTAssertEqual(r.refused, refusal)
        }
    }

    func testBothOpensFailingLeavesTheReaderClosedWithTheSharedResult() {
        let r = KeyListReader.openKeyboard(tryExclusive: true) { o in o == 0 ? kIOReturnNotPermitted : kIOReturnExclusiveAccess }
        XCTAssertFalse(r.isOpen); XCTAssertFalse(r.exclusive)
        XCTAssertEqual(r.result, kIOReturnNotPermitted, "the shared open's own answer is what the reader reports")
        XCTAssertEqual(r.refused, kIOReturnExclusiveAccess)
    }

    func testAReaderThatIsToldNotToSeizeOnlyOpensShared() {
        var options: [IOOptionBits] = []
        let r = KeyListReader.openKeyboard(tryExclusive: false) { o in options.append(o); return kIOReturnSuccess }
        XCTAssertEqual(options, [IOOptionBits(kIOHIDOptionsTypeNone)])
        XCTAssertFalse(r.exclusive); XCTAssertNil(r.refused)
        XCTAssertFalse(KeyListReader.Config(vendorId: 1, productId: 2, usagePage: 1, usage: 6, keyListReportID: 1, descriptorSHA256: "", sources: []).exclusive,
                       "shared only by default: macOS refuses the engine the exclusive open, and the shared open after the refusal got no reports (2026-12-10)")
    }

    func testTheRefusalNoticeSaysWhatHappenedInWords() {
        let text = KeyListReader.refusedNotice(kIOReturnExclusiveAccess)
        XCTAssertTrue(text.hasPrefix("omega: keyboard interface: exclusive open refused ("), text)
        XCTAssertTrue(text.contains("0xe00002c5"), "the IOReturn code")
        XCTAssertTrue(text.contains("another process has it open exclusively"), "and its meaning in words")
        XCTAssertTrue(text.hasSuffix("; reading it shared, the key silence stays on"), text)
    }

    func testAnUnopenedReaderIsNotExclusive() {
        let reader = KeyListReader(queue: DispatchQueue(label: "t"), config: .init(vendorId: 1, productId: 2, usagePage: 1, usage: 6, keyListReportID: 1,
                                                                                 descriptorSHA256: "", sources: []))
        XCTAssertFalse(reader.isExclusive); XCTAssertFalse(reader.isOpen)
    }

    // MARK: The rig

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

    /// The Omega's pad, its router, the forwarder of keys no control owns and a poster, wired as `EngineService` wires them.
    private final class Rig {
        let env = ManualScheduler()
        let arbiter: PadArbiter
        let pad: OmegaPad
        let router: OutputRouter
        let poster: OutputPosting
        let plan: LearnedKeyPlan
        let sources: [GKeySource]
        let desc: DeviceDescription
        var armed: [Bool] = []
        var exclusive: [Bool] = []
        var mappingInForce = true
        /// The arbiter's effects (it holds them weakly).
        private let effects = Recorder()

        init(desc: DeviceDescription, poster: OutputPosting, debounce: Bool, learned: [(group: Int, usage: Int)], exclusive open: Bool?,
             mapping edit: (inout ControlMapping) -> Void) {
            self.desc = desc
            self.poster = poster
            let groups = desc.learnableGroups
            var keys = LearnedKeys()
            for l in learned { keys = keys.assigning(l.usage, to: groups[l.group], in: groups) }
            plan = LearnedKeyPlan(groups: groups, keys: keys)
            sources = GKeySources.derive(from: desc)
            router = OutputRouter(poster: poster)
            let fx = effects
            let env = self.env
            arbiter = PadArbiter(devices: [.init(id: "envision-pro", displayName: "SCUF Envision Pro", hasDriverPath: true),
                                           .init(id: "omega", displayName: "SCUF Omega", hasDriverPath: false)], scheduler: env, effects: fx)
            pad = OmegaPad(id: "omega", displayName: "SCUF Omega", queue: nil, arbiter: arbiter, clock: { env.now }, keyScheduler: debounce ? env : nil)
            let router = self.router, pad = self.pad
            fx.onRelease = { [poster] in router.reset(); poster.releaseAll(.controllerGone, wait: false) }
            pad.deliver = { f, _ in if router.isActive { router.step(f) } }
            pad.setGKeyUsages(Set(sources.filter { $0.page == 7 }.map(\.usage)))
            pad.setGKeySources(sources)
            pad.setLearned(buttonsByUsage: plan.buttonsByUsage)
            pad.unowned = UnownedKeyForwarder(poster: poster)
            router.ownMediaHeld = { [unowned pad] id in pad.isHeldViaConsumer(control: id) }
            router.ownKeysApply = { [unowned self] _ in self.mappingInForce }
            let sources = self.sources, plan = self.plan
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
            pad.xinputOpenChanged(true)
            if let open { pad.keyboardOpenChanged(true, exclusive: open) }
            env.advance(by: 2)
            pad.xinput(frame: GamepadFrame(), atNs: env.now)
            // The Omega drives: a face button, then rest.
            var a = GamepadFrame(); a.buttons = 1
            env.advance(by: 2); pad.xinput(frame: a, atNs: env.now)
            env.advance(by: 2); pad.xinput(frame: GamepadFrame(), atNs: env.now)
        }
    }

    private func rig(poster: OutputPosting = RecPoster(), debounce: Bool = false, learned: [(group: Int, usage: Int)] = [], exclusive: Bool? = true,
                     mapping edit: (inout ControlMapping) -> Void = { _ in }) -> Rig {
        let r = Rig(desc: desc, poster: poster, debounce: debounce, learned: learned, exclusive: exclusive, mapping: edit)
        _ = (poster as? RecPoster)?.take()                                       // what building it made the router and the arbiter say
        return r
    }

    private func events(_ r: Rig) -> [String] { (r.poster as! RecPoster).take() }

    private let all6: [(group: Int, usage: Int)] = [(0, 0x68), (1, 0x69), (2, 0x6A), (3, 0x6B), (4, 0x6C), (5, 0x6D)]

    // MARK: What GDHub sends while exclusive

    func testAnUnmappedLearnedControlTypesItsOwnKeyAndLetsGo() {
        let r = rig(learned: [(0, f13)])
        r.pad.keys(reportID: 1, bits: 0, usages: [f13])
        XCTAssertEqual(events(r), ["down paddle_outer_left key:7:104"])
        r.pad.keys(reportID: 1, bits: 0, usages: [])
        XCTAssertEqual(events(r), ["up paddle_outer_left key:7:104"])
    }

    func testAMappedControlTypesOnlyItsPick() {
        let r = rig(learned: [(0, f13)]) { $0.outputs["paddle_outer_left"] = .key(KeyChord.key(20)!) }
        r.pad.keys(reportID: 1, bits: 0, usages: [f13])
        XCTAssertEqual(events(r), ["down paddle_outer_left key:7:20"], "its pick, never F13 as well")
        r.pad.keys(reportID: 1, bits: 0, usages: [])
        XCTAssertEqual(events(r), ["up paddle_outer_left key:7:20"])
    }

    func testAControlMappedToNothingOrAShifterTypesNothing() {
        let r = rig(learned: [(0, f13), (1, f14)]) {
            $0.outputs["paddle_outer_left"] = .nothing
            $0.outputs["paddle_inner_left"] = .shifter(1)
            $0.outputs["g1"] = .shifter(2)
            $0.layers = [1: ["g3": .key(KeyChord.key(20)!)], 2: ["g5": .key(KeyChord.key(8)!)]]
        }
        r.pad.keys(reportID: 1, bits: 0, usages: [f13, f14])
        r.pad.keys(reportID: 1, bits: 0b00001, usages: [f13, f14, 0x1e])
        XCTAssertEqual(events(r).filter { $0.contains("key:7:104") || $0.contains("key:7:105") || $0.contains("key:7:30") }, [],
                       "Nothing and a Button Shifter send no key, F13 and F14 and G1's 1 included")
        r.pad.keys(reportID: 1, bits: 0, usages: [])
        XCTAssertEqual(events(r).filter { $0.hasPrefix("down") }, [])
    }

    func testAControlLeftAsSentInALayerTypesItsOwnKeyThereAndAPickAnotherLayer() {
        let r = rig(learned: all6.prefix(4).map { $0 }) {
            $0.outputs["g1"] = .shifter(1)
            $0.layers = [1: ["paddle_inner_left": .key(KeyChord.key(8)!)]]
        }
        r.pad.keys(reportID: 1, bits: 0, usages: [f14])
        XCTAssertEqual(events(r), ["down paddle_inner_left key:7:105"], "Base leaves it as sent: its own F14")
        r.pad.keys(reportID: 1, bits: 0, usages: [])
        _ = events(r)
        r.pad.keys(reportID: 1, bits: 0b1, usages: [0x1e])                       // Shift 1 (G1) held
        XCTAssertEqual(events(r), [], "a Button Shifter sends nothing")
        r.pad.keys(reportID: 1, bits: 0b1, usages: [0x1e, f14, f16])
        XCTAssertEqual(Set(events(r)), ["down paddle_inner_left key:7:8", "down paddle_outer_right key:7:107"],
                       "Shift 1: the layer's pick for one, the other (no pick anywhere) is as sent in this layer too: its own F16")
    }

    func testTheGKeysTypeTheirDigitsAndG2AndG4TheirFactoryVolumeKeys() {
        let r = rig()
        for (g, digit) in [(1, 30), (3, 32), (5, 34)] {
            r.pad.keys(reportID: 1, bits: 1 << UInt8(g - 1), usages: [digit])
            XCTAssertEqual(events(r), ["down g\(g) key:7:\(digit)"], "G\(g) types its own digit")
            r.pad.keys(reportID: 1, bits: 0, usages: [])
            XCTAssertEqual(events(r), ["up g\(g) key:7:\(digit)"])
        }
        // The owner's SCUF setting: G2 and G4 as digits.
        r.pad.keys(reportID: 1, bits: 0b00010, usages: [31])
        XCTAssertEqual(events(r), ["down g2 key:7:31"], "the digit it arrived as, not a volume key as well")
        r.pad.keys(reportID: 1, bits: 0, usages: []); _ = events(r)
        // The factory setting: G2 and G4 as the Consumer volume keys.
        r.pad.keys(reportID: 3, bits: 0b00010, usages: [])
        XCTAssertEqual(events(r), ["down g2 key:12:234"], "volume down, as the media key")
        r.pad.keys(reportID: 3, bits: 0, usages: [])
        XCTAssertEqual(events(r), ["up g2 key:12:234"])
        r.pad.keys(reportID: 3, bits: 0b01000, usages: [])
        XCTAssertEqual(events(r), ["down g4 key:12:233"], "volume up")
        r.pad.keys(reportID: 3, bits: 0, usages: [])
        XCTAssertEqual(events(r), ["up g4 key:12:233"])
    }

    func testAGKeyWithAPickTypesItsPickAndNoVolumeKey() {
        let r = rig { $0.outputs["g2"] = .key(KeyChord.key(20)!) }
        r.pad.keys(reportID: 3, bits: 0b00010, usages: [])
        XCTAssertEqual(events(r), ["down g2 key:7:20"], "its pick, not the factory volume key")
        r.pad.keys(reportID: 3, bits: 0, usages: [])
        XCTAssertEqual(events(r), ["up g2 key:7:20"])
    }

    func testAKeyNoControlOwnsIsSentAsItselfAndLetGo() {
        let r = rig(learned: [(0, f13)])
        r.pad.keys(reportID: 1, bits: 0, usages: [f15])                         // a key the owner gave a button in SCUF's app, before Learn
        XCTAssertEqual(events(r), ["down unowned.106 key:7:106"])
        r.pad.keys(reportID: 1, bits: 0, usages: [f15, 0xE1])                    // and a modifier
        XCTAssertEqual(events(r), ["down unowned.225 key:7:0+shift"])
        r.pad.keys(reportID: 1, bits: 0, usages: [0xE1])
        XCTAssertEqual(events(r), ["up unowned.106 key:7:106"])
        r.pad.keys(reportID: 1, bits: 0, usages: [])
        XCTAssertEqual(events(r), ["up unowned.225 key:7:0+shift"])
    }

    func testAKeyThatIsLearnedNowIsNoLongerSentAsItselfAndOneNoNameIsLeftAlone() {
        let r = rig()
        r.pad.keys(reportID: 1, bits: 0, usages: [f15])
        _ = events(r)
        r.pad.setLearned(buttonsByUsage: [f15: 22])
        XCTAssertEqual(events(r), ["up unowned.106 key:7:106"], "it belongs to a control now: let go, and that control's own rules apply")
        r.pad.keys(reportID: 1, bits: 0, usages: [0x01])                         // a rollover code: no key to send
        XCTAssertEqual(events(r), [])
    }

    func testNothingIsSentWhileSharedAndTheKeySilenceIsTheWayItsKeysAreHeldBack() {
        let r = rig(learned: [(0, f13)], exclusive: false)
        r.pad.keys(reportID: 1, bits: 0, usages: [f13, f15])
        r.pad.keys(reportID: 1, bits: 0b1, usages: [f13, f15, 0x1e])
        XCTAssertEqual(events(r), [], "shared: macOS types them as before; GDHub types nothing for controls with no pick")
    }

    func testTheEnvisionsMappingGetsNoOwnKeys() {
        let r = rig()
        r.mappingInForce = false                                                 // the Envision drives: the router holds its mapping
        r.router.setOwnKeys(OwnKeys.make(sources: r.sources, learned: []), media: OwnKeys.media(sources: r.sources), exclusive: false)
        r.router.setOwnKeys(OwnKeys.make(sources: r.sources, learned: []), media: OwnKeys.media(sources: r.sources), exclusive: true)
        r.pad.keys(reportID: 1, bits: 0b1, usages: [0x1e])
        XCTAssertEqual(events(r).filter { $0.hasPrefix("down") }, [], "the own keys are the Omega's, typed for its mapping alone")
    }

    // MARK: The same gates as any press

    func testNothingIsSentWhileAnotherControllerDrivesForAKeyNoControlOwns() {
        let r = rig()
        r.arbiter.presence(envision, .active)
        r.arbiter.activity(envision)
        r.pad.driverChanged(from: omega, to: envision)
        _ = events(r)
        r.pad.keys(reportID: 1, bits: 0, usages: [f15])
        XCTAssertEqual(events(r), [], "an unowned key of a controller that does not drive is dropped")
        XCTAssertEqual(r.pad.droppedKeyChanges, 1)
        // A control's own press is activity: the last pressed drives, as for any key. The press that takes the pad over is the router's "held when the
        // controller took over" (it sends nothing until let go, for a pick as for an own key); the next one types.
        r.pad.keys(reportID: 1, bits: 0b1, usages: [0x1e])
        XCTAssertEqual(r.arbiter.driver, omega)
        XCTAssertEqual(events(r).filter { $0.hasPrefix("down") }, [])
        r.pad.keys(reportID: 1, bits: 0, usages: [])
        r.pad.keys(reportID: 1, bits: 0b1, usages: [0x1e])
        XCTAssertEqual(events(r).filter { $0.hasPrefix("down") }, ["down g1 key:7:30"])
    }

    func testNothingIsSentBeforeTheStreamIsLiveOrAfterTheKeyboardIsGone() {
        let r = rig(learned: [(0, f13)])
        r.pad.keys(reportID: 1, bits: 0, usages: [f13, f15])
        XCTAssertEqual(Set(events(r)), ["down paddle_outer_left key:7:104", "down unowned.106 key:7:106"])
        r.pad.keyboardOpenChanged(false)
        XCTAssertEqual(Set(events(r).filter { $0.hasPrefix("up") }), ["up paddle_outer_left key:7:104", "up unowned.106 key:7:106"],
                       "the keyboard interface going away lets go of both")
        r.pad.keys(reportID: 1, bits: 0, usages: [f13, f15])
        XCTAssertEqual(events(r), [], "a report after it is only trusted once it is open again")
    }

    /// The real poster over a recording sink: GDHub in front, a Developer run and the editing level hold a press back, as any press.
    func testThePostersGatesHoldBackTheOwnKeysAndTheKeysNoControlOwns() {
        let p = PosterRig()
        let r = rig(poster: p.poster, learned: [(0, f13)])
        p.flush(); p.sink.clear()
        r.pad.keys(reportID: 1, bits: 0, usages: [f13, f15])
        XCTAssertEqual(Set(p.calls.map(\.description)), ["7:104 down", "7:106 down"], "no gate: both go out")
        r.pad.keys(reportID: 1, bits: 0, usages: [])
        p.flush(); p.sink.clear()
        p.poster.setGUIFront(true); p.flush()
        r.pad.keys(reportID: 1, bits: 0, usages: [f13, f15])
        XCTAssertEqual(p.calls, [], "GDHub in front: nothing is posted")
        r.pad.keys(reportID: 1, bits: 0, usages: [])
        p.poster.setGUIFront(false); p.poster.setDeveloperRun(true); p.flush()
        r.pad.keys(reportID: 1, bits: 0, usages: [f13, f15])
        XCTAssertEqual(p.calls, [], "a Developer run owns the keyboard: nothing is posted")
        r.pad.keys(reportID: 1, bits: 0, usages: [])
        p.poster.setDeveloperRun(false); p.flush()
        r.pad.keys(reportID: 1, bits: 0, usages: [f13, f15])
        XCTAssertEqual(Set(p.calls.map(\.description)), ["7:104 down", "7:106 down"], "and the gates open again")
    }

    func testAControllerGoingAwayLetsGoOfEverythingItHeld() {
        let p = PosterRig()
        let r = rig(poster: p.poster, learned: [(0, f13)])
        r.pad.keys(reportID: 1, bits: 0, usages: [f13, f15])
        p.flush(); p.sink.clear()
        r.env.advance(by: 300)                                                   // no packet for 250 ms: presence leaves active
        r.pad.presence.tick()
        XCTAssertEqual(r.pad.presence.status, .asleep)
        XCTAssertEqual(Set(p.calls.map(\.description)), ["7:104 up", "7:106 up"], "the router's and the forwarder's keys are let go")
        r.pad.keys(reportID: 1, bits: 0, usages: [f13])
        XCTAssertEqual(p.calls.filter { $0.description.hasSuffix("down") }.count, 0, "a report while asleep is dropped")
    }

    func testAMappingChangeLetsGoOfEverythingAndAHeldControlSendsNothingUntilLetGo() {
        let p = PosterRig()
        let r = rig(poster: p.poster, learned: [(0, f13)])
        r.pad.keys(reportID: 1, bits: 0, usages: [f13, f15])
        p.flush(); p.sink.clear()
        var m = ControlMapping.default
        m.ownButtons = r.desc.ownButtons(plan: r.plan)
        m.extraControlIDs = r.desc.ownExtraControls
        m.ownDefaults = r.desc.ownDefaultOutputs
        m.outputs["g3"] = .key(q)
        r.router.setMapping(m)
        XCTAssertEqual(Set(p.calls.map(\.description)), ["7:104 up", "7:106 up"], "the router's rebuild lets go of everything held")
        r.pad.keys(reportID: 1, bits: 0, usages: [f13, f15, 0x04])               // a new key arrives while F13 is still held
        XCTAssertEqual(p.calls.filter { $0.description.hasSuffix("down") }.map(\.description).sorted(), ["7:4 down"],
                       "F13 stays quiet until it has been let go; the new key is sent")
        r.pad.keys(reportID: 1, bits: 0, usages: [])
        r.pad.keys(reportID: 1, bits: 0, usages: [f13])
        XCTAssertTrue(p.calls.contains { $0.description == "7:104 down" }, "then it types again")
    }

    // MARK: The debounce's effective state

    func testAPhantomPressOf2MsSendsNothingAndARealPressSendsAfter10Ms() {
        let r = rig(debounce: true, learned: [(0, f13)])
        r.pad.keys(reportID: 1, bits: 0, usages: [f13, f15])
        r.env.advance(by: 2)
        r.pad.keys(reportID: 1, bits: 0, usages: [])
        r.env.advance(by: 100)
        XCTAssertEqual(events(r), [], "a 2 ms press never happened on the button: neither the own key nor an unowned one is sent")
        r.pad.keys(reportID: 1, bits: 0, usages: [f13, f15])
        r.env.advance(by: 5)
        XCTAssertEqual(events(r), [], "not yet 10 ms")
        r.env.advance(by: 6)
        XCTAssertEqual(Set(events(r)), ["down paddle_outer_left key:7:104", "down unowned.106 key:7:106"])
        // A release and a new press 2 ms apart is no release at all.
        r.pad.keys(reportID: 1, bits: 0, usages: [])
        r.env.advance(by: 2)
        r.pad.keys(reportID: 1, bits: 0, usages: [f13, f15])
        r.env.advance(by: 100)
        XCTAssertEqual(events(r), [], "a held key does not stutter")
        r.pad.keys(reportID: 1, bits: 0, usages: [])
        r.env.advance(by: 20)
        XCTAssertEqual(events(r), [], "20 ms of release is not yet 30")
        r.env.advance(by: 20)
        XCTAssertEqual(Set(events(r)), ["up paddle_outer_left key:7:104", "up unowned.106 key:7:106"])
    }

    // MARK: The key silence, and what the status says

    func testTheKeySilenceIsNotArmedWhileExclusiveAndIsArmedAsTodayWhenShared() {
        let r = rig(exclusive: nil)
        r.pad.keyboardOpenChanged(true, exclusive: true)
        XCTAssertFalse(r.pad.armed)
        XCTAssertEqual(r.armed, [], "both readers open and the stream live, but nothing else receives the keys: nothing to silence")
        XCTAssertEqual(r.exclusive, [true]); XCTAssertEqual(r.pad.keysExclusive, true)
        r.pad.keyboardOpenChanged(false)
        XCTAssertEqual(r.exclusive, [true, false]); XCTAssertNil(r.pad.keysExclusive, "not open: the status says nothing")
        // The receiver re-enumerates (the controller woke) and macOS refuses the exclusive open this time: shared, silence armed.
        r.pad.keyboardOpenChanged(true, exclusive: false)
        XCTAssertEqual(r.armed, [true]); XCTAssertTrue(r.pad.armed)
        XCTAssertEqual(r.pad.keysExclusive, false)
        XCTAssertEqual(r.exclusive, [true, false], "no change of exclusivity: not told again")
        // And exclusive again at the next open: the silence is let go of.
        r.pad.keyboardOpenChanged(false)
        r.pad.keyboardOpenChanged(true, exclusive: true)
        XCTAssertEqual(r.armed, [true, false]); XCTAssertEqual(r.exclusive, [true, false, true])
    }

    func testTheEnginesDeviceStatusCarriesKeysExclusiveAndAnOlderOneDecodesWithout() throws {
        let s = EngineDeviceStatus(id: "omega", status: "active", driving: true, layoutKnown: true, keysExclusive: true)
        let back = try JSONDecoder().decode(EngineDeviceStatus.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s); XCTAssertEqual(back.keysExclusive, true)
        let old = Data(#"{"id":"omega","status":"active","driving":true,"layoutKnown":true}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(EngineDeviceStatus.self, from: old).keysExclusive, "an older engine says nothing")
        XCTAssertNotEqual(EngineDeviceStatus(id: "omega", status: "active", driving: true, layoutKnown: true, keysExclusive: false), s)
    }

    func testTheKeySilenceStillBindsTheSameUsagesWhenShared() {
        // Unchanged by O7m: what `KeyMute` would switch off for a mapping (the rollback and the refused path rely on it).
        var m = ControlMapping.default
        m.outputs["g1"] = .key(q)
        XCTAssertEqual(KeyMute.usages(for: m, sources: GKeySources.derive(from: desc), learned: []),
                       Set(GKeySources.derive(from: desc).filter { $0.gKey == 1 }.map(KeyMute.usage(of:))))
    }

    // MARK: Own keys, pure

    func testTheMediaKeysAreTheFactoryConsumerKeysOfG2AndG4() {
        let media = OwnKeys.media(sources: GKeySources.derive(from: desc))
        XCTAssertEqual(media["g2"], KeyChord(page: 12, usage: 0xEA)); XCTAssertEqual(media["g4"], KeyChord(page: 12, usage: 0xE9))
        XCTAssertEqual(media.count, 2)
        XCTAssertTrue(media.values.allSatisfy(\.isMedia))
        XCTAssertEqual(UnownedKeyForwarder.chord(forUsage: 0xE1), KeyChord.modifiersOnly(.shift))
        XCTAssertEqual(UnownedKeyForwarder.chord(forUsage: 0xE5), KeyChord.modifiersOnly(.shift), "left and right are not told apart")
        XCTAssertEqual(UnownedKeyForwarder.chord(forUsage: 0x04), KeyChord.key(0x04))
        XCTAssertNil(UnownedKeyForwarder.chord(forUsage: 0x01)); XCTAssertNil(UnownedKeyForwarder.chord(forUsage: 0xFF))
    }
}
