import XCTest
@testable import GDHub

/// K2c of docs/plans/omega-keys-driver-plan.md: the `omegaKeysPath` switch, the firmware memory (written when the shared reader sees the pinned descriptor,
/// in a folder of the test's own), the status the engine publishes (`EngineKeysSource`, rows 1 to 7 of the approved mockup), and the wiring of all of it in
/// `OmegaPadParts` (the readers are never started: nothing here opens a device).
final class OmegaKeysSourceTests: XCTestCase {
    private var folder: URL!
    private let q = DispatchQueue(label: "p")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-k2c-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    // MARK: The switch

    func testTheSwitchIsSharedUnlessItSaysDriver() {
        XCTAssertEqual(OmegaKeysPath(defaultsValue: nil), .shared, "off by default")
        XCTAssertEqual(OmegaKeysPath(defaultsValue: "shared"), .shared)
        XCTAssertEqual(OmegaKeysPath(defaultsValue: "driver"), .driver)
        XCTAssertEqual(OmegaKeysPath(defaultsValue: " Driver\n"), .driver)
        for odd: Any in ["", "both", "drivers", 1, true, ["driver"]] { XCTAssertEqual(OmegaKeysPath(defaultsValue: odd), .shared, "\(odd): a value this build does not know never arms") }
        XCTAssertEqual(OmegaKeysPath.defaultsKey, "omegaKeysPath")
    }

    func testTheSwitchIsReadFromTheDefaultsLiveEachTime() throws {
        let suite = "gdhub-k2c-\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        XCTAssertEqual(OmegaKeysPath.current(defaults: d), .shared)
        d.set("driver", forKey: OmegaKeysPath.defaultsKey)
        XCTAssertEqual(OmegaKeysPath.current(defaults: d), .driver)
        d.set("shared", forKey: OmegaKeysPath.defaultsKey)
        XCTAssertEqual(OmegaKeysPath.current(defaults: d), .shared)
    }

    // MARK: The firmware memory

    func testTheMemoryIsWrittenOnceAtomicallyAndReadBackValidated() throws {
        let store = ReceiverFirmwareStore(url: folder.appendingPathComponent("devices/omega/state/receiver-firmware.json"))
        XCTAssertNil(store.load())
        let data = KeysFixtures.descriptorData()
        let m = try XCTUnwrap(ReceiverFirmwareMemory(bcdDevice: 0x0123, descriptor: data))
        XCTAssertTrue(store.record(m), "written (the folder is made)")
        XCTAssertFalse(store.record(m), "unchanged: not written again")
        let back = try XCTUnwrap(store.load())
        XCTAssertEqual(back, m)
        XCTAssertEqual(back.descriptorLength, data.count)
        XCTAssertEqual(back.validatedDescriptor(pin: KeysFixtures.keyList.descriptorSHA256), data)
        XCTAssertNil(back.validatedDescriptor(pin: String(repeating: "0", count: 64)), "a memory that is not the pin's is not used")
        var edited = back; edited.descriptorBase64 = Data(data.dropLast()).base64EncodedString()
        XCTAssertNil(edited.validatedDescriptor(pin: KeysFixtures.keyList.descriptorSHA256), "the bytes and their length and hash must agree")
        let m2 = try XCTUnwrap(ReceiverFirmwareMemory(bcdDevice: 0x0124, descriptor: data))
        XCTAssertTrue(store.record(m2), "a new firmware is written")
        XCTAssertEqual(store.load()?.bcdDevice, 0x0124)
        XCTAssertNil(ReceiverFirmwareMemory(bcdDevice: nil, descriptor: data)); XCTAssertNil(ReceiverFirmwareMemory(bcdDevice: 0, descriptor: data))
        XCTAssertNil(ReceiverFirmwareMemory(bcdDevice: 0x0123, descriptor: Data()))
    }

    func testTheMemoryHoldsNothingPrivate() throws {
        let m = try XCTUnwrap(ReceiverFirmwareMemory(bcdDevice: 0x0123, descriptor: KeysFixtures.descriptorData()))
        let json = String(decoding: try JSONEncoder().encode(m), as: UTF8.self)
        XCTAssertTrue(Set(["schema", "bcdDevice", "descriptorLength", "descriptorSHA256", "descriptorBase64"]).isSuperset(of: Set(((try JSONSerialization.jsonObject(with: Data(json.utf8))) as! [String: Any]).keys)),
                      "only these five fields: no serial, no path, no name")
    }

