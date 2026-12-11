// K1b/K2a of docs/plans/omega-keys-driver-plan.md: the Swift side of the wire contract of the receiver-keys driver (the keys root in the second process of
// GDHub's own driver), `Dext/GDHubVirtualHID/Core/GDHubKeysProtocol.h`, protocol 2. `KeysProbeProtocolTests` pins every number below to that header, so the
// two cannot drift. Everything here is pure: decoding the status, the push and the snapshot structures, and writing them as words. (The "probe" in the
// Swift names is what the checks of K1 are still called: GDHub --keys-probe, the Developer row "Driver probe: who gets the receiver's keys".)

enum KeysProbeProtocol {
    static let version: UInt64 = 2
    /// The status structure's own version (GK_STATUS_VERSION): equal to the protocol's today, but not the same thing.
    static let statusVersion: UInt64 = 2
    static let userClientType: UInt32 = 0
    /// GDHub's own driver's bundle id (DriverManager activates it; this file never does). The keys root runs in a second process of it, under the
    /// server name `<id>.keys`.
    static let extensionID = "com.interlinked.gdhub.VirtualHID"
    static let keysServerName = extensionID + ".keys"
    static let keysRootClass = "GDHubKeysRoot"

    enum Selector {
        static let hello: UInt32 = 0
        static let arm: UInt32 = 1
        static let disarm: UInt32 = 2
        static let status: UInt32 = 3
        static let terminate: UInt32 = 4
        static let registerFeed: UInt32 = 5
        static let setMasks: UInt32 = 6
        static let snapshot: UInt32 = 7
        static let kick: UInt32 = 8
        static let count: UInt32 = 9
    }

    static let maxBuffers = 4
    /// The longest lease the driver accepts, in milliseconds. An arm is a lease: whoever armed renews it (every `renewSeconds`).
    static let leaseMaxMs = 10_000
    static let renewSeconds = 2
    static let statusSize = 1664
    static let eventCap = 32
    static let reportIDs = 8
    static let payloadBytes = 32
    static let ifaceSize = 512
    static let headerSize = 128

    /// The arm's interface mask: one bit per slot (slot 0 = interface 1, slot 1 = interface 5).
    enum Mask {
        static let if1 = 1, if5 = 2, all = 3
    }

    // The same constants the header calls GK_ST_OFF_*.
    enum Header {
        static let version = 0, size = 2, build = 4, nonce = 8, pid = 16, armMask = 20, flags = 24, armBuffers = 28, rootStarts = 32, rootStops = 36
        static let nowTicks = 40, tbNumer = 48, tbDenom = 52, armLeaseMs = 56, armBcd = 60, uptimeNs = 64, eventCount = 72, eventCap = 76
        static let ifaceCount = 80, ifaceStride = 84, eventOffset = 88, ifaceOffset = 92, armDeadlineNs = 96, armDescLen = 104, feed = 108, armNs = 112
    }

    enum Flag {
        static let armed: UInt32 = 1, declineBuild: UInt32 = 2, terminating: UInt32 = 4, powered: UInt32 = 8
    }

    // The same constants the header calls GK_IF_OFF_*.
    enum IfOff {
        static let slot = 0, ifNumber = 4, present = 8, pid = 12, starts = 16, declines = 20, stops = 24, lastDecline = 28
        static let lastStartTicks = 32, lastStopTicks = 40, openStatus = 48, copyPipeStatus = 52, firstSubmit = 56, lastSubmit = 60
        static let cfgTotalLength = 64, cfgValue = 68, ifClass = 72, ifSubClass = 76, ifProtocol = 80, numEndpoints = 84, altSetting = 88
        static let epAddress = 92, epAttributes = 96, epMaxPacket = 100, epInterval = 104, buffers = 108, bufferBytes = 112
        static let inEndpoints = 116, outEndpoints = 120, outstanding = 124, packets = 128, bytes = 136, errors = 144, cutReads = 152
        static let endOfLink = 160, retried = 168, pushes = 176, dedupeSkips = 184, pushSeq = 192, firstPacket = 200, lastPacket = 208
        static let reportCount = 216, bcdDevice = 280, reportDescLen = 284, consecErrMax = 288, stalled = 292, restarts = 296, kicks = 300
        static let errCode = 304, errCount = 320, errOther = 336, inflightMask = 340, readsIdle = 344
    }

