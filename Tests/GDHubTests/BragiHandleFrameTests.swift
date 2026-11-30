import XCTest
@testable import GDHub

/// Phase K1: the handle commands of the Bragi channel, byte for byte against the research table
/// (docs/research/controller-hardware-vs-app.md), and the waits they use.
final class BragiHandleFrameTests: XCTestCase {
    /// The frame without its zero padding: `02 <target> <command…>`.
    private func trimmed(_ frame: [UInt8]) -> [UInt8] {
        var f = frame
        while f.last == 0 { f.removeLast() }
        return f
    }

    private func assertFrame(_ frame: [UInt8], _ expected: [UInt8], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(frame.count, 64, file: file, line: line)
        XCTAssertEqual(Array(frame.prefix(expected.count)), expected, file: file, line: line)
        XCTAssertTrue(frame.dropFirst(expected.count).allSatisfy { $0 == 0 }, "padding is zero", file: file, line: line)
    }

    func testOpenLightingHandle() {
        assertFrame(BragiPacket.open(target: 9, handle: 0, resource: 1), [0x02, 0x09, 0x0D, 0x00, 0x01])
    }

    func testOpenKeyTableHandle() {
        assertFrame(BragiPacket.open(target: 9, handle: 1, resource: 2), [0x02, 0x09, 0x0D, 0x01, 0x02])
    }

    func testCloseFrames() {
        assertFrame(BragiPacket.close(target: 9, handle: 1), [0x02, 0x09, 0x05, 0x01, 0x01])
        assertFrame(BragiPacket.close(target: 9, handle: 0), [0x02, 0x09, 0x05, 0x01, 0x00])
    }

    func testLEDWriteIsPlanarWithLengthTwentySeven() throws {
        var colours: [LEDColor] = []
        for i in 0..<9 { colours.append(LEDColor(r: UInt8(10 + i), g: UInt8(20 + i), b: UInt8(30 + i))) }
        let data = ControllerTakeover.planar(colours, minValue: 1)
        XCTAssertEqual(data.count, 27)
        let frame = try XCTUnwrap(BragiPacket.write(target: 9, handle: 0, data: data))
        var expected: [UInt8] = [0x02, 0x09, 0x06, 0x00, 0x1B, 0x00, 0x00, 0x00]
        for base in [10, 20, 30] { for i in 0..<9 { expected.append(UInt8(base + i)) } }
        assertFrame(frame, expected)
    }

    func testKeyTableWriteIsThirtyTwoBytes() throws {
        var table = [UInt8](repeating: 1, count: 32)
        table[27] = 0; table[28] = 0; table[29] = 0
        let frame = try XCTUnwrap(BragiPacket.write(target: 9, handle: 1, data: table))
        assertFrame(frame, [0x02, 0x09, 0x06, 0x01, 0x20, 0x00, 0x00, 0x00] + table)
    }

    func testWriteRefusesDataThatDoesNotFitOneFrame() {
        XCTAssertEqual(BragiPacket.maxWriteData, 56)
        XCTAssertNotNil(BragiPacket.write(target: 9, handle: 1, data: [UInt8](repeating: 1, count: 56)))
        XCTAssertNil(BragiPacket.write(target: 9, handle: 1, data: [UInt8](repeating: 1, count: 57)))
        XCTAssertNil(BragiPacket.writeCommand(handle: 1, data: [UInt8](repeating: 1, count: 200)))
    }

    func testProbeAndReadFrames() {
        assertFrame(BragiPacket.probe(target: 9, handle: 1), [0x02, 0x09, 0x09, 0x01])
        assertFrame(BragiPacket.read(target: 9, handle: 1), [0x02, 0x09, 0x08, 0x01])
    }

    func testHeartbeatFrameForEachTarget() {
        assertFrame(BragiPacket.heartbeat(target: 8, command: 18), [0x02, 0x08, 0x12])
        assertFrame(BragiPacket.heartbeat(target: 9, command: 18), [0x02, 0x09, 0x12])
    }

    func testGetAndSetStillBuildTheSameFrames() {
        assertFrame(BragiPacket.get(target: 9, property: 3), [0x02, 0x09, 0x02, 0x03])
        assertFrame(BragiPacket.set(target: 9, property: 3, value: 2), [0x02, 0x09, 0x01, 0x03, 0x00, 0x02])
    }

    // MARK: replies

    func testReplyKeepsTheWholePayload() throws {
        var bytes: [UInt8] = [0x01, 0x01, 0x08, 0x00]
        bytes += (0..<32).map { _ in UInt8(1) }
        bytes += [UInt8](repeating: 0, count: 28)
        let r = try XCTUnwrap(BragiPacket.decode(bytes))
        XCTAssertEqual(r.payload.count, 60)
        XCTAssertEqual(Array(r.payload.prefix(32)), [UInt8](repeating: 1, count: 32))
        XCTAssertEqual(r.value, 0x01010101, "value is still the first four bytes")
        XCTAssertEqual(r.raw, bytes)
    }

