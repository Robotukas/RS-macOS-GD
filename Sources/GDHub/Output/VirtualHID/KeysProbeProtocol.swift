import Foundation

// K1 of docs/plans/omega-keys-driver-plan.md (throwaway, removed after K1): the Swift side of the keys probe's wire contract,
// `Probe/GDHubKeysProbe/GDHubKeysProbeProtocol.h`. `KeysProbeProtocolTests` pins every number below to that header, so the two cannot
// drift. Everything here is pure: decoding the status structure and writing it as words.

enum KeysProbeProtocol {
    static let version: UInt64 = 1
    static let userClientType: UInt32 = 0
    /// The probe dext's bundle id; its two roots run under `<id>.claim` and `<id>.second`.
    static let extensionID = "com.interlinked.gdhub.KeysProbe"
    static let claimServerName = extensionID + ".claim"
    static let secondServerName = extensionID + ".second"
    static let claimRootClass = "GDHubKeysProbeRoot"
    static let secondRootClass = "GDHubKeysProbeSecond"

    enum Selector {
        static let hello: UInt32 = 0
        static let arm: UInt32 = 1
        static let disarm: UInt32 = 2
        static let status: UInt32 = 3
        static let crashOnce: UInt32 = 4
        static let terminate: UInt32 = 5
        static let count: UInt32 = 6
    }

    /// Which root a call goes to: the one that shares its process with the two USB interface services, or the second one.
    enum Role: UInt32, Equatable { case claim = 1, second = 2 }

    static let crashMagic: UInt64 = 0x4B31_4352_4153_4821     // "K1CRASH!"
    static let maxBuffers = 4
    static let statusSize = 2688
    static let eventCap = 32
    static let reportBuckets = 8
    static let histBins = 16
    static let ifaceSize = 1024
    static let headerSize = 128

    // The same constants the header calls KP_ST_OFF_*.
    enum Header {
        static let version = 0, size = 2, build = 4, nonce = 8, pid = 16, role = 20, flags = 24, armBuffers = 28, rootStarts = 32, rootStops = 36
        static let nowTicks = 40, tbNumer = 48, tbDenom = 52, cpuNs = 56, uptimeNs = 64, eventCount = 72, eventCap = 76
        static let ifaceCount = 80, ifaceStride = 84, eventOffset = 88, ifaceOffset = 92, armNs = 96
    }

    enum Flag {
        static let armed: UInt32 = 1, declineBuild: UInt32 = 2, terminating: UInt32 = 4, powered: UInt32 = 8
    }

    // The same constants the header calls KP_IF_OFF_*.
    enum IfOff {
        static let slot = 0, ifNumber = 4, present = 8, pid = 12, starts = 16, declines = 20, stops = 24, lastDecline = 28
        static let lastStartTicks = 32, lastStopTicks = 40, openStatus = 48, copyPipeStatus = 52, firstSubmit = 56, lastSubmit = 60
        static let cfgTotalLength = 64, cfgValue = 68, ifClass = 72, ifSubClass = 76, ifProtocol = 80, numEndpoints = 84, altSetting = 88
        static let epAddress = 92, epAttributes = 96, epMaxPacket = 100, epInterval = 104, buffers = 108, bufferBytes = 112
        static let inEndpoints = 116, outEndpoints = 120, outstanding = 124, packets = 128, bytes = 136, errors = 144, aborted = 152
        static let firstPacket = 160, lastPacket = 168, deltaCount = 176, deltaMin = 184, deltaMax = 192, deltaSum = 200
        static let deltaHist = 208, errCode = 272, errCount = 288, errOther = 304, consecErrMax = 308, stalled = 312, reports = 320
        static let reportSize = 56
        static let reportCount = 0, reportLastLen = 8, reportMinLen = 12, reportMaxLen = 16, reportFirstByte = 20, reportLast = 24
    }

