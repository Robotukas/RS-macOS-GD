import XCTest
@testable import GDHub

/// O1b of docs/plans/omega-plan.md: the device descriptions (step 0), the registry that loads them, the USB presence counting and
/// what a listed device says. Pure data and a source scan; nothing here opens a device.
final class DeviceRegistryTests: XCTestCase {
    private func file(_ name: String, _ json: String) -> (name: String, data: Data) { (name, Data(json.utf8)) }

    private func json(id: String, ids: [(String, String, String)], name: String = "Some Pad") -> String {
        let items = ids.map { #"{"vendorId":"\#($0.0)","productId":"\#($0.1)","role":"\#($0.2)"}"# }.joined(separator: ",")
        return #"{"id":"\#(id)","displayName":"\#(name)","identities":[\#(items)]}"#
    }

    // MARK: Descriptions

    @MainActor
    func testTheEnvisionDescriptionIsPinnedToTheDevice() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gdhub-registry-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let device = EnvisionProDevice(layout: nil, store: MappingStore(url: dir.appendingPathComponent("m.json")))
        let d = DeviceRegistry.envision
        XCTAssertEqual(d.id, device.id)
        XCTAssertEqual(d.id, DeviceRegistry.envisionID)
        XCTAssertEqual(d.displayName, device.displayName)
        XCTAssertEqual(d.identities.map { [$0.vendorId, $0.productId] }, device.matchList.map { [$0.vendorId, $0.productId] })
        XCTAssertEqual(d.identities.first { $0.role == "linked" }?.productId, EnvisionProDevice.linkedProductId)
        XCTAssertEqual(d.identities.first { $0.role == "idle" }?.productId, EnvisionProDevice.idleProductId)
        XCTAssertNil(d.problem)
    }

    func testTheOmegaFileDecodesWithItsFourIdentities() throws {
        let files = DeviceRegistry.bundledFiles()
        let omega = try XCTUnwrap(files.first { $0.name == "omega-device.json" })
        let d = try JSONDecoder().decode(DeviceDescription.self, from: omega.data)
        XCTAssertEqual(d.id, "omega")
        XCTAssertEqual(d.displayName, "SCUF Omega")
        XCTAssertEqual(d.identities, [DeviceIdentity(vendorId: 0x1b1c, productId: 0x3a29, role: "linked"),
                                      DeviceIdentity(vendorId: 0x1b1c, productId: 0x3a2a, role: "pcMode"),
                                      DeviceIdentity(vendorId: 0x1b1c, productId: 0x3a28, role: "cable"),
                                      DeviceIdentity(vendorId: 0x1b1c, productId: 0x3a27, role: "cablePlayStation")])
        XCTAssertNil(d.problem)
    }

    func testTheBundledRegistryListsTheEnvisionFirstThenTheOmega() {
        XCTAssertEqual(DeviceRegistry.all.map(\.id), ["envision-pro", "omega"])
        XCTAssertEqual(DeviceRegistry.listed.map(\.id), ["omega"])
    }

    func testIdsDecodeFromHexStringsAndPlainIntegers() throws {
        let d = try JSONDecoder().decode(DeviceDescription.self, from: Data(
            #"{"id":"x","displayName":"X","identities":[{"vendorId":"0x1B1C","productId":14889,"role":"linked"},{"vendorId":6940,"productId":"3a2a","role":"cable"}]}"#.utf8))
        XCTAssertEqual(d.identities, [DeviceIdentity(vendorId: 0x1b1c, productId: 14889, role: "linked"),
                                      DeviceIdentity(vendorId: 6940, productId: 0x3a2a, role: "cable")])
    }

    func testADescriptionRoundTripsAsHexStrings() throws {
        let data = try JSONEncoder().encode(DeviceRegistry.envision)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"0x3a08\""))
        XCTAssertEqual(try JSONDecoder().decode(DeviceDescription.self, from: data), DeviceRegistry.envision)
    }

    // MARK: Loading