    func testTheFileLivesBesideTheOtherStateFilesOfTheController() {
        let files = DeviceFiles.device("omega")
        XCTAssertEqual(files.receiverFirmware, "devices/omega/state/receiver-firmware.json")
        XCTAssertTrue(files.ownPaths.contains(files.receiverFirmware))
        XCTAssertTrue(files.receiverFirmwareURL.path.hasSuffix("devices/omega/state/receiver-firmware.json"))
        XCTAssertFalse(files.receiverFirmwareURL.path.contains("/Library/Application Support/GDHub/"), "under the tests the data folder is a throw-away one")
    }

    // MARK: What the engine publishes

    private func facts(_ change: (inout EngineKeysSource.DriverFacts) -> Void = { _ in }) -> EngineKeysSource.DriverFacts {
        var f = EngineKeysSource.DriverFacts(); change(&f); return f
    }

    func testEveryRowOfTheMockupIsOneSituation() {
        func decide(_ wants: OmegaKeysPath, memory: Bool = true, layout: Bool? = true, _ f: EngineKeysSource.DriverFacts) -> EngineKeysSource.Kind {
            EngineKeysSource.decide(wants: wants, hasMemory: memory, sharedLayoutKnown: layout, driver: f).kind
        }
        XCTAssertEqual(decide(.driver, facts { $0.held = true }), .driver, "1")
        XCTAssertEqual(decide(.shared, facts()), .shared, "2")
        XCTAssertEqual(decide(.shared, memory: false, layout: nil, facts()), .shared, "2: no memory matters not in shared")
        XCTAssertEqual(decide(.driver, facts()), .nextConnect, "3")
        XCTAssertEqual(decide(.driver, facts { $0.tooOld = (27, "protocol 1") }), .driverTooOld, "4")
        XCTAssertEqual(decide(.driver, memory: false, layout: nil, facts()), .checkingReceiver, "5")
        XCTAssertEqual(decide(.driver, facts { $0.declinedFirmware = true }), .newFirmware, "6: the driver declined")
        XCTAssertEqual(decide(.driver, layout: false, facts()), .newFirmware, "6: the shared reader saw a descriptor that is not the pin")
        XCTAssertEqual(decide(.shared, layout: false, facts()), .newFirmware, "6: also while the switch says shared")
        XCTAssertEqual(decide(.driver, facts { $0.held = true; $0.stalled = true }), .stalled, "7")
        // Order: a driver that is too old wins over a missing memory; a held driver wins over everything but a stall.
        XCTAssertEqual(decide(.driver, memory: false, layout: nil, facts { $0.tooOld = (nil, "missing") }), .driverTooOld)
        XCTAssertEqual(decide(.driver, memory: false, layout: false, facts { $0.held = true }), .driver)
        XCTAssertEqual(decide(.shared, facts { $0.held = true }), .driver, "switched back, still held until the next off/on")
    }

    func testTheReasonAndTheBuildTravelWithTheCase() {
        let old = EngineKeysSource.decide(wants: .driver, hasMemory: true, sharedLayoutKnown: true, driver: facts { $0.tooOld = (27, "the keys driver speaks protocol 1") })
        XCTAssertEqual(old, EngineKeysSource(.driverTooOld, reason: "the keys driver speaks protocol 1", driverBuild: 27))
        XCTAssertNotNil(EngineKeysSource.decide(wants: .driver, hasMemory: false, sharedLayoutKnown: nil, driver: facts()).reason)
        XCTAssertNil(EngineKeysSource.decide(wants: .shared, hasMemory: false, sharedLayoutKnown: nil, driver: facts()).reason)
    }