    enum Decline: UInt32 {
        case none = 0, build, notArmed, terminating, provider, setup, noEndpoint, open, notListed, lease, firmware, descriptor

        var words: String {
            switch self {
            case .none: return "none"
            case .build: return "a decline build"
            case .notArmed: return "not armed"
            case .terminating: return "terminating"
            case .provider: return "not the expected interface"
            case .setup: return "setup failed"
            case .noEndpoint: return "no interrupt IN endpoint"
            case .open: return "Open failed"
            case .notListed: return "not in the arm's list"
            case .lease: return "the lease had run out"
            case .firmware: return "other firmware than armed"
            case .descriptor: return "other report descriptor than armed"
            }
        }
    }

    enum EventKind: UInt16 {
        case rootStart = 1, rootStop, ifClaimed, ifDeclined, ifStop, power, openFailed, firstPacket, ioError, stalled, armed, disarmed
        case terminate, submitFailed, userClient, leaseExpired, firmware, descriptor, readsCut, readsRestarted, kick, feedRegistered, feedEnded

        var words: String {
            switch self {
            case .rootStart: return "root start"
            case .rootStop: return "root stop"
            case .ifClaimed: return "interface claimed"
            case .ifDeclined: return "interface declined"
            case .ifStop: return "interface stop"
            case .power: return "power"
            case .openFailed: return "open failed"
            case .firstPacket: return "first packet"
            case .ioError: return "read error"
            case .stalled: return "reads stopped"
            case .armed: return "armed"
            case .disarmed: return "disarmed"
            case .terminate: return "terminate"
            case .submitFailed: return "submit failed"
            case .userClient: return "client"
            case .leaseExpired: return "lease had run out"
            case .firmware: return "other firmware"
            case .descriptor: return "other report descriptor"
            case .readsCut: return "reads cut"
            case .readsRestarted: return "reads restarted"
            case .kick: return "kick"
            case .feedRegistered: return "feed registered"
            case .feedEnded: return "feed ended"
            }
        }
    }

    /// Why reads were submitted again (the high part of a `readsRestarted` event's argument; the low byte is how many).
    enum Restart {
        static let power = 1, kick = 2
    }

    /// The push (selector 5's completion): 8 words.
    enum Push {
        static let words = 8
        static let flagFirst: UInt64 = 1
    }

    /// The snapshot structure (selector 7).
    enum Snap {
        static let version = 1, size = 1088, headerSize = 32, slotHeader = 16, entrySize = 64, slotSize = 528
        static let offVersion = 0, offSize = 2, offSlotCount = 4, offSlotStride = 8, offEntryCount = 12, offEntrySize = 16, offTorn = 20, offNonce = 24
        static let slotOffSeq = 0
        static let entryOffValid = 0, entryOffID = 1, entryOffLen = 2, entryOffSeq = 8, entryOffArrival = 16, entryOffData = 32
    }

    /// IOReturn codes in the words the owner reads (the few the keys driver meets; others show as hex). The values are IOReturn.h's (a test pins them).
    static func ioReturnWords(_ code: Int32) -> String {
        let u = UInt32(bitPattern: code)
        switch u {
        case 0: return "success"
        case 0xE000_02C5: return "exclusive access"
        case 0xE000_02C1: return "not privileged"
        case 0xE000_02EB: return "aborted"
        case 0xE000_02C7: return "unsupported"
        case 0xE000_02E2: return "not permitted"
        case 0xE000_02ED: return "not responding"
        case 0xE000_02D8: return "not ready"
        case 0xE000_02D7: return "offline"
        case 0xE000_02C0: return "no device"
        case 0xE000_02D5: return "busy"
        case 0xE000_02F0: return "not found"
        case 0xE000_02C2: return "bad argument"
        default: return "0x" + String(u, radix: 16)
        }
    }
}

