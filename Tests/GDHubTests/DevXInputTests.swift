import XCTest
@testable import GDHub

/// The Xbox-protocol packet of a USB interface read by a listening run (docs/protocol/developer-mode-files.md, "USB interfaces"): the published
/// layout as a table, what it classifies as a press, what it leaves as motion, and how the run core and the raw survey name the bits. Synthetic
/// packets; nothing is read from a device.
final class DevXInputTests: XCTestCase {
    private typealias F = ListenFixtures
    private let ms: UInt64 = 1_000_000

    private func makeRun(packet: Int = 20) -> DevListenRun {
        var r = DevListenRun()
        r.apply(.attached(F.xinputInterface(src: 1000, packet: packet)), tNs: 0)
        return r
    }

    private func names(_ got: DevListenRun.Ingested) -> [String] { got.presses.map(\.name) }

    // MARK: The table

    func testTheLayoutIsTheXboxPacket() throws {
        let d = HIDReportDescriptor.xinput(packetSize: 20)
        XCTAssertFalse(d.usesReportIDs)
        let l = try XCTUnwrap(d.layout(forReport: 0))
        XCTAssertEqual(l.byteCount, 20)
        XCTAssertEqual(d.firstDataByte, 0)
        // Byte 0 (message type) and 1 (length) are neither press nor analog; bytes 2 and 3 are all press; 4 to 13 are analog.
        XCTAssertEqual(l.pressMask.prefix(4), [0, 0, 0xff, 0xff])
        XCTAssertEqual(Array(l.analogMask[4..<14]), [UInt8](repeating: 0xff, count: 10))
        XCTAssertEqual(Array(l.pressMask[4..<14]), [UInt8](repeating: 0, count: 10))
        XCTAssertEqual(l.analogMask[0], 0)
        XCTAssertEqual(l.analogMask[1], 0)
        // Everything from byte 14 on is a press bit.
        XCTAssertEqual(Array(l.pressMask[14..<20]), [UInt8](repeating: 0xff, count: 6))
        XCTAssertEqual(Array(l.analogMask[14..<20]), [UInt8](repeating: 0, count: 6))
    }

    func testAShortPacketSizeStillCoversTheFixedPart() throws {
        let l = try XCTUnwrap(HIDReportDescriptor.xinput(packetSize: 8).layout(forReport: 0))
        XCTAssertEqual(l.byteCount, 14)
        XCTAssertEqual(l.pressMask.count, 14)
    }

    func testEveryButtonBitHasItsName() throws {
        let d = HIDReportDescriptor.xinput(packetSize: 20)
        let want = ["D-pad up", "D-pad down", "D-pad left", "D-pad right", "Start", "Back", "LS", "RS",
                    "LB", "RB", "Guide", "unused bit 3 of byte 3", "A", "B", "X", "Y"]
        for bit in 0..<16 {
            var new = [UInt8](repeating: 0, count: 20)
            new[2 + bit / 8] = UInt8(1 << (bit % 8))
            let c = try XCTUnwrap(d.pressChanges(reportID: 0, old: [UInt8](repeating: 0, count: 20), new: new).first, "bit \(bit)")
            XCTAssertEqual(c.name, want[bit], "bit \(bit)")
            XCTAssertEqual(c.byte, 2 + bit / 8)
            XCTAssertEqual(c.bit, bit % 8)
            XCTAssertTrue(c.down)
        }
    }

    // MARK: In the run

    func testAButtonIsAPressAndTheSticksAndTriggersAreMotion() {
        var r = makeRun()
        r.beginStep(learning: false)
        var a = r.report(src: 1000, id: 0, bytes: F.xinputPacket(), tNs: 4 * ms)
        XCTAssertTrue(a.presses.isEmpty)
        a = r.report(src: 1000, id: 0, bytes: F.xinputPacket(lt: 60, rt: 3, lx: 12_000, ly: -4_000), tNs: 8 * ms)
        XCTAssertTrue(a.presses.isEmpty, "a small trigger pull and the sticks are motion (a pull past half is a press, see DevListenTriggerTests)")
        XCTAssertTrue(a.motion)
        a = r.report(src: 1000, id: 0, bytes: F.xinputPacket(buttons: 0x1000, lt: 60), tNs: 12 * ms)
        XCTAssertEqual(names(a), ["A"])
        XCTAssertTrue(a.presses[0].down)
        XCTAssertEqual(a.presses[0].text, "byte 3 bit 4 (A) off → on")
        a = r.report(src: 1000, id: 0, bytes: F.xinputPacket(buttons: 0x1000 | 0x0001), tNs: 16 * ms)
        XCTAssertEqual(names(a), ["D-pad up"])
        a = r.report(src: 1000, id: 0, bytes: F.xinputPacket(buttons: 0x0001), tNs: 20 * ms)
        XCTAssertEqual(names(a), ["A"])
        XCTAssertFalse(a.presses[0].down)
        let rec = r.endStep(base: 0, endNs: 30 * ms)
        XCTAssertEqual(rec.pressed.map(\.name), ["A", "D-pad up"])
        XCTAssertEqual(rec.presses, 2)
        XCTAssertEqual(rec.reportCount, 5)
        XCTAssertEqual(r.lastMoved, "byte 3 bit 4 (A) on → off")
    }

    func testABitAfterByte13IsAPressNamedByItsPlace() {
        var r = makeRun()
        r.beginStep(learning: false)
        r.report(src: 1000, id: 0, bytes: F.xinputPacket(), tNs: 4 * ms)
        let a = r.report(src: 1000, id: 0, bytes: F.xinputPacket { $0[17] = 0x20 }, tNs: 8 * ms)
        XCTAssertEqual(names(a), ["extra byte 17 bit 5"])
        let b = r.report(src: 1000, id: 0, bytes: F.xinputPacket { $0[14] = 0x01 }, tNs: 12 * ms)
        XCTAssertEqual(Set(names(b)), ["extra byte 17 bit 5", "extra byte 14 bit 0"])
    }

