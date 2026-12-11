import Foundation
import IOKit

// K1b/K2a of docs/plans/omega-keys-driver-plan.md: the app's side of the keys root's user client, in the second process of GDHub's own driver.
// Stateless on purpose: every call finds the root, opens a connection, says hello, does its one thing and closes, so a driver that
// went away, was reinstalled or was terminated is simply found again at the next call (a status that follows a restart carries a new nonce).

/// What one call to the keys driver came back with.
struct KeysProbeReply: Equatable {
    var kr: Int32
    /// Scalar outputs and the structure output, as the keys driver returned them.
    var scalars: [UInt64] = []
    var bytes: [UInt8] = []
    /// Why there is no kr: the keys driver was not found, or hello was refused.
    var note: String?

    var ok: Bool { kr == KERN_SUCCESS }
    static func failure(_ kr: Int32, _ note: String) -> KeysProbeReply { KeysProbeReply(kr: kr, note: note) }
}

/// The thing a template step and the command line talk to. The real one is `KeysProbeClient`; tests use a fake.
protocol KeysProbeControlling: AnyObject, Sendable {
    /// Arms (or renews the lease of) the keys driver: the next Start of a listed interface claims it (`interfaces`: a mask, 1 = interface 1,
    /// 2 = interface 5; `buffers`: 1...4 reads in flight; `leaseMs`: 1...10 000, the lease runs from this call; `bcdDevice`: the receiver's firmware it must
    /// have, 0 = not checked; `reportDescriptorLength`: interface 1's HID report descriptor length it must have, 0 = not checked).
    func arm(interfaces: Int, buffers: Int, leaseMs: Int, bcdDevice: Int, reportDescriptorLength: Int) -> KeysProbeReply
    func disarm() -> KeysProbeReply
    /// The keys root's status.
    func status() -> (reply: KeysProbeReply, status: KeysProbeStatus?)
    /// Interface services, then the keys root, end, so the keys process can exit (a DEBUG-only selector, as the main driver's devTerminate).
    func terminate() -> KeysProbeReply
}

extension KeysProbeControlling {
    /// The measuring row's and the command line's arm: both interfaces, the longest lease, firmware and descriptor not checked.
    func armForProbe(buffers: Int) -> KeysProbeReply {
        arm(interfaces: KeysProbeProtocol.Mask.all, buffers: buffers, leaseMs: KeysProbeProtocol.leaseMaxMs, bcdDevice: 0, reportDescriptorLength: 0)
    }
}

/// The raw call: `(selector, scalarsIn, scalarOutCount, structOutCapacity)`. The real one opens an IOKit connection; tests answer by hand.
typealias KeysProbeCall = (_ selector: UInt32, _ scalarsIn: [UInt64], _ scalarOutCount: Int, _ structOutCapacity: Int) -> KeysProbeReply

final class KeysProbeClient: KeysProbeControlling, @unchecked Sendable {
    private let call: KeysProbeCall
    /// Terminate's own call: it goes out after a hello whatever protocol the driver answers (K2f), which every other call refuses.
    private let terminateCall: KeysProbeCall
    /// The app build number is sent nowhere: the hello takes only the protocol version.
    init() { call = KeysProbeClient.ioKitCall; terminateCall = KeysProbeClient.ioKitTerminateCall }
    /// A test's: every call, terminate included, goes to `call` unless `terminateCall` says otherwise.
    init(call: @escaping KeysProbeCall, terminateCall: KeysProbeCall? = nil) { self.call = call; self.terminateCall = terminateCall ?? call }

    func arm(interfaces: Int, buffers: Int, leaseMs: Int, bcdDevice: Int, reportDescriptorLength: Int) -> KeysProbeReply {
        guard (1...KeysProbeProtocol.Mask.all).contains(interfaces) else { return .failure(kIOReturnBadArgument, "interfaces must be a mask of 1...\(KeysProbeProtocol.Mask.all)") }
        guard (1...KeysProbeProtocol.maxBuffers).contains(buffers) else { return .failure(kIOReturnBadArgument, "buffers must be 1...\(KeysProbeProtocol.maxBuffers)") }
        guard (1...KeysProbeProtocol.leaseMaxMs).contains(leaseMs) else { return .failure(kIOReturnBadArgument, "the lease must be 1...\(KeysProbeProtocol.leaseMaxMs) ms") }
        guard (0...0xFFFF).contains(bcdDevice), (0...0xFFFF).contains(reportDescriptorLength) else { return .failure(kIOReturnBadArgument, "firmware and descriptor length are 16-bit values") }
        return call(KeysProbeProtocol.Selector.arm, [UInt64(interfaces), UInt64(buffers), UInt64(leaseMs), UInt64(bcdDevice), UInt64(reportDescriptorLength)], 1, 0)
    }