/// A little-endian reader over the status bytes. Reads past the end give 0, so a short structure from an older driver still decodes.
struct KeysProbeBytes {
    let b: [UInt8]
    init(_ bytes: [UInt8]) { b = bytes }
    func u16(_ o: Int) -> UInt16 { o >= 0 && o + 2 <= b.count ? UInt16(b[o]) | UInt16(b[o + 1]) << 8 : 0 }
    func u32(_ o: Int) -> UInt32 { o >= 0 && o + 4 <= b.count ? (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[o + $1]) << (8 * UInt32($1)) } : 0 }
    func u64(_ o: Int) -> UInt64 { o >= 0 && o + 8 <= b.count ? (0..<8).reduce(UInt64(0)) { $0 | UInt64(b[o + $1]) << (8 * UInt64($1)) } : 0 }
    func i32(_ o: Int) -> Int32 { Int32(bitPattern: u32(o)) }
    func slice(_ o: Int, _ n: Int) -> [UInt8] { o >= 0 && o + n <= b.count ? Array(b[o..<(o + n)]) : [] }
}

struct KeysProbeEvent: Equatable {
    var ticks: UInt64
    var kind: UInt16
    var iface: UInt16
    var arg: UInt32
    var known: KeysProbeProtocol.EventKind? { KeysProbeProtocol.EventKind(rawValue: kind) }
}

/// One interface slot of the keys driver: what the descriptors said, how the claim went, and what the reads delivered and passed on.
struct KeysProbeInterface: Equatable {
    var slot: Int
    var interfaceNumber: Int
    var present: Bool
    var pid: Int
    var starts: Int
    var declines: Int
    var stops: Int
    var lastDecline: KeysProbeProtocol.Decline?
    var lastStartTicks: UInt64
    var lastStopTicks: UInt64
    var openStatus: Int32
    var copyPipeStatus: Int32
    var firstSubmitStatus: Int32
    var lastSubmitStatus: Int32
    var configurationLength: Int
    var configurationValue: Int
    var interfaceClass: Int
    var interfaceSubClass: Int
    var interfaceProtocol: Int
    var endpointCount: Int
    var alternateSetting: Int
    var endpointAddress: Int
    var endpointAttributes: Int
    var maxPacket: Int
    var interval: Int
    var buffers: Int
    var bufferBytes: Int
    var inEndpoints: Int
    var outEndpoints: Int
    var outstanding: Int
    var packets: UInt64
    var bytes: UInt64
    var errors: UInt64
    var cutReads: UInt64
    var endOfLinkReads: UInt64
    var retriedErrors: UInt64
    var pushes: UInt64
    var dedupeSkips: UInt64
    var pushSequence: UInt64
    var firstPacketTicks: UInt64
    var lastPacketTicks: UInt64
    /// Packets per byte 0: index 0...6 each, 7 = 7 and above.
    var reportCounts: [UInt64]
    var bcdDevice: Int
    var reportDescriptorLength: Int
    var consecutiveErrorsMax: Int
    var stalled: Bool
    var restarts: Int
    var kicks: Int
    var errorCodes: [(code: Int32, count: UInt32)]
    var errorsOther: Int
    var inflightMask: Int
    /// Claimed and powered with no read in flight (the last was cut or could not be submitted): nothing completes by itself, the engine kicks.
    var readsIdle: Bool

    /// The descriptor was read in some Start (a slot that never saw a service has interface number 0).
    var seen: Bool { interfaceNumber != 0 }

    static func == (a: KeysProbeInterface, b: KeysProbeInterface) -> Bool {
        a.slot == b.slot && a.interfaceNumber == b.interfaceNumber && a.present == b.present && a.packets == b.packets && a.bytes == b.bytes
            && a.errors == b.errors && a.starts == b.starts && a.declines == b.declines && a.stops == b.stops && a.reportCounts == b.reportCounts
            && a.pushes == b.pushes && a.pushSequence == b.pushSequence && a.dedupeSkips == b.dedupeSkips && a.cutReads == b.cutReads
            && a.lastPacketTicks == b.lastPacketTicks && a.endpointAddress == b.endpointAddress && a.stalled == b.stalled
            && a.errorCodes.map(\.code) == b.errorCodes.map(\.code) && a.errorCodes.map(\.count) == b.errorCodes.map(\.count)
    }

