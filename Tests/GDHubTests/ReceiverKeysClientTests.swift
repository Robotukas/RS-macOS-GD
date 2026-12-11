import XCTest
@testable import GDHub

/// K2c of docs/plans/omega-keys-driver-plan.md: the engine's lasting connection to the keys root, against a fake driver and a manual clock. The arm policy
/// (shared never arms; driver arms interface 1 only, renewed every 2 s, stopped on shared), the old driver and the missing firmware memory (shared, with the
/// reason), the firmware gate, the snapshot on a gap or a new nonce, and the wake check of D3.
final class ReceiverKeysClientTests: XCTestCase {
    private let q = DispatchQueue(label: "k")
    private let sec = 1000                                                          // ManualScheduler.advance(by:) takes milliseconds

    private var memory: ReceiverFirmwareMemory { ReceiverFirmwareMemory(bcdDevice: 0x0123, descriptor: KeysFixtures.descriptorData())! }

    private final class Rig {
        let sched = ManualScheduler()
        let driver: FakeKeysDriver
        var connects = 0
        var path = OmegaKeysPath.shared
        var memory: ReceiverFirmwareMemory?
        var pushes: [KeysPush] = [], snapshots: [KeysSnapshot] = [], held: [Bool] = []
        var factChanges = 0
        var logs: [String] = []
        var feedEnded = 0
        var connectResult: ReceiverKeysConnect?
        let client: ReceiverKeysClient

        init(queue: DispatchQueue, driver: FakeKeysDriver = FakeKeysDriver(), masks: [ReceiverKeysClient.Mask] = []) {
            self.driver = driver
            var rig: Rig!
            client = ReceiverKeysClient(queue: queue, scheduler: sched, masks: masks, connector: { _ in
                rig.connects += 1
                return rig.connectResult ?? .connected(rig.driver)
            }, log: { rig.logs.append($0) })
            rig = self
            client.wanted = { [unowned self] in path }
            client.firmware = { [unowned self] in memory }
            client.onPush = { [unowned self] in pushes.append($0) }
            client.onSnapshot = { [unowned self] in snapshots.append($0) }
            client.onHeld = { [unowned self] in held.append($0) }
            client.onFactsChanged = { [unowned self] in factChanges += 1 }
            client.onFeedEnded = { [unowned self] in feedEnded += 1 }
        }
        func seconds(_ n: Int) { sched.advance(by: n * 1000) }
    }

    // MARK: Off by default

