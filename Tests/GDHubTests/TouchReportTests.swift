import XCTest
import IOKit
@testable import GDHub

/// O7c of docs/plans/omega-plan.md (mockup D v3): the touchpad the receiver's keyboard interface reports with SCUF's "Mobile Settings" on. The layout
/// is the description's data and decodes from it; a descriptor that is not the pinned one decodes no touch; report 0x02 says one finger, two or none and
/// the pad's own click; the click's half is decided by finger 1's X at the down edge; the DualSense's touch bytes are written as Sony lays them out, on
/// change only, and dropped for the Xbox identity. Synthetic reports in the layout of docs/protocol/omega-receiver.md; nothing is read from a device.
final class TouchReportTests: XCTestCase {
    private let keyboardHex = "scuf-omega/captures/desc_pc_if1_keyboard.hex"
    private var omega: DeviceDescription { DeviceRegistry.all.first { $0.id == "omega" }! }
    private var layout: TouchLayout { omega.touchLayout! }

    /// A report 0x02 as the receiver sends it: finger flags (confidence + tip + contact id), X and Y little-endian, the absent finger as
    /// `18 ff 0f ff 0f`, the scan-time counter, the contact count and the click.
    static func report(_ f1: (x: Int, y: Int)? = nil, _ f2: (x: Int, y: Int)? = nil, click: Bool = false, id1: Int = 2, id2: Int = 3,
                       scan: UInt16 = 0) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 15)
        b[0] = 2
        func put(_ at: Int, _ f: (x: Int, y: Int)?, _ id: Int) {
            if let f {
                b[at] = UInt8(0x03 | (id << 2))
                b[at + 1] = UInt8(f.x & 0xFF); b[at + 2] = UInt8(f.x >> 8); b[at + 3] = UInt8(f.y & 0xFF); b[at + 4] = UInt8(f.y >> 8)
            } else {
                b[at] = 0x18; b[at + 1] = 0xFF; b[at + 2] = 0x0F; b[at + 3] = 0xFF; b[at + 4] = 0x0F
            }
        }
        put(1, f1, id1); put(6, f2, id2)
        b[11] = UInt8(scan & 0xFF); b[12] = UInt8(scan >> 8)
        b[13] = UInt8((f1 == nil ? 0 : 1) + (f2 == nil ? 0 : 1))
        b[14] = click ? 1 : 0
        return b
    }

    // MARK: The layout is data

    func testTheLayoutDecodesFromTheDescription() throws {
        let t = try XCTUnwrap(omega.touchLayout)
        XCTAssertNil(t.problem)
        XCTAssertNil(omega.problem, "the Omega's description is valid with its touchpad")
        XCTAssertEqual(t.reportID, 2); XCTAssertEqual(t.length, 15)
        XCTAssertEqual(t.fingers, [.init(flags: 1, x: 2, y: 4), .init(flags: 6, x: 7, y: 9)])
        XCTAssertEqual(t.activeBits, [0, 1]); XCTAssertEqual(t.contactShift, 2); XCTAssertEqual(t.contactBits, 3)
        XCTAssertEqual(t.maxX, 1919); XCTAssertEqual(t.maxY, 1079, "the DualSense's own ranges")
        XCTAssertEqual(t.click.byte, 14); XCTAssertEqual(t.click.bit, 0); XCTAssertEqual(t.click.output, "touchpad")
        XCTAssertEqual(t.halfControls, ["touchpad_left", "touchpad_right"])
        XCTAssertEqual(t.click.halves.map(\.word), ["left", "right"])
        XCTAssertEqual(t.ignore, [11, 12, 13], "the scan-time counter and the contact count")
        XCTAssertEqual(t.setting, "Mobile Settings")
        XCTAssertEqual(t.significantBytes, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 14], "every finger's flags and position and the click; never the scan time")
        // It sits under the key list's pinned descriptor, in the same file.
        XCTAssertEqual(omega.engineRead?.keyList.touch, t)
        XCTAssertTrue(omega.engineRead!.keyList.descriptorSHA256.hasPrefix("025aa60f"))
    }

    func testTheHalvesAreFrameButtonsAfterTheLearnableGroupsAndStartWithDefaultsOfTheirOwn() {
        XCTAssertEqual(omega.frameGroups.count, 6, "the paddles and side buttons; the G-keys' groups (O7n) take no button here")
        XCTAssertEqual(omega.touchButtons, ["touchpad_left": 26, "touchpad_right": 27], "after the six groups' buttons 20 to 25")
        XCTAssertEqual(omega.ownDefaultOutputs, ["touchpad_left": .pad(.touchpad), "touchpad_right": .pad(.touchpad)])
        let plan = LearnedKeyPlan(groups: omega.frameGroups, keys: LearnedKeys().assigning(0x68, to: omega.learnableGroups[0], in: omega.learnableGroups))
        let own = omega.ownButtons(plan: plan)
        XCTAssertEqual(own["paddle_outer_left"], 20); XCTAssertEqual(own["touchpad_left"], 26); XCTAssertEqual(own["touchpad_right"], 27)
        XCTAssertEqual(omega.ownExtraControls, ["touchpad_left", "touchpad_right"])
        XCTAssertEqual(DeviceRegistry.envision.touchButtons, [:]); XCTAssertEqual(DeviceRegistry.envision.ownDefaultOutputs, [:])
        XCTAssertEqual(DeviceRegistry.envision.ownExtraControls, [])
    }

    func testABadLayoutMakesTheDescriptionInvalid() {
        func bad(_ change: (inout TouchLayout) -> Void) -> String? {
            var d = omega
            var read = d.engineRead!
            change(&read.keyList.touch!)
            d.engineRead = read
            return d.problem
        }
        XCTAssertNotNil(bad { $0.fingers = [] })
        XCTAssertNotNil(bad { $0.fingers[1].y = 14 }, "a field past the end of the report")
        XCTAssertNotNil(bad { $0.click.output = "no-such-output" })
        XCTAssertNotNil(bad { $0.click.halves = [] })
        XCTAssertNotNil(bad { $0.click.halves[1].control = "touchpad_left" }, "a half named twice")
        XCTAssertNotNil(bad { $0.maxX = 0 })
        XCTAssertNotNil(bad { $0.click.halves[0].control = "paddle_outer_left" }, "also a learnable control")
        XCTAssertNil(bad { _ in })
    }

    // MARK: A descriptor that is not the pinned one decodes no touch

    private func descriptorData() -> Data {
        let hex = ListenFixtures.descriptorHex(keyboardHex)
        var data = Data()
        var i = hex.startIndex
        while i < hex.endIndex { let j = hex.index(i, offsetBy: 2); data.append(UInt8(hex[i..<j], radix: 16)!); i = j }
        return data
    }

    private func config(_ touch: TouchLayout?) -> KeyListReader.Config {
        let read = omega.engineRead!
        return KeyListReader.Config(vendorId: 0x1b1c, productId: 0x3a2a, usagePage: read.keyList.usagePage, usage: read.keyList.usage,
                                    keyListReportID: read.keyList.reportID, descriptorSHA256: read.keyList.descriptorSHA256,
                                    sources: GKeySources.derive(from: omega), touch: touch)
    }

    func testThePinnedDescriptorDecodesTouchAndAnyOtherDoesNot() {
        let data = descriptorData()
        XCTAssertEqual(KeyListReader.sha256Hex(data), omega.engineRead?.keyList.descriptorSHA256)
        XCTAssertEqual(KeyListReader.touchLayout(forDescriptor: data, config: config(layout)), layout)
        var other = data
        other[other.count - 2] ^= 0x01
        XCTAssertNil(KeyListReader.touchLayout(forDescriptor: other, config: config(layout)), "one byte different: not the described layout, no touch")
        XCTAssertNil(KeyListReader.touchLayout(forDescriptor: Data(), config: config(layout)))
        XCTAssertNil(KeyListReader.touchLayout(forDescriptor: data, config: config(nil)), "a description without a touchpad reads none")
        var elsewhere = layout
        elsewhere.reportID = 9
        XCTAssertNil(KeyListReader.touchLayout(forDescriptor: data, config: config(elsewhere)), "the descriptor has no report 9")
    }

    func testTheRealDescriptorsReport2IsTheLayoutTheDescriptionDescribes() throws {
        let d = ListenFixtures.descriptor(keyboardHex)
        let r = try XCTUnwrap(d.layout(forReport: 2))
        XCTAssertEqual(r.byteCount, layout.length)
        // Finger 1's X and Y are the 16-bit fields at the bytes the layout says; the click is the one-bit button at byte 14.
        let sixteen = r.fields.filter { $0.bitSize == 16 }.map { $0.bitOffset / 8 }
        XCTAssertTrue(sixteen.contains(layout.fingers[0].x) && sixteen.contains(layout.fingers[0].y))
        XCTAssertTrue(sixteen.contains(layout.fingers[1].x) && sixteen.contains(layout.fingers[1].y))
        XCTAssertTrue(r.fields.contains { $0.bitOffset == layout.click.byte * 8 + layout.click.bit && $0.usagePage == 9 })
        XCTAssertTrue(r.fields.contains { $0.usagePage == 0x0D && $0.bitSize == 1 && $0.bitOffset <= layout.fingers[0].flags * 8 + 1
                                          && layout.fingers[0].flags * 8 + 1 < $0.bitOffset + $0.bitLength }, "the confidence and tip bits of finger 1's flags")
    }

    // MARK: Report 0x02

    func testNoFingerOneFingerTwoFingers() throws {
        let none = try XCTUnwrap(layout.sample(Self.report()))
        XCTAssertFalse(none.anyDown); XCTAssertFalse(none.click)
        XCTAssertEqual(layout.padTouch(none), .none)
        let one = try XCTUnwrap(layout.sample(Self.report((784, 540))))
        XCTAssertEqual(one.first, TouchFinger(down: true, id: 2, x: 784, y: 540))
        XCTAssertFalse(one.second.down); XCTAssertFalse(one.click)
        let two = try XCTUnwrap(layout.sample(Self.report((100, 1079), (1919, 0), id1: 4, id2: 5)))
        XCTAssertEqual(two.first, TouchFinger(down: true, id: 4, x: 100, y: 1079))
        XCTAssertEqual(two.second, TouchFinger(down: true, id: 5, x: 1919, y: 0))
        // The finger with only the confidence bit, or only the tip, is not on the pad.
        var b = Self.report((50, 60)); b[1] = 0x01
        XCTAssertFalse(try XCTUnwrap(layout.sample(b)).first.down)
        b[1] = 0x02
        XCTAssertFalse(try XCTUnwrap(layout.sample(b)).first.down)
    }

    func testTheClickIsItsOwnBitAndAShortOrForeignReportIsNotDecoded() throws {
        XCTAssertTrue(try XCTUnwrap(layout.sample(Self.report((10, 10), click: true))).click)
        XCTAssertFalse(try XCTUnwrap(layout.sample(Self.report((10, 10)))).click)
        XCTAssertNil(layout.sample(Array(Self.report().prefix(14))), "shorter than the layout")
        var other = Self.report(); other[0] = 1
        XCTAssertNil(layout.sample(other), "not report 2")
    }

    func testTheScanTimeAndTheContactCountNeverChangeWhatASampleSays() throws {
        let a = Self.report((300, 400), scan: 100), b = Self.report((300, 400), scan: 9999)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(layout.sample(a), layout.sample(b))
        let significant = layout.significantBytes
        XCTAssertTrue(significant.allSatisfy { a[$0] == b[$0] }, "the reader compares only the bytes that matter: the scan time is none of them")
        var c = a; c[13] = 2
        XCTAssertTrue(significant.allSatisfy { a[$0] == c[$0] })
        let moved = Self.report((301, 400), scan: 100)
        XCTAssertTrue(significant.contains { a[$0] != moved[$0] }, "a finger that moved is seen")
        let clicked = Self.report((300, 400), click: true, scan: 100)
        XCTAssertTrue(significant.contains { a[$0] != clicked[$0] }, "so is the click")
    }

    func testThePadsTouchFieldsAreTheFingersInsideTheRanges() throws {
        let s = try XCTUnwrap(layout.sample(Self.report((1919, 1079), (0, 0), id1: 6, id2: 7)))
        XCTAssertEqual(layout.padTouch(s), PadTouch(first: PadTouchPoint(id: 6, x: 1919, y: 1079), second: PadTouchPoint(id: 7, x: 0, y: 0)))
        var wild = s; wild.first.x = 4000; wild.first.y = -5
        XCTAssertEqual(layout.padTouch(wild).first, PadTouchPoint(id: 6, x: 1919, y: 0), "kept inside the DualSense's ranges")
        XCTAssertEqual(layout.padTouch(.idle), .none)
    }

    // MARK: The click's half

    func testTheHalfIsToldByXAtTheDownEdgeLeftBelowTheMiddle() {
        XCTAssertEqual(layout.half(ofX: 0), 0); XCTAssertEqual(layout.half(ofX: 959), 0)
        XCTAssertEqual(layout.half(ofX: 960), 1, "the middle of 0...1919 is 960"); XCTAssertEqual(layout.half(ofX: 1919), 1)
        XCTAssertEqual(layout.half(ofX: -50), 0); XCTAssertEqual(layout.half(ofX: 5000), 1)
    }

    func testTheReleaseLetsGoOfTheHalfThatWasPressedEvenAfterTheFingerSlidAcross() throws {
        var t = TouchClickTracker()
        func step(_ r: [UInt8]) -> TouchClickTracker.Change { t.step(layout.sample(r)!, layout: layout) }
        XCTAssertEqual(step(Self.report((300, 500))), .none, "touching is not clicking")
        XCTAssertEqual(step(Self.report((300, 500), click: true)), .down(half: 0))
        XCTAssertEqual(t.half, 0)
        XCTAssertEqual(step(Self.report((1700, 500), click: true)), .none, "the finger slid across while the pad is down: still the left half")
        XCTAssertEqual(step(Self.report((1700, 500))), .up(half: 0), "the left half is let go of, not the right")
        XCTAssertNil(t.half)
        XCTAssertEqual(step(Self.report((1700, 500), click: true)), .down(half: 1))
        XCTAssertEqual(step(Self.report((100, 500))), .up(half: 1))
        // A click with no finger on the pad uses the last place a finger was seen at (the right half here), not the 0x0FFF an absent finger reads.
        XCTAssertEqual(step(Self.report((1700, 500))), .none)
        XCTAssertEqual(step(Self.report(nil, nil, click: true)), .down(half: 1))
        _ = step(Self.report())
        // With finger 1 off the pad, finger 2 is the one that clicks.
        XCTAssertEqual(step(Self.report(nil, (100, 500), click: true)), .down(half: 0))
        _ = step(Self.report())
        var tracker = TouchClickTracker()
        XCTAssertEqual(tracker.step(layout.sample(Self.report((959, 0), click: true))!, layout: layout), .down(half: 0))
        tracker.reset()
        XCTAssertNil(tracker.half)
        XCTAssertEqual(tracker.step(layout.sample(Self.report((960, 0), click: true))!, layout: layout), .down(half: 1))
    }

    // MARK: The DualSense's bytes

    private func ds(_ s: PadState) -> [UInt8] { PadReportBuilders.dualSenseUSB(s)[0].bytes }

    func testTheDualSenseTouchPointsAreWrittenAsSonyLaysThemOut() {
        var s = PadState()
        s.touch = PadTouch(first: PadTouchPoint(id: 5, x: 0x0784, y: 0x021C), second: nil)
        let r = ds(s)
        XCTAssertEqual(r.count, 64)
        XCTAssertEqual(Array(r[33...36]), [0x05, 0x84, 0xC7, 0x21], "contact 5 (bit 7 clear: touching), x low, x high nibble with y's low nibble above, y high byte")
        XCTAssertEqual(r[37], 0x80, "the second slot has no finger")
        XCTAssertEqual(Array(r[38...40]), [0, 0, 0])
        // x = 0x784 = 1924 would be out of range, but the field is 12 bits: the builder only packs. y = 0x21C = 540.
        s.touch = PadTouch(first: PadTouchPoint(id: 0x7F, x: 1919, y: 1079), second: PadTouchPoint(id: 1, x: 0, y: 0))
        let two = ds(s)
        XCTAssertEqual(Array(two[33...36]), [0x7F, 0x7F, 0x07 | 0x70, 0x43], "1919 = 0x77F, 1079 = 0x437")
        XCTAssertEqual(Array(two[37...40]), [0x01, 0, 0, 0])
        XCTAssertEqual(ds(.neutral)[33], 0x80); XCTAssertEqual(ds(.neutral)[37], 0x80)
        // Everything else in the report is as it was.
        var plain = two; plain[33...40] = ds(.neutral)[33...40]
        XCTAssertEqual(plain, ds(.neutral))
    }

    func testTheTouchpadClickIsBit1OfByte10AndTheXboxPadShowsItAsView() {
        XCTAssertEqual(ds(PadState(buttons: .touchpad))[10], 0x02)
        XCTAssertEqual(ds(PadState(buttons: [.touchpad, .guide]))[10], 0x03)
        XCTAssertEqual(ds(PadState(buttons: .touchpad))[9], 0, "not Create")
        let xbox = PadReportBuilders.xboxBT16(PadState(buttons: .touchpad))
        XCTAssertEqual(xbox, PadReportBuilders.xboxBT16(PadState(buttons: .view)), "the Xbox pad has no touchpad: its nearest button is View")
        var withTouch = PadState(); withTouch.touch = PadTouch(first: PadTouchPoint(id: 1, x: 5, y: 5), second: nil)
        XCTAssertEqual(PadReportBuilders.xboxBT16(withTouch), PadReportBuilders.xboxBT16(.neutral), "touch is dropped by the Xbox pad")
    }

    func testTheTouchpadOutputIsIdentityNeutralAndNamedForThePlayStationPadOnly() {
        XCTAssertEqual(PadOutput.touchpad.rawValue, "touchpad")
        XCTAssertEqual(ControlOutput(string: "touchpad"), .pad(.touchpad))
        XCTAssertEqual(ControlOutput.pad(.touchpad).string, "touchpad", "profiles keep the neutral id")
        XCTAssertEqual(PassthroughPadMapper.buttons(of: .touchpad), .touchpad)
        XCTAssertEqual(PadButtonNames.playStation.menu(.touchpad), "Touchpad click")
        XCTAssertEqual(PadButtonNames.playStation.short(.touchpad), "▭")
        XCTAssertTrue(PadButtonNames.playStation.offers(.touchpad))
        XCTAssertFalse(PadButtonNames.xbox.offers(.touchpad), "the Envision's menu never offers it")
        for o in PadOutput.allCases where o != .touchpad { XCTAssertTrue(PadButtonNames.xbox.offers(o)) }
        XCTAssertTrue(PadIdentity.dualSenseUSB.supportsTouch)
        XCTAssertFalse(PadIdentity.xboxBT16_02E0.supportsTouch); XCTAssertFalse(PadIdentity.xboxBT16.supportsTouch)
        XCTAssertEqual(PadIdentity.default.id, "xbox-bt16-02e0", "unchanged")
        XCTAssertEqual(omega.padButtonNames, PadButtonNames.playStation)
    }

    func testTheMapperSendsTheClickWhereTheMappingSaysAndCarriesTheFingers() {
        var m = ControlMapping.default
        m.ownButtons = omega.ownButtons(plan: .none)
        m.extraControlIDs = omega.ownExtraControls
        m.ownDefaults = omega.ownDefaultOutputs
        var f = GamepadFrame()
        f.touch = PadTouch(first: PadTouchPoint(id: 2, x: 10, y: 20), second: nil)
        let none = PassthroughPadMapper.padState(f, m)
        XCTAssertTrue(none.buttons.isEmpty)
        XCTAssertEqual(none.touch, f.touch)
        f.buttons = 1 << 25
        XCTAssertEqual(PassthroughPadMapper.padState(f, m).buttons, .touchpad, "as the controller sends it: the pad's touchpad click")
        m.outputs["touchpad_left"] = .pad(.x)
        XCTAssertEqual(PassthroughPadMapper.padState(f, m).buttons, .x, "mapped: the pick, not the click")
        f.buttons = 1 << 26
        XCTAssertEqual(PassthroughPadMapper.padState(f, m).buttons, .touchpad, "the right half still sends it")
        m.outputs["touchpad_right"] = .nothing
        XCTAssertTrue(PassthroughPadMapper.padState(f, m).buttons.isEmpty)
    }

    // MARK: The sink

    private final class Env {
        let queue = DispatchQueue(label: "test.touch")
        let env = ManualScheduler()
        lazy var transport = FakeTransport(env: env)
        var defaults: UserDefaults
        let suite = "gdhub.tests.touch.\(UUID().uuidString)"
        init() { defaults = UserDefaults(suiteName: suite)! }
        func sink(_ identity: PadIdentity) -> VirtualPadSink {
            let s = VirtualPadSink(queue: queue, transport: transport, clock: { [env] in env.now }, scheduler: env, config: .init(), defaults: defaults,
                                   duplicateCheck: { _ in nil })
            queue.sync { s.transportConnected(); s.publish(identity, persist: false) }
            transport.clear()
            return s
        }
    }

    func testTheDualSenseSinkPostsTheFingersOnChangeOnlyAndLetsGoOnNeutral() {
        let e = Env()
        defer { e.defaults.removePersistentDomain(forName: e.suite) }
        let sink = e.sink(.dualSenseUSB)
        var s = PadState()
        s.touch = PadTouch(first: PadTouchPoint(id: 3, x: 800, y: 500), second: nil)
        e.queue.sync { sink.submit(state: s); e.env.advance(by: 20) }
        XCTAssertEqual(e.queue.sync { sink.stats.posts }, 1, "one change post (the keep-alive repeats it between)")
        XCTAssertEqual(Array(e.transport.posts[0][33...36]), [0x03, 0x20, 0x43, 0x1F], "contact 3, x 800 = 0x320, y 500 = 0x1F4")
        e.transport.clear()
        e.queue.sync { sink.submit(state: s); e.env.advance(by: 20) }
        XCTAssertEqual(e.queue.sync { sink.stats.posts }, 1, "the same fingers again changes nothing")
        s.touch = PadTouch(first: PadTouchPoint(id: 3, x: 810, y: 500), second: nil)
        e.queue.sync { sink.submit(state: s); e.env.advance(by: 20) }
        XCTAssertEqual(e.queue.sync { sink.stats.posts }, 2, "a finger that moved is a change")
        e.transport.clear()
        e.queue.sync { sink.neutral(force: false) }
        XCTAssertEqual(e.transport.calls.map(\.call).filter { $0 == .neutral }.count, 1, "the neutral lets the fingers go with everything else")
        XCTAssertEqual(PadIdentity.dualSenseUSB.reports(for: .neutral)[0].bytes[33], 0x80)
    }

    func testTheXboxSinkDropsTheFingersAndPostsNothingForThem() {
        let e = Env()
        defer { e.defaults.removePersistentDomain(forName: e.suite) }
        let sink = e.sink(.xboxBT16_02E0)
        var s = PadState()
        s.touch = PadTouch(first: PadTouchPoint(id: 3, x: 800, y: 500), second: PadTouchPoint(id: 4, x: 10, y: 10))
        e.queue.sync { sink.submit(state: s); e.env.advance(by: 20) }
        XCTAssertEqual(e.queue.sync { sink.stats.posts }, 0, "a pad without a touchpad has nothing to say about a finger")
        s.buttons = .touchpad
        e.queue.sync { sink.submit(state: s); e.env.advance(by: 20) }
        XCTAssertEqual(e.transport.posts.first?[14], 0x40, "the click shows as View")
        // Through the frame path as well.
        var f = GamepadFrame(); f.touch = s.touch
        e.queue.sync { sink.handle(frame: f, mapping: .default) }
        e.transport.clear()
        let before = e.queue.sync { sink.stats.posts }
        e.queue.sync { sink.handle(frame: f, mapping: .default); e.env.advance(by: 20) }
        XCTAssertEqual(e.queue.sync { sink.stats.posts }, before)
    }
}