    enum Decline: UInt32 {
        case none = 0, build, notArmed, terminating, provider, setup, noEndpoint, open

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
            }
        }
    }

    enum EventKind: UInt16 {
        case rootStart = 1, rootStop, ifClaimed, ifDeclined, ifStop, power, openFailed, firstPacket, ioError, stalled, armed, disarmed
        case terminate, crash, submitFailed, userClient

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
            case .crash: return "crash"
            case .submitFailed: return "submit failed"
            case .userClient: return "client"
            }
        }
    }

    /// IOReturn codes in the words the owner reads (the few the probe meets; others show as hex).
    static func ioReturnWords(_ code: Int32) -> String {
        let u = UInt32(bitPattern: code)
        switch u {
        case 0: return "success"
        case 0xE000_02C5: return "exclusive access"
        case 0xE000_02C1: return "not privileged"
        case 0xE000_02D8: return "aborted"
        case 0xE000_02C7: return "unsupported"
        case 0xE000_02E2: return "not permitted"
        case 0xE000_02D5: return "not responding"
        case 0xE000_02ED: return "not ready"
        case 0xE000_02BC: return "not found"
        case 0xE000_02C2: return "bad argument"
        default: return "0x" + String(u, radix: 16)
        }
    }
}

/// A little-endian reader over the status bytes. Reads past the end give 0, so a short structure from an older probe still decodes.
struct KeysProbeBytes {
    let b: [UInt8]
    init(_ bytes: [UInt8]) { b = bytes }
    func u16(_ o: Int) -> UInt16 { o >= 0 && o + 2 <= b.count ? UInt16(b[o]) | UInt16(b[o + 1]) << 8 : 0 }
    func u32(_ o: Int) -> UInt32 { o >= 0 && o + 4 <= b.count ? (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[o + $1]) << (8 * UInt32($1)) } : 0 }
    func u64(_ o: Int) -> UInt64 { o >= 0 && o + 8 <= b.count ? (0..<8).reduce(UInt64(0)) { $0 | UInt64(b[o + $1]) << (8 * UInt64($1)) } : 0 }
    func i32(_ o: Int) -> Int32 { Int32(bitPattern: u32(o)) }
    func slice(_ o: Int, _ n: Int) -> [UInt8] { o >= 0 && o + n <= b.count ? Array(b[o..<(o + n)]) : [] }
}

/// What one byte-0 value delivered on an interface.
struct KeysProbeReport: Equatable {
    var count: UInt64
    var lastLength: Int
    var minLength: Int
    var maxLength: Int
    var lastFirstByte: Int
    var last: [UInt8]
}

struct KeysProbeEvent: Equatable {
    var ticks: UInt64
    var kind: UInt16
    var iface: UInt16
    var arg: UInt32
    var known: KeysProbeProtocol.EventKind? { KeysProbeProtocol.EventKind(rawValue: kind) }
}

/// One interface slot of the probe: what the descriptor said, how the claim went, and what the reads delivered.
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
    var aborted: UInt64
    var firstPacketTicks: UInt64
    var lastPacketTicks: UInt64
    var deltaCount: UInt64
    var deltaMinTicks: UInt64
    var deltaMaxTicks: UInt64
    var deltaSumTicks: UInt64
    var deltaHistogram: [UInt32]
    var errorCodes: [(code: Int32, count: UInt32)]
    var errorsOther: Int
    var consecutiveErrorsMax: Int
    var stalled: Bool
    var reports: [KeysProbeReport]

    /// The descriptor was read in some Start (a slot that never saw a service has interface number 0).
    var seen: Bool { interfaceNumber != 0 }

    static func == (a: KeysProbeInterface, b: KeysProbeInterface) -> Bool {
        a.slot == b.slot && a.interfaceNumber == b.interfaceNumber && a.present == b.present && a.packets == b.packets && a.bytes == b.bytes
            && a.errors == b.errors && a.starts == b.starts && a.declines == b.declines && a.stops == b.stops && a.reports == b.reports
            && a.deltaMaxTicks == b.deltaMaxTicks && a.lastPacketTicks == b.lastPacketTicks && a.endpointAddress == b.endpointAddress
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
        packets = r.u64(base + O.packets); bytes = r.u64(base + O.bytes); errors = r.u64(base + O.errors); aborted = r.u64(base + O.aborted)
        firstPacketTicks = r.u64(base + O.firstPacket); lastPacketTicks = r.u64(base + O.lastPacket)
        deltaCount = r.u64(base + O.deltaCount); deltaMinTicks = r.u64(base + O.deltaMin)
        deltaMaxTicks = r.u64(base + O.deltaMax); deltaSumTicks = r.u64(base + O.deltaSum)
        deltaHistogram = (0..<KeysProbeProtocol.histBins).map { r.u32(base + O.deltaHist + 4 * $0) }
        errorCodes = (0..<4).compactMap { j in
            let n = r.u32(base + O.errCount + 4 * j)
            return n == 0 ? nil : (r.i32(base + O.errCode + 4 * j), n)
        }
        errorsOther = u(O.errOther); consecutiveErrorsMax = u(O.consecErrMax); stalled = r.u32(base + O.stalled) != 0
        reports = (0..<KeysProbeProtocol.reportBuckets).map { i in
            let o = base + O.reports + i * O.reportSize
            return KeysProbeReport(count: r.u64(o + O.reportCount), lastLength: Int(r.u32(o + O.reportLastLen)),
                                   minLength: Int(r.u32(o + O.reportMinLen)), maxLength: Int(r.u32(o + O.reportMaxLen)),
                                   lastFirstByte: Int(r.u32(o + O.reportFirstByte)), last: r.slice(o + O.reportLast, 32))
        }
    }

    /// The first 32 bytes of the last packet with this byte 0 (bucket 7 holds every value from 7 up), as hex.
    func lastHex(bucket: Int) -> String {
        guard reports.indices.contains(bucket) else { return "" }
        let r = reports[bucket]
        return r.last.prefix(max(0, min(r.lastLength, 32))).map { String(format: "%02x", $0) }.joined(separator: " ")
    }
}

