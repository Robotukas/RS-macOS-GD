import XCTest
import IOKit
@testable import GDHub

// D8b: the driver's keyboard and mouse as the engine drives them (docs/plans/driver-keyboard-mouse-plan.md, "Engine"): the identities and
// descriptors, the report builders, `DriverHIDSink` (what is down, the reports, the queue hand-off), `KeyDevices` (made when the driver connects)
// and `KeysPath`. Nothing here opens the driver or posts an event.

/// A transport that records every call by slot; each slot's create answers come from a queue (then `createResult`).
final class FakeKeyTransport: PadTransport, @unchecked Sendable {
    enum Call: Equatable {
        case create(slot: UInt8, product: UInt32)
        case destroy(UInt8)
        case post(slot: UInt8, bytes: [UInt8])
        case neutral(UInt8)
        case heartbeat
    }
    private let log = Locked<[Call]>([])
    private let answers = Locked<[UInt8: [kern_return_t]]>([:])
    var createResult: kern_return_t = KERN_SUCCESS
    var heartbeatResult: kern_return_t = KERN_SUCCESS

    var calls: [Call] { log.get() }
    func clear() { log.update { $0.removeAll() } }
    /// The answers the next creates of `slot` give, in order.
    func answer(slot: UInt8, _ krs: [kern_return_t]) { answers.update { $0[slot] = krs } }

    func createDevice(_ spec: DeviceSpec) -> kern_return_t {
        log.update { $0.append(.create(slot: spec.slot.rawValue, product: spec.productID)) }
        return answers.update { a -> kern_return_t in
            guard var list = a[spec.slot.rawValue], !list.isEmpty else { return createResult }
            let first = list.removeFirst()
            a[spec.slot.rawValue] = list
            return first
        }
    }
    func destroyDevice(slot: UInt8) -> kern_return_t { log.update { $0.append(.destroy(slot)) }; return KERN_SUCCESS }
    func post(slot: UInt8, report: [UInt8]) -> kern_return_t { log.update { $0.append(.post(slot: slot, bytes: report)) }; return KERN_SUCCESS }
    func postNeutral(slot: UInt8) -> kern_return_t { log.update { $0.append(.neutral(slot)) }; return KERN_SUCCESS }
    func heartbeat() -> kern_return_t { log.update { $0.append(.heartbeat) }; return heartbeatResult }

    var posts: [(slot: UInt8, bytes: [UInt8])] {
        calls.compactMap { if case .post(let s, let b) = $0 { return (s, b) } else { return nil } }
    }
    var creates: [UInt8] { calls.compactMap { if case .create(let s, _) = $0 { return s } else { return nil } } }
    var heartbeats: Int { calls.filter { $0 == .heartbeat }.count }
}

// MARK: - Identities and descriptors