    func testTheStatusFieldIsAdditiveAndAnOlderFileDecodes() throws {
        var s = EngineDeviceStatus(id: "omega", status: "active", driving: true, layoutKnown: true)
        XCTAssertNil(s.keysSource)
        let old = try JSONEncoder().encode(s)
        XCTAssertNil(try JSONDecoder().decode(EngineDeviceStatus.self, from: old).keysSource, "an older engine's status has none")
        s.keysSource = EngineKeysSource(.driverTooOld, reason: "r", driverBuild: 27)
        let back = try JSONDecoder().decode(EngineDeviceStatus.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.keysSource, s.keysSource)
        let text = String(decoding: try JSONEncoder().encode(s.keysSource), as: UTF8.self)
        XCTAssertTrue(text.contains("\"driverTooOld\""), text)
        XCTAssertEqual(Set(["driver", "shared", "nextConnect", "driverTooOld", "checkingReceiver", "newFirmware", "stalled"]),
                       Set([EngineKeysSource.Kind.driver, .shared, .nextConnect, .driverTooOld, .checkingReceiver, .newFirmware, .stalled].map(\.rawValue)),
                       "rows 8 (the engine is away) and 9 (the controller is off) are the app's")
    }

    // MARK: OmegaPadParts

    private final class NoBackend: XInputUSBBackend {
        var onInterface: ((XInputInterfaceInfo) -> Void)?
        var onDeviceLeft: ((UInt64) -> Void)?
        func start(vendorId: Int, productId: Int) {}
        func stop() {}
        func open(interface id: UInt64, onEvent: @escaping (XInputUSBEvent) -> Void) throws -> XInputUSBOpened { throw NSError(domain: "none", code: 1) }
    }

    private final class Effects: PadArbiterEffects {
        func releaseHeldOutputs() {}
        func padNeutral() {}
        func resetEchoState() {}
        func setMapping(forDevice id: String) {}
        func controllerStatus(_ status: ControllerStatus) {}
        func invalidateMapping() {}
        func driverChanged(from: String?, to: String?) {}
    }

    private final class Parts {
        let sched = ManualScheduler()
        let effects = Effects()
        let arbiter: PadArbiter
        let parts: OmegaPadParts
        let fake = FakeKeysDriver()
        var path = OmegaKeysPath.shared
        var connect: ReceiverKeysConnect?
        var connects = 0
        var changes = 0

        init(store: ReceiverFirmwareStore, queue: DispatchQueue) {
            arbiter = PadArbiter(devices: [.init(id: "envision-pro", displayName: "SCUF Envision Pro", hasDriverPath: true),
                                           .init(id: "omega", displayName: "SCUF Omega", hasDriverPath: false)], scheduler: sched, effects: effects)
            var me: Parts!
            parts = OmegaPadParts(description: KeysFixtures.omega, queue: queue, arbiter: arbiter, scheduler: sched, backend: NoBackend(), mapping: .default,
                                  firmwareStore: store, keysPath: { me.path }, keysScheduler: sched, keysConnector: { _ in
                                      me.connects += 1
                                      return me.connect ?? .connected(me.fake)
                                  })
            me = self
            parts.onKeysSourceChange = { [unowned self] in changes += 1 }
        }
        var kind: EngineKeysSource.Kind { parts.keysSource.kind }
        func seen(bcd: Int? = 0x0123, descriptor: Data? = KeysFixtures.descriptorData(), pinned: Bool = true) {
            parts.sharedDescriptorSeen(.init(bcdDevice: bcd, descriptor: descriptor, pinned: pinned), pin: KeysFixtures.pin)
        }
    }

    private func store() -> ReceiverFirmwareStore { ReceiverFirmwareStore(url: folder.appendingPathComponent("receiver-firmware.json")) }

    func testByDefaultTheEnginesKeysAreTheSharedReadersAndNothingIsOpenedOrArmed() {
        let p = Parts(store: store(), queue: q)
        p.parts.receiverKeys.start()
        p.sched.advance(by: 30_000)
        XCTAssertEqual(p.kind, .shared)
        XCTAssertEqual(p.connects, 1, "K2f: shared looks once for a claim left from before an engine restart")
        XCTAssertEqual(p.fake.count(KeysProbeProtocol.Selector.arm), 0); XCTAssertEqual(p.fake.count(KeysProbeProtocol.Selector.disarm), 0)
        XCTAssertTrue(p.fake.closed, "nothing held: let go of again")
        XCTAssertFalse(p.parts.driverFeed.isOpen)
        XCTAssertEqual(p.parts.pad.keysExclusive, nil)
    }

