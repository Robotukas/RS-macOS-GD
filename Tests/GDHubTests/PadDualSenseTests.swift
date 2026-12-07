import XCTest
@testable import GDHub

/// PS1 of docs/plans/ps-pad-identity-plan.md: the DualSense identity (D1), its report (D2) and its decoder (D4).
final class PadDualSenseTests: XCTestCase {
    private let id = PadIdentity.dualSenseUSB
    private func r(_ s: PadState) -> [UInt8] { PadReportBuilders.dualSenseUSB(s)[0].bytes }

    // MARK: D1, the identity

    func testTheIdentityIsADualSenseOverUSBAndNeverTheDefault() {
        XCTAssertEqual(id.id, "dualsense-usb")
        XCTAssertEqual([id.vendorID, id.productID, id.versionNumber], [0x054C, 0x0CE6, 0x0100])
        XCTAssertEqual(id.transport, "USB")
        XCTAssertEqual(id.manufacturer, "Sony Interactive Entertainment")
        XCTAssertEqual(id.product, "DualSense Wireless Controller")
        XCTAssertEqual(id.serialNumber, PadIdentity.serial)
        XCTAssertEqual(id.reportIntervalUs, 4000)
        XCTAssertEqual(id.locationID, PadIdentity.xboxBT16_02E0.locationID, "like the Xbox ones")
        XCTAssertTrue(PadIdentity.all.contains(id))
        XCTAssertEqual(PadIdentity.named("dualsense-usb"), id)
        XCTAssertEqual(PadIdentity.default.id, "xbox-bt16-02e0", "the default and the generated defaults header depend on it")
        XCTAssertNotEqual(PadIdentity.default, id)
    }

    func testTheDescriptorIsSonys273BytesWithOneInputOf64BytesAndTheSpecFitsTheDriversLimits() throws {
        XCTAssertEqual(id.descriptor.count, 273)
        XCTAssertEqual(Array(id.descriptor.prefix(8)), [0x05, 0x01, 0x09, 0x05, 0xA1, 0x01, 0x85, 0x01])
        XCTAssertEqual(id.descriptor.last, 0xC0)
        let inputs = try HIDReportSizer.inputs(id.descriptor)
        XCTAssertEqual(inputs, [HIDReportSizer.ReportSize(0x01, 64)], "exactly one input, 0x01, 64 bytes")
        let all = try HIDReportSizer.parse(id.descriptor)
        XCTAssertEqual(all.outputs, [HIDReportSizer.ReportSize(0x02, 48)])
        let spec = try id.spec()
        let bytes = try spec.encoded()
        XCTAssertLessThanOrEqual(spec.descriptor.count, DextProtocol.Limit.maxDescriptor)
        XCTAssertLessThanOrEqual(inputs.count, DextProtocol.Limit.maxInputReports)
        XCTAssertLessThanOrEqual(inputs[0].length, DextProtocol.Limit.maxReport)
        XCTAssertEqual(spec.neutralReports, [PadReportBuilders.dualSenseUSB(.neutral)[0].bytes])
        XCTAssertEqual(spec.transport, "USB")
        XCTAssertFalse(bytes.isEmpty)
    }

    func testTheDescriptorSourceNoteIsOneLineAndNoAnnotatedDumpIsCommitted() throws {
        let text = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Output/VirtualPad/PadDescriptors.swift"), encoding: .utf8)
        XCTAssertTrue(text.contains("nondebug/dualsense"))
        XCTAssertFalse(text.contains("Usage Page (Generic Desktop Ctrls)"), "the bytes only, not the annotated dump")
    }

    func testTheXboxIdentitiesAreUnchanged() throws {
        for x in [PadIdentity.xboxBT16_02E0, .xboxBT16] {
            XCTAssertEqual(x.transport, "Bluetooth Low Energy")
            XCTAssertNil(x.keepAlive); XCTAssertNil(x.stamping)
            XCTAssertFalse(x.fallsBackToDefault)
            XCTAssertTrue(x.inDriverMenu)
            XCTAssertEqual(x.descriptor.count, 285)
        }
        XCTAssertEqual(try PadIdentity.default.spec().encoded().count, 559, "the 559-byte spec the generated defaults pin")
    }

    func testTheKeepAliveAndTheStampingAreDataOfTheIdentity() {
        XCTAssertEqual(id.keepAlive, PadKeepAlive(reportID: 1, silenceNs: 8_000_000))
        XCTAssertEqual(id.stamping?.sequenceOffset, 7)
        XCTAssertEqual(id.stamping?.timestampOffsets, [12, 28])
        XCTAssertTrue(id.fallsBackToDefault)
        XCTAssertFalse(id.inDriverMenu, "left out of the in-app Driver menu until PS5")
    }