    func testSharedLooksOnceWithoutArmingAndLetsGoWhenNothingIsHeld() {
        let r = Rig(queue: q)
        r.client.start()
        r.seconds(30)
        XCTAssertEqual(r.connects, 1, "one look at engine start, never again while the connection is not needed")
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.arm), 0, "never armed in shared mode")
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.disarm), 0)
        XCTAssertTrue(r.driver.closed)
        XCTAssertFalse(r.client.isConnected)
        XCTAssertEqual(r.client.facts.held, false); XCTAssertNil(r.client.facts.tooOld)
        r.client.stop()
    }

    func testSharedWithNoKeysRootIsAskedAgainOnTheRetryCadenceAndSaysNothing() {
        let r = Rig(queue: q)
        r.connectResult = .tooOld(build: nil, note: "the keys driver is not running")
        var lines: [String] = []
        let client = ReceiverKeysClient(queue: q, scheduler: r.sched, connector: { _ in r.connects += 1; return r.connectResult! }, log: { lines.append($0) })
        client.start()
        XCTAssertEqual(r.connects, 1)
        r.seconds(8); XCTAssertEqual(r.connects, 1)
        r.seconds(2); XCTAssertEqual(r.connects, 2)
        XCTAssertNil(client.facts.tooOld, "shared does not report a driver it does not want"); XCTAssertEqual(lines, [])
        client.stop()
    }

    func testSharedTakesAHeldFeedLeftFromBeforeAnEngineRestartAndNeverArms() {
        let r = Rig(queue: q)
        r.driver.status = KeysFixtures.statusBytes(present: true)
        r.driver.snapshot = KeysFixtures.snapshotBytes(sequence: 7, reports: [1: KeysFixtures.keyReport([0x1E])])
        r.client.start()
        XCTAssertEqual(r.connects, 1); XCTAssertTrue(r.client.isConnected); XCTAssertTrue(r.client.isHeld)
        XCTAssertEqual(r.held, [true]); XCTAssertEqual(r.snapshots.count, 1, "the keys down at the connect are known")
        XCTAssertNotNil(r.driver.feed)
        r.driver.feed!(KeysFixtures.pushWords(reportID: 1, sequence: 8, payload: KeysFixtures.keyReport()))
        XCTAssertEqual(r.pushes.map(\.sequence), [8])
        r.seconds(20)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.arm), 0, "shared never arms")
        XCTAssertEqual(r.connects, 1); XCTAssertFalse(r.driver.closed, "read until the slot goes")
        r.driver.status = KeysFixtures.statusBytes(present: false)
        r.seconds(2)
        XCTAssertEqual(r.held, [true, false]); XCTAssertTrue(r.driver.closed); XCTAssertFalse(r.client.isConnected)
        r.seconds(30); XCTAssertEqual(r.connects, 1, "and it does not look again")
    }

    // MARK: The arm

    func testDriverArmsInterface1OnlyWithTheRememberedFirmwareAndTheLongestLease() {
        let r = Rig(queue: q, masks: [ReceiverKeysClient.touchMask(KeysFixtures.keyList.touch)!])
        r.memory = memory
        r.path = .driver
        r.client.start()
        let arm = try! XCTUnwrap(r.driver.last(KeysProbeProtocol.Selector.arm))
        XCTAssertEqual(arm, [1, 2, 10_000, 0x0123, UInt64(memory.descriptorLength)], "interface mask 1 (never 5), 2 buffers, a 10 s lease, the memory's bcdDevice and descriptor length")
        XCTAssertEqual(arm[0] & UInt64(KeysProbeProtocol.Mask.if5), 0, "interface 5 stays with the engine's XInput reader")
        let order = r.driver.selectors()
        XCTAssertEqual(order.prefix(4).map { $0 }, [KeysProbeProtocol.Selector.setMasks, KeysProbeProtocol.Selector.snapshot, KeysProbeProtocol.Selector.arm,
                                                    KeysProbeProtocol.Selector.status], "masks, the feed, then the whole picture, then arm and status")
        XCTAssertNotNil(r.driver.feed)
    }

    func testTheTouchMaskIsTheSignificantBytesOfTheLayoutAtTheSameIndices() throws {
        let mask = try XCTUnwrap(ReceiverKeysClient.touchMask(KeysFixtures.keyList.touch))
        XCTAssertEqual(mask.slot, 0); XCTAssertEqual(mask.reportID, 2); XCTAssertEqual(mask.bytes.count, 32)
        let layout = try XCTUnwrap(KeysFixtures.keyList.touch)
        XCTAssertEqual(mask.bytes.enumerated().filter { $0.element == 0xFF }.map(\.offset), layout.significantBytes, "byte 0 is the report ID, as IOHID's callback delivers it")
        XCTAssertEqual(mask.bytes.filter { $0 != 0 && $0 != 0xFF }, [])
        var wide = layout; wide.reportID = 9
        XCTAssertNil(ReceiverKeysClient.touchMask(wide), "an ID above 7 cannot be masked")
        var far = layout; far.length = 40; far.click.byte = 36
        XCTAssertNil(ReceiverKeysClient.touchMask(far), "a significant byte beyond the 32 a push carries")
        XCTAssertNil(ReceiverKeysClient.touchMask(nil))
    }

    func testTheMaskIsSentAsFourLittleEndianWords() {
        let mask = ReceiverKeysClient.touchMask(KeysFixtures.keyList.touch)!
        let r = Rig(queue: q, masks: [mask])
        r.memory = memory; r.path = .driver
        r.client.start()
        let s = try! XCTUnwrap(r.driver.last(KeysProbeProtocol.Selector.setMasks))
        XCTAssertEqual(s.count, 6); XCTAssertEqual(Array(s.prefix(2)), [0, 2])
        for w in 0..<4 { for b in 0..<8 { XCTAssertEqual(UInt8((s[2 + w] >> (8 * UInt64(b))) & 0xFF), mask.bytes[8 * w + b]) } }
    }

    func testTheArmIsRenewedEveryTwoSecondsAndStopsWhenTheSwitchSaysShared() {
        let r = Rig(queue: q)
        r.memory = memory; r.path = .driver
        r.client.start()
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.arm), 1)
        r.seconds(2); XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.arm), 2)
        r.sched.advance(by: 1900); XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.arm), 2, "not before the 2 s")
        r.sched.advance(by: 100); XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.arm), 3)
        r.seconds(6); XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.arm), 6)
        XCTAssertEqual(KeysProbeProtocol.leaseMaxMs / 1000, 5 * KeysProbeProtocol.renewSeconds, "a lease of 10 s outlives four lost renewals")
        r.path = .shared
        r.seconds(2)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.disarm), 1, "disarmed once")
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.arm), 6)
        r.seconds(20)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.arm), 6, "no renewal any more")
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.disarm), 1)
        XCTAssertTrue(r.driver.closed, "nothing held: the connection (and so the feed) is let go of")
        XCTAssertFalse(r.client.isArmed)
    }

    func testSwitchingBackWhileHeldKeepsTheFeedUntilTheControllersNextOffAndOn() {
        let r = Rig(queue: q)
        r.memory = memory; r.path = .driver
        r.driver.status = KeysFixtures.statusBytes(present: true)
        r.client.start()
        XCTAssertTrue(r.client.isHeld); XCTAssertEqual(r.held, [true])
        r.path = .shared
        r.seconds(2)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.disarm), 1)
        XCTAssertFalse(r.driver.closed, "the driver still holds interface 1 until the controller goes off: its keys keep coming through the feed")
        XCTAssertEqual(r.held, [true])
        r.driver.status = KeysFixtures.statusBytes(present: false)
        r.seconds(2)
        XCTAssertEqual(r.held, [true, false]); XCTAssertTrue(r.driver.closed)
    }

    func testStoppingDisarmsAndClosesAndTellsTheFeed() {
        let r = Rig(queue: q)
        r.memory = memory; r.path = .driver
        r.driver.status = KeysFixtures.statusBytes(present: true)
        r.client.start()
        r.client.stop()
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.disarm), 1); XCTAssertTrue(r.driver.closed)
        XCTAssertEqual(r.held, [true, false])
        r.seconds(10)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.arm), 1)
    }

    // MARK: Shared, with the reason

    func testAnOldDriverIsSharedWithItsBuildAndIsAskedAgainOnlyEveryFiveTicks() {
        let r = Rig(queue: q)
        r.memory = memory; r.path = .driver
        r.connectResult = .tooOld(build: 27, note: "the keys driver speaks protocol 1, this build speaks 2")
        r.client.start()
        XCTAssertEqual(r.connects, 1)
        XCTAssertEqual(r.client.facts.tooOld?.build, 27)
        XCTAssertEqual(r.driver.calls.count, 0, "nothing is armed or registered")
        let source = EngineKeysSource.decide(wants: .driver, hasMemory: true, sharedLayoutKnown: true, driver: r.client.facts)
        XCTAssertEqual(source.kind, .driverTooOld); XCTAssertEqual(source.driverBuild, 27)
        r.seconds(8); XCTAssertEqual(r.connects, 1, "not asked again at once")
        r.seconds(2); XCTAssertEqual(r.connects, 2)
        r.connectResult = nil                                                      // the new driver is installed
        r.seconds(10)
        XCTAssertEqual(r.connects, 3); XCTAssertNil(r.client.facts.tooOld)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.arm), 1)
    }

    func testAMissingKeysRootIsTheSameAsAnOldDriver() {
        let r = Rig(queue: q)
        r.memory = memory; r.path = .driver
        r.connectResult = .tooOld(build: nil, note: "the keys driver is not running")
        r.client.start()
        XCTAssertNil(r.client.facts.tooOld?.build); XCTAssertNotNil(r.client.facts.tooOld)
        r.connectResult = .failed(note: "hello refused")
        r.seconds(10)
        XCTAssertEqual(r.client.facts.tooOld?.note, "hello refused")
    }

    func testNoFirmwareMemoryMeansNoArmAndTheReasonSaysTheSharedReaderRecordsItFirst() {
        let r = Rig(queue: q)
        r.path = .driver
        r.client.start()
        r.seconds(6)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.arm), 0, "never armed without firmware to hold the driver to")
        XCTAssertTrue(r.client.isConnected)
        XCTAssertEqual(EngineKeysSource.decide(wants: .driver, hasMemory: false, sharedLayoutKnown: nil, driver: r.client.facts).kind, .checkingReceiver)
        r.memory = memory
        r.seconds(2)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.arm), 1, "armed at the next tick once it is recorded")
    }

    func testTheFirmwareGateSendsTheMemorysBcdAndLengthAndANewMemoryChangesThem() {
        let r = Rig(queue: q)
        r.path = .driver
        r.memory = ReceiverFirmwareMemory(bcdDevice: 0x0201, descriptor: KeysFixtures.descriptorData())
        // A memory whose descriptor is not the pin is not used: the loader's validation (the engine never hands it to the client).
        XCTAssertNil(r.memory?.validatedDescriptor(pin: String(repeating: "0", count: 64)))
        r.client.start()
        XCTAssertEqual(r.driver.last(KeysProbeProtocol.Selector.arm)?[3], 0x0201)
        XCTAssertEqual(r.driver.last(KeysProbeProtocol.Selector.arm)?[4], UInt64(KeysFixtures.descriptorData().count))
        r.memory = ReceiverFirmwareMemory(bcdDevice: 0x0202, descriptor: KeysFixtures.descriptorData())
        r.seconds(2)
        XCTAssertEqual(r.driver.last(KeysProbeProtocol.Selector.arm)?[3], 0x0202, "the next renewal carries the new firmware")
    }

    func testADeclineOnFirmwareIsReportedAsNewFirmware() {
        let r = Rig(queue: q)
        r.memory = memory; r.path = .driver
        r.driver.status = KeysFixtures.statusBytes(present: false, decline: .firmware)
        r.client.start()
        XCTAssertTrue(r.client.facts.declinedFirmware)
        XCTAssertEqual(EngineKeysSource.decide(wants: .driver, hasMemory: true, sharedLayoutKnown: true, driver: r.client.facts).kind, .newFirmware)
        r.driver.status = KeysFixtures.statusBytes(present: false, decline: .descriptor)
        r.seconds(2); XCTAssertTrue(r.client.facts.declinedFirmware)
        r.driver.status = KeysFixtures.statusBytes(present: false, decline: .notArmed)
        r.seconds(2); XCTAssertFalse(r.client.facts.declinedFirmware, "any other decline is no reason to say the firmware changed")
    }

    func testArmedAndNotHeldIsTheNextConnectAndHeldIsTheDriver() {
        let r = Rig(queue: q)
        r.memory = memory; r.path = .driver
        r.client.start()
        XCTAssertEqual(EngineKeysSource.decide(wants: .driver, hasMemory: true, sharedLayoutKnown: true, driver: r.client.facts).kind, .nextConnect)
        r.driver.status = KeysFixtures.statusBytes(present: true)
        r.seconds(2)
        XCTAssertEqual(EngineKeysSource.decide(wants: .driver, hasMemory: true, sharedLayoutKnown: true, driver: r.client.facts).kind, .driver)
        XCTAssertEqual(r.held, [true])
    }

    func testAnArmThatFailsDropsTheConnectionAndTellsTheFeed() {
        let r = Rig(queue: q)
        r.memory = memory; r.path = .driver
        r.driver.status = KeysFixtures.statusBytes(present: true)
        r.client.start()
        XCTAssertEqual(r.held, [true])
        r.driver.reachable = false
        r.seconds(2)
        XCTAssertFalse(r.client.isConnected); XCTAssertEqual(r.held, [true, false]); XCTAssertTrue(r.driver.closed)
        XCTAssertNotNil(r.client.facts.tooOld, "it says why")
    }

    // MARK: Pushes, gaps and new nonces

    private func started(held: Bool = true) -> Rig {
        let r = Rig(queue: q)
        r.memory = memory; r.path = .driver
        r.driver.snapshot = KeysFixtures.snapshotBytes(sequence: 0, reports: [:])
        r.driver.status = KeysFixtures.statusBytes(present: held)
        r.client.start()
        r.snapshots = []; r.pushes = []
        return r
    }

    func testPushesInSequenceAreHandedOnAndOnlyTheInterface1SlotIsRead() {
        let r = started()
        let before = r.client.resyncs
        for n in 1...3 { r.driver.feed!(KeysFixtures.pushWords(reportID: 1, sequence: UInt64(n), payload: KeysFixtures.keyReport([0x1E]))) }
        XCTAssertEqual(r.pushes.map(\.sequence), [1, 2, 3]); XCTAssertEqual(r.client.resyncs, before, "no gap: no snapshot")
        r.driver.feed!(KeysFixtures.pushWords(slot: 1, reportID: 1, sequence: 1, payload: KeysFixtures.keyReport()))
        r.driver.feed!([1, 2, 3])
        XCTAssertEqual(r.pushes.count, 3, "interface 5's slot and a malformed push are not this client's")
    }

    func testAGapInTheSequenceAsksForTheSnapshotAndTheStalePushIsNotAppliedTwice() {
        let r = started()
        r.driver.feed!(KeysFixtures.pushWords(reportID: 1, sequence: 1, payload: KeysFixtures.keyReport([0x1E])))
        r.driver.snapshot = KeysFixtures.snapshotBytes(sequence: 3, reports: [1: KeysFixtures.keyReport()])      // pushes 2 and 3 were lost; the up was one of them
        r.driver.feed!(KeysFixtures.pushWords(reportID: 3, sequence: 4, payload: KeysFixtures.consumerReport(0x02)))
        XCTAssertEqual(r.snapshots.count, 1, "the snapshot was fetched")
        XCTAssertEqual(r.snapshots[0].slots[0].entries[1]?.payload, KeysFixtures.keyReport(), "and says the key list is empty")
        XCTAssertEqual(r.pushes.map(\.sequence), [1, 4], "push 4 follows the snapshot at 3, so it counts")
        r.driver.feed!(KeysFixtures.pushWords(reportID: 1, sequence: 2, payload: KeysFixtures.keyReport([0x1E])))
        XCTAssertEqual(r.pushes.map(\.sequence), [1, 4], "an older push that comes in late is dropped")
    }

    func testAPushTheSnapshotAlreadyCoversIsNotAppliedAgain() {
        let r = started()
        r.driver.snapshot = KeysFixtures.snapshotBytes(sequence: 9, reports: [1: KeysFixtures.keyReport([0x1E])])
        r.driver.feed!(KeysFixtures.pushWords(reportID: 1, sequence: 9, payload: KeysFixtures.keyReport([0x1E])))      // the first push of this connection
        XCTAssertEqual(r.snapshots.count, 1); XCTAssertEqual(r.pushes.count, 0, "the snapshot holds it")
        r.driver.feed!(KeysFixtures.pushWords(reportID: 1, sequence: 10, payload: KeysFixtures.keyReport()))
        XCTAssertEqual(r.pushes.map(\.sequence), [10])
    }

    func testANewNonceAsksForTheSnapshotAndStartsTheSequenceOver() {
        let r = started()
        r.driver.feed!(KeysFixtures.pushWords(reportID: 1, sequence: 50, payload: KeysFixtures.keyReport([0x1E])))
        XCTAssertEqual(r.pushes.count, 1)
        r.driver.snapshot = KeysFixtures.snapshotBytes(nonce: 0x9999, sequence: 1, reports: [1: KeysFixtures.keyReport()])
        r.snapshots = []
        r.driver.feed!(KeysFixtures.pushWords(reportID: 1, sequence: 2, nonce: 0x9999, payload: KeysFixtures.keyReport([0x1F])))
        XCTAssertEqual(r.snapshots.count, 1, "another driver process: the whole picture again")
        XCTAssertEqual(r.snapshots[0].nonce, 0x9999)
        XCTAssertEqual(r.pushes.map(\.sequence), [50, 2], "and the sequence of the new process counts from its own snapshot")
    }

    func testAFailedSnapshotIsAskedForAgainAtTheNextTick() {
        let r = started()
        r.driver.snapshot = [1, 2, 3]
        r.driver.feed!(KeysFixtures.pushWords(reportID: 1, sequence: 5, payload: KeysFixtures.keyReport()))
        XCTAssertEqual(r.snapshots.count, 0)
        XCTAssertEqual(r.pushes.map(\.sequence), [5], "the push still counts")
        let n = r.client.resyncs
        r.driver.snapshot = KeysFixtures.snapshotBytes(sequence: 5, reports: [:])
        r.seconds(2)
        XCTAssertEqual(r.client.resyncs, n + 1); XCTAssertEqual(r.snapshots.count, 1)
    }

    func testANewConnectionStartsWithTheSnapshot() {
        let r = Rig(queue: q)
        r.memory = memory; r.path = .driver
        r.driver.snapshot = KeysFixtures.snapshotBytes(sequence: 12, reports: [1: KeysFixtures.keyReport([0x1E])])
        r.client.start()
        XCTAssertEqual(r.snapshots.count, 1, "keys that are down when the engine connects are known at once")
    }

    func testTheSlotGoingAwayTellsTheFeedAndTheNextClaimsFirstPushStartsFromTheSnapshot() {
        let r = started()
        r.driver.feed!(KeysFixtures.pushWords(reportID: 1, sequence: 1, payload: KeysFixtures.keyReport([0x1E])))
        XCTAssertEqual(r.held, [true])
        r.driver.status = KeysFixtures.statusBytes(present: false)
        r.seconds(2)
        XCTAssertEqual(r.held, [true, false])
        r.driver.snapshot = KeysFixtures.snapshotBytes(sequence: 1, reports: [:])
        r.driver.feed!(KeysFixtures.pushWords(reportID: 1, first: true, sequence: 2, payload: KeysFixtures.keyReport()))
        XCTAssertEqual(r.held, [true, false, true]); XCTAssertEqual(r.pushes.last?.isFirstAfterStart, true)
    }

    // MARK: Sleep and wake (D3)

    func testAfterAWakeAStillSlotIsKickedOnceAndThenSaidToBeStalled() {
        let r = started()
        r.driver.status = KeysFixtures.statusBytes(present: true, packets: 500)
        r.seconds(2)
        r.client.willSleep()
        r.client.didWake()
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 0)
        r.sched.advance(by: 2900); XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 0, "3 s after the wake, not before")
        r.sched.advance(by: 100)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 1, "the packet count has not moved: one kick, reads only")
        XCTAssertEqual(r.driver.last(KeysProbeProtocol.Selector.kick), [1], "interface 1's slot")
        XCTAssertFalse(r.client.facts.stalled)
        r.sched.advance(by: 3000)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 1, "kicked once only")
        XCTAssertTrue(r.client.facts.stalled)
        XCTAssertEqual(EngineKeysSource.decide(wants: .driver, hasMemory: true, sharedLayoutKnown: true, driver: r.client.facts).kind, .stalled)
        r.driver.status = KeysFixtures.statusBytes(present: true, packets: 501)
        r.seconds(2)
        XCTAssertFalse(r.client.facts.stalled, "the first packet clears it")
    }

    func testAfterAWakeAFlowingSlotIsNotKicked() {
        let r = started()
        r.driver.status = KeysFixtures.statusBytes(present: true, packets: 500)
        r.seconds(2)
        r.client.didWake()
        for n in 1...5 {                                                            // a real slot's count moves between every two ticks
            r.driver.status = KeysFixtures.statusBytes(present: true, packets: UInt64(500 + 400 * n))
            r.sched.advance(by: 2000)
            XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 0)
        }
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 0); XCTAssertFalse(r.client.facts.stalled)
    }

    func testAKickAfterAMovedCountAfterTheKickClearsTheCheck() {
        let r = started()
        r.driver.status = KeysFixtures.statusBytes(present: true, packets: 500)
        r.seconds(2)
        r.client.didWake()
        r.sched.advance(by: 3000)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 1)
        r.driver.status = KeysFixtures.statusBytes(present: true, packets: 520)
        r.sched.advance(by: 3000)
        XCTAssertFalse(r.client.facts.stalled, "the kick worked")
    }

    func testAWakeWithNothingHeldChecksNothing() {
        let r = started(held: false)
        r.client.didWake()
        r.sched.advance(by: 10_000)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 0)
    }

    func testTheDriversOwnStallFlagIsStalledToo() {
        let r = started()
        r.driver.status = KeysFixtures.statusBytes(present: true, stalled: true)
        r.seconds(2)
        XCTAssertTrue(r.client.facts.stalled)
    }

    // MARK: K2f: the flow check of every tick while held

    func testAHeldSlotWhosePacketCountDidNotMoveIsKickedOnceThenStalledAndMovementClearsIt() {
        let r = started()
        r.driver.status = KeysFixtures.statusBytes(present: true, packets: 500)
        r.seconds(2)                                                                // the baseline
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 0)
        r.driver.status = KeysFixtures.statusBytes(present: true, packets: 1700)
        r.seconds(2)                                                                // moved: nothing
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 0); XCTAssertFalse(r.client.facts.stalled)
        r.seconds(2)                                                                // no movement: one kick, reads only
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 1)
        XCTAssertEqual(r.driver.last(KeysProbeProtocol.Selector.kick), [1], "interface 1's slot")
        XCTAssertFalse(r.client.facts.stalled)
        r.seconds(2)                                                                // still none: stalled, and no second kick
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 1)
        XCTAssertTrue(r.client.facts.stalled)
        XCTAssertEqual(EngineKeysSource.decide(wants: .driver, hasMemory: true, sharedLayoutKnown: true, driver: r.client.facts).kind, .stalled)
        r.seconds(6)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 1, "kicked once, not every tick"); XCTAssertTrue(r.client.facts.stalled)
        r.driver.status = KeysFixtures.statusBytes(present: true, packets: 1800)
        r.seconds(2)
        XCTAssertFalse(r.client.facts.stalled, "movement clears it")
        r.seconds(2)                                                                // stopped again later: a new round starts with a kick
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 2); XCTAssertFalse(r.client.facts.stalled)
    }

    func testMovementAfterTheKickMeansNoStall() {
        let r = started()
        r.driver.status = KeysFixtures.statusBytes(present: true, packets: 500)
        r.seconds(4)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 1)
        r.driver.status = KeysFixtures.statusBytes(present: true, packets: 560)
        r.seconds(2)
        XCTAssertFalse(r.client.facts.stalled)
        for n in 1...5 {
            r.driver.status = KeysFixtures.statusBytes(present: true, packets: UInt64(900 + 400 * n))
            r.seconds(2)
        }
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 1, "a flowing slot is never kicked again")
    }

    func testTheDriversReadsIdleFlagKicksAtOnce() {
        let r = started()
        r.driver.status = KeysFixtures.statusBytes(present: true, packets: 500)
        r.seconds(2)
        r.driver.status = KeysFixtures.statusBytes(present: true, packets: 900, readsIdle: true)      // packets moved, but the driver says nothing is in flight
        r.seconds(2)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 1, "readsIdle: one kick")
        XCTAssertFalse(r.client.facts.stalled)
        r.driver.status = KeysFixtures.statusBytes(present: true, packets: 1300, readsIdle: true)
        r.seconds(2)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 1); XCTAssertTrue(r.client.facts.stalled, "still idle at the next tick")
        r.driver.status = KeysFixtures.statusBytes(present: true, packets: 1800)
        r.seconds(2)
        XCTAssertFalse(r.client.facts.stalled)
    }

    func testNothingHeldIsNeverKicked() {
        let r = started(held: false)
        r.seconds(20)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 0); XCTAssertFalse(r.client.facts.stalled)
    }

    func testTheFlowCheckAlsoRunsInSharedModeWhileAHeldFeedIsRead() {
        let r = Rig(queue: q)
        r.driver.status = KeysFixtures.statusBytes(present: true, packets: 500)
        r.client.start()
        r.seconds(4)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.kick), 1)
        r.seconds(2)
        XCTAssertTrue(r.client.facts.stalled)
        XCTAssertEqual(r.driver.count(KeysProbeProtocol.Selector.arm), 0)
    }

    // MARK: K2f: resyncs are logged once, keys let go at the status

    func testEachResyncIsOneLogLineWithItsReasonAndSequencesAndNeverOnePerPush() {
        let r = started()
        r.logs = []
        for n in 1...50 { r.driver.feed!(KeysFixtures.pushWords(reportID: 1, sequence: UInt64(n), payload: KeysFixtures.keyReport([0x1E]))) }
        XCTAssertEqual(r.logs.filter { $0.contains("resync") }.count, 0, "pushes in order log nothing")
        r.driver.snapshot = KeysFixtures.snapshotBytes(sequence: 59, reports: [:])
        r.driver.feed!(KeysFixtures.pushWords(reportID: 1, sequence: 60, payload: KeysFixtures.keyReport()))
        XCTAssertEqual(r.logs.count, 1)
        XCTAssertTrue(r.logs[0].contains("gap") && r.logs[0].contains("expected 51") && r.logs[0].contains("got 60") && r.logs[0].contains("sequence 59"), r.logs[0])
        r.driver.snapshot = KeysFixtures.snapshotBytes(nonce: 0x9999, sequence: 1, reports: [:])
        r.driver.feed!(KeysFixtures.pushWords(reportID: 1, sequence: 2, nonce: 0x9999, payload: KeysFixtures.keyReport()))
        XCTAssertEqual(r.logs.count, 2)
        XCTAssertTrue(r.logs[1].contains("new driver process"), r.logs[1])
        for n in 3...40 { r.driver.feed!(KeysFixtures.pushWords(reportID: 1, sequence: UInt64(n), nonce: 0x9999, payload: KeysFixtures.keyReport())) }
        XCTAssertEqual(r.logs.count, 2, "no line per push")
    }

    func testAStatusThatSaysNotHeldEndsTheFeedAtOnceEvenWhenTheClientNeverSawItHeld() {
        let r = started(held: false)
        XCTAssertGreaterThan(r.feedEnded, 0, "a status that says slot 0 is not held tells the feed (a waiting snapshot is stale)")
        let n = r.feedEnded
        r.seconds(2)
        XCTAssertEqual(r.feedEnded, n + 1, "on every such status")
        r.driver.status = KeysFixtures.statusBytes(present: true)
        r.seconds(2)
        XCTAssertEqual(r.feedEnded, n + 1, "not while held")
        r.driver.status = KeysFixtures.statusBytes(present: false)
        r.seconds(2)
        XCTAssertEqual(r.held, [true, false], "and the held change reaches the feed first, in the same status")
        XCTAssertEqual(r.feedEnded, n + 2)
    }

    func testTheConnectionEndingTellsTheFeed() {
        let r = started()
        let n = r.feedEnded
        r.client.stop()
        XCTAssertEqual(r.feedEnded, n + 1)
    }
}