    func testShortReplyKeepsWhatIsThere() throws {
        let r = try XCTUnwrap(BragiPacket.decode([0x01, 0x00, 0x12, 0x00]))
        XCTAssertEqual(r.payload, [])
        XCTAssertEqual(r.value, 0)
        XCTAssertFalse(r.fromController)
    }

    func testHandleCommandsAreTheOnesWithTheirOwnTiming() {
        for c: UInt8 in [0x0D, 0x05, 0x06, 0x07, 0x08, 0x09] { XCTAssertTrue(BragiPacket.isHandleCommand(c)) }
        for c: UInt8 in [BragiPacket.cmdGet, BragiPacket.cmdSet, 0x12] { XCTAssertFalse(BragiPacket.isHandleCommand(c)) }
    }

    // MARK: waits: a handle command waits 2 s and drains 1 s, GET and SET keep 0.6 s and 0.3 s

    @ControlActor
    private func makeControl(_ clock: FakeControlClock, sent: @escaping @ControlActor ([UInt8]) -> Void) -> EnvisionProControl {
        let c = EnvisionProControl(lights: .empty, scheduler: clock.scheduler)
        c.send = { packet in sent(packet); return true }
        clock.watch(c)
        c.statusChanged(active: true)
        return c
    }

    @ControlActor
    func testHandleCommandWaitsTwoSecondsAndDrainsOneSecond() async {
        let clock = FakeControlClock()
        var sentAt: [(UInt8, TimeInterval)] = []
        let control = makeControl(clock) { sentAt.append(($0[2], clock.now)) }
        await clock.advance(5)               // the first read after activation ran, timed out, and drained
        sentAt.removeAll()
        let start = clock.now
        // Two tasks on the actor start in the order they were made: the close is queued first.
        let first = Task { @ControlActor in await control.runExclusive { await $0.exchange(target: 9, command: BragiPacket.closeCommand(handle: 1)) } }
        let second = Task { @ControlActor in await control.runExclusive { await $0.exchange(target: 9, command: BragiPacket.getCommand(property: 3)) } }
        await clock.advance(1.9)
        XCTAssertEqual(sentAt.count, 1, "still waiting for the close at 1.9 s")
        await clock.advance(0.2)              // 2.1 s: timed out, now draining for 1 s
        XCTAssertEqual(sentAt.count, 1, "the next request waits for the drain")
        await clock.advance(0.8)              // 2.9 s
        XCTAssertEqual(sentAt.count, 1)
        await clock.advance(0.2)              // 3.1 s: drain over
        XCTAssertEqual(sentAt.count, 2)
        XCTAssertEqual(sentAt[0].0, BragiPacket.cmdClose)
        XCTAssertEqual(sentAt[1].0, BragiPacket.cmdGet)
        XCTAssertEqual(sentAt[1].1 - start, 3.0, accuracy: 1e-6)
        XCTAssertEqual(sentAt[0].1 - start, 0, accuracy: 1e-6)
        await clock.advance(5)
        let a = await first.value, b = await second.value
        XCTAssertEqual(a.status, EnvisionProControl.Exchange.noReply)
        XCTAssertEqual(b.status, EnvisionProControl.Exchange.noReply)
        control.statusChanged(active: false)
    }

    @ControlActor
    func testGetKeepsTheShortWaitAndDrain() async {
        let clock = FakeControlClock()
        var sentAt: [(UInt8, TimeInterval)] = []
        let control = makeControl(clock) { sentAt.append(($0[2], clock.now)) }
        await clock.advance(10)
        sentAt.removeAll()
        let start = clock.now
        let first = Task { @ControlActor in await control.runExclusive { await $0.exchange(target: 9, command: BragiPacket.getCommand(property: 3)) } }
        let second = Task { @ControlActor in await control.runExclusive { await $0.exchange(target: 9, command: BragiPacket.getCommand(property: 4)) } }
        await clock.advance(0.5)
        XCTAssertEqual(sentAt.count, 1)
        await clock.advance(0.2)              // 0.7 s: timed out, draining for 0.3 s
        XCTAssertEqual(sentAt.count, 1)
        await clock.advance(0.3)              // 1.0 s
        XCTAssertEqual(sentAt.count, 2)
        XCTAssertEqual(sentAt[1].1 - start, 0.9, accuracy: 1e-6)
        await clock.advance(3)
        _ = await first.value; _ = await second.value
        control.statusChanged(active: false)
    }
}