    func testAnExtraBitThatMovesByItselfIsLearnedAsNoiseAndNoLongerAPress() {
        var r = makeRun()
        r.beginStep(learning: true)
        r.report(src: 1000, id: 0, bytes: F.xinputPacket(), tNs: 4 * ms)
        r.report(src: 1000, id: 0, bytes: F.xinputPacket { $0[15] = 0x04 }, tNs: 8 * ms)
        _ = r.endStep(base: 0, endNs: 20 * ms)
        XCTAssertEqual(r.noiseText(), "byte 15")
        r.beginStep(learning: false)
        r.report(src: 1000, id: 0, bytes: F.xinputPacket(), tNs: 24 * ms)
        var a = r.report(src: 1000, id: 0, bytes: F.xinputPacket { $0[15] = 0x04 }, tNs: 28 * ms)
        XCTAssertTrue(a.presses.isEmpty, "that bit is noise now")
        a = r.report(src: 1000, id: 0, bytes: F.xinputPacket { $0[15] = 0x04; $0[16] = 0x80 }, tNs: 32 * ms)
        XCTAssertEqual(names(a), ["extra byte 16 bit 7"])
    }

    func testAnXInputInterfaceIsDescribedInTheHeaderWithItsEndpointAndNoDescriptor() throws {
        var r = makeRun(packet: 32)
        let info = try XCTUnwrap(r.interfaces[1000])
        XCTAssertNotNil(info.descriptor, "the run attaches the layout to the interface")
        XCTAssertEqual(info.descriptorHex, "")
        let block = DevUSBInterfaceBlock(info)
        XCTAssertNil(block.descriptor)
        XCTAssertEqual(block.usbInterface?.endpointAddress, 0x84)
        XCTAssertEqual(block.usbInterface?.number, 5)
        XCTAssertEqual(block.maxInputReportSize, 32)
        r.beginStep(learning: false)
        XCTAssertEqual(r.peek().reportCount, 0)
        let rec = r.endStep(base: 0, endNs: 1)
        XCTAssertEqual(rec.interfaceEvents, [])
    }

    func testTheAttachEventCarriesTheInterfaceNumber() {
        var r = DevListenRun()
        r.beginStep(learning: false)
        r.apply(.attached(F.xinputInterface(src: 1000)), tNs: 2 * ms)
        r.apply(.detached(src: 1000), tNs: 4 * ms)
        let rec = r.endStep(base: 0, endNs: 10 * ms)
        XCTAssertEqual(rec.interfaceEvents.map(\.event), ["attached", "detached"])
        XCTAssertEqual(rec.interfaceEvents.map(\.interfaceNumber), [5, 5])
    }

    func testAHIDInterfaceIsClassifiedExactlyAsBefore() throws {
        var r = DevListenRun()
        r.apply(.attached(F.interface(src: 0)), tNs: 0)
        XCTAssertEqual(r.interfaces[0]?.descriptor, F.gamepad)
        XCTAssertNil(r.interfaces[0]?.usbRead)
        r.beginStep(learning: false)
        r.report(src: 0, id: 1, bytes: F.idle, tNs: 4 * ms)
        let a = r.report(src: 0, id: 1, bytes: F.report(F.button2), tNs: 8 * ms)
        XCTAssertEqual(a.presses.map(\.name), ["Button 2"])
        // A bare interface with no descriptor and no USB read keeps every byte as motion.
        var bare = DevListenRun()
        bare.apply(.attached(F.interface(src: 3, descriptor: nil)), tNs: 0)
        bare.beginStep(learning: false)
        bare.report(src: 3, id: 0, bytes: [0, 0], tNs: 4 * ms)
        let m = bare.report(src: 3, id: 0, bytes: [1, 0], tNs: 8 * ms)
        XCTAssertTrue(m.presses.isEmpty)
        XCTAssertTrue(m.motion)
    }

    func testAPressOpensTheWindowOfAListenStepOnAnXInputInterface() {
        let rig = ListenRig()
        rig.start(F.template([F.listen("press", seconds: 1, noPress: 30)], usbInterfaces: [F.xinputMatch]), attach: false)
        rig.attach(F.xinputInterface(src: 1000))
        rig.src = 1000
        rig.id = 0
        rig.current = F.xinputPacket()
        rig.advance(300)
        XCTAssertNotEqual(rig.phase, .window, "no press yet")
        rig.current = F.xinputPacket(buttons: 0x2000)
        rig.advance(40)
        rig.current = F.xinputPacket()
        for _ in 0..<400 where rig.core.isRunning { rig.advance(20) }
        let a = rig.attempt(0)
        XCTAssertEqual(a?.verdict, .recorded("1 press, 0 bytes changed besides presses, 250 reports/s"))
        XCTAssertTrue(rig.forbiddenActions.isEmpty)
    }

    func testAnInterfaceThatHasNeverAttachedGivesNoStreamsButANoteGoesToTheRun() {
        let rig = ListenRig()
        rig.start(F.template([F.ask("q"), F.ask("q2")], usbInterfaces: [F.xinputMatch]))
        rig.send(.deviceNote("USB interface 5 (class 255/93/1) of 1B1C:3A2A is held by another driver or program (X); it was not opened.", tNs: rig.now))
        rig.send(.answer("Nothing changed"))
        rig.send(.answer("Not sure"))
        let report = rig.reports.last
        XCTAssertTrue(report?.notes.contains { $0.contains("held by another driver") } == true, "\(String(describing: report?.notes))")
    }
}
