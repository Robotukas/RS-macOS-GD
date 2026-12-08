import XCTest
@testable import GDHub

/// The engine's reader of a game pad's Xbox-protocol interface (docs/plans/omega-plan.md V3.3) on a fake backend: matching by class triple, the
/// layout guard, decoding in place, termination in the middle of a read, error storms and the backoff, a new match, a refused open, that no
/// callback touches a destroyed interface, and the read-only lease a listening row takes.
final class XInputInterfaceReaderTests: XCTestCase {
    final class FakeOpened: XInputUSBOpened {
        var endpoints: [DevUSBEndpoint]
        let onEvent: (XInputUSBEvent) -> Void
        var onPacket: ((UnsafeBufferPointer<UInt8>, UInt64) -> Void)?
        /// The closure the reader gave, kept after `destroy()` so a test can call it late, as a stray completion would.
        private(set) var staleOnPacket: ((UnsafeBufferPointer<UInt8>, UInt64) -> Void)?
        private(set) var destroyed = 0
        var readFails = false
        init(endpoints: [DevUSBEndpoint], onEvent: @escaping (XInputUSBEvent) -> Void) { self.endpoints = endpoints; self.onEvent = onEvent }
        func read(_ endpoint: DevUSBReadableEndpoint, onPacket: @escaping (UnsafeBufferPointer<UInt8>, UInt64) -> Void) throws {
            if readFails { throw NSError(domain: "fake", code: 1) }
            self.onPacket = onPacket; staleOnPacket = onPacket
            XCTAssertEqual(endpoint.address, 0x84)
        }
        func destroy() { destroyed += 1; onPacket = nil }
        func send(_ bytes: [UInt8], at t: UInt64 = 1, stale: Bool = false) {
            bytes.withUnsafeBufferPointer { (stale ? staleOnPacket : onPacket)?($0, t) }
        }
    }

    final class FakeBackend: XInputUSBBackend {
        var onInterface: ((XInputInterfaceInfo) -> Void)?
        var onDeviceLeft: ((UInt64) -> Void)?
        var started: (vendor: Int, product: Int)?
        var stops = 0
        var refusals = 0
        var opens: [UInt64] = []
        var opened: [FakeOpened] = []
        var endpoints = [DevUSBEndpoint(address: 0x84, attributes: 3, maxPacketSize: 32), DevUSBEndpoint(address: 0x03, attributes: 3, maxPacketSize: 32)]
        func start(vendorId: Int, productId: Int) { started = (vendorId, productId) }
        func stop() { stops += 1 }
        func open(interface id: UInt64, onEvent: @escaping (XInputUSBEvent) -> Void) throws -> XInputUSBOpened {
            opens.append(id)
            if refusals > 0 { refusals -= 1; throw NSError(domain: "fake", code: 2, userInfo: [NSLocalizedDescriptionKey: "refused"]) }
            let o = FakeOpened(endpoints: endpoints, onEvent: onEvent)
            opened.append(o)
            return o
        }
        func arrive(_ number: Int = 5, id: UInt64 = 50, device: UInt64 = 1, cls: Int = 255, sub: Int = 93, proto: Int = 1) {
            onInterface?(XInputInterfaceInfo(interfaceID: id, deviceID: device,
                                             usb: DevUSBInterfaceClass(number: number, interfaceClass: cls, subClass: sub, interfaceProtocol: proto)))
        }
    }

    private let queue = DispatchQueue(label: "test.xinput")
    private var env = ManualScheduler()
    private var backend = FakeBackend()
    private var frames: [(GamepadFrame, UInt64, UInt64)] = []
    private var openChanges: [Bool] = []

    override func setUp() { env = ManualScheduler(); backend = FakeBackend(); frames = []; openChanges = [] }