final class DriverHIDIdentityTests: XCTestCase {
    private func u32(_ b: [UInt8], _ o: Int) -> UInt32 { (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[o + $1]) << UInt32(8 * $1) } }
    private func u16(_ b: [UInt8], _ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
    private func text(_ b: [UInt8], _ o: Int) -> String {
        String(decoding: b[o...].prefix { $0 != 0 }, as: UTF8.self)
    }

    func testTheDescriptorsHaveTheSizesOfDesign47() throws {
        XCTAssertEqual(DriverHIDIdentities.keyboardDescriptor.count, 90)
        XCTAssertEqual(DriverHIDIdentities.mouseDescriptor.count, 75)
        let kb = try HIDReportSizer.parse(DriverHIDIdentities.keyboardDescriptor)
        XCTAssertEqual(kb.inputs, [.init(1, 31), .init(2, 3)])
        XCTAssertEqual(kb.outputs, [.init(1, 2)], "the LEDs: accepted and ignored")
        XCTAssertEqual(kb.features, [])
        let mouse = try HIDReportSizer.parse(DriverHIDIdentities.mouseDescriptor)
        XCTAssertEqual(mouse.inputs, [.init(1, 8)])
        XCTAssertEqual(mouse.outputs, [])
        XCTAssertEqual(kb.inputs[0].length, DriverHIDReports.keyboardLength)
        XCTAssertEqual(kb.inputs[1].length, DriverHIDReports.mediaLength)
        XCTAssertEqual(mouse.inputs[0].length, DriverHIDReports.mouseLength)
    }

    func testTheDescriptorsAreTheBytesOfDesign47() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/plans/driverkit-dext-design.md")
        let doc = try String(contentsOf: url, encoding: .utf8)
        let section = try XCTUnwrap(doc.components(separatedBy: "### 4.7 Keyboard and pointer").last?.components(separatedBy: "\n---").first)
        let fences = section.components(separatedBy: "```").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
        XCTAssertEqual(fences.count, 2)
        func bytes(_ f: String) -> [UInt8] {
            let hex = f.split(separator: "\n").map { $0.components(separatedBy: "//").first ?? "" }.joined(separator: " ")
            return [UInt8](hex: hex)
        }
        XCTAssertEqual(bytes(fences[0]), DriverHIDIdentities.keyboardDescriptor)
        XCTAssertEqual(bytes(fences[1]), DriverHIDIdentities.mouseDescriptor)
    }

    func testTheKeyboardSpecBytes() throws {
        let b = try DriverHIDIdentities.keyboardSpec().encoded()
        XCTAssertEqual(u32(b, DextProtocol.Offset.magic), DextProtocol.Spec.magic)
        XCTAssertEqual(b[DextProtocol.Offset.slot], 1)
        XCTAssertEqual(b[DextProtocol.Offset.flags], DextProtocol.Spec.flagHIDDefaultBehavior)
        XCTAssertEqual(b[DextProtocol.Offset.inputCount], 2)
        XCTAssertEqual(u32(b, DextProtocol.Offset.vendor), 0x1209)
        XCTAssertEqual(u32(b, DextProtocol.Offset.product), 0x4744)
        XCTAssertEqual(u32(b, DextProtocol.Offset.country), 32)
        XCTAssertEqual(u32(b, DextProtocol.Offset.usagePage), 1)
        XCTAssertEqual(u32(b, DextProtocol.Offset.usage), 6)
        XCTAssertEqual(u16(b, DextProtocol.Offset.descLen), 90)
        XCTAssertEqual(u16(b, DextProtocol.Offset.neutralLen), 34, "31 + 3")
        let t = DextProtocol.Offset.inputTable
        XCTAssertEqual(Array(b[t..<t + 4]), [1, 0, 31, 0])
        XCTAssertEqual(Array(b[t + 4..<t + 8]), [2, 0, 3, 0])
        XCTAssertEqual(text(b, DextProtocol.Offset.transport), "USB")
        XCTAssertEqual(text(b, DextProtocol.Offset.manufacturer), "GDHub")
        XCTAssertEqual(text(b, DextProtocol.Offset.productName), "GDHub Virtual Keyboard")
        XCTAssertEqual(text(b, DextProtocol.Offset.serial), "GDHub-K1")
        XCTAssertEqual(b.count, 256 + 90 + 34)
        XCTAssertEqual(Array(b.suffix(34)), [1] + [UInt8](repeating: 0, count: 30) + [2, 0, 0], "the neutral reports are all zeros after the ID")
    }

    func testTheMouseSpecBytes() throws {
        let b = try DriverHIDIdentities.mouseSpec().encoded()
        XCTAssertEqual(b[DextProtocol.Offset.slot], 2)
        XCTAssertEqual(b[DextProtocol.Offset.flags], DextProtocol.Spec.flagHIDDefaultBehavior)
        XCTAssertEqual(b[DextProtocol.Offset.inputCount], 1)
        XCTAssertEqual(u32(b, DextProtocol.Offset.vendor), 0x1209)
        XCTAssertEqual(u32(b, DextProtocol.Offset.product), 0x4745)
        XCTAssertEqual(u32(b, DextProtocol.Offset.country), 0)
        XCTAssertEqual(u32(b, DextProtocol.Offset.usagePage), 1)
        XCTAssertEqual(u32(b, DextProtocol.Offset.usage), 2)
        XCTAssertEqual(u16(b, DextProtocol.Offset.descLen), 75)
        XCTAssertEqual(u16(b, DextProtocol.Offset.neutralLen), 8)
        let t = DextProtocol.Offset.inputTable
        XCTAssertEqual(Array(b[t..<t + 4]), [1, 0, 8, 0])
        XCTAssertEqual(text(b, DextProtocol.Offset.productName), "GDHub Virtual Mouse")
        XCTAssertEqual(text(b, DextProtocol.Offset.serial), "GDHub-P1")
        XCTAssertEqual(Array(b.suffix(8)), [1, 0, 0, 0, 0, 0, 0, 0])
    }

    func testTheCountryCodeIsOneNamedConstantAndOnlyTheCountryBytesChangeWithIt() throws {
        XCTAssertEqual(DriverHIDIdentities.keyboardCountryCode, 32, "UK/ISO until D8c measures")
        let a = try DriverHIDIdentities.keyboardSpec().encoded()
        let b = try DriverHIDIdentities.keyboardSpec(countryCode: 33).encoded()
        let differing = a.indices.filter { a[$0] != b[$0] }
        XCTAssertEqual(differing, [DextProtocol.Offset.country], "32 and 33 differ in one byte, the country's")
    }

    func testBothSpecsPassTheSameChecksAsTheDriversValidation() throws {
        // `encoded()` enforces the rules of `GDHubSpecValidate`; the slots are the ones the driver accepts.
        XCTAssertNoThrow(try DriverHIDIdentities.keyboardSpec().encoded())
        XCTAssertNoThrow(try DriverHIDIdentities.mouseSpec().encoded())
        XCTAssertEqual(try DriverHIDIdentities.keyboardSpec().slot, .keyboard)
        XCTAssertEqual(try DriverHIDIdentities.mouseSpec().slot, .pointer)
    }
}