    func disarm() -> KeysProbeReply { call(KeysProbeProtocol.Selector.disarm, [], 0, 0) }

    func status() -> (reply: KeysProbeReply, status: KeysProbeStatus?) {
        let r = call(KeysProbeProtocol.Selector.status, [], 0, KeysProbeProtocol.statusSize)
        guard r.ok else { return (r, nil) }
        guard let s = KeysProbeStatus(bytes: r.bytes) else {
            return (.failure(kIOReturnUnsupported, "the keys driver's status is not a structure this build understands (\(r.bytes.count) bytes)"), nil)
        }
        return (r, s)
    }

    func terminate() -> KeysProbeReply { terminateCall(KeysProbeProtocol.Selector.terminate, [], 0, 0) }

    /// Which interface reports matter: `mask` is 32 bytes, bit i of byte j set = that bit of byte j of a report of this ID counts; all zero removes the mask.
    /// (The mask is applied by the interface's own queue; one connection at a time is enough for a one-shot call, but a lasting feed needs a lasting connection:
    /// that is K2c's client.)
    func setMasks(slot: Int, reportID: Int, mask: [UInt8]) -> KeysProbeReply {
        guard (0..<2).contains(slot), (0..<KeysProbeProtocol.reportIDs).contains(reportID), mask.count == KeysProbeProtocol.payloadBytes else {
            return .failure(kIOReturnBadArgument, "slot 0...1, report ID 0...7 and a 32-byte mask")
        }
        let words = (0..<4).map { w in (0..<8).reduce(UInt64(0)) { $0 | UInt64(mask[8 * w + $1]) << (8 * UInt64($1)) } }
        return call(KeysProbeProtocol.Selector.setMasks, [UInt64(slot), UInt64(reportID)] + words, 0, 0)
    }

    /// The last pushed report of every ID on every slot.
    func snapshot() -> (reply: KeysProbeReply, snapshot: KeysSnapshot?) {
        let r = call(KeysProbeProtocol.Selector.snapshot, [], 0, KeysProbeProtocol.Snap.size)
        guard r.ok else { return (r, nil) }
        guard let s = KeysSnapshot(bytes: r.bytes) else {
            return (.failure(kIOReturnUnsupported, "the keys driver's snapshot is not a structure this build understands (\(r.bytes.count) bytes)"), nil)
        }
        return (r, s)
    }

    /// Reads only: each claimed interface in `slots` (a mask) clears its stall and submits every read that is not in flight. The reply's scalar is the mask
    /// of slots that had a service.
    func kick(slots: Int) -> KeysProbeReply {
        guard (1...KeysProbeProtocol.Mask.all).contains(slots) else { return .failure(kIOReturnBadArgument, "slots must be a mask of 1...\(KeysProbeProtocol.Mask.all)") }
        return call(KeysProbeProtocol.Selector.kick, [UInt64(slots)], 1, 0)
    }

    // MARK: IOKit

    static func matching() -> CFDictionary {
        let dict = IOServiceMatching("IOUserService") as NSMutableDictionary
        dict[kIOPropertyMatchKey] = [
            "IOUserServerName": KeysProbeProtocol.keysServerName,
            "IOUserClass": KeysProbeProtocol.keysRootClass,
        ]
        return dict
    }

    /// Finds the root, opens a connection, says hello, makes the call, closes. Every failure is a reply with a note, never a throw.
    static let ioKitCall: KeysProbeCall = { selector, scalarsIn, scalarOutCount, structOutCapacity in
        ioKit(selector, scalarsIn, scalarOutCount, structOutCapacity, anyProtocol: false)
    }

    /// The same for terminate: a driver that answers another protocol than this build's (build 27 answers 1, a later one may answer 3) is still ended,
    /// because the driver lets an authorized caller terminate whatever protocol it asked for. Only an authorization refusal stops it.
    static let ioKitTerminateCall: KeysProbeCall = { selector, scalarsIn, scalarOutCount, structOutCapacity in
        ioKit(selector, scalarsIn, scalarOutCount, structOutCapacity, anyProtocol: true)
    }

