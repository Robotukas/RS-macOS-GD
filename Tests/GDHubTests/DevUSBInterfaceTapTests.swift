import XCTest
@testable import GDHub

/// The USB-interface listener of a listening run (docs/plans/omega-plan.md §8, "Answers" 2026-12-05): which interfaces it opens, which
/// endpoint it reads, what it does when an interface is held, fails or goes away, and that it closes everything. The backend is a fake;
/// nothing touches a device.
@MainActor
final class DevUSBInterfaceTapTests: XCTestCase {
    private typealias F = ListenFixtures
    private let immediate: DevUSBInterfaceTap.Hop = { work in MainActor.assumeIsolated(work) }

    private let hid = DevUSBInterfaceClass(number: 0, interfaceClass: 3, subClass: 0, interfaceProtocol: 0)
    private let xinput = F.xinputClass

    private struct Rig {
        let tap: DevUSBInterfaceTap
        let backend: FakeUSBInterfaceBackend
        let opened: FakeOpenedInterface
    }

    private func match(_ interfaces: [DevUSBInterfaceMatch]? = [F.xinputMatch], products: [Int] = [F.productId, F.otherProductId]) -> DevMatch {
        DevMatch(vendorId: F.vendorId, productIds: products, usbInterfaces: interfaces)
    }

    private func rig(_ m: DevMatch? = nil, endpoints: [DevUSBEndpoint] = F.xinputEndpoints) -> Rig {
        let backend = FakeUSBInterfaceBackend()
        let opened = FakeOpenedInterface(endpoints: endpoints)
        backend.interfaces[50] = opened
        let tap = DevUSBInterfaceTap(match: m ?? match(), backend: backend, hop: immediate)
        return Rig(tap: tap, backend: backend, opened: opened)
    }

    private func device(product: Int = F.productId, id: UInt64 = 7, _ interfaces: [DevUSBInterfaceCandidate]? = nil) -> DevUSBDeviceArrival {
        DevUSBDeviceArrival(deviceId: id, vendorId: F.vendorId, productId: product, productString: F.productName, bcdDevice: 0x0402,
                            interfaces: interfaces ?? [DevUSBInterfaceCandidate(id: 40, usb: hid), DevUSBInterfaceCandidate(id: 50, usb: xinput)])
    }

    private final class Log {
        var changes: [DevInterfaceChange] = []
        var reports: [(Int, Int, [UInt8], UInt64)] = []
        var notes: [String] = []
    }

    private func listen(_ r: Rig) -> Log {
        let log = Log()
        r.tap.onInterface = { change, _ in log.changes.append(change) }
        r.tap.onReport = { src, id, bytes, t in log.reports.append((src, id, bytes, t)) }
        r.tap.onNote = { text, _ in log.notes.append(text) }
        return log
    }

    // MARK: Choosing (pure)

    func testAnInterfaceIsChosenByItsClassTriple() {
        let specs = [F.xinputMatch]
        XCTAssertTrue(DevUSBInterfaceSelect.matches(xinput, specs: specs))
        XCTAssertFalse(DevUSBInterfaceSelect.matches(hid, specs: specs))
        XCTAssertFalse(DevUSBInterfaceSelect.matches(DevUSBInterfaceClass(number: 5, interfaceClass: 255, subClass: 93, interfaceProtocol: 2), specs: specs))
        XCTAssertFalse(DevUSBInterfaceSelect.matches(DevUSBInterfaceClass(number: 5, interfaceClass: 255, subClass: 94, interfaceProtocol: 1), specs: specs))
        XCTAssertFalse(DevUSBInterfaceSelect.matches(xinput, specs: []))
        XCTAssertTrue(DevUSBInterfaceSelect.matches(hid, specs: specs + [DevUSBInterfaceMatch(interfaceClass: 3, subClass: 0, interfaceProtocol: 0)]))
    }