/// The probe's status structure (selector 3): the process, the last events and both interface slots.
struct KeysProbeStatus: Equatable {
    var version: Int
    var build: Int
    var nonce: UInt64
    var pid: Int
    var role: KeysProbeProtocol.Role?
    var flags: UInt32
    var armBuffers: Int
    var rootStarts: Int
    var rootStops: Int
    var nowTicks: UInt64
    var timebaseNumer: UInt32
    var timebaseDenom: UInt32
    var cpuNs: UInt64
    var uptimeNs: UInt64
    var eventCount: Int
    var armNs: UInt64
    var events: [KeysProbeEvent]
    var interfaces: [KeysProbeInterface]

    var armed: Bool { flags & KeysProbeProtocol.Flag.armed != 0 }
    var declineBuild: Bool { flags & KeysProbeProtocol.Flag.declineBuild != 0 }
    var terminating: Bool { flags & KeysProbeProtocol.Flag.terminating != 0 }
    var powered: Bool { flags & KeysProbeProtocol.Flag.powered != 0 }

    /// nil when the bytes are not a status of a version this build knows, or are shorter than the fixed part.
    init?(bytes: [UInt8]) {
        typealias H = KeysProbeProtocol.Header
        let r = KeysProbeBytes(bytes)
        guard bytes.count >= KeysProbeProtocol.headerSize, Int(r.u16(H.version)) == Int(KeysProbeProtocol.version) else { return nil }
        version = Int(r.u16(H.version))
        build = Int(r.u32(H.build))
        nonce = r.u64(H.nonce)
        pid = Int(r.u32(H.pid))
        role = KeysProbeProtocol.Role(rawValue: r.u32(H.role))
        flags = r.u32(H.flags)
        armBuffers = Int(r.u32(H.armBuffers))
        rootStarts = Int(r.u32(H.rootStarts)); rootStops = Int(r.u32(H.rootStops))
        nowTicks = r.u64(H.nowTicks)
        timebaseNumer = r.u32(H.tbNumer); timebaseDenom = r.u32(H.tbDenom)
        cpuNs = r.u64(H.cpuNs); uptimeNs = r.u64(H.uptimeNs)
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

    /// Process CPU between two statuses of the same process, in percent of one core (Q13); nil when they are not comparable.
    func cpuPercent(since earlier: KeysProbeStatus) -> Double? {
        guard nonce == earlier.nonce, uptimeNs > earlier.uptimeNs, cpuNs >= earlier.cpuNs else { return nil }
        return Double(cpuNs - earlier.cpuNs) / Double(uptimeNs - earlier.uptimeNs) * 100
    }

    func interface(_ slot: Int) -> KeysProbeInterface? { interfaces.first { $0.slot == slot } }
}

// MARK: - Words

enum KeysProbeWords {
    /// The packets-per-second of an interface between two statuses of the same process; nil when not comparable.
    static func rate(_ now: KeysProbeInterface, since earlier: KeysProbeInterface, seconds: Double) -> Double? {
        guard seconds > 0, now.packets >= earlier.packets else { return nil }
        return Double(now.packets - earlier.packets) / seconds
    }