    init(_ r: KeysProbeBytes, at base: Int) {
        typealias O = KeysProbeProtocol.IfOff
        func u(_ o: Int) -> Int { Int(r.u32(base + o)) }
        slot = u(O.slot)
        interfaceNumber = u(O.ifNumber)
        present = r.u32(base + O.present) != 0
        pid = u(O.pid)
        starts = u(O.starts); declines = u(O.declines); stops = u(O.stops)
        lastDecline = KeysProbeProtocol.Decline(rawValue: r.u32(base + O.lastDecline))
        lastStartTicks = r.u64(base + O.lastStartTicks); lastStopTicks = r.u64(base + O.lastStopTicks)
        openStatus = r.i32(base + O.openStatus); copyPipeStatus = r.i32(base + O.copyPipeStatus)
        firstSubmitStatus = r.i32(base + O.firstSubmit); lastSubmitStatus = r.i32(base + O.lastSubmit)
        configurationLength = u(O.cfgTotalLength); configurationValue = u(O.cfgValue)
        interfaceClass = u(O.ifClass); interfaceSubClass = u(O.ifSubClass); interfaceProtocol = u(O.ifProtocol)
        endpointCount = u(O.numEndpoints); alternateSetting = u(O.altSetting)
        endpointAddress = u(O.epAddress); endpointAttributes = u(O.epAttributes); maxPacket = u(O.epMaxPacket); interval = u(O.epInterval)
        buffers = u(O.buffers); bufferBytes = u(O.bufferBytes); inEndpoints = u(O.inEndpoints); outEndpoints = u(O.outEndpoints)
        outstanding = u(O.outstanding)
        packets = r.u64(base + O.packets); bytes = r.u64(base + O.bytes); errors = r.u64(base + O.errors)
        cutReads = r.u64(base + O.cutReads); endOfLinkReads = r.u64(base + O.endOfLink); retriedErrors = r.u64(base + O.retried)
        pushes = r.u64(base + O.pushes); dedupeSkips = r.u64(base + O.dedupeSkips); pushSequence = r.u64(base + O.pushSeq)
        firstPacketTicks = r.u64(base + O.firstPacket); lastPacketTicks = r.u64(base + O.lastPacket)
        reportCounts = (0..<KeysProbeProtocol.reportIDs).map { r.u64(base + O.reportCount + 8 * $0) }
        bcdDevice = u(O.bcdDevice); reportDescriptorLength = u(O.reportDescLen)
        consecutiveErrorsMax = u(O.consecErrMax); stalled = r.u32(base + O.stalled) != 0
        restarts = u(O.restarts); kicks = u(O.kicks)
        errorCodes = (0..<4).compactMap { j in
            let n = r.u32(base + O.errCount + 4 * j)
            return n == 0 ? nil : (r.i32(base + O.errCode + 4 * j), n)
        }
        errorsOther = u(O.errOther)
        inflightMask = u(O.inflightMask)
        readsIdle = r.u32(base + O.readsIdle) != 0
    }
}

/// The keys driver's status structure (selector 3): the process, the arm, the last events and both interface slots.
struct KeysProbeStatus: Equatable {
    var version: Int
    var build: Int
    var nonce: UInt64
    var pid: Int
    var flags: UInt32
    var armMask: Int
    var armBuffers: Int
    var armLeaseMs: Int
    var armBcdDevice: Int
    var armReportDescriptorLength: Int
    var armDeadlineNs: UInt64
    var feedRegistered: Bool
    var rootStarts: Int
    var rootStops: Int
    var nowTicks: UInt64
    var timebaseNumer: UInt32
    var timebaseDenom: UInt32
    var uptimeNs: UInt64
    var eventCount: Int
    var armNs: UInt64
    var events: [KeysProbeEvent]
    var interfaces: [KeysProbeInterface]