    func testTheSwitchTurnsToDriverWhileItRunsAndTheMemoryComesFromTheSharedReader() throws {
        let p = Parts(store: store(), queue: q)
        p.parts.receiverKeys.start()
        p.path = .driver
        p.sched.advance(by: 2000)
        XCTAssertEqual(p.kind, .checkingReceiver, "no firmware memory yet")
        XCTAssertEqual(p.fake.count(KeysProbeProtocol.Selector.arm), 0)
        XCTAssertGreaterThan(p.changes, 0, "the status was told")
        p.seen()                                                                  // the shared reader opened the interface under the pinned descriptor
        XCTAssertNotNil(p.parts.firmware); XCTAssertTrue(p.parts.driverFeed.layoutKnown)
        XCTAssertEqual(try XCTUnwrap(store().load()).bcdDevice, 0x0123, "kept in the state folder")
        p.sched.advance(by: 2000)
        XCTAssertEqual(p.fake.last(KeysProbeProtocol.Selector.arm), [1, 2, 10_000, 0x0123, UInt64(KeysFixtures.descriptorData().count)])
        XCTAssertEqual(p.kind, .nextConnect)
        p.path = .shared
        p.sched.advance(by: 2000)
        XCTAssertEqual(p.kind, .shared); XCTAssertEqual(p.fake.count(KeysProbeProtocol.Selector.disarm), 1)
    }

    func testAMemoryOfAnEarlierRunIsLoadedAndArmedAtOnce() throws {
        let s = store()
        s.record(try XCTUnwrap(ReceiverFirmwareMemory(bcdDevice: 0x0300, descriptor: KeysFixtures.descriptorData())))
        let p = Parts(store: s, queue: q)
        p.path = .driver
        XCTAssertNotNil(p.parts.firmware); XCTAssertTrue(p.parts.driverFeed.layoutKnown)
        p.parts.receiverKeys.start()
        XCTAssertEqual(p.fake.last(KeysProbeProtocol.Selector.arm)?[3], 0x0300)
        XCTAssertEqual(p.kind, .nextConnect)
    }

    func testADamagedMemoryIsNotUsed() throws {
        try Data("{\"nonsense\":1}".utf8).write(to: folder.appendingPathComponent("receiver-firmware.json"))
        var bad = try XCTUnwrap(ReceiverFirmwareMemory(bcdDevice: 0x0300, descriptor: KeysFixtures.descriptorData()))
        bad.descriptorBase64 = Data([1, 2, 3]).base64EncodedString()
        let s = ReceiverFirmwareStore(url: folder.appendingPathComponent("bad.json"))
        s.record(bad)
        let p = Parts(store: s, queue: q)
        XCTAssertNil(p.parts.firmware); XCTAssertFalse(p.parts.driverFeed.layoutKnown)
    }

    func testADescriptorThatIsNotThePinIsNewFirmwareAndIsNeverRemembered() {
        let p = Parts(store: store(), queue: q)
        p.seen(descriptor: Data([1, 2, 3]), pinned: false)
        XCTAssertEqual(p.kind, .newFirmware)
        XCTAssertNil(store().load()); XCTAssertNil(p.parts.firmware)
        p.seen()
        XCTAssertEqual(p.kind, .shared, "the pinned descriptor again")
    }

    func testAChangedFirmwareIsRememberedAndTheNextRenewalCarriesIt() throws {
        let p = Parts(store: store(), queue: q)
        p.path = .driver
        p.seen(bcd: 0x0123)
        p.parts.receiverKeys.start()
        p.seen(bcd: 0x0124)
        p.sched.advance(by: 2000)
        XCTAssertEqual(p.fake.last(KeysProbeProtocol.Selector.arm)?[3], 0x0124)
        XCTAssertEqual(store().load()?.bcdDevice, 0x0124)
        p.seen(bcd: nil)
        XCTAssertEqual(p.parts.firmware?.bcdDevice, 0x0124, "no bcdDevice read: the memory stays as it was")
    }

    func testAnOldDriverIsSharedWithTheBuildForTheApp() {
        let p = Parts(store: store(), queue: q)
        p.path = .driver
        p.seen()
        p.connect = .tooOld(build: 27, note: "the keys driver speaks protocol 1")
        p.parts.receiverKeys.start()
        XCTAssertEqual(p.kind, .driverTooOld); XCTAssertEqual(p.parts.keysSource.driverBuild, 27)
        XCTAssertEqual(p.fake.calls.count, 0)
        XCTAssertNil(p.parts.pad.keysExclusive, "the shared path is untouched")
    }