    private static func us(_ s: KeysProbeStatus, _ ticks: UInt64) -> String { String(format: "%.0f", Double(s.nanoseconds(ticks)) / 1000) }

    /// "1:1200 2:300 3:20": how many packets each byte 0 delivered (a bucket with none is left out; 7 means 7 and above).
    static func reportCounts(_ i: KeysProbeInterface) -> String {
        let parts = i.reports.enumerated().filter { $0.element.count > 0 }.map { (b, r) in "\(b == 7 ? "7+" : String(b)):\(r.count)" }
        return parts.isEmpty ? "none" : parts.joined(separator: " ")
    }

    /// The lengths each byte 0 came in: "1:7 2:6 3:3" or "1:6..7" when a byte 0 came in more than one length.
    static func lengths(_ i: KeysProbeInterface) -> String {
        let parts = i.reports.enumerated().filter { $0.element.count > 0 }.map { (b, r) in
            "\(b == 7 ? "7+" : String(b)):\(r.minLength == r.maxLength ? String(r.minLength) : "\(r.minLength)..\(r.maxLength)")"
        }
        return parts.isEmpty ? "none" : parts.joined(separator: " ")
    }

    /// One interface in a line: who holds it, what the descriptor said, what the reads delivered.
    static func interfaceLine(_ i: KeysProbeInterface, in s: KeysProbeStatus, since earlier: KeysProbeInterface?) -> String {
        let name = i.slot == 0 ? "if1" : "if5"
        guard i.seen else { return "\(name): never started a service" }
        var parts: [String] = []
        parts.append(i.present ? "held by the probe" : (i.declines > 0 && i.starts == 0 ? "declined (\(i.lastDecline?.words ?? "?"))" : "not held"))
        if i.starts > 0 || i.declines > 0 { parts.append("starts \(i.starts)/declines \(i.declines)/stops \(i.stops)") }
        parts.append(String(format: "ep 0x%02x int %d ms mps %d", i.endpointAddress, i.interval, i.maxPacket))
        let delta = earlier.map { i.packets >= $0.packets ? " (+\(i.packets - $0.packets))" : "" } ?? ""
        parts.append("\(i.packets) packets\(delta)")
        if i.packets > 0 {
            parts.append("byte0 " + reportCounts(i))
            parts.append("len " + lengths(i))
            if i.deltaCount > 0 {
                let mean = i.deltaSumTicks / i.deltaCount
                parts.append("gap us min/mean/max \(us(s, i.deltaMinTicks))/\(us(s, mean))/\(us(s, i.deltaMaxTicks))")
            }
        }
        if i.errors > 0 {
            let codes = i.errorCodes.map { "\(KeysProbeProtocol.ioReturnWords($0.code)) x\($0.count)" }.joined(separator: ", ")
            parts.append("errors \(i.errors)" + (codes.isEmpty ? "" : " (\(codes))") + (i.stalled ? ", reads stopped" : ""))
        }
        return "\(name): " + parts.joined(separator: ", ")
    }

    /// The summary line the CLI prints once a second and a template step keeps: the probe's process and both interfaces.
    static func summary(_ s: KeysProbeStatus, since earlier: KeysProbeStatus? = nil) -> String {
        let same = earlier.flatMap { $0.nonce == s.nonce ? $0 : nil }
        var head = "probe pid \(s.pid) \(s.armed ? "armed" : "not armed")"
        if s.declineBuild { head += " (decline build)" }
        if s.terminating { head += " (terminating)" }
        if let c = same.flatMap({ s.cpuPercent(since: $0) }) { head += String(format: ", cpu %.2f%%", c) }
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