    /// An arm is live: its mask is not 0 and the lease has not run out (the driver's own judgement at the time of the status).
    var armed: Bool { flags & KeysProbeProtocol.Flag.armed != 0 }
    var declineBuild: Bool { flags & KeysProbeProtocol.Flag.declineBuild != 0 }
    var terminating: Bool { flags & KeysProbeProtocol.Flag.terminating != 0 }
    var powered: Bool { flags & KeysProbeProtocol.Flag.powered != 0 }

    /// Seconds of the lease that were left when the status was made (the deadline and `uptimeNs` are the same clock); nil when no arm was ever made or
    /// it was cleared, 0 when it had run out.
    var leaseLeftSeconds: Double? {
        guard armDeadlineNs > 0 else { return nil }
        return armDeadlineNs > uptimeNs ? Double(armDeadlineNs - uptimeNs) / 1e9 : 0
    }

    /// nil when the bytes are not a status of a version this build knows, or are shorter than the fixed part.
    init?(bytes: [UInt8]) {
        typealias H = KeysProbeProtocol.Header
        let r = KeysProbeBytes(bytes)
        guard bytes.count >= KeysProbeProtocol.headerSize, Int(r.u16(H.version)) == Int(KeysProbeProtocol.statusVersion) else { return nil }
        version = Int(r.u16(H.version))
        build = Int(r.u32(H.build))
        nonce = r.u64(H.nonce)
        pid = Int(r.u32(H.pid))
        flags = r.u32(H.flags)
        armMask = Int(r.u32(H.armMask))
        armBuffers = Int(r.u32(H.armBuffers))
        armLeaseMs = Int(r.u32(H.armLeaseMs)); armBcdDevice = Int(r.u32(H.armBcd)); armReportDescriptorLength = Int(r.u32(H.armDescLen))
        armDeadlineNs = r.u64(H.armDeadlineNs)
        feedRegistered = r.u32(H.feed) != 0
        rootStarts = Int(r.u32(H.rootStarts)); rootStops = Int(r.u32(H.rootStops))
        nowTicks = r.u64(H.nowTicks)
        timebaseNumer = r.u32(H.tbNumer); timebaseDenom = r.u32(H.tbDenom)
        uptimeNs = r.u64(H.uptimeNs)
        eventCount = Int(r.u32(H.eventCount))
        armNs = r.u64(H.armNs)
        let cap = Int(r.u32(H.eventCap)), eventsAt = Int(r.u32(H.eventOffset))
        let n = min(eventCount, cap)
        events = (0..<n).map { i in
            let o = eventsAt + i * 16
            return KeysProbeEvent(ticks: r.u64(o), kind: r.u16(o + 8), iface: r.u16(o + 10), arg: r.u32(o + 12))
        }
        let count = Int(r.u32(H.ifaceCount)), stride = Int(r.u32(H.ifaceStride)), at = Int(r.u32(H.ifaceOffset))
        interfaces = stride >= KeysProbeProtocol.ifaceSize && at + count * stride <= bytes.count
            ? (0..<count).map { KeysProbeInterface(r, at: at + $0 * stride) } : []
    }

    func nanoseconds(_ ticks: UInt64) -> UInt64 {
        timebaseDenom == 0 ? ticks : UInt64(Double(ticks) * Double(timebaseNumer) / Double(timebaseDenom))
    }

    func interface(_ slot: Int) -> KeysProbeInterface? { interfaces.first { $0.slot == slot } }
}

/// One pushed report (the 8 words a feed's completion gets: GDHubKeysProtocol.h).
struct KeysPush: Equatable {
    var slot: Int
    var reportID: Int
    /// The whole report's length (the payload is cut at 32 bytes).
    var length: Int
    var flags: UInt64
    var sequence: UInt64
    /// The USB arrival time of the report in mach ticks.
    var arrivalTicks: UInt64
    var nonce: UInt64
    /// The first min(length, 32) bytes of the report.
    var payload: [UInt8]

