import XCTest
@testable import GDHub

/// O5a of docs/plans/omega-plan.md §5: the in-flight file gains `deviceID` (missing = envision-pro, so a file an older build wrote still reads and an
/// older build reads this one), and the takeover refuses to adopt or restore a file of another device. A fake controller, a fake clock and a throw-away folder.
@ControlActor
final class ControllerInflightDeviceTests: ControllerTakeoverTestCase {
    private let changed = ControllerChangeState(keyTableCopy: [UInt8](repeating: 1, count: 32), keyTableCopyRead: true, keyTableWritten: true,
                                                softwareMode: true, opened: [0])

    // MARK: The file

    func testTheFileNamesItsDeviceAndAMissingNameIsTheEnvision() throws {
        let file = ControllerInflightFile(pid: 9, processStart: 1, state: changed)
        XCTAssertEqual(file.deviceID, "envision-pro", "the default is the Envision's")
        try store.write(file)
        let text = try XCTUnwrap(String(data: Data(contentsOf: store.url), encoding: .utf8))
        XCTAssertTrue(text.contains("\"deviceID\" : \"envision-pro\""))
        let other = ControllerInflightFile(pid: 9, processStart: 1, state: changed, deviceID: "omega")
        try store.write(other)
        XCTAssertEqual(try XCTUnwrap(store.read()).deviceID, "omega")
        // A file an older build wrote has no deviceID: it is the Envision's.
        let old = Data(#"{"pid":5,"processStart":1,"keyTableWritten":false,"softwareMode":true,"opened":[]}"#.utf8)
        try old.write(to: store.url)
        let read = try XCTUnwrap(store.read())
        XCTAssertEqual(read.deviceID, "envision-pro")
        XCTAssertEqual(read.pid, 5)
        XCTAssertTrue(read.softwareMode)
        // An empty name is no name.
        try Data(#"{"deviceID":"","pid":5,"keyTableWritten":false,"softwareMode":true,"opened":[]}"#.utf8).write(to: store.url)
        XCTAssertEqual(try XCTUnwrap(store.read()).deviceID, "envision-pro")
    }

    /// The file as the build before this one reads it (the same synthesized shape, no `deviceID`): it ignores the new key and reads the rest.
    func testAnOlderBuildStillReadsTheFile() throws {
        struct OlderFile: Codable { var pid: Int32; var processStart: Double?; var keyTableCopy: [UInt8]?; var keyTableCopyRead: Bool?
            var keyTableWritten: Bool; var softwareMode: Bool; var opened: [UInt8] }
        let data = try JSONEncoder().encode(ControllerInflightFile(pid: 31, processStart: 2, state: changed, deviceID: "omega"))
        let older = try JSONDecoder().decode(OlderFile.self, from: data)
        XCTAssertEqual(older.pid, 31)
        XCTAssertTrue(older.softwareMode)
        XCTAssertEqual(older.opened, [0])
    }

    func testTheEnvisionsFileLivesWhereItAlwaysDid() {
        XCTAssertEqual(ControllerInflightStore.defaultURL, MappingStore.defaultURL(fileName: "dev-runs/.controller-inflight"))
        XCTAssertEqual(ControllerInflightStore.forDevice(.device("omega")).url, MappingStore.defaultURL(fileName: "devices/omega/state/controller-inflight"))
    }

    // MARK: The takeover

    func testTheTakeoverWritesItsOwnDeviceIntoTheFile() async throws {
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        XCTAssertEqual(try XCTUnwrap(store.read()).deviceID, "envision-pro")
        XCTAssertEqual(takeover.deviceID, "envision-pro")
    }

    func testAFileOfAnotherDeviceIsNeitherAdoptedNorRestoredNorRemoved() async throws {
        try store.write(ControllerInflightFile(pid: 777, processStart: 1, state: changed, deviceID: "omega"))   // a dead process's, as far as anyone can tell
        device.mode = 2
        takeover = await makeTakeover()
        XCTAssertFalse(takeover.isChanged, "its state is not this device's")
        XCTAssertFalse(takeover.showsGiveBack, "nothing of this device to give back")
        XCTAssertFalse(takeover.externallyChanged)
        XCTAssertFalse(takeover.sleepControlHidden)
        control.statusChanged(active: true)
        await settle(2)
        XCTAssertEqual(device.mode, 2, "the controller was not given back anything: that is not this device's job")
        XCTAssertTrue(device.trace.filter { $0.hasPrefix("set") }.isEmpty, "nothing was written to the controller: \(device.trace)")
        let file = try XCTUnwrap(store.read())
        XCTAssertEqual(file.deviceID, "omega", "left exactly where it was")
        XCTAssertEqual(file.pid, 777)
        XCTAssertTrue(file.softwareMode)
        takeover.giveBack()
        await settle()
        XCTAssertEqual(try XCTUnwrap(store.read()).pid, 777, "even a give-back does not remove it")
    }

    func testAFileOfAnotherDeviceIsNotOverwrittenByThisDevicesOwnChange() async throws {
        try store.write(ControllerInflightFile(pid: 777, processStart: 1, state: changed, deviceID: "omega"))
        takeover = await makeTakeover()
        await activate()
        let lease = try beginLease()
        _ = await lease.perform(.softwareMode)
        XCTAssertEqual(try XCTUnwrap(store.read()).deviceID, "omega", "this copy does not write over another device's file")
        XCTAssertEqual(try XCTUnwrap(store.read()).pid, 777)
    }

    func testAFileOfThisDeviceIsAdoptedAsAlways() async throws {
        try writeFile(pid: 777, state: changed)                       // no deviceID given: the Envision's
        device.mode = 2
        takeover = await makeTakeover()
        XCTAssertTrue(takeover.isChanged)
        XCTAssertTrue(takeover.showsGiveBack)
        control.statusChanged(active: true)
        await settle(2)
        XCTAssertEqual(device.mode, 1)
        XCTAssertFalse(store.exists)
    }

    func testATakeoverOfAnotherDeviceAdoptsItsOwnFileAndNotTheEnvisions() async throws {
        let mine = ControllerTakeover(control: control, store: store, deviceID: "omega", scheduler: clock.scheduler,
                                      now: { [clock] in clock!.now }, pid: ownPid, processStart: 1_000, isProcessAlive: { _, _ in false })
        clock.watch(mine)
        try store.write(ControllerInflightFile(pid: 777, processStart: 1, state: changed))                     // the Envision's (no deviceID given)
        mine.refreshFile()
        XCTAssertFalse(mine.isChanged, "the Envision's file is not the Omega's takeover's to adopt")
        try store.write(ControllerInflightFile(pid: 778, processStart: 1, state: changed, deviceID: "omega"))
        mine.refreshFile()
        XCTAssertTrue(mine.isChanged, "its own is")
    }
}
