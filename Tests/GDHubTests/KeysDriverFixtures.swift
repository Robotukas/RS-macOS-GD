import XCTest
@testable import GDHub

/// K2c (docs/plans/omega-keys-driver-plan.md): what the tests of the engine's side of the keys driver share: the Omega's pinned keyboard descriptor,
/// reports as K1 measured them (report 1: 17 bytes, report 2: 15 bytes), the driver's wire structures built by hand and a fake connection to the keys root.
enum KeysFixtures {
    static let keyboardHex = "scuf-omega/captures/desc_pc_if1_keyboard.hex"
    static var omega: DeviceDescription { DeviceRegistry.all.first { $0.id == "omega" }! }
    static var keyList: DeviceEngineRead.KeyList { omega.engineRead!.keyList }
    static var pin: KeyboardReportDecoding.Pin {
        KeyboardReportDecoding.Pin(descriptorSHA256: keyList.descriptorSHA256, keyListReportID: keyList.reportID, touch: keyList.touch)
    }
    static var sources: [GKeySource] { GKeySources.derive(from: omega) }

    /// The pinned descriptor's bytes (the capture the description's hash is of).
    static func descriptorData() -> Data {
        let hex = ListenFixtures.descriptorHex(keyboardHex)
        var data = Data()
        var i = hex.startIndex
        while i < hex.endIndex { let j = hex.index(i, offsetBy: 2); data.append(UInt8(hex[i..<j], radix: 16)!); i = j }
        return data
    }

    static func decoding(sources: [GKeySource]? = nil) throws -> KeyboardReportDecoding {
        try KeyboardReportDecoding.make(descriptor: descriptorData(), pin: pin, sources: sources ?? Self.sources).get()
    }

    /// Report 1, 17 bytes: the key list (modifiers, a reserved byte, then up to the keys). `keys` are keyboard-page usages.
    static func keyReport(_ keys: [UInt8] = []) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 17)
        b[0] = 1
        for (i, k) in keys.enumerated() { b[2 + i] = k }
        return b
    }

    /// Report 2, 15 bytes (the touch): one finger or none.
    static func touchReport(_ finger: (x: Int, y: Int)? = nil, click: Bool = false) -> [UInt8] { TouchReportTests.report(finger, nil, click: click) }

    /// Report 3, 3 bytes: the factory Consumer usages (G2 = volume down 0x02, G4 = volume up 0x01 in the first byte).
    static func consumerReport(_ bits: UInt8 = 0) -> [UInt8] { [3, bits, 0] }

    // MARK: The driver's wire structures

    /// A push as its 8 async words.
    static func pushWords(slot: Int = 0, reportID: Int, length: Int? = nil, first: Bool = false, sequence: UInt64, arrival: UInt64 = 1000, nonce: UInt64 = 0x1234,
                          payload: [UInt8]) -> [UInt64] {
        let len = length ?? payload.count
        var w: [UInt64] = [UInt64(slot) | UInt64(reportID) << 8 | UInt64(len) << 16 | (first ? UInt64(1) << 32 : 0), sequence, arrival, nonce, 0, 0, 0, 0]
        for (i, byte) in payload.prefix(32).enumerated() { w[4 + i / 8] |= UInt64(byte) << (8 * UInt64(i % 8)) }
        return w
    }

    static func push(reportID: Int, _ payload: [UInt8], sequence: UInt64, first: Bool = false, arrival: UInt64 = 1000, nonce: UInt64 = 0x1234) -> KeysPush {
        KeysPush(words: pushWords(reportID: reportID, first: first, sequence: sequence, arrival: arrival, nonce: nonce, payload: payload))!
    }

    /// A snapshot structure: slot 0's push sequence and the last report of the IDs given.
    static func snapshotBytes(nonce: UInt64 = 0x1234, sequence: UInt64, reports: [Int: [UInt8]]) -> [UInt8] {
        typealias S = KeysProbeProtocol.Snap
        var b = [UInt8](repeating: 0, count: S.size)
        func put(_ o: Int, _ v: UInt64, _ n: Int) { for i in 0..<n { b[o + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) } }
        put(S.offVersion, 1, 2); put(S.offSize, UInt64(S.size), 2); put(S.offSlotCount, 2, 4); put(S.offSlotStride, UInt64(S.slotSize), 4)
        put(S.offEntryCount, 8, 4); put(S.offEntrySize, 64, 4); put(S.offNonce, nonce, 8)
        let slot0 = S.headerSize
        put(slot0 + S.slotOffSeq, sequence, 8)
        for (id, payload) in reports {
            let e = slot0 + S.slotHeader + id * S.entrySize
            b[e + S.entryOffValid] = 1; b[e + S.entryOffID] = UInt8(id); put(e + S.entryOffLen, UInt64(payload.count), 2)
            put(e + S.entryOffSeq, sequence, 8); put(e + S.entryOffArrival, 500, 8)
            for (i, byte) in payload.prefix(32).enumerated() { b[e + S.entryOffData + i] = byte }
        }
        return b
    }

    static func snapshot(nonce: UInt64 = 0x1234, sequence: UInt64, reports: [Int: [UInt8]]) -> KeysSnapshot {
        KeysSnapshot(bytes: snapshotBytes(nonce: nonce, sequence: sequence, reports: reports))!
    }

    /// A status: interface 1 present or not, with the packet count, the stall flag and the last decline.
    static func statusBytes(nonce: UInt64 = 0x1234, present: Bool = true, packets: UInt64 = 1000, stalled: Bool = false,
                            decline: KeysProbeProtocol.Decline = .none, armed: Bool = true, readsIdle: Bool = false) -> [UInt8] {
        KeysProbeProtocolTests.status(armed: armed, nonce: nonce, if1: { b, at in
            KeysProbeProtocolTests.fillInterface1(&b, at, packets: packets, present: present)
            func put(_ o: Int, _ v: UInt64, _ n: Int) { for i in 0..<n { b[at + o + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) } }
            put(KeysProbeProtocol.IfOff.stalled, stalled ? 1 : 0, 4)
            put(KeysProbeProtocol.IfOff.readsIdle, readsIdle ? 1 : 0, 4)
            put(KeysProbeProtocol.IfOff.lastDecline, UInt64(decline.rawValue), 4)
            if decline != .none { put(KeysProbeProtocol.IfOff.declines, 1, 4) }
        })
    }
}