    var isFirstAfterStart: Bool { flags & KeysProbeProtocol.Push.flagFirst != 0 }

    /// nil unless there are exactly 8 words.
    init?(words: [UInt64]) {
        guard words.count == KeysProbeProtocol.Push.words else { return nil }
        slot = Int(words[0] & 0xFF)
        reportID = Int((words[0] >> 8) & 0xFF)
        length = Int((words[0] >> 16) & 0xFFFF)
        flags = (words[0] >> 32) & 0xFFFF
        sequence = words[1]
        arrivalTicks = words[2]
        nonce = words[3]
        let n = min(length, KeysProbeProtocol.payloadBytes)
        payload = (0..<n).map { UInt8(truncatingIfNeeded: words[4 + $0 / 8] >> (8 * UInt64($0 % 8))) }
    }
}

/// The snapshot structure (selector 7): per slot the push sequence and, per report ID 0...7, the last report pushed with that ID.
struct KeysSnapshot: Equatable {
    struct Entry: Equatable {
        var reportID: Int
        var length: Int
        /// The push sequence this report was pushed with.
        var sequence: UInt64
        var arrivalTicks: UInt64
        var payload: [UInt8]
    }

    struct Slot: Equatable {
        var sequence: UInt64
        /// Indexed by report ID; nil = nothing pushed with that ID since the interface started.
        var entries: [Entry?]
    }

    var nonce: UInt64
    /// Entries that never settled while the driver read them (they show as nil).
    var torn: Int
    var slots: [Slot]

    init?(bytes: [UInt8]) {
        typealias S = KeysProbeProtocol.Snap
        let r = KeysProbeBytes(bytes)
        guard bytes.count >= S.headerSize, Int(r.u16(S.offVersion)) == S.version else { return nil }
        let count = Int(r.u32(S.offSlotCount)), stride = Int(r.u32(S.offSlotStride)), entries = Int(r.u32(S.offEntryCount)), entrySize = Int(r.u32(S.offEntrySize))
        guard stride >= S.slotHeader + entries * entrySize, entrySize >= S.entrySize, S.headerSize + count * stride <= bytes.count else { return nil }
        nonce = r.u64(S.offNonce)
        torn = Int(r.u32(S.offTorn))
        slots = (0..<count).map { sl in
            let base = S.headerSize + sl * stride
            let list: [Entry?] = (0..<entries).map { id in
                let o = base + S.slotHeader + id * entrySize
                guard bytes[o + S.entryOffValid] != 0 else { return nil }
                let length = Int(r.u16(o + S.entryOffLen))
                return Entry(reportID: Int(bytes[o + S.entryOffID]), length: length, sequence: r.u64(o + S.entryOffSeq),
                             arrivalTicks: r.u64(o + S.entryOffArrival), payload: r.slice(o + S.entryOffData, min(length, KeysProbeProtocol.payloadBytes)))
            }
            return Slot(sequence: r.u64(base + S.slotOffSeq), entries: list)
        }
    }
}

// MARK: - Words

enum KeysProbeWords {
    /// The packets-per-second of an interface between two statuses of the same process; nil when not comparable.
    static func rate(_ now: KeysProbeInterface, since earlier: KeysProbeInterface, seconds: Double) -> Double? {
        guard seconds > 0, now.packets >= earlier.packets else { return nil }
        return Double(now.packets - earlier.packets) / seconds
    }

    /// "1:1200 2:300 3:20": how many packets each byte 0 delivered (a bucket with none is left out; 7 means 7 and above).
    static func reportCounts(_ i: KeysProbeInterface) -> String {
        let parts = i.reportCounts.enumerated().filter { $0.element > 0 }.map { (b, n) in "\(b == 7 ? "7+" : String(b)):\(n)" }
        return parts.isEmpty ? "none" : parts.joined(separator: " ")
    }