    func testTheDriverMenuListsOnlyIdentitiesMarkedForIt() throws {
        let text = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/UI/DriverCommands.swift"), encoding: .utf8)
        XCTAssertTrue(text.contains("PadIdentity.all.filter(\\.inDriverMenu)"))
        XCTAssertEqual(PadIdentity.all.filter(\.inDriverMenu).map(\.id), ["xbox-bt16-02e0", "xbox-bt16"])
    }

    // MARK: D2, the report

    func testNeutralBytes() {
        let n = r(.neutral)
        XCTAssertEqual(n.count, 64)
        var want = [UInt8](repeating: 0, count: 64)
        want[0] = 0x01
        want[1] = 0x80; want[2] = 0x80; want[3] = 0x80; want[4] = 0x80
        want[8] = 0x08                      // hat: none
        want[33] = 0x80; want[37] = 0x80    // no finger on the touchpad
        want[53] = 0x2A; want[54] = 0x08
        XCTAssertEqual(n, want)
        XCTAssertEqual(PadReportBuilders.dualSenseUSB(.neutral).map(\.id), [1])
    }

    func testEveryButtonBit() {
        func b(_ buttons: PadButtons) -> (b8: UInt8, b9: UInt8, b10: UInt8) { let x = r(PadState(buttons: buttons)); return (x[8], x[9], x[10]) }
        XCTAssertEqual(b(.x).b8, 0x18, "square, hat none"); XCTAssertEqual(b(.a).b8, 0x28, "cross")
        XCTAssertEqual(b(.b).b8, 0x48, "circle"); XCTAssertEqual(b(.y).b8, 0x88, "triangle")
        XCTAssertEqual(b(.lb).b9, 0x01); XCTAssertEqual(b(.rb).b9, 0x02)
        XCTAssertEqual(b(.view).b9, 0x10, "Create"); XCTAssertEqual(b(.menu).b9, 0x20, "Options")
        XCTAssertEqual(b(.ls).b9, 0x40, "L3"); XCTAssertEqual(b(.rs).b9, 0x80, "R3")
        XCTAssertEqual(b(.guide).b10, 0x01, "PS"); XCTAssertEqual(b(.guide).b8, 0x08)
        XCTAssertEqual(b([.a, .b, .x, .y]).b8, 0xF8)
        let all = r(PadState(buttons: [.a, .b, .x, .y, .lb, .rb, .view, .menu, .ls, .rs, .guide]))
        XCTAssertEqual(all[10] & 0x06, 0, "touchpad click and mute stay 0")
        XCTAssertEqual(r(PadState(buttons: .share)), r(.neutral), "Share has no place in the report")
    }

    func testTheSonyHatForEveryDirectionAndDiagonal() {
        func hat(_ b: PadButtons) -> UInt8 { r(PadState(buttons: b))[8] & 0x0F }
        XCTAssertEqual(hat([]), 8, "none is 8")
        XCTAssertEqual(hat(.dpadUp), 0); XCTAssertEqual(hat([.dpadUp, .dpadRight]), 1)
        XCTAssertEqual(hat(.dpadRight), 2); XCTAssertEqual(hat([.dpadDown, .dpadRight]), 3)
        XCTAssertEqual(hat(.dpadDown), 4); XCTAssertEqual(hat([.dpadDown, .dpadLeft]), 5)
        XCTAssertEqual(hat(.dpadLeft), 6); XCTAssertEqual(hat([.dpadUp, .dpadLeft]), 7)
        XCTAssertEqual(hat([.dpadUp, .dpadDown]), 8, "opposite directions cancel")
        XCTAssertEqual(r(PadState(buttons: [.dpadLeft, .a]))[8], 0x26)
    }

    func testSticksCentreEndsAndYIsNegated() {
        XCTAssertEqual(Array(r(.neutral)[1...4]), [0x80, 0x80, 0x80, 0x80])
        XCTAssertEqual(Array(r(PadState(lx: -1, rx: 1))[1...4]), [0x00, 0x80, 0xFF, 0x80])
        XCTAssertEqual(Array(r(PadState(ly: 1, ry: -1))[1...4]), [0x80, 0x00, 0x80, 0xFF], "up is a small number")
        XCTAssertEqual(Array(r(PadState(ly: -1, ry: 1))[1...4]), [0x80, 0xFF, 0x80, 0x00], "down is a large number")
        XCTAssertEqual(r(PadState(lx: 9))[1], 0xFF, "clamped")
        XCTAssertEqual(r(PadState(lx: 0.5))[1], 0xBF, "1.5 × 127.5 = 191.25")
    }