    private func make() -> XInputInterfaceReader {
        let r = XInputInterfaceReader(queue: queue, backend: backend, scheduler: env, match: DevUSBInterfaceMatch(interfaceClass: 255, subClass: 93, interfaceProtocol: 1),
                                      vendorId: 0x1b1c, productId: 0x3a2a, packetBytes: 32)
        r.onFrame = { [unowned self] f, t, fp in frames.append((f, t, fp)) }
        r.onOpenChanged = { [unowned self] in openChanges.append($0) }
        return r
    }

    private func started() -> XInputInterfaceReader {
        let r = make()
        queue.sync { r.start() }
        return r
    }

    private func packet(a: Bool = false) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 32); b[1] = 0x14
        if a { b[3] |= 0x10 }
        return b
    }

    private func on(_ body: () -> Void) { queue.sync(execute: body) }

    // MARK: Matching and reading

    func testItWatchesTheDescribedProductAndOpensOnlyTheClassTriple() {
        let r = started()
        XCTAssertEqual(backend.started?.vendor, 0x1b1c); XCTAssertEqual(backend.started?.product, 0x3a2a)
        on { backend.arrive(0, id: 10, cls: 255, sub: 0, proto: 0); backend.arrive(1, id: 11, cls: 3, sub: 1, proto: 1); backend.arrive(2, id: 12, cls: 1, sub: 1, proto: 0) }
        XCTAssertEqual(backend.opens, [], "no other interface is opened")
        on { backend.arrive(5, id: 15) }
        XCTAssertEqual(backend.opens, [15])
        XCTAssertTrue(r.isOpen); XCTAssertEqual(openChanges, [true]); XCTAssertEqual(r.counters.opens, 1)
    }

    func testPacketsAreDecodedInPlaceAndTheOthersAreRefusedAndCounted() {
        let r = started()
        on { backend.arrive() }
        let o = backend.opened[0]
        on {
            o.send(packet(a: true), at: 7)
            o.send([UInt8](repeating: 0, count: 32), at: 8)             // type 0, length 0: not an input message
            var wrongType = packet(); wrongType[0] = 3; o.send(wrongType, at: 9)
            o.send(Array(packet().prefix(10)), at: 10)
        }
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].0.buttons, 1); XCTAssertEqual(frames[0].1, 7)
        XCTAssertEqual(r.counters.packets, 1); XCTAssertEqual(r.counters.refused, 3, "counted, and they never reach the frame callback (so never presence)")
    }

    func testAnEndpointOfAnotherSizeIsAnUnknownLayoutAndNotRead() {
        backend.endpoints = [DevUSBEndpoint(address: 0x84, attributes: 3, maxPacketSize: 64)]
        let r = started()
        on { backend.arrive() }
        XCTAssertFalse(r.isOpen); XCTAssertFalse(r.layoutKnown)
        XCTAssertEqual(backend.opened[0].destroyed, 1, "opened to look, then given back")
        XCTAssertEqual(env.activeTimers, 0, "a layout that is wrong stays wrong: no retry until the next match")
        XCTAssertEqual(openChanges, [])
    }

    func testAnOutEndpointIsNeverChosen() {
        backend.endpoints = [DevUSBEndpoint(address: 0x03, attributes: 3, maxPacketSize: 32)]
        let r = started()
        on { backend.arrive() }
        XCTAssertFalse(r.isOpen); XCTAssertEqual(backend.opened[0].destroyed, 1)
    }

    // MARK: When it goes away

    func testTerminationInTheMiddleOfAReadDestroysOnceTellsPresenceAndWaitsForAMatch() {
        let r = started()
        on { backend.arrive() }
        let o = backend.opened[0]
        on { o.send(packet(a: true)) }
        on { o.onEvent(.terminated) }
        XCTAssertEqual(o.destroyed, 1); XCTAssertFalse(r.isOpen); XCTAssertEqual(openChanges, [true, false])
        on { o.onEvent(.terminated); o.onEvent(.aborted); o.send(packet(a: true), stale: true) }
        XCTAssertEqual(o.destroyed, 1, "once"); XCTAssertEqual(frames.count, 1, "a late packet of the destroyed interface is ignored")
        XCTAssertEqual(env.activeTimers, 0, "no retry: it waits for a new match")
        XCTAssertEqual(backend.opens, [50])
        on { backend.arrive(5, id: 51) }                       // the receiver came back: a new service
        XCTAssertEqual(backend.opens, [50, 51]); XCTAssertTrue(r.isOpen); XCTAssertEqual(openChanges, [true, false, true])
    }

    func testTheDeviceLeavingClosesItAndARematchOpensAgain() {
        let r = started()
        on { backend.arrive(5, id: 50, device: 1) }
        on { backend.onDeviceLeft?(2) }
        XCTAssertTrue(r.isOpen, "another device")
        on { backend.onDeviceLeft?(1) }
        XCTAssertFalse(r.isOpen); XCTAssertEqual(backend.opened[0].destroyed, 1)
        on { backend.arrive(5, id: 60, device: 3) }
        XCTAssertTrue(r.isOpen)
    }

    func testAnAbortItDidNotCauseOrAFailureClosesAndRetriesWithBackoff() {
        let r = started()
        on { backend.arrive() }
        on { backend.opened[0].onEvent(.aborted) }
        XCTAssertFalse(r.isOpen)
        env.advance(by: 499_000_000 as UInt64); XCTAssertEqual(backend.opens.count, 1)
        env.advance(by: 2_000_000 as UInt64); XCTAssertEqual(backend.opens.count, 2); XCTAssertTrue(r.isOpen)
    }

    func testAnErrorStormBacksOffAndNeverSpins() {
        let r = started()
        on { backend.arrive() }
        // Each interface opens and fails at once; the waits are 0.5, 1, 2, 5, 5 s.
        var expected: [UInt64] = [500, 1000, 2000, 5000, 5000, 5000].map { $0 * 1_000_000 }
        var times: [UInt64] = []
        for _ in 0..<6 {
            let before = backend.opened.count
            on { backend.opened.last!.onEvent(.failed("0xe00002ed")) }
            XCTAssertFalse(r.isOpen)
            let start = env.now
            while backend.opened.count == before { env.advance(by: 100_000_000 as UInt64); XCTAssertLessThan(env.now - start, 6_000_000_000) }
            times.append(env.now - start)
        }
        for (got, want) in zip(times, expected) { XCTAssertEqual(Double(got), Double(want), accuracy: 150_000_000) }
        expected = []
        XCTAssertEqual(r.counters.opens, 7)
        env.advance(by: 60_000_000_000 as UInt64)
        XCTAssertEqual(backend.opened.count, 7, "an interface that reads is left alone")
    }

    func testTheBackoffStartsAgainOnceItReads() {
        let r = started()
        on { backend.arrive() }
        for _ in 0..<3 { on { backend.opened.last!.onEvent(.failed("x")) }; env.advance(by: 6_000_000_000 as UInt64) }
        XCTAssertTrue(r.isOpen)
        on { backend.opened.last!.send(packet()) }              // it delivered a packet: the trouble was over
        on { backend.opened.last!.onEvent(.aborted) }
        let n = backend.opened.count
        env.advance(by: 510_000_000 as UInt64)
        XCTAssertEqual(backend.opened.count, n + 1, "0.5 s again, not 5")
    }

    // MARK: A refused open

    func testARefusedOpenIsRetriedWithBackoffAndLoggedOnce() {
        backend.refusals = 3
        let r = started()
        on { backend.arrive() }
        XCTAssertFalse(r.isOpen); XCTAssertEqual(r.counters.refusedOpens, 1)
        env.advance(by: 500_000_000 as UInt64); XCTAssertEqual(r.counters.refusedOpens, 2)
        env.advance(by: 999_000_000 as UInt64); XCTAssertEqual(r.counters.refusedOpens, 2)
        env.advance(by: 2_000_000 as UInt64); XCTAssertEqual(r.counters.refusedOpens, 3)
        env.advance(by: 1_999_000_000 as UInt64); XCTAssertEqual(r.counters.refusedOpens, 3, "2 s after the second wait")
        env.advance(by: 2_000_000 as UInt64)
        XCTAssertTrue(r.isOpen, "the fourth try succeeded")
        XCTAssertEqual(backend.opens, [50, 50, 50, 50])
    }

    func testAnOpenThatIsNeverGrantedKeepsTryingEveryFiveSeconds() {
        backend.refusals = 1000
        let r = started()
        on { backend.arrive() }
        env.advance(by: 100_000_000_000 as UInt64)
        XCTAssertFalse(r.isOpen)
        XCTAssertLessThan(backend.opens.count, 30); XCTAssertGreaterThan(backend.opens.count, 15)
        XCTAssertEqual(openChanges, [])
    }

    // MARK: The lease

    func testALeaseDestroysTheInterfaceBeforeItAnswersAndItIsNotOpenedAgainMeanwhile() {
        let r = started()
        on { backend.arrive() }
        var answered = false
        var destroyedAtAnswer = -1
        on { r.lease { answered = true; destroyedAtAnswer = backend.opened[0].destroyed } }
        XCTAssertTrue(answered); XCTAssertEqual(destroyedAtAnswer, 1, "the answer comes after destroy() returned")
        XCTAssertFalse(r.isOpen); XCTAssertTrue(r.isLeased); XCTAssertEqual(openChanges, [true, false])
        on { backend.onDeviceLeft?(1); backend.arrive(5, id: 51, device: 2) }                    // the receiver re-enumerates during the row
        env.advance(by: 30_000_000_000 as UInt64)
        XCTAssertEqual(backend.opens, [50], "not while a row has it")
        on { r.takeBack() }
        XCTAssertEqual(backend.opens, [50], "under the retry rule, not at once")
        env.advance(by: 510_000_000 as UInt64)
        XCTAssertEqual(backend.opens, [50, 51]); XCTAssertTrue(r.isOpen)
    }

    func testTwoLeasesAreTakenBackBothBeforeItOpens() {
        let r = started()
        on { backend.arrive() }
        on { r.lease {}; r.lease {} }
        on { r.takeBack() }
        env.advance(by: 5_000_000_000 as UInt64)
        XCTAssertFalse(r.isOpen)
        on { r.takeBack() }
        env.advance(by: 600_000_000 as UInt64)
        XCTAssertTrue(r.isOpen)
        on { r.takeBack() }                                   // one too many changes nothing
        XCTAssertTrue(r.isOpen)
    }

    func testALeaseBeforeTheReceiverIsThereKeepsItClosedWhenItComes() {
        let r = started()
        on { r.lease {} }
        on { backend.arrive() }
        XCTAssertEqual(backend.opens, [])
        XCTAssertTrue(r.canLeaseNow(on: queue))
    }

    func testStopDestroysOnceAndStopsWatching() {
        let r = started()
        on { backend.arrive() }
        on { r.stop(); r.stop() }
        XCTAssertEqual(backend.opened[0].destroyed, 1); XCTAssertEqual(backend.stops, 1)
        XCTAssertEqual(openChanges, [true, false])
        env.advance(by: 20_000_000_000 as UInt64)
        XCTAssertEqual(backend.opens.count, 1)
    }

    func testTheReaderMakesNoIOKitCallAndKnowsNoDevice() throws {
        let whole = try String(contentsOf: ListenFixtures.repoRoot.appendingPathComponent("Sources/GDHub/Engine/Omega/XInputInterfaceReader.swift"), encoding: .utf8)
        let text = whole.split(separator: "\n", omittingEmptySubsequences: false).map { $0.components(separatedBy: "//").first ?? "" }.joined(separator: "\n")
        for token in ["import IOKit", "IOUSBHost", "MainActor", "DispatchQueue.main", "RunLoop", "CFRunLoop", "dispatchMain"] {
            XCTAssertFalse(text.contains(token), token)
        }
    }
}

private extension XInputInterfaceReader {
    /// For the test above: a lease can be taken before anything is known.
    func canLeaseNow(on queue: DispatchQueue) -> Bool { queue.sync { canLease(interface: 5) } }
}