    func testAHeldInterfaceIsSkippedAndAFreeOneIsOpened() {
        XCTAssertEqual(DevUSBInterfaceSelect.decide(DevUSBInterfaceCandidate(id: 1, usb: xinput)), .open)
        XCTAssertEqual(DevUSBInterfaceSelect.decide(DevUSBInterfaceCandidate(id: 1, usb: xinput, heldBy: ["SomeDriver"])), .skipHeld(["SomeDriver"]))
    }

    func testOnlyAnInterruptInEndpointIsEverChosen() throws {
        let inInterrupt = DevUSBEndpoint(address: 0x84, attributes: 0x03, maxPacketSize: 32)
        let outInterrupt = DevUSBEndpoint(address: 0x03, attributes: 0x03, maxPacketSize: 32)
        let inBulk = DevUSBEndpoint(address: 0x81, attributes: 0x02, maxPacketSize: 64)
        let outBulk = DevUSBEndpoint(address: 0x02, attributes: 0x02, maxPacketSize: 64)
        let inIso = DevUSBEndpoint(address: 0x83, attributes: 0x01, maxPacketSize: 64)
        let chosen = try XCTUnwrap(DevUSBInterfaceSelect.readableEndpoint([outInterrupt, inInterrupt]))
        XCTAssertEqual(chosen.address, 0x84)
        XCTAssertEqual(chosen.maxPacketSize, 32)
        XCTAssertEqual(DevUSBInterfaceSelect.readableEndpoint(F.xinputEndpoints)?.address, 0x84)
        XCTAssertNil(DevUSBInterfaceSelect.readableEndpoint([outInterrupt]), "an OUT endpoint is refused")
        XCTAssertNil(DevUSBInterfaceSelect.readableEndpoint([outBulk]), "a bulk-only-OUT interface is refused")
        XCTAssertNil(DevUSBInterfaceSelect.readableEndpoint([outBulk, inBulk]), "a bulk IN endpoint is not an interrupt one")
        XCTAssertNil(DevUSBInterfaceSelect.readableEndpoint([inIso]))
        XCTAssertNil(DevUSBInterfaceSelect.readableEndpoint([DevUSBEndpoint(address: 0x84, attributes: 0x03, maxPacketSize: 0)]))
        XCTAssertNil(DevUSBInterfaceSelect.readableEndpoint([]))
        XCTAssertEqual(DevUSBInterfaceSelect.readableEndpoint([DevUSBEndpoint(address: 0x81, attributes: 0x03, maxPacketSize: 0x0808)])?.maxPacketSize, 8,
                       "the multiplier bits of wMaxPacketSize are not part of the size")
    }

    // MARK: The tap

    func testItOpensTheListedInterfaceOnlyAndReadsItsInEndpointOnly() throws {
        let r = rig()
        let log = listen(r)
        r.tap.start()
        XCTAssertEqual(r.backend.started, [F.vendorId])
        r.backend.arrive(device())
        XCTAssertEqual(r.backend.opened, [50], "the HID interface 40 is not opened")
        XCTAssertEqual(r.opened.readAddresses, [0x84], "the IN endpoint, and no other")
        XCTAssertEqual(r.tap.openCount, 1)
        guard case .attached(let info)? = log.changes.first else { return XCTFail("no attach") }
        XCTAssertEqual(info.src, DevUSBInterfaceTap.firstSource)
        XCTAssertEqual(info.vendorId, F.vendorId)
        XCTAssertEqual(info.productId, F.productId)
        XCTAssertEqual(info.productString, F.productName)
        XCTAssertEqual(info.bcdDevice, 0x0402)
        XCTAssertEqual(info.maxInputReportSize, 32)
        XCTAssertNil(info.descriptor, "no HID descriptor")
        XCTAssertEqual(info.usbRead, DevUSBInterfaceRead(number: 5, interfaceClass: 255, subClass: 93, interfaceProtocol: 1, endpointAddress: 0x84, maxPacketSize: 32))
        XCTAssertEqual(log.notes, [])
    }