    func testTriggerBytesAndTheirDigitalBitsMoveTogether() {
        XCTAssertEqual(r(PadState(lt: 1))[5], 0xFF); XCTAssertEqual(r(PadState(rt: 1))[6], 0xFF)
        XCTAssertEqual(r(PadState(lt: 0.5))[5], 128, "round(0.5 × 255)")
        XCTAssertEqual(r(PadState(lt: 1))[9] & 0x0C, 0x04, "L2 digital only")
        XCTAssertEqual(r(PadState(rt: 1))[9] & 0x0C, 0x08, "R2 digital only")
        XCTAssertEqual(r(PadState(lt: 0.001, rt: 0))[5], 0, "round(0.255) is 0")
        XCTAssertEqual(r(PadState(lt: 0.001))[9] & 0x04, 0, "the digital bit is exactly when the byte is above 0")
        XCTAssertEqual(r(PadState(lt: 0.004))[5], 1)
        XCTAssertEqual(r(PadState(lt: 0.004))[9] & 0x04, 0x04)
        XCTAssertEqual(r(.neutral)[9] & 0x0C, 0)
    }

    func testTheStampedAndMotionBytesStayZero() {
        for s in [PadState.neutral, PadState(buttons: [.a, .dpadUp], lx: 1, ly: -1, lt: 1, rt: 1)] {
            let b = r(s)
            for i in [7, 11] + Array(12...15) + Array(28...31) + Array(16...27) + Array(55...63) { XCTAssertEqual(b[i], 0, "byte \(i)") }
        }
    }

    // MARK: D4, the decoder

    private let dec = DualSenseReportDecoder()
    private func decode(_ s: PadState) -> PadDecodedState {
        var d = PadDecodedState.neutral
        dec.apply(reportID: 1, bytes: r(s), to: &d)
        return d
    }

    func testTheDecoderReadsWhatTheBuilderWrote() {
        XCTAssertEqual(decode(.neutral), .neutral)
        let s = PadState(buttons: [.a, .b, .x, .y, .lb, .rb, .view, .menu, .ls, .rs, .guide, .dpadLeft], lx: -1, ly: 1, rx: 1, ry: -1, lt: 1, rt: 0.5)
        let d = decode(s)
        XCTAssertEqual(d.buttons, [.a, .b, .x, .y, .lb, .rb, .view, .menu, .ls, .rs])
        XCTAssertTrue(d.guide)
        XCTAssertEqual(d.hat, 7, "W in PadDecodedState's numbering")
        XCTAssertEqual([d.lx, d.ly, d.rx, d.ry], [-1, 1, 1, -1])
        XCTAssertEqual(d.lt, 1); XCTAssertEqual(d.rt, 128.0 / 255, accuracy: 1e-9)
    }

    func testTheDecoderConvertsTheSonyHatForEveryDirection() {
        let dirs: [(PadButtons, UInt8)] = [([], 0), (.dpadUp, 1), ([.dpadUp, .dpadRight], 2), (.dpadRight, 3), ([.dpadDown, .dpadRight], 4),
                                           (.dpadDown, 5), ([.dpadDown, .dpadLeft], 6), (.dpadLeft, 7), ([.dpadUp, .dpadLeft], 8)]
        for (b, hat) in dirs { XCTAssertEqual(decode(PadState(buttons: b)).hat, hat, "\(b)") }
        var d = PadDecodedState.neutral
        var raw = r(.neutral); raw[8] = 0x0F
        dec.apply(reportID: 1, bytes: raw, to: &d)
        XCTAssertEqual(d.hat, 0, "any value above 7 is none")
    }

    func testTheDecoderIgnoresTheStampedBytesSoAKeepAliveChangesNothing() {
        var d = PadDecodedState.neutral
        let first = r(PadState(buttons: .a))
        XCTAssertTrue(dec.apply(reportID: 1, bytes: first, to: &d))
        var stamped = first
        stamped[7] = 9
        for i in [12, 13, 14, 15, 28, 29, 30, 31] { stamped[i] = 0x77 }
        XCTAssertFalse(dec.apply(reportID: 1, bytes: stamped, to: &d), "a repeat with other stamps is not a change")
        XCTAssertTrue(dec.countsOnlyChanges)
        XCTAssertFalse(PadReportDecoder.xboxBT16.countsOnlyChanges)
    }