    func testABrokenFileIsSkippedAndTheRestLoad() {
        let loaded = DeviceRegistry.load(files: [
            file("a-device.json", "{ not json"),
            file("b-device.json", json(id: "b", ids: [("0x1111", "0x0001", "linked")])),
            file("c-device.json", #"{"id":"c","displayName":"C"}"#),
        ])
        XCTAssertEqual(loaded.map(\.id), ["envision-pro", "b"])
    }

    func testAnInvalidDescriptionIsRefused() {
        let loaded = DeviceRegistry.load(files: [
            file("a-device.json", json(id: "", ids: [("0x1111", "0x0001", "linked")])),
            file("b-device.json", json(id: "b", ids: [])),
            file("c-device.json", json(id: "c", ids: [("0x1111", "0x0003", "linked"), ("0x1111", "0x0003", "idle")])),
            file("d-device.json", json(id: "d", ids: [("0x1111", "0x0004", "")])),
            file("e-device.json", json(id: "e", ids: [("0x1111", "0x0005", "linked")])),
        ])
        XCTAssertEqual(loaded.map(\.id), ["envision-pro", "e"])
    }

    func testADuplicateIdOrASharedIdentityIsRefused() {
        let loaded = DeviceRegistry.load(files: [
            file("one-device.json", json(id: "dup", ids: [("0x1111", "0x0001", "linked")])),
            file("two-device.json", json(id: "dup", ids: [("0x1111", "0x0002", "linked")])),
            file("three-device.json", json(id: "three", ids: [("0x1111", "0x0001", "linked")])),   // shares dup's identity
            file("four-device.json", json(id: "four", ids: [("0x1b1c", "0x3a08", "linked")])),      // shares the Envision's
            file("five-device.json", json(id: "envision-pro", ids: [("0x1111", "0x0009", "linked")])),
            file("six-device.json", json(id: "six", ids: [("0x1111", "0x0006", "linked")])),
        ])
        XCTAssertEqual(loaded.map(\.id), ["envision-pro", "dup", "six"])
        XCTAssertEqual(loaded[1].identities.map(\.productId), [1], "the first by id keeps it")
    }

    func testBundledDescriptionsAreSortedById() {
        let loaded = DeviceRegistry.load(files: [
            file("z-device.json", json(id: "zeta", ids: [("0x1111", "0x0001", "linked")])),
            file("a-device.json", json(id: "alpha", ids: [("0x1111", "0x0002", "linked")])),
        ])
        XCTAssertEqual(loaded.map(\.id), ["envision-pro", "alpha", "zeta"])
    }

    // MARK: Status

    private let omega = DeviceDescription(id: "omega", displayName: "SCUF Omega", identities: [
        DeviceIdentity(vendorId: 0x1b1c, productId: 0x3a28, role: "cable"),
        DeviceIdentity(vendorId: 0x1b1c, productId: 0x3a29, role: "linked"),
        DeviceIdentity(vendorId: 0x1b1c, productId: 0x3a2a, role: "pcMode"),
    ])

    private func ids(_ products: Int...) -> Set<USBID> { Set(products.map { USBID(vendor: 0x1b1c, product: $0) }) }

    func testStatusFromThePresentIdentities() {
        XCTAssertEqual(ListedDeviceStatus.from(present: [], description: omega), .disconnected)
        XCTAssertEqual(ListedDeviceStatus.from(present: ids(0x1234), description: omega), .disconnected)
        XCTAssertEqual(ListedDeviceStatus.from(present: [USBID(vendor: 0x9999, product: 0x3a29)], description: omega), .disconnected)
        XCTAssertEqual(ListedDeviceStatus.from(present: ids(0x3a29), description: omega), .pluggedIn(role: "linked"))
        XCTAssertEqual(ListedDeviceStatus.from(present: ids(0x3a2a), description: omega), .pluggedIn(role: "pcMode"))
        XCTAssertEqual(ListedDeviceStatus.from(present: ids(0x3a28), description: omega), .pluggedIn(role: "cable"))
        XCTAssertEqual(ListedDeviceStatus.from(present: ids(0x3a28, 0x3a2a), description: omega), .pluggedIn(role: "pcMode"))
        XCTAssertEqual(ListedDeviceStatus.from(present: ids(0x3a28, 0x3a29, 0x3a2a), description: omega), .pluggedIn(role: "linked"))
    }

    func testTheStatusWords() {
        XCTAssertEqual(ListedDeviceStatus.disconnected.label, "Disconnected")
        XCTAssertEqual(ListedDeviceStatus.disconnected.label, ControllerStatus.disconnected.label)
        XCTAssertEqual(ListedDeviceStatus.pluggedIn(role: "cable").label, "Plugged in by cable")
        XCTAssertEqual(ListedDeviceStatus.pluggedIn(role: "cablePlayStation").label, "Plugged in by cable")
        XCTAssertEqual(ListedDeviceStatus.pluggedIn(role: "linked").label, "Receiver plugged in")
        XCTAssertEqual(ListedDeviceStatus.pluggedIn(role: "pcMode").label, "Receiver plugged in")
        XCTAssertEqual(ListedDeviceStatus.pluggedIn(role: "idle").label, "Receiver plugged in")
    }

    @MainActor
    func testAListedDeviceFollowsThePresentSet() {
        let device = ListedDevice(description: omega)
        XCTAssertEqual(device.status, .disconnected)
        XCTAssertEqual(device.id, "omega")
        XCTAssertEqual(device.displayName, "SCUF Omega")
        device.update(present: ids(0x3a29))
        XCTAssertEqual(device.status, .pluggedIn(role: "linked"))
        device.update(present: [])
        XCTAssertEqual(device.status, .disconnected)
    }

    func testThePresenceCounterKeepsACountPerPair() {
        var c = USBPresenceCounter()
        let a = USBID(vendor: 1, product: 2)
        XCTAssertTrue(c.present.isEmpty)
        c.removed(a)                                    // an unknown pair going away is nothing
        XCTAssertTrue(c.present.isEmpty)
        c.added(a)
        c.added(a)
        XCTAssertEqual(c.present, [a])
        c.removed(a)
        XCTAssertEqual(c.present, [a], "one of two is still there")
        c.removed(a)
        XCTAssertTrue(c.present.isEmpty)
    }

    /// The watch can be armed and put away on this Mac (it only reads the registry); the first look is always reported.
    @MainActor
    func testTheWatcherReportsItsFirstLookAndStopsCleanly() {
        let watcher = USBPresenceWatcher(ids: [USBID(vendor: 0xFFFF, product: 0xFFFE)])    // a pair nothing uses
        var looks: [Set<USBID>] = []
        watcher.onChange = { looks.append($0) }
        watcher.start()
        watcher.start()                                 // a second start does nothing
        XCTAssertEqual(looks, [[]])
        watcher.stop()
        watcher.stop()
        XCTAssertTrue(watcher.present.isEmpty)
    }

    // MARK: Selection

    func testAnUnknownSelectionFallsBackToTheEnvision() {
        XCTAssertEqual(DeviceSelection.key, "selectedDevice")
        XCTAssertEqual(DeviceSelection.resolved("nothing", listed: ["omega"]), "envision-pro")
        XCTAssertEqual(DeviceSelection.resolved("", listed: ["omega"]), "envision-pro")
        XCTAssertEqual(DeviceSelection.resolved("omega", listed: []), "envision-pro", "a device that is no longer listed")
        XCTAssertEqual(DeviceSelection.resolved("omega", listed: ["omega"]), "omega")
        XCTAssertEqual(DeviceSelection.resolved("envision-pro", listed: ["omega"]), "envision-pro")
    }

    // MARK: Source scan

    /// The watch reads the registry and nothing else (the Omega plan's safety rule 1). The seize option stays forbidden here: the one file that may name it
    /// is the engine's `KeyListReader.swift` (the owner's word, 2026-12-10 09:09; allow-listed in `ListeningSafetyTests.seizeAllowList`).
    func testTheUSBWatcherNeverOpensOrAsksAnything() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GDHub/HID/USBPresenceWatcher.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(source.contains("IOServiceAddMatchingNotification"), "the scan is reading the right file")
        for word in ["IOHIDDeviceOpen", "IOHIDDeviceSetReport", "IOHIDDeviceGetReport", "IOHIDDeviceSetValue", "IOHIDDeviceGetValue",
                     "kIOHIDOptionsTypeSeizeDevice", "DeviceRequest", "IOServiceOpen", "USB Serial Number", "kUSBSerialNumberString",
                     "SerialNumber"] {
            XCTAssertFalse(source.contains(word), "USBPresenceWatcher.swift must not contain \(word)")
        }
    }
}