/// A keys root's lasting connection, answered by hand.
final class FakeKeysDriver: ReceiverKeysConnection {
    var hello: KeysHello
    var status: [UInt8]
    var snapshot: [UInt8]
    var armResult: Int32 = 0
    var calls: [(selector: UInt32, scalars: [UInt64])] = []
    var feed: (([UInt64]) -> Void)?
    var closed = false
    var reachable = true

    init(build: Int = 28, nonce: UInt64 = 0x1234, status: [UInt8]? = nil, snapshot: [UInt8]? = nil) {
        hello = KeysHello(protocolVersion: 2, build: build, pid: 99, nonce: nonce)
        self.status = status ?? KeysFixtures.statusBytes(nonce: nonce, present: false)
        self.snapshot = snapshot ?? KeysFixtures.snapshotBytes(nonce: nonce, sequence: 0, reports: [:])
    }

    func call(_ selector: UInt32, _ scalarsIn: [UInt64], scalarOutCount: Int, structOutCapacity: Int) -> KeysProbeReply {
        calls.append((selector, scalarsIn))
        guard reachable else { return .failure(kIOReturnNotAttached, "gone") }
        switch selector {
        case KeysProbeProtocol.Selector.arm: return armResult == 0 ? KeysProbeReply(kr: 0, scalars: [1]) : .failure(armResult, "arm refused")
        case KeysProbeProtocol.Selector.status: return KeysProbeReply(kr: 0, bytes: status)
        case KeysProbeProtocol.Selector.snapshot: return KeysProbeReply(kr: 0, bytes: snapshot)
        case KeysProbeProtocol.Selector.kick: return KeysProbeReply(kr: 0, scalars: [1])
        default: return KeysProbeReply(kr: 0)
        }
    }

    func registerFeed(_ handler: @escaping ([UInt64]) -> Void) -> KeysProbeReply { feed = handler; return KeysProbeReply(kr: 0) }
    func close() { closed = true }

    func selectors() -> [UInt32] { calls.map(\.selector) }
    func count(_ selector: UInt32) -> Int { calls.filter { $0.selector == selector }.count }
    func last(_ selector: UInt32) -> [UInt64]? { calls.last { $0.selector == selector }?.scalars }
}