    func testPacketsAreDeliveredAsReportsOfIdZeroWithTheirTimeInOrder() throws {
        let r = rig()
        let log = listen(r)
        r.tap.start()
        r.backend.arrive(device())
        let packets = [F.xinputPacket(buttons: 0x1000), F.xinputPacket(buttons: 0), F.xinputPacket(lt: 9)]
        for (i, p) in packets.enumerated() { r.opened.onPacket?(p, UInt64(1_000 + i)) }
        XCTAssertEqual(log.reports.map(\.0), [1000, 1000, 1000])
        XCTAssertEqual(log.reports.map(\.1), [0, 0, 0])
        XCTAssertEqual(log.reports.map(\.2), packets)
        XCTAssertEqual(log.reports.map(\.3), [1000, 1001, 1002])
    }

    func testNothingOpensWithoutAListOfInterfacesOrProducts() {
        for m in [match(nil), match([]), match([F.xinputMatch], products: [])] {
            let r = rig(m)
            r.tap.start()
            XCTAssertEqual(r.backend.started, [], "no watch")
            XCTAssertFalse(r.tap.isRunning)
            r.backend.arrive(device())
            XCTAssertEqual(r.backend.opened, [])
        }
    }

    func testAnotherProductOrVendorIsLeftAlone() {
        let r = rig(match(products: [F.otherProductId]))
        r.tap.start()
        r.backend.arrive(device(product: F.productId))
        XCTAssertEqual(r.backend.opened, [])
        var d = device(product: F.otherProductId)
        d.vendorId = 0x1234
        r.backend.arrive(d)
        XCTAssertEqual(r.backend.opened, [])
        r.backend.arrive(device(product: F.otherProductId))
        XCTAssertEqual(r.backend.opened, [50])
    }

    func testAnInterfaceHeldByADriverIsNotOpenedAndTheRunIsToldWhy() {
        let r = rig()
        let log = listen(r)
        r.tap.start()
        r.backend.arrive(device([DevUSBInterfaceCandidate(id: 50, usb: xinput, heldBy: ["SomeGamePadDriver"])]))
        XCTAssertEqual(r.backend.opened, [], "never opened")
        XCTAssertEqual(r.opened.readAddresses, [])
        XCTAssertEqual(log.changes, [])
        XCTAssertEqual(log.notes.count, 1)
        XCTAssertTrue(log.notes[0].contains("held by another driver"), log.notes[0])
        XCTAssertTrue(log.notes[0].contains("SomeGamePadDriver"), log.notes[0])
        XCTAssertTrue(log.notes[0].contains("5 (class 255/93/1)"), log.notes[0])
    }

    func testAnOpenThatFailsIsRecordedAndNothingElseHappens() {
        let r = rig()
        let log = listen(r)
        r.backend.openError[50] = NSError(domain: "IOUSBHost", code: -536870174, userInfo: [NSLocalizedDescriptionKey: "not permitted"])
        r.tap.start()
        r.backend.arrive(device())
        XCTAssertEqual(log.changes, [])
        XCTAssertEqual(r.tap.openCount, 0)
        XCTAssertEqual(log.notes.count, 1)
        XCTAssertTrue(log.notes[0].contains("could not be opened"), log.notes[0])
        XCTAssertTrue(log.notes[0].contains("not permitted"), log.notes[0])
        XCTAssertTrue(log.notes[0].contains("-536870174"), log.notes[0])
        XCTAssertEqual(r.opened.closes, 0)
    }

    func testAnInterfaceWithNoInterruptInEndpointIsClosedAgainAtOnce() {
        let r = rig(endpoints: [DevUSBEndpoint(address: 0x03, attributes: 0x03, maxPacketSize: 32), DevUSBEndpoint(address: 0x02, attributes: 0x02, maxPacketSize: 64)])
        let log = listen(r)
        r.tap.start()
        r.backend.arrive(device())
        XCTAssertEqual(r.opened.readAddresses, [], "no pipe for an OUT or bulk endpoint")
        XCTAssertEqual(r.opened.closes, 1)
        XCTAssertEqual(log.changes, [])
        XCTAssertTrue(log.notes.first?.contains("no interrupt IN endpoint") == true, "\(log.notes)")
    }