    private static func ioKit(_ selector: UInt32, _ scalarsIn: [UInt64], _ scalarOutCount: Int, _ structOutCapacity: Int, anyProtocol: Bool) -> KeysProbeReply {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, matching())
        guard svc != 0 else { return .failure(kIOReturnNotFound, "the keys driver (the keys root of GDHub's driver) is not running: is the driver with the receiver-keys path installed and approved?") }
        defer { IOObjectRelease(svc) }
        var conn: io_connect_t = 0
        let open = IOServiceOpen(svc, mach_task_self_, KeysProbeProtocol.userClientType, &conn)
        guard open == KERN_SUCCESS else { return .failure(open, "IOServiceOpen failed: 0x\(String(UInt32(bitPattern: open), radix: 16))") }
        defer { IOServiceClose(conn) }
        return greeted(hello: {
            var helloIn: [UInt64] = [KeysProbeProtocol.version]
            var helloOut = [UInt64](repeating: 0, count: 4)
            var helloN: UInt32 = 4
            let hr = IOConnectCallScalarMethod(conn, KeysProbeProtocol.Selector.hello, &helloIn, 1, &helloOut, &helloN)
            return (hr, Array(helloOut.prefix(Int(helloN))))
        }, then: { invoke(conn, selector, scalarsIn, scalarOutCount, structOutCapacity) }, anyProtocol: anyProtocol)
    }

    /// The greeting and what it allows, apart from IOKit (tests drive it with a fake hello): a refused hello ends the call; an answer of another protocol
    /// ends it too unless `anyProtocol` (terminate).
    static func greeted(hello: () -> (kr: Int32, out: [UInt64]), then run: () -> KeysProbeReply, anyProtocol: Bool) -> KeysProbeReply {
        let (hr, out) = hello()
        guard hr == KERN_SUCCESS else {
            let refused = UInt32(bitPattern: hr) == 0xE000_02E2
            if anyProtocol && !refused { return run() }          // only an authorization refusal stops a terminate
            let words = refused ? "the keys driver refused hello: this copy is not signed by the driver's team" : "hello failed"
            return .failure(hr, "\(words) (0x\(String(UInt32(bitPattern: hr), radix: 16)))")
        }
        let answered = out.first ?? 0
        guard anyProtocol || answered == KeysProbeProtocol.version else { return .failure(kIOReturnUnsupported, "the keys driver speaks protocol \(answered), this build \(KeysProbeProtocol.version)") }
        return run()
    }

    /// One call on an open, greeted connection: the scalars in, the scalars and the structure out (`ReceiverKeysClient`'s lasting connection makes the same call).
    static func invoke(_ conn: io_connect_t, _ selector: UInt32, _ scalarsIn: [UInt64], _ scalarOutCount: Int, _ structOutCapacity: Int) -> KeysProbeReply {
        var sIn = scalarsIn
        let sOut = UnsafeMutablePointer<UInt64>.allocate(capacity: max(scalarOutCount, 1))
        let nOut = UnsafeMutablePointer<UInt32>.allocate(capacity: 1)
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: max(structOutCapacity, 1))
        let bufLen = UnsafeMutablePointer<Int>.allocate(capacity: 1)
        defer { sOut.deallocate(); nOut.deallocate(); buf.deallocate(); bufLen.deallocate() }
        sOut.initialize(repeating: 0, count: max(scalarOutCount, 1))
        buf.initialize(repeating: 0, count: max(structOutCapacity, 1))
        nOut.pointee = UInt32(scalarOutCount)
        bufLen.pointee = structOutCapacity
        let kr = IOConnectCallMethod(conn, selector, &sIn, UInt32(sIn.count), nil, 0,
                                     scalarOutCount > 0 ? sOut : nil, scalarOutCount > 0 ? nOut : nil,
                                     structOutCapacity > 0 ? buf : nil, structOutCapacity > 0 ? bufLen : nil)
        guard kr == KERN_SUCCESS else { return KeysProbeReply(kr: kr, note: "selector \(selector) returned 0x\(String(UInt32(bitPattern: kr), radix: 16))") }
        return KeysProbeReply(kr: kr,
                              scalars: scalarOutCount > 0 ? Array(UnsafeBufferPointer(start: sOut, count: min(Int(nOut.pointee), scalarOutCount))) : [],
                              bytes: structOutCapacity > 0 ? Array(UnsafeBufferPointer(start: buf, count: min(bufLen.pointee, structOutCapacity))) : [])
    }
}