    func testTheDriverHoldingTheKeysOpensTheFeedThroughTheMuxExclusiveAndTheKeySilenceIsNotArmed() throws {
        let p = Parts(store: store(), queue: q)
        p.path = .driver
        p.seen()
        p.fake.status = KeysFixtures.statusBytes(present: true)
        p.parts.receiverKeys.start()
        XCTAssertEqual(p.kind, .driver)
        XCTAssertTrue(p.parts.driverFeed.isOpen)
        XCTAssertEqual(p.parts.keySource.active, .driver)
        XCTAssertEqual(p.parts.pad.keysExclusive, true, "the pad is told exclusive: no key silence, GDHub types every key")
        p.fake.feed!(KeysFixtures.pushWords(reportID: 1, sequence: 1, payload: KeysFixtures.keyReport([0x1E])))
        XCTAssertEqual(p.parts.pad.keyChanges, 1, "the push reached the pad through the feed and the mux")
        // The controller goes off: the slot is gone, the feed closes, the pad is no longer exclusive.
        p.fake.status = KeysFixtures.statusBytes(present: false)
        p.sched.advance(by: 2000)
        XCTAssertFalse(p.parts.driverFeed.isOpen); XCTAssertNil(p.parts.pad.keysExclusive); XCTAssertEqual(p.kind, .nextConnect)
        // Sleep: nothing is down to let go of, and no check is left running.
        p.parts.keysWillSleep(); p.parts.keysDidWake()
    }

    func testSleepLetsGoOfTheDriversKeys() {
        let p = Parts(store: store(), queue: q)
        p.path = .driver
        p.seen()
        p.fake.status = KeysFixtures.statusBytes(present: true)
        p.parts.receiverKeys.start()
        var told: [String] = []
        p.parts.driverFeed.onKeys = { id, bits, u in told.append("\(id):\(bits):\(u)") }
        p.fake.feed!(KeysFixtures.pushWords(reportID: 1, sequence: 1, payload: KeysFixtures.keyReport([0x1E])))
        told = []
        p.parts.keysWillSleep()
        XCTAssertEqual(told, ["1:0:[]"])
    }

    /// K2f finding 5: in shared mode the engine still reads a feed the driver holds from before an engine restart, without ever arming.
    func testSharedModeReadsAHeldFeedLeftFromBeforeAnEngineRestartAndNeverArms() {
        let p = Parts(store: store(), queue: q)
        p.seen()
        p.fake.status = KeysFixtures.statusBytes(present: true)
        p.parts.receiverKeys.start()
        XCTAssertEqual(p.kind, .driver, "switched to shared, but the driver still holds it")
        XCTAssertTrue(p.parts.driverFeed.isOpen); XCTAssertEqual(p.parts.keySource.active, .driver)
        p.fake.feed!(KeysFixtures.pushWords(reportID: 1, sequence: 1, payload: KeysFixtures.keyReport([0x1E])))
        XCTAssertEqual(p.parts.pad.keyChanges, 1)
        p.sched.advance(by: 20_000)
        XCTAssertEqual(p.fake.count(KeysProbeProtocol.Selector.arm), 0)
        p.fake.status = KeysFixtures.statusBytes(present: false)
        p.sched.advance(by: 2000)
        XCTAssertFalse(p.parts.driverFeed.isOpen); XCTAssertNil(p.parts.pad.keysExclusive); XCTAssertEqual(p.kind, .shared)
    }

    /// K2f finding 6: the snapshot the connect fetched while nothing was held is not replayed when the driver claims later.
    func testAStaleSnapshotFromTheConnectIsNotReplayedAtALaterClaim() {
        let p = Parts(store: store(), queue: q)
        p.path = .driver
        p.seen()
        p.fake.snapshot = KeysFixtures.snapshotBytes(sequence: 5, reports: [1: KeysFixtures.keyReport([0x1E])])
        p.fake.status = KeysFixtures.statusBytes(present: false)
        p.parts.receiverKeys.start()
        p.fake.status = KeysFixtures.statusBytes(present: true)
        p.sched.advance(by: 2000)
        XCTAssertTrue(p.parts.driverFeed.isOpen)
        XCTAssertEqual(p.parts.pad.keyChanges, 0, "the old snapshot's key never reaches the pad")
    }
}