    /// One interface in a line: who holds it, what the descriptors said, what the reads delivered and what was passed on.
    static func interfaceLine(_ i: KeysProbeInterface, in s: KeysProbeStatus, since earlier: KeysProbeInterface?) -> String {
        let name = i.slot == 0 ? "if1" : "if5"
        guard i.seen else { return "\(name): never started a service" }
        var parts: [String] = []
        parts.append(i.present ? "held by GDHub's driver" : (i.declines > 0 && i.starts == 0 ? "declined (\(i.lastDecline?.words ?? "?"))" : "not held"))
        if i.starts > 0 || i.declines > 0 { parts.append("starts \(i.starts)/declines \(i.declines)/stops \(i.stops)") }
        parts.append(String(format: "ep 0x%02x int %d ms mps %d", i.endpointAddress, i.interval, i.maxPacket))
        if i.bcdDevice != 0 { parts.append(String(format: "fw 0x%04x", i.bcdDevice)) }
        if i.reportDescriptorLength != 0 { parts.append("descriptor \(i.reportDescriptorLength) B") }
        let delta = earlier.map { i.packets >= $0.packets ? " (+\(i.packets - $0.packets))" : "" } ?? ""
        parts.append("\(i.packets) packets\(delta)")
        if i.packets > 0 { parts.append("byte0 " + reportCounts(i)) }
        if i.slot == 0 && (i.pushSequence > 0 || i.pushes > 0 || i.dedupeSkips > 0) {
            parts.append("pushes \(i.pushes), skipped \(i.dedupeSkips), seq \(i.pushSequence)")
        }
        if i.cutReads > 0 { parts.append("cut \(i.cutReads) (end of link \(i.endOfLinkReads))") }
        if i.restarts > 0 || i.kicks > 0 { parts.append("restarts \(i.restarts), kicks \(i.kicks)") }
        let faults = i.errors >= i.cutReads ? i.errors - i.cutReads : 0
        if faults > 0 {
            let codes = i.errorCodes.map { "\(KeysProbeProtocol.ioReturnWords($0.code)) x\($0.count)" }.joined(separator: ", ")
            parts.append("errors \(faults)" + (codes.isEmpty ? "" : " (\(codes))"))
        }
        if i.stalled { parts.append("STALLED: reads stopped, switch the controller off and on, or kick") }
        return "\(name): " + parts.joined(separator: ", ")
    }

    /// "armed (lease 7.3 s left)", "armed, lease run out", "not armed".
    static func armWords(_ s: KeysProbeStatus) -> String {
        guard let left = s.leaseLeftSeconds else { return "not armed" }
        if s.armed { return String(format: "armed (lease %.1f s left)", left) }
        return s.armMask == 0 ? "not armed" : "armed, lease run out"
    }

    /// The summary line the CLI prints once a second and a template step keeps: the keys driver's process and both interfaces.
    static func summary(_ s: KeysProbeStatus, since earlier: KeysProbeStatus? = nil) -> String {
        let same = earlier.flatMap { $0.nonce == s.nonce ? $0 : nil }
        var head = "keys driver pid \(s.pid) \(armWords(s))"
        if s.declineBuild { head += " (decline build)" }
        if s.terminating { head += " (terminating)" }
        head += s.feedRegistered ? ", feed on" : ", feed off"
        let lines = s.interfaces.map { i in interfaceLine(i, in: s, since: same?.interface(i.slot)) }
        return ([head] + lines).joined(separator: " | ")
    }

    /// The last events, newest last, in words, for a step's note.
    static func events(_ s: KeysProbeStatus, last n: Int = 6) -> String {
        let shown = s.events.suffix(n)
        let base = s.events.first?.ticks ?? 0
        return shown.map { e in
            let name = e.known?.words ?? "event \(e.kind)"
            let ms = e.ticks >= base ? Double(s.nanoseconds(e.ticks - base)) / 1e6 : 0
            let iface = e.iface == 0xFFFF ? "" : (e.iface == 0 ? " if1" : " if5")
            return String(format: "+%.0f ms %@%@ (%u)", ms, name, iface, e.arg)
        }.joined(separator: "; ")
    }
}
