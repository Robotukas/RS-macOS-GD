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
        /// Who `exclusiveHolder` names (the registry's `UsbExclusiveOwner`); nil: nobody / not told.
        var holder: String?
        func exclusiveHolder(ofInterface id: UInt64) -> String? { holder }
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
    private var frames: [(GamepadFrame, UInt64)] = []
    private var openChanges: [Bool] = []
    private var refusedLines: [String] = []
    private var wantedChanges: [Bool] = []

    override func setUp() { env = ManualScheduler(); backend = FakeBackend(); frames = []; openChanges = []; refusedLines = []; wantedChanges = [] }

    private func make() -> XInputInterfaceReader {
        let r = XInputInterfaceReader(queue: queue, backend: backend, scheduler: env, match: DevUSBInterfaceMatch(interfaceClass: 255, subClass: 93, interfaceProtocol: 1),
                                      vendorId: 0x1b1c, productId: 0x3a2a, packetBytes: 32)
        r.onFrame = { [unowned self] f, t in frames.append((f, t)) }
        r.onOpenChanged = { [unowned self] in openChanges.append($0) }
        r.onRefusedLine = { [unowned self] in refusedLines.append($0) }
        r.onWantedChanged = { [unowned self] in wantedChanges.append($0) }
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

    /// O7o: a refused open (another program holds the interface) is tried again at a fixed 1.5 s, not on the ladder of a read that ended.
    func testARefusedOpenIsRetriedEveryOneAndAHalfSecondsAndLoggedOnce() {
        backend.refusals = 3
        let r = started()
        on { backend.arrive() }
        XCTAssertFalse(r.isOpen); XCTAssertEqual(r.counters.refusedOpens, 1)
        env.advance(by: 1_499_000_000 as UInt64); XCTAssertEqual(r.counters.refusedOpens, 1)
        env.advance(by: 2_000_000 as UInt64); XCTAssertEqual(r.counters.refusedOpens, 2)                  // 1.501 s
        env.advance(by: 1_497_000_000 as UInt64); XCTAssertEqual(r.counters.refusedOpens, 2)              // 2.998 s
        env.advance(by: 4_000_000 as UInt64); XCTAssertEqual(r.counters.refusedOpens, 3)                  // 3.002 s
        env.advance(by: 1_497_000_000 as UInt64); XCTAssertFalse(r.isOpen)                                // 4.499 s
        env.advance(by: 4_000_000 as UInt64)
        XCTAssertTrue(r.isOpen, "the fourth try succeeded")
        XCTAssertEqual(backend.opens, [50, 50, 50, 50])
        XCTAssertEqual(refusedLines.count, 1, "three refusals, one line")
        XCTAssertEqual(env.activeTimers, 0, "once it reads, nothing is scheduled")
    }

    /// The incident of 2026-12-10: the app's monitor held the interface for twelve minutes. The reader never gives up: it was still trying, every
    /// 1.5 s, an hour later, and it has the pad within one interval of the holder letting go.
    func testARefusedOpenIsRetriedForAsLongAsTheInterfaceIsThereAndSucceedsWhenTheHolderLetsGo() {
        backend.refusals = 100_000
        backend.holder = "GDHub"
        let r = started()
        on { backend.arrive() }
        env.advance(by: 3_600_000_000_000 as UInt64)
        XCTAssertFalse(r.isOpen)
        XCTAssertEqual(backend.opens.count, 1 + 2400, "an hour at 1.5 s, and still going")
        XCTAssertEqual(openChanges, [])
        backend.refusals = 0                                                   // the holder let go
        env.advance(by: 1_500_000_000 as UInt64)
        XCTAssertTrue(r.isOpen); XCTAssertEqual(openChanges, [true])
        env.advance(by: 60_000_000_000 as UInt64)
        XCTAssertEqual(backend.opened.count, 1, "an interface that reads is left alone")
    }

    func testTheLogHasTheFirstRefusalThenOneALineMinuteWithTheCountAndTheHolder() {
        backend.refusals = 100_000
        backend.holder = "GDHub"
        let r = started()
        on { backend.arrive() }
        XCTAssertEqual(refusedLines.count, 1)
        XCTAssertTrue(refusedLines[0].contains("open refused") && refusedLines[0].contains("exclusive owner: GDHub") && refusedLines[0].contains("trying again"), refusedLines[0])
        env.advance(by: 58_000_000_000 as UInt64)                              // 38 retries: tries 2...39
        XCTAssertEqual(refusedLines.count, 1, "nothing until the minute")
        env.advance(by: 3_000_000_000 as UInt64)                               // the 40th try
        XCTAssertEqual(refusedLines.count, 2)
        XCTAssertEqual(refusedLines[1], "xinput: interface \(DevUSBInterfaceSelect.words(DevUSBInterfaceClass(number: 5, interfaceClass: 255, subClass: 93, interfaceProtocol: 1))) still held by GDHub (40 tries); retrying")
        env.advance(by: 600_000_000_000 as UInt64)                             // ten more minutes
        XCTAssertEqual(refusedLines.count, 2 + 10, "one a minute")
        XCTAssertTrue(refusedLines.last!.contains("(440 tries)"), refusedLines.last!)
        XCTAssertEqual(r.counters.refusedOpens, 441)
    }

    func testWithNoHolderToNameTheLineSaysAnotherProgramAndAReadingInterfaceStartsANewStreak() {
        backend.refusals = 40
        let r = started()
        on { backend.arrive() }
        env.advance(by: 70_000_000_000 as UInt64)
        XCTAssertTrue(r.isOpen)
        XCTAssertEqual(refusedLines.count, 2); XCTAssertTrue(refusedLines[1].contains("still held by another program (40 tries)"), refusedLines[1])
        on { backend.opened.last!.send(packet()) }                             // it read: the trouble was over
        on { backend.opened.last!.onEvent(.terminated); backend.refusals = 5; backend.arrive(5, id: 51, device: 2) }
        XCTAssertEqual(refusedLines.count, 3, "the first refusal of the next streak is told again")
    }

    func testTheRetryStopsWhenTheDeviceGoesTheEngineStopsOrANewServiceComes() {
        backend.refusals = 100_000
        let r = started()
        on { backend.arrive(5, id: 50, device: 1) }
        env.advance(by: 4_600_000_000 as UInt64)
        XCTAssertEqual(backend.opens.count, 4)
        on { backend.onDeviceLeft?(1) }                                        // the receiver left
        XCTAssertEqual(env.activeTimers, 0)
        env.advance(by: 30_000_000_000 as UInt64)
        XCTAssertEqual(backend.opens.count, 4, "device gone: no more tries")
        on { backend.arrive(5, id: 51, device: 2) }                            // it came back as a new service (a new epoch of the registry)
        XCTAssertEqual(backend.opens.suffix(1), [51]); env.advance(by: 1_500_000_000 as UInt64)
        XCTAssertEqual(backend.opens.suffix(2), [51, 51], "the new service is the one tried")
        let n = backend.opens.count
        on { r.stop() }
        XCTAssertEqual(env.activeTimers, 0)
        env.advance(by: 30_000_000_000 as UInt64)
        XCTAssertEqual(backend.opens.count, n, "stopped: no more tries")
    }

    func testARefusedInterfaceIsLeftAloneWhileARowHasItAndTriedAgainWhenTheRowIsOver() {
        backend.refusals = 100_000
        let r = started()
        on { backend.arrive() }
        env.advance(by: 3_100_000_000 as UInt64)
        let before = backend.opens.count
        on { r.lease {} }
        XCTAssertEqual(env.activeTimers, 0, "yielded: no retry")
        env.advance(by: 30_000_000_000 as UInt64)
        XCTAssertEqual(backend.opens.count, before, "not while a row has it")
        backend.refusals = 0
        on { r.takeBack() }
        XCTAssertEqual(backend.opens.count, before, "under the retry rule, not at once")
        env.advance(by: 510_000_000 as UInt64)
        XCTAssertTrue(r.isOpen)
    }

    func testTheEngineWantsTheInterfaceWhileItIsKnownEvenWhenTheOpenIsRefused() {
        backend.refusals = 100_000
        let r = started()
        XCTAssertFalse(r.wantsInterface, "nothing seen yet")
        on { backend.arrive(0, id: 10, cls: 255, sub: 0, proto: 0) }
        XCTAssertFalse(r.wantsInterface, "not the interface")
        on { backend.arrive() }
        XCTAssertTrue(r.wantsInterface); XCTAssertFalse(r.isOpen)
        env.advance(by: 10_000_000_000 as UInt64)
        XCTAssertTrue(r.wantsInterface, "refused again and again: it still wants it")
        XCTAssertEqual(wantedChanges, [true])
        on { r.lease {} }
        XCTAssertFalse(r.wantsInterface); XCTAssertEqual(wantedChanges, [true, false], "yielded to a listening row")
        on { r.takeBack() }
        XCTAssertTrue(r.wantsInterface); XCTAssertEqual(wantedChanges, [true, false, true])
        on { backend.onDeviceLeft?(1) }
        XCTAssertFalse(r.wantsInterface); XCTAssertEqual(wantedChanges, [true, false, true, false])
        on { backend.arrive() }
        on { r.stop() }
        XCTAssertFalse(r.wantsInterface); XCTAssertEqual(wantedChanges, [true, false, true, false, true, false])
    }

    func testAnUnknownLayoutIsNotWanted() {
        backend.endpoints = [DevUSBEndpoint(address: 0x84, attributes: 3, maxPacketSize: 64)]
        let r = started()
        on { backend.arrive() }
        XCTAssertFalse(r.wantsInterface, "the engine gives it back and does not decode it: the monitor may read it")
        XCTAssertEqual(wantedChanges, [true, false])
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