// MARK: - Report builders

final class DriverHIDReportTests: XCTestCase {
    func testTheModifiersMapToHIDE0ToE3() {
        XCTAssertEqual(DriverHIDReports.modifierBits([.control]), 0x01, "E0")
        XCTAssertEqual(DriverHIDReports.modifierBits([.shift]), 0x02, "E1")
        XCTAssertEqual(DriverHIDReports.modifierBits([.option]), 0x04, "E2")
        XCTAssertEqual(DriverHIDReports.modifierBits([.command]), 0x08, "E3")
        XCTAssertEqual(DriverHIDReports.modifierBits([.shift, .command]), 0x0A)
        XCTAssertEqual(DriverHIDReports.modifierBits([]), 0)
    }

    func testTheKeyboardReportHasTheIDTheModifierByteAReservedZeroAndTheBitmap() {
        let r = DriverHIDReports.keyboard(modifierBits: 0x0A, usages: [4, 0x1E])
        XCTAssertEqual(r.count, 31)
        XCTAssertEqual(r[0], 0x01)
        XCTAssertEqual(r[1], 0x0A)
        XCTAssertEqual(r[2], 0, "the reserved byte")
        XCTAssertEqual(r[3 + 0], 0x10, "usage 4 (A): byte 0, bit 4")
        XCTAssertEqual(r[3 + 3], 0x40, "usage 0x1E (1): byte 3, bit 6")
        XCTAssertEqual(r.indices.filter { r[$0] != 0 }, [0, 1, 3, 6])
    }

    func testTheBitmapCoversUsages0To0xDFAndNothingElse() {
        let edge = DriverHIDReports.keyboard(modifierBits: 0, usages: [0xDF])
        XCTAssertEqual(edge[3 + 27], 0x80, "the last bit of the 28-byte bitmap")
        let none = DriverHIDReports.keyboard(modifierBits: 0, usages: [0, 0xE0, 0x1FF])
        XCTAssertEqual(none, [0x01] + [UInt8](repeating: 0, count: 30), "usage 0 and the usages above 0xDF set no bit")
        let f19 = DriverHIDReports.keyboard(modifierBits: 0, usages: [0x6E])
        XCTAssertEqual(f19[3 + 13], 0x40, "F19, the highest key the app holds")
    }

    func testAModifierAloneSetsNoBitmapBit() {
        let r = DriverHIDReports.keyboard(modifierBits: DriverHIDReports.modifierBits(.shift), usages: [])
        XCTAssertEqual(r[1], 0x02)
        XCTAssertTrue(r.dropFirst(2).allSatisfy { $0 == 0 })
    }

    func testTheMediaReportIsTheIDAndOneUsageLittleEndian() {
        XCTAssertEqual(DriverHIDReports.media(usage: 0xE9), [0x02, 0xE9, 0x00])
        XCTAssertEqual(DriverHIDReports.media(usage: 0x192), [0x02, 0x92, 0x01])
        XCTAssertEqual(DriverHIDReports.media(usage: 0), [0x02, 0, 0], "none")
    }