    func testTheDecoderRefusesWhatIsNotItsReport() {
        var d = PadDecodedState.neutral
        XCTAssertFalse(dec.apply(reportID: 2, bytes: r(.neutral), to: &d))
        XCTAssertFalse(dec.apply(reportID: 1, bytes: Array(r(PadState(buttons: .a)).prefix(63)), to: &d), "shorter than 64")
        var wrong = r(PadState(buttons: .a)); wrong[0] = 2
        XCTAssertFalse(dec.apply(reportID: 1, bytes: wrong, to: &d))
        XCTAssertEqual(d, .neutral)
        XCTAssertEqual(dec.seedReports.map(\.id), [1]); XCTAssertEqual(dec.seedReports.map(\.length), [64])
    }

    func testDecodersFollowTheIdentityNotTheSavedKey() {
        XCTAssertTrue(PadDecoders.decoder(forIdentityID: "dualsense-usb") is DualSenseReportDecoder)
        XCTAssertTrue(PadDecoders.decoder(forIdentityID: "xbox-bt16-02e0") is PadReportDecoder)
        XCTAssertTrue(PadDecoders.decoder(forIdentityID: nil) is PadReportDecoder)
        XCTAssertTrue(PadDecoders.decoder(forIdentityID: "no-such-pad") is PadReportDecoder)
    }

    // MARK: The app follows the engine

    func testTheReaderFollowsTheEnginesIdentityAndNeverTheDefaultsKey() {
        let suite = "gdhub.tests.follow.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let follow = PadIdentityFollow()
        defaults.set("xbox-bt16", forKey: VirtualPadSink.identityKey)
        XCTAssertEqual(follow.current(defaults: defaults).id, "xbox-bt16", "in-app mode: the sink saves what it publishes")
        follow.engineSays(id: "dualsense-usb", note: nil)
        XCTAssertEqual(follow.current(defaults: defaults).id, "dualsense-usb", "engine mode: the engine's word")
        defaults.set("xbox-bt16", forKey: VirtualPadSink.identityKey)
        XCTAssertEqual(follow.current(defaults: defaults).id, "dualsense-usb", "a trial saves nothing; the key is not read")
        follow.engineSays(id: nil, note: "x")
        XCTAssertEqual(follow.current(defaults: defaults), PadIdentity.default)
        XCTAssertEqual(follow.note, "x")
        follow.engineGone()
        XCTAssertEqual(follow.current(defaults: defaults).id, "xbox-bt16")
    }

    func testTheReaderKeepsOnlyReportsThatChangedTheDecodedState() {
        let reader = VirtualPadReader(capacity: 64, decoder: DualSenseReportDecoder())
        func stamp(_ b: [UInt8], _ n: UInt8) -> [UInt8] { var x = b; x[7] = n; x[12] = n; return x }
        let held = r(PadState(buttons: .a))
        reader.record(id: 1, bytes: r(.neutral), tNs: 1)
        for i in 0..<50 { reader.record(id: 1, bytes: stamp(r(.neutral), UInt8(i)), tNs: UInt64(2 + i)) }
        reader.record(id: 1, bytes: held, tNs: 100)
        for i in 0..<50 { reader.record(id: 1, bytes: stamp(held, UInt8(i)), tNs: UInt64(101 + i)) }
        let d = reader.drain(after: 0)
        XCTAssertEqual(d.reports.count, 2, "the first report and the press; fifty keep-alives each did not fill the ring")
        XCTAssertFalse(d.lost)
        XCTAssertEqual(reader.heldSnapshot().state?.buttons, [.a])
        XCTAssertEqual(reader.heldSnapshot().seq, 2)
    }

    func testTheJudgeCountsAReportOnlyWhenItsDecodedStateChanged() {
        // 5 reports in the window: a press, three keep-alives of it, a release. Only two of them change the state.
        let press = r(PadState(buttons: .a)), rel = r(.neutral)
        var reports: [DevJudge.TimedReport] = []
        func add(_ t: UInt64, _ b: [UInt8]) { reports.append(DevJudge.TimedReport(tNs: t, id: 1, bytes: b)) }
        add(1_000_000, press)
        for i in 1...3 { var k = press; k[7] = UInt8(i); add(1_000_000 + UInt64(i) * 8_000_000, k) }
        add(40_000_000, rel)
        var step = DevStep(id: "a", kind: .digital, controls: ["a"], title: "A")
        step.expect = DevExpect()
        let input = DevJudge.Input(step: step, expected: DevExpectedItems(), entryState: .neutral, reports: reports,
                                   windowStartNs: 0, windowEndNs: 50_000_000)
        let o = DevJudge.judge(input, decoder: DualSenseReportDecoder())
        XCTAssertEqual(o.metrics.padReports, 2)
        XCTAssertEqual(o.metrics.padChanged, 2)
        // The same reports through the Xbox decoder would be nonsense bytes: the judge takes the decoder it is given.
    }
}