    func testAReadThatCannotStartIsClosedAndSaid() {
        let r = rig()
        let log = listen(r)
        r.opened.readError = NSError(domain: "IOUSBHost", code: 5)
        r.tap.start()
        r.backend.arrive(device())
        XCTAssertEqual(r.opened.closes, 1)
        XCTAssertEqual(r.tap.openCount, 0)
        XCTAssertEqual(log.changes.count, 2, "attached, then detached")
        XCTAssertTrue(log.notes.first?.contains("could not be read") == true, "\(log.notes)")
    }

    func testAReadFailureDuringTheRunClosesTheInterfaceAndSaysSo() {
        let r = rig()
        let log = listen(r)
        r.tap.start()
        r.backend.arrive(device())
        r.opened.onFailure?("the read ended with status 0xe00002ed")
        XCTAssertEqual(r.opened.closes, 1)
        XCTAssertEqual(r.tap.openCount, 0)
        XCTAssertEqual(log.changes.last, .detached(src: 1000))
        XCTAssertTrue(log.notes.first?.contains("stopped being read") == true && log.notes.first?.contains("0xe00002ed") == true, "\(log.notes)")
        r.opened.onPacket?(F.xinputPacket(), 1)
        XCTAssertEqual(log.reports.count, 0, "a late packet is dropped")
    }

    func testTheSameArrivalSeenTwiceOpensOnce() {
        let r = rig()
        r.tap.start()
        r.backend.arrive(device())
        r.backend.arrive(device())
        XCTAssertEqual(r.backend.opened, [50])
        XCTAssertEqual(r.tap.openCount, 1)
    }

    func testWhenTheDeviceLeavesTheInterfaceIsClosedAndDetachedAndAReplugOpensAgainWithANewNumber() {
        let r = rig()
        let log = listen(r)
        r.tap.start()
        r.backend.arrive(device())
        r.backend.leave(99)
        XCTAssertEqual(r.tap.openCount, 1, "another device's departure changes nothing")
        r.backend.leave(7)
        XCTAssertEqual(r.opened.closes, 1)
        XCTAssertEqual(r.tap.openCount, 0)
        XCTAssertEqual(log.changes.last, .detached(src: 1000))
        r.backend.arrive(device())
        guard case .attached(let again)? = log.changes.last else { return XCTFail("no second attach") }
        XCTAssertEqual(again.src, 1001)
    }

    func testStopClosesEverythingStopsTheBackendAndDropsLatePackets() {
        let r = rig()
        let log = listen(r)
        r.tap.start()
        r.backend.arrive(device())
        r.tap.stop()
        XCTAssertEqual(r.opened.closes, 1)
        XCTAssertEqual(r.backend.stops, 1)
        XCTAssertEqual(r.tap.openCount, 0)
        XCTAssertFalse(r.tap.isRunning)
        r.opened.onPacket?(F.xinputPacket(), 5)
        XCTAssertEqual(log.reports.count, 0)
        r.backend.arrive(device(id: 8))
        XCTAssertEqual(r.backend.opened, [50], "nothing opens after Stop")
        r.tap.stop()
        XCTAssertEqual(r.opened.closes, 1, "a second Stop closes nothing twice")
        XCTAssertEqual(r.backend.stops, 1)
    }

    func testTheRealPacketHopKeepsPacketsInOrder() async throws {
        let backend = FakeUSBInterfaceBackend()
        let opened = FakeOpenedInterface(endpoints: F.xinputEndpoints)
        backend.interfaces[50] = opened
        let tap = DevUSBInterfaceTap(match: match(), backend: backend)
        var got: [UInt8] = []
        tap.onReport = { _, _, bytes, _ in got.append(bytes[4]) }
        tap.start()
        backend.arrive(device())
        let packet = opened.onPacket
        DispatchQueue.global().async { for i in 0..<20 { packet?(F.xinputPacket(lt: UInt8(i)), UInt64(i)) } }
        for _ in 0..<100 where got.count < 20 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(got, (0..<20).map { UInt8($0) })
        tap.stop()
    }
}