    func testTheMouseReportHasTheButtonsAndSignedLittleEndianMoves() {
        XCTAssertEqual(DriverHIDReports.mouse(buttons: 0), [1, 0, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(DriverHIDReports.mouse(buttons: 0b101, dx: -1, dy: 300, wheel: -2, pan: 3),
                       [1, 0b101, 0xFF, 0xFF, 0x2C, 0x01, 0xFE, 0x03])
        XCTAssertEqual(DriverHIDReports.mouse(buttons: 0, dx: 32767, dy: -32767).count, 8)
        XCTAssertEqual(Array(DriverHIDReports.mouse(buttons: 0, dx: 32767, dy: -32767)[2...5]), [0xFF, 0x7F, 0x01, 0x80])
        XCTAssertEqual([MouseButton.left, .right, .middle, .back, .forward].map(DriverHIDReports.buttonBit), [1, 2, 4, 8, 16],
                       "the app's buttons 0-4 are bits 0-4")
    }
}

// MARK: - The sink

final class DriverHIDSinkTests: XCTestCase {
    private var queue: DispatchQueue!
    private var transport: FakeKeyTransport!
    private var sink: DriverHIDSink!

    override func setUp() {
        queue = DispatchQueue(label: "test.vhid.sink")
        transport = FakeKeyTransport()
        sink = DriverHIDSink(queue: queue, transport: transport, location: { CGPoint(x: 5, y: 6) }, displays: { [] })
    }

    /// What reached the driver, once the queue has run.
    private var posts: [(slot: UInt8, bytes: [UInt8])] { queue.sync {}; return transport.posts }
    private func kb(_ mods: UInt8 = 0, _ usages: Set<UInt16> = []) -> [UInt8] { DriverHIDReports.keyboard(modifierBits: mods, usages: usages) }
    private func key(_ usage: UInt16, _ m: KeyModifiers = []) -> KeyChord { KeyChord.key(usage, m)! }

    func testAPlainKeyIsOneReportEachWay() {
        sink.key(key(26), down: true)
        sink.key(key(26), down: false)
        XCTAssertEqual(posts.map(\.slot), [1, 1])
        XCTAssertEqual(posts.map(\.bytes), [kb(0, [26]), kb()])
    }

    func testAChordGoesDownModifiersFirstThenTheKeyAndUpTheKeyFirstThenTheModifiers() {
        sink.key(key(26, [.shift, .command]), down: true)
        XCTAssertEqual(posts.map(\.bytes), [kb(0x0A), kb(0x0A, [26])], "two reports: modifiers, then the key")
        transport.clear()
        sink.key(key(26, [.shift, .command]), down: false)
        XCTAssertEqual(posts.map(\.bytes), [kb(0x0A), kb()], "two reports: the key up, then the modifiers")
    }

    func testAModifierOnlyChordIsOneReportWithNoBitmapBit() throws {
        let chord = try XCTUnwrap(KeyChord.modifiersOnly([.shift]))
        sink.key(chord, down: true)
        sink.key(chord, down: false)
        XCTAssertEqual(posts.map(\.bytes), [kb(0x02), kb()])
    }

    func testTwoOutputsHoldingOneKeyKeepItDownUntilBothLetGo() {
        sink.key(key(26), down: true)                               // W
        sink.key(key(26, [.shift]), down: true)                     // shift+W: the same usage
        XCTAssertEqual(posts.map(\.bytes), [kb(0, [26]), kb(0x02, [26])], "the key is already down: no second key report")
        transport.clear()
        sink.key(key(26), down: false)
        XCTAssertEqual(posts.count, 0, "shift+W still holds it")
        sink.key(key(26, [.shift]), down: false)
        XCTAssertEqual(posts.map(\.bytes), [kb(0x02), kb()], "the key goes with the last, then the modifier")
    }

    func testTwoOutputsHoldingOneModifierKeepItDown() {
        sink.key(key(4, [.shift]), down: true)
        sink.key(key(5, [.shift]), down: true)
        queue.sync {}
        transport.clear()
        sink.key(key(4, [.shift]), down: false)
        XCTAssertEqual(posts.map(\.bytes), [kb(0x02, [5])], "shift stays for the other key")
        sink.key(key(5, [.shift]), down: false)
        XCTAssertEqual(posts.map(\.bytes), [kb(0x02, [5]), kb(0x02), kb()], "the key first, then the last modifier")
    }

    func testAnUpWithoutADownSendsNothing() {
        sink.key(key(26), down: false)
        sink.mouseButton(.left, down: false)
        XCTAssertEqual(posts.count, 0)
    }

    func testTheMediaKeyIsOneAtATimeAndTheLastPressedWins() {
        let up = KeyChord(page: 12, usage: 0xE9)!, down = KeyChord(page: 12, usage: 0xEA)!
        sink.key(up, down: true)
        sink.key(down, down: true)
        sink.key(up, down: false)                                   // not the current one: nothing changes
        XCTAssertEqual(posts.map(\.bytes), [DriverHIDReports.media(usage: 0xE9), DriverHIDReports.media(usage: 0xEA)])
        sink.key(down, down: false)
        XCTAssertEqual(posts.last?.bytes, DriverHIDReports.media(usage: 0))
        XCTAssertEqual(posts.count, 3)
        XCTAssertTrue(posts.allSatisfy { $0.slot == 1 }, "the media report is the keyboard device's")
    }

    func testMouseButtonsAreBitsAndMovesCarryThem() {
        sink.mouseButton(.left, down: true)
        sink.mouseButton(.back, down: true)
        sink.movePointer(to: .zero, dx: 3, dy: -4, dragging: .left)
        sink.mouseButton(.left, down: false)
        XCTAssertEqual(posts.map(\.slot), [2, 2, 2, 2])
        XCTAssertEqual(posts.map(\.bytes), [DriverHIDReports.mouse(buttons: 1), DriverHIDReports.mouse(buttons: 9),
                                            DriverHIDReports.mouse(buttons: 9, dx: 3, dy: -4), DriverHIDReports.mouse(buttons: 8)])
    }

    func testAMoveIgnoresTheLocationAndIsSplitIntoStepsOfAtMost32767() {
        sink.movePointer(to: CGPoint(x: 9999, y: 9999), dx: 70_000, dy: -40_000, dragging: nil)
        XCTAssertEqual(posts.map(\.bytes), [DriverHIDReports.mouse(buttons: 0, dx: 32767, dy: -32767),
                                            DriverHIDReports.mouse(buttons: 0, dx: 32767, dy: -7233),
                                            DriverHIDReports.mouse(buttons: 0, dx: 4466, dy: 0)])
        transport.clear()
        sink.movePointer(to: .zero, dx: 0, dy: 0, dragging: nil)
        XCTAssertEqual(posts.count, 0, "no move, no report")
    }

    func testTheWheelTurnsAtMost127AReportAndUpIsPositive() {
        sink.scroll(lines: 1)
        sink.scroll(lines: -1)
        sink.scroll(lines: 300)
        XCTAssertEqual(posts.map(\.bytes), [DriverHIDReports.mouse(buttons: 0, wheel: 1), DriverHIDReports.mouse(buttons: 0, wheel: -1),
                                            DriverHIDReports.mouse(buttons: 0, wheel: 127), DriverHIDReports.mouse(buttons: 0, wheel: 127),
                                            DriverHIDReports.mouse(buttons: 0, wheel: 46)])
        transport.clear()
        sink.scroll(lines: 0)
        XCTAssertEqual(posts.count, 0)
    }

    func testThePositionFunctionsAreTheSystemOnesThePosterStillUses() {
        XCTAssertEqual(sink.pointerLocation(), CGPoint(x: 5, y: 6))
        XCTAssertEqual(sink.displayBounds(), [])
    }

    func testEveryDriverCallIsMadeOnTheDriverQueueAndTheSinkNeverWaitsForIt() {
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        queue.async { started.signal(); release.wait() }            // the driver queue is busy (a call in flight)
        started.wait()
        sink.key(key(4), down: true)                                // must return at once: async only, never sync
        sink.key(key(4), down: false)
        XCTAssertEqual(transport.posts.count, 0, "nothing reached the driver while its queue was busy")
        XCTAssertEqual(sink.pendingCount, 2)
        release.signal()
        queue.sync {}
        XCTAssertEqual(transport.posts.map(\.bytes), [kb(0, [4]), kb()], "in the order of the calls")
        XCTAssertEqual(sink.pendingCount, 0)
    }

    func testCallsOnTheDriverTransportNeverComeFromTheCallersThread() {
        final class ThreadCheckingTransport: PadTransport, @unchecked Sendable {
            let queue: DispatchQueue
            let offQueue = Locked(0)
            init(queue: DispatchQueue) { self.queue = queue }
            func createDevice(_ spec: DeviceSpec) -> kern_return_t { KERN_SUCCESS }
            func destroyDevice(slot: UInt8) -> kern_return_t { KERN_SUCCESS }
            func post(slot: UInt8, report: [UInt8]) -> kern_return_t {
                if DispatchQueue.getSpecific(key: Self.marker) != queue.label { offQueue.update { $0 += 1 } }
                return KERN_SUCCESS
            }
            func postNeutral(slot: UInt8) -> kern_return_t { KERN_SUCCESS }
            func heartbeat() -> kern_return_t { KERN_SUCCESS }
            static let marker = DispatchSpecificKey<String>()
        }
        let q = DispatchQueue(label: "test.vhid.thread")
        q.setSpecific(key: ThreadCheckingTransport.marker, value: q.label)
        let t = ThreadCheckingTransport(queue: q)
        let s = DriverHIDSink(queue: q, transport: t)
        DispatchQueue(label: "test.poster.thread").sync { s.key(key(4), down: true); s.mouseButton(.left, down: true); s.scroll(lines: 1) }
        q.sync {}
        XCTAssertEqual(t.offQueue.get(), 0)
    }

    func testDrainPendingSendsWhatIsWaitingAtOnceFromTheDriverQueue() {
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        queue.async { started.signal(); release.wait() }
        started.wait()
        sink.key(key(4), down: true)
        // The sleep step: it is already on the driver queue (here: a block that runs on it), and sends the waiting reports itself.
        let drained = DispatchSemaphore(value: 0)
        queue.async { self.sink.drainPending(); drained.signal() }
        release.signal()
        drained.wait()
        XCTAssertEqual(transport.posts.map(\.bytes), [kb(0, [4])])
        queue.sync {}
        XCTAssertEqual(transport.posts.count, 1, "the drain that was scheduled finds nothing left")
    }

    func testResendSendsWhatIsDownWholeAndNothingWhenNothingIs() {
        queue.sync { sink.resend() }
        XCTAssertEqual(transport.posts.count, 0, "nothing down: the watchdog's all-up is what the device shows")
        sink.key(key(4, [.shift]), down: true)
        sink.mouseButton(.right, down: true)
        sink.key(KeyChord(page: 12, usage: 0xE2)!, down: true)
        queue.sync {}
        transport.clear()
        queue.sync { sink.resend() }
        XCTAssertEqual(transport.posts.map(\.bytes), [kb(0x02, [4]), DriverHIDReports.media(usage: 0xE2), DriverHIDReports.mouse(buttons: 2)])
        XCTAssertEqual(transport.posts.map(\.slot), [1, 1, 2])
    }

    func testALostDeviceForgetsWhatWasDownAndWhatWasWaiting() {
        sink.key(key(4), down: true)
        queue.sync {}
        XCTAssertTrue(sink.isHolding)
        sink.deviceLost()
        XCTAssertFalse(sink.isHolding)
        transport.clear()
        queue.sync { sink.resend() }
        XCTAssertEqual(transport.posts.count, 0)
        sink.key(key(4), down: false)                               // the poster's late key-up: nothing is down, nothing to say
        XCTAssertEqual(posts.count, 0)
    }
}

// MARK: - Which way

final class KeysPathTests: XCTestCase {
    func testThePathFollowsTheDriverTheBitsTheDevicesAndThePermission() {
        func path(_ conn: Bool, _ bits: Bool, _ up: Bool, _ perm: Bool) -> KeysPath {
            KeysPath.decide(driverConnected: conn, deviceBits: bits, devicesUp: up, permission: perm)
        }
        XCTAssertEqual(path(true, true, true, false), .driver, "no permission needed on the driver path")
        XCTAssertEqual(path(true, true, true, true), .driver)
        XCTAssertEqual(path(true, true, false, true), .waitingForDriver, "bits, devices not up yet")
        XCTAssertEqual(path(true, true, false, false), .waitingForDriver)
        XCTAssertEqual(path(true, false, false, true), .events, "an older driver: today's events")
        XCTAssertEqual(path(true, false, false, false), .events, "(and the strip says it needs the permission)")
        XCTAssertEqual(path(false, false, false, true), .events, "no driver but macOS allows events")
        XCTAssertEqual(path(false, false, false, false), .none)
        XCTAssertTrue(KeysPath.events.needsPermission); XCTAssertTrue(KeysPath.none.needsPermission)
        XCTAssertFalse(KeysPath.driver.needsPermission); XCTAssertFalse(KeysPath.waitingForDriver.needsPermission)
    }

    func testTheStatusFileCarriesThePathAndTheTwoDevicesAdditively() {
        var s = EngineControllerStatus()
        s.keysPath = .waitingForDriver; s.keyboardDevice = .on; s.mouseDevice = .waiting
        let back = EngineControllerStatus.decode(s.encoded()!)
        XCTAssertEqual(back?.keysPath, .waitingForDriver)
        XCTAssertEqual(back?.keyboardDevice, .on)
        XCTAssertEqual(back?.mouseDevice, .waiting)
        XCTAssertNotEqual(s.significant, EngineControllerStatus().significant)
        let old = EngineControllerStatus.decode(Data(#"{"schema":1,"keysNeeded":true}"#.utf8))
        XCTAssertNil(old?.keysPath, "a file of an older engine has no path")
        XCTAssertEqual(old?.keyboardDevice, .off)
        let odd = EngineControllerStatus.decode(Data(#"{"schema":1,"keysPath":"somethingNew"}"#.utf8))
        XCTAssertNil(odd?.keysPath, "a path this build does not know reads as none said")
        XCTAssertEqual(String(data: s.encoded()!, encoding: .utf8)?.contains("\"keysPath\":\"waitingForDriver\""), true)
    }
}

// MARK: - The devices

final class KeyDevicesTests: XCTestCase {
    private var queue: DispatchQueue!
    private var env: ManualScheduler!
    private var transport: FakeKeyTransport!
    private var sink: DriverHIDSink!
    private var caps: UInt64 = DextProtocol.Capability.keyboard | DextProtocol.Capability.pointer
    private var changes = 0
    private var slotChanges: [Bool] = []

    override func setUp() {
        queue = DispatchQueue(label: "test.keydevices")
        env = ManualScheduler()
        transport = FakeKeyTransport()
        sink = DriverHIDSink(queue: queue, transport: transport)
        caps = DextProtocol.Capability.keyboard | DextProtocol.Capability.pointer
        changes = 0; slotChanges = []
    }

    private func make() -> KeyDevices {
        let d = KeyDevices(queue: queue, transport: transport, sink: sink, scheduler: env, capabilities: { [unowned self] in self.caps })
        d.onChange = { [unowned self] in changes += 1 }
        d.onSlotsChange = { [unowned self] in slotChanges.append(d.anySlot) }
        return d
    }

    func testTheKeyboardIsMadeThenTheMouseWhenTheDriverConnects() {
        let d = make()
        queue.sync { d.transportConnected() }
        XCTAssertEqual(transport.calls, [.create(slot: 1, product: 0x4744), .create(slot: 2, product: 0x4745)])
        XCTAssertEqual(d.keyboard, .on); XCTAssertEqual(d.mouse, .on)
        XCTAssertTrue(d.driverUp); XCTAssertTrue(d.hasBits); XCTAssertTrue(d.driverConnected)
        XCTAssertGreaterThan(changes, 0)
        XCTAssertEqual(slotChanges, [true], "the heartbeat is told once that a slot exists")
    }

    func testNothingIsMadeWithoutTheBitsAndNothingIsMadeByAKeyPress() {
        caps = DextProtocol.Capability.pad                          // an older driver
        let d = make()
        queue.sync { d.transportConnected() }
        XCTAssertEqual(transport.calls, [])
        XCTAssertEqual(d.keyboard, .off); XCTAssertEqual(d.mouse, .off)
        XCTAssertFalse(d.driverUp); XCTAssertFalse(d.hasBits); XCTAssertTrue(d.driverConnected)
        sink.key(KeyChord.key(4)!, down: true)
        queue.sync {}
        XCTAssertEqual(transport.creates, [], "a key press never makes a device")
    }

    func testOnlyTheDeviceTheBitsNameIsMade() {
        caps = DextProtocol.Capability.keyboard
        let d = make()
        queue.sync { d.transportConnected() }
        XCTAssertEqual(transport.creates, [1])
        XCTAssertEqual(d.keyboard, .on); XCTAssertEqual(d.mouse, .off)
        XCTAssertFalse(d.driverUp); XCTAssertFalse(d.hasBits, "both bits are what the driver path needs")
    }

    func testANotReadyCreateIsRetriedEvery100msWithoutBlockingTheQueue() {
        transport.answer(slot: 1, [DextProtocol.krNotReady, DextProtocol.krNotReady])
        let d = make()
        queue.sync { d.transportConnected() }
        XCTAssertEqual(transport.creates, [1], "one try, then the call returned: a timer does the rest")
        XCTAssertEqual(d.keyboard, .waiting)
        XCTAssertFalse(d.driverUp)
        queue.sync { env.advance(by: 99) }
        XCTAssertEqual(transport.creates, [1])
        queue.sync { env.advance(by: 1) }
        XCTAssertEqual(transport.creates, [1, 1])
        queue.sync { env.advance(by: 100) }
        XCTAssertEqual(transport.creates, [1, 1, 1, 2], "the third try made the keyboard; the mouse follows")
        XCTAssertTrue(d.driverUp)
    }

    func testItGivesUpOnADeviceThatNeverStartsAfterFiveRetriesButStillMakesTheOther() {
        transport.answer(slot: 1, [DextProtocol.krNotReady])
        transport.createResult = DextProtocol.krNotReady
        let d = make()
        queue.sync { d.transportConnected() }
        queue.sync { env.advance(by: 2000) }
        XCTAssertEqual(transport.creates.filter { $0 == 1 }.count, 6, "the first try and five retries")
        XCTAssertEqual(d.keyboard, .waiting)
        queue.sync { env.advance(by: 5000) }
        XCTAssertEqual(transport.creates.filter { $0 == 1 }.count, 6, "no more")
        XCTAssertFalse(d.driverUp)
    }

    func testAnotherErrorIsNotRetriedAndTheDeviceIsOff() {
        transport.answer(slot: 1, [DextProtocol.krBadArgument])
        let d = make()
        queue.sync { d.transportConnected() }
        queue.sync { env.advance(by: 1000) }
        XCTAssertEqual(transport.creates, [1, 2])
        XCTAssertEqual(d.keyboard, .off); XCTAssertEqual(d.mouse, .on)
    }

    func testLosingTheConnectionTakesThemDownAndAReconnectMakesThemAgain() {
        let d = make()
        queue.sync { d.transportConnected() }
        sink.key(KeyChord.key(4)!, down: true); queue.sync {}
        queue.sync { d.transportLost() }
        XCTAssertEqual(d.keyboard, .off); XCTAssertEqual(d.mouse, .off); XCTAssertFalse(d.driverConnected)
        XCTAssertFalse(sink.isHolding, "the driver let go with the connection")
        XCTAssertEqual(slotChanges, [true, false])
        transport.clear()
        queue.sync { d.transportConnected() }
        XCTAssertEqual(transport.creates, [1, 2])
        XCTAssertTrue(d.driverUp)
    }

    func testTheEngineStoppingSendsWhatIsWaitingThenNeutralThenDestroyForEachDevice() {
        let d = make()
        queue.sync { d.transportConnected() }
        transport.clear()
        sink.key(KeyChord.key(4)!, down: false)                      // the poster's last key-up, still in the outbox
        sink.key(KeyChord.key(4)!, down: true)
        queue.sync { d.shutdown() }
        XCTAssertEqual(transport.calls, [.post(slot: 1, bytes: DriverHIDReports.keyboard(modifierBits: 0, usages: [4])),
                                         .neutral(1), .destroy(1), .neutral(2), .destroy(2)])
        XCTAssertEqual(d.keyboard, .off); XCTAssertEqual(d.mouse, .off)
        XCTAssertEqual(slotChanges.last, false)
    }

    func testAHeartbeatThatSaysNotReadyMarksThemLostAndTheyAreMadeAgainAfterASecond() {
        let d = make()
        queue.sync { d.transportConnected() }
        transport.clear()
        queue.sync { d.heartbeatFailed(kr: DextProtocol.krNotReady) }
        XCTAssertEqual(d.keyboard, .waiting); XCTAssertEqual(d.mouse, .waiting)
        queue.sync { env.advance(by: 999) }
        XCTAssertEqual(transport.creates, [])
        queue.sync { env.advance(by: 1) }
        XCTAssertEqual(transport.creates, [1, 2])
        XCTAssertTrue(d.driverUp)
    }

    func testAStallResendsWhatIsDownAndIsQuietWithNoDevices() {
        let d = make()
        queue.sync { d.heartbeatStalled() }
        XCTAssertEqual(transport.posts.count, 0)
        queue.sync { d.transportConnected() }
        sink.key(KeyChord.key(4)!, down: true); queue.sync {}
        transport.clear()
        queue.sync { d.heartbeatStalled() }
        XCTAssertEqual(transport.posts.map(\.bytes), [DriverHIDReports.keyboard(modifierBits: 0, usages: [4])])
    }
}
