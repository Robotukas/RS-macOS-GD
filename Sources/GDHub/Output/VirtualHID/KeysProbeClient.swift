import Foundation
import IOKit

// K1 of docs/plans/omega-keys-driver-plan.md (throwaway, removed after K1): the app's side of the keys probe dext's user client.
// Stateless on purpose: every call finds the root, opens a connection, says hello, does its one thing and closes, so a probe that
// crashed, was reinstalled or was terminated is simply found again at the next call (a status that follows a crash carries a new nonce).

/// What one probe call came back with.
struct KeysProbeReply: Equatable {
    var kr: Int32
    /// Scalar outputs and the structure output, as the probe returned them.
    var scalars: [UInt64] = []
    var bytes: [UInt8] = []
    /// Why there is no kr: the probe was not found, or hello was refused.
    var note: String?

    var ok: Bool { kr == KERN_SUCCESS }
    static func failure(_ kr: Int32, _ note: String) -> KeysProbeReply { KeysProbeReply(kr: kr, note: note) }
}

/// The thing a template step and the command line talk to. The real one is `KeysProbeClient`; tests use a fake.
protocol KeysProbeControlling: AnyObject, Sendable {
    /// The next Start of an interface personality claims the interface (`buffers`: 1...4 reads in flight).
    func arm(buffers: Int) -> KeysProbeReply
    func disarm() -> KeysProbeReply
    /// The claim root's status (`second: true`: the second root's, which has no interfaces of its own).
    func status(second: Bool) -> (reply: KeysProbeReply, status: KeysProbeStatus?)
    /// The probe crashes itself at once (the owner's yes, Q15; the probe only).
    func crashOnce() -> KeysProbeReply
    /// Interface services, then the roots, end, so the process can exit.
    func terminate() -> KeysProbeReply
}

/// The raw call: `(role, selector, scalarsIn, scalarOutCount, structOutCapacity)`. The real one opens an IOKit connection; tests answer by hand.
typealias KeysProbeCall = (_ role: KeysProbeProtocol.Role, _ selector: UInt32, _ scalarsIn: [UInt64], _ scalarOutCount: Int,
                           _ structOutCapacity: Int) -> KeysProbeReply

final class KeysProbeClient: KeysProbeControlling, @unchecked Sendable {
    private let call: KeysProbeCall
    /// The app build number sent nowhere: the probe's hello takes only the protocol version.
    init(call: @escaping KeysProbeCall = KeysProbeClient.ioKitCall) { self.call = call }

    func arm(buffers: Int) -> KeysProbeReply {
        guard (1...KeysProbeProtocol.maxBuffers).contains(buffers) else { return .failure(kIOReturnBadArgument, "buffers must be 1...\(KeysProbeProtocol.maxBuffers)") }
        return call(.claim, KeysProbeProtocol.Selector.arm, [UInt64(buffers)], 1, 0)
    }

    func disarm() -> KeysProbeReply { call(.claim, KeysProbeProtocol.Selector.disarm, [], 0, 0) }

    func status(second: Bool = false) -> (reply: KeysProbeReply, status: KeysProbeStatus?) {
        let r = call(second ? .second : .claim, KeysProbeProtocol.Selector.status, [], 0, KeysProbeProtocol.statusSize)
        guard r.ok else { return (r, nil) }
        guard let s = KeysProbeStatus(bytes: r.bytes) else {
            return (.failure(kIOReturnUnsupported, "the probe's status is not a structure this build understands (\(r.bytes.count) bytes)"), nil)
        }
        return (r, s)
    }

    func crashOnce() -> KeysProbeReply { call(.claim, KeysProbeProtocol.Selector.crashOnce, [KeysProbeProtocol.crashMagic], 0, 0) }

    /// Both roots are asked; the answer is the claim root's, with the second's failure kept in the note when only it failed.
    func terminate() -> KeysProbeReply {
        let second = call(.second, KeysProbeProtocol.Selector.terminate, [], 0, 0)
        var first = call(.claim, KeysProbeProtocol.Selector.terminate, [], 0, 0)
        if !second.ok, first.ok { first.note = "the second root answered 0x\(String(UInt32(bitPattern: second.kr), radix: 16))" }
        return first
    }

    // MARK: IOKit

    private static func matching(_ role: KeysProbeProtocol.Role) -> CFDictionary {
        let dict = IOServiceMatching("IOUserService") as NSMutableDictionary
        dict[kIOPropertyMatchKey] = [
            "IOUserServerName": role == .claim ? KeysProbeProtocol.claimServerName : KeysProbeProtocol.secondServerName,
            "IOUserClass": role == .claim ? KeysProbeProtocol.claimRootClass : KeysProbeProtocol.secondRootClass,
        ]
        return dict
    }

    /// Finds the root, opens a connection, says hello, makes the call, closes. Every failure is a reply with a note, never a throw.
    static let ioKitCall: KeysProbeCall = { role, selector, scalarsIn, scalarOutCount, structOutCapacity in
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, matching(role))
        guard svc != 0 else { return .failure(kIOReturnNotFound, "the keys probe (\(role == .claim ? "claim" : "second") root) is not running: is it installed and approved?") }
        defer { IOObjectRelease(svc) }
        var conn: io_connect_t = 0
        let open = IOServiceOpen(svc, mach_task_self_, KeysProbeProtocol.userClientType, &conn)
        guard open == KERN_SUCCESS else { return .failure(open, "IOServiceOpen failed: 0x\(String(UInt32(bitPattern: open), radix: 16))") }
        defer { IOServiceClose(conn) }

        var helloIn: [UInt64] = [KeysProbeProtocol.version]
        var helloOut = [UInt64](repeating: 0, count: 5)
        var helloN: UInt32 = 5
        let hr = IOConnectCallScalarMethod(conn, KeysProbeProtocol.Selector.hello, &helloIn, 1, &helloOut, &helloN)
        guard hr == KERN_SUCCESS else {
            let words = UInt32(bitPattern: hr) == 0xE000_02E2 ? "the probe refused hello: this copy is not signed by the driver's team" : "hello failed"
            return .failure(hr, "\(words) (0x\(String(UInt32(bitPattern: hr), radix: 16)))")
        }
        guard helloOut[0] == KeysProbeProtocol.version else { return .failure(kIOReturnUnsupported, "the probe speaks protocol \(helloOut[0]), this build \(KeysProbeProtocol.version)") }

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
