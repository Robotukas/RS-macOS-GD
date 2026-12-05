import Foundation

// The recording side of a listening run (docs/plans/omega-plan.md §8): what the raw tap and the USB watcher send, how a report is told
// to be a press or only motion, the noise mask a hands-still step learns, and the per-step record that goes into the report
// (`deviceReports`, `deviceSummary`, `usbEvents`, `interfaceEvents`). Pure: no clock, no IOKit; `DevRunCore` feeds it.
// Nothing here names a device. The listening code reads, it never asks the device for anything.

// MARK: - What the tap tells the run

struct DevUsagePair: Codable, Equatable {
    var usagePage: Int
    var usage: Int
}

/// One HID interface the tap is reading, described once when it appears, from registry properties only.
struct DevDeviceInterface: Equatable {
    /// The run's own number for the interface (counts up as interfaces attach; a replugged interface gets a new one).
    var src: Int
    var vendorId: Int
    var productId: Int
    var productString: String
    /// The device's release number (bcdDevice).
    var bcdDevice: Int
    var primaryUsagePage: Int
    var primaryUsage: Int
    var usagePairs: [DevUsagePair]
    var maxInputReportSize: Int
    var maxOutputReportSize: Int
    var maxFeatureReportSize: Int
    var descriptorSha256: String
    /// The names of other programs that hold the interface open (no pid), this app left out.
    var otherPrograms: [String]
    /// The parsed report descriptor; nil when the interface gave none.
    var descriptor: HIDReportDescriptor?
    /// The descriptor's own bytes as lowercase hex without spaces ("" when the interface gave none); the run header carries it.
    var descriptorHex: String
    /// Set when the interface is a USB interface the run opened and reads by its interrupt IN endpoint (no HID descriptor, no usage
    /// pairs); nil for a HID interface.
    var usbRead: DevUSBInterfaceRead?

    init(src: Int, vendorId: Int, productId: Int, productString: String = "", bcdDevice: Int = 0, primaryUsagePage: Int = 0,
         primaryUsage: Int = 0, usagePairs: [DevUsagePair] = [], maxInputReportSize: Int = 0, maxOutputReportSize: Int = 0,
         maxFeatureReportSize: Int = 0, descriptorSha256: String = "", otherPrograms: [String] = [],
         descriptor: HIDReportDescriptor? = nil, descriptorHex: String = "", usbRead: DevUSBInterfaceRead? = nil) {
        self.src = src; self.vendorId = vendorId; self.productId = productId; self.productString = productString
        self.bcdDevice = bcdDevice; self.primaryUsagePage = primaryUsagePage; self.primaryUsage = primaryUsage
        self.usagePairs = usagePairs; self.maxInputReportSize = maxInputReportSize
        self.maxOutputReportSize = maxOutputReportSize; self.maxFeatureReportSize = maxFeatureReportSize
        self.descriptorSha256 = descriptorSha256; self.otherPrograms = otherPrograms; self.descriptor = descriptor
        self.descriptorHex = descriptorHex
        self.usbRead = usbRead
    }
}

/// A USB interface the run reads through its interrupt IN endpoint (a template's `match.usbInterfaces`): which interface it is and the
/// one endpoint read. The run header carries it as `usbInterface`.
struct DevUSBInterfaceRead: Codable, Equatable {
    var number: Int
    var interfaceClass: Int
    var subClass: Int
    var interfaceProtocol: Int
    /// bEndpointAddress of the interrupt IN endpoint that is read, and its wMaxPacketSize.
    var endpointAddress: Int
    var maxPacketSize: Int

    init(number: Int, interfaceClass: Int, subClass: Int, interfaceProtocol: Int, endpointAddress: Int, maxPacketSize: Int) {
        self.number = number; self.interfaceClass = interfaceClass; self.subClass = subClass
        self.interfaceProtocol = interfaceProtocol; self.endpointAddress = endpointAddress; self.maxPacketSize = maxPacketSize
    }

    /// The Xbox-protocol game pad interface (class 255, subclass 93, protocol 1): its packets have the layout `HIDReportDescriptor.xinput` knows.
    var isXInput: Bool { interfaceClass == 255 && subClass == 93 && interfaceProtocol == 1 }
}

/// An interface appeared or went away.
enum DevInterfaceChange: Equatable {
    case attached(DevDeviceInterface)
    case detached(src: Int)
}

/// One interface of a USB device as the registry shows it (class, subclass, protocol); nothing is opened to learn it.
struct DevUSBInterfaceClass: Codable, Equatable {
    var number: Int
    var interfaceClass: Int
    var subClass: Int
    var interfaceProtocol: Int

    init(number: Int, interfaceClass: Int, subClass: Int, interfaceProtocol: Int) {
        self.number = number; self.interfaceClass = interfaceClass; self.subClass = subClass; self.interfaceProtocol = interfaceProtocol
    }
}

/// A USB device of the template's vendor arrived or left, from the registry only (no identifier of the unit is read).
struct DevUSBObservation: Equatable {
    var arrived: Bool
    /// Already plugged in when the watch began (not an arrival during the run).
    var present: Bool
    var vendorId: Int
    var productId: Int
    var productString: String?
    var bcdDevice: Int?
    var interfaces: [DevUSBInterfaceClass]

    init(arrived: Bool, present: Bool = false, vendorId: Int, productId: Int, productString: String? = nil, bcdDevice: Int? = nil,
         interfaces: [DevUSBInterfaceClass] = []) {
        self.arrived = arrived; self.present = present; self.vendorId = vendorId; self.productId = productId
        self.productString = productString; self.bcdDevice = bcdDevice; self.interfaces = interfaces
    }
}

// MARK: - What goes into the report

/// A report kept whole: `n` counts every report of the run, `t` is ms from the step's window start (negative before it), `hex` has the
/// id byte first when the descriptor has ids.
struct DevDeviceReport: Codable, Equatable {
    var n: Int
    var t: Double
    var src: Int
    var id: Int
    var hex: String
}

/// What one byte of a stream did in a step.
struct DevDeviceByte: Codable, Equatable {
    var byte: Int
    var changes: Int
    var min: Int
    var max: Int
    var first: Int
    var last: Int
}

/// One stream (an interface and a report id) over a step: its bytes, and the first and last 50 reports whole.
struct DevDeviceSummary: Codable, Equatable {
    var src: Int
    var id: Int
    var reports: Int
    var bytes: [DevDeviceByte]
    var firstReports: [String]
    var lastReports: [String]
}

/// A USB arrival or departure with its time (ms from the step's window start).
struct DevUSBEvent: Codable, Equatable {
    var t: Double
    var event: String
    var vendorId: String
    var productId: String
    var product: String?
    var bcdDevice: String?
    var interfaces: [DevUSBInterfaceClass]
    /// The product is one of the template's own (`match`).
    var listed: Bool
}

/// A HID interface of the listed products appearing or going away.
struct DevInterfaceEvent: Codable, Equatable {
    var t: Double
    var event: String
    var src: Int
    var productId: String
    var usagePage: String
    var usage: String
    /// The USB interface number, for an interface read through its interrupt IN endpoint (it has no usage page). Left out otherwise.
    var interfaceNumber: Int?
}

/// One interface of the run header's USB device block: a HID interface, or a USB interface read through its interrupt IN endpoint.
struct DevUSBInterfaceBlock: Codable, Equatable {
    var usagePage: String
    var usage: String
    var usagePairs: [String]
    var descriptorSha256: String
    /// The report descriptor itself, lowercase hex without spaces, so a reader can name fields without guessing. Left out when empty.
    /// A descriptor is a property of the product, not of the unit.
    var descriptor: String?
    var maxInputReportSize: Int
    var maxOutputReportSize: Int
    var maxFeatureReportSize: Int
    var otherPrograms: [String]
    /// For an interface read through its interrupt IN endpoint: its number, class triple and the endpoint read. Left out for a HID interface.
    var usbInterface: DevUSBInterfaceRead?

    init(_ i: DevDeviceInterface) {
        usagePage = DevMatch.hex(i.primaryUsagePage)
        usage = DevMatch.hex(i.primaryUsage)
        usagePairs = i.usagePairs.map { "\(DevMatch.hex($0.usagePage)):\(DevMatch.hex($0.usage))" }
        descriptorSha256 = i.descriptorSha256
        descriptor = i.descriptorHex.isEmpty ? nil : i.descriptorHex
        maxInputReportSize = i.maxInputReportSize
        maxOutputReportSize = i.maxOutputReportSize
        maxFeatureReportSize = i.maxFeatureReportSize
        otherPrograms = i.otherPrograms
        usbInterface = i.usbRead
    }
}

/// The run header's `usbDevice` (a listening run only): one USB identity the tap read. No identifier of the unit is in it.
struct DevUSBDeviceBlock: Codable, Equatable {
    var vendorId: String
    /// nil when no interface of the listed products appeared during the run.
    var productId: String?
    var product: String?
    var bcdDevice: String?
    var interfaces: [DevUSBInterfaceBlock]
}

/// The bits a hands-still step found moving by themselves, for one stream (a hex string of the report's bytes).
struct DevNoiseEntry: Codable, Equatable {
    var src: Int
    var id: Int
    var mask: String
}

/// Everything a step records, ready to put on an attempt.
struct DevListenRecord: Equatable {
    var reports: [DevDeviceReport] = []
    var dropped = 0
    var summary: [DevDeviceSummary] = []
    var usbEvents: [DevUSBEvent] = []
    var interfaceEvents: [DevInterfaceEvent] = []
    /// Changes of the Mac's sound devices (a template with `watchAudio`), and how many did not fit under `DevListenRun.maxAudioEvents`.
    var audioEvents: [DevAudioEvent] = []
    var audioDropped = 0
    var noise: [DevNoiseEntry] = []
    var reportCount = 0
    /// Reports a second over the span of the step's own reports (0 when there were fewer than two).
    var reportsPerSecond = 0.0
    var presses = 0
    /// Press names in the order first seen, with how many times each went down and up.
    var pressed: [PressCount] = []
    /// Bytes (report byte numbers, any stream) that changed and are not press-class bits.
    var movingBytes: [Int: [Int]] = [:]
    var seconds = 0.0

    struct PressCount: Equatable {
        var name: String
        var down = 0
        var up = 0
    }

    var movingByteCount: Int { movingBytes.values.reduce(0) { $0 + $1.count } }
}

// MARK: - The run's listening state

struct DevListenRun {
    /// One stream: an interface and a report id.
    struct Key: Hashable { var src: Int; var id: Int }

    /// What `report` found.
    struct Ingested: Equatable {
        /// Press-class changes outside the noise mask.
        var presses: [HIDChange] = []
        /// Bits that are not (unmasked) press bits changed.
        var motion = false
        /// The report differs from the one before it in the stream.
        var changed = false
    }

    /// Every interface the run has seen, by `src`, and the ones attached now in attach order.
    private(set) var interfaces: [Int: DevDeviceInterface] = [:]
    private(set) var attached: [Int] = []
    private var last: [Key: [UInt8]] = [:]
    private(set) var noise: [Key: [UInt8]] = [:]
    /// The kernel time of the newest report of any interface, and how many the run has had.
    private(set) var lastReportNs: UInt64?
    private(set) var totalReports = 0
    /// The last press-class change, in words ("byte 8 bit 5 (Button 2) on → off"), for the live line.
    private(set) var lastMoved: String?
    private var rates: [Int: RateWindow] = [:]
    /// The streams whose newest report shows a press-class control held (outside the noise mask).
    private var holding: Set<Key> = []
    /// Trigger axes (an analogue field that is a trigger): a pull past half is a press, falling back under a quarter a release.
    private struct TriggerKey: Hashable { var key: Key; var offset: Int }
    private struct TriggerState {
        /// The axis was at the low end when first seen (a stick rests at half and is never a trigger).
        var restOK: Bool
        /// First seen in the middle of its range: a stick (a DualSense-style pad's right stick is Z/Rz), never a trigger, however far it
        /// is pushed later.
        var stick = false
        var down = false
        /// The axis is off its rest (a pull is going on), and a digital press went down during it (the report has its own bit for this
        /// trigger: that bit is the press, this one is not counted twice).
        var pulling = false
        var digitalInPull = false
        var quiet = false
    }
    private var triggers: [TriggerKey: TriggerState] = [:]

    private struct RateWindow {
        var startNs: UInt64
        var count = 0
        var perSecond = 0.0
    }

    /// The open step's recording; nil between steps.
    private var step: Recording?
    private(set) var learning = false

    // MARK: Constants

    /// About this many analog-only reports are kept a second per interface.
    static let analogKeptPerSecond = 25.0
    /// Reports kept whole at the start and at the end of a stream, per step.
    static let wholeReports = 50
    /// Sound changes kept in one step (a held volume key can make many); the rest are counted.
    static let maxAudioEvents = 400
    /// The rate to use before one second of reports has been seen: 250 a second is the plain case.
    static let assumedRate = 250.0
    /// Samples of motion stop here, so presses always have room under `DevRecorder.maxFramesPerStep`.
    static var analogCap: Int { DevRecorder.maxFramesPerStep * 3 / 4 }

    // MARK: Interfaces and USB

    mutating func apply(_ change: DevInterfaceChange, tNs: UInt64) {
        switch change {
        case .attached(var info):
            // An Xbox-protocol interface has no HID descriptor: its packets are classified from the published layout instead.
            if info.descriptor == nil, let usb = info.usbRead, usb.isXInput {
                info.descriptor = HIDReportDescriptor.xinput(packetSize: max(usb.maxPacketSize, info.maxInputReportSize))
            }
            interfaces[info.src] = info
            if !attached.contains(info.src) { attached.append(info.src) }
            step?.interfaceEvents.append((tNs, DevInterfaceEvent(t: 0, event: "attached", src: info.src, productId: DevMatch.hex(info.productId),
                                                                 usagePage: DevMatch.hex(info.primaryUsagePage), usage: DevMatch.hex(info.primaryUsage),
                                                                 interfaceNumber: info.usbRead?.number)))
        case .detached(let src):
            attached.removeAll { $0 == src }
            for k in last.keys where k.src == src { last[k] = nil }
            holding = holding.filter { $0.src != src }
            triggers = triggers.filter { $0.key.key.src != src }
            if let info = interfaces[src] {
                step?.interfaceEvents.append((tNs, DevInterfaceEvent(t: 0, event: "detached", src: src, productId: DevMatch.hex(info.productId),
                                                                     usagePage: DevMatch.hex(info.primaryUsagePage), usage: DevMatch.hex(info.primaryUsage),
                                                                     interfaceNumber: info.usbRead?.number)))
            }
        }
    }

    mutating func note(usb o: DevUSBObservation, listed: Bool, tNs: UInt64) {
        step?.usb.append((tNs, DevUSBEvent(t: 0, event: o.present ? "present" : o.arrived ? "arrived" : "left", vendorId: DevMatch.hex(o.vendorId),
                                           productId: DevMatch.hex(o.productId), product: o.productString,
                                           bcdDevice: o.bcdDevice.map(DevMatch.hex), interfaces: o.interfaces, listed: listed)))
    }

    /// A change of a sound device. Kept in the open step with its time; `false` when no step is open (the run notes it instead).
    @discardableResult
    mutating func note(audio e: DevAudioEvent, tNs: UInt64) -> Bool {
        guard step != nil else { return false }
        if step!.audio.count < Self.maxAudioEvents { step!.audio.append((tNs, e)) } else { step!.audioDropped += 1 }
        return true
    }

    /// A new run, or a re-run: the tap reads from nothing again, so what it said before is forgotten (the learned noise stays).
    mutating func resetStreams() {
        attached = []
        last = [:]
        holding = []
        triggers = [:]
        lastReportNs = nil
        rates = [:]
    }

    mutating func resetAll() {
        self = DevListenRun()
    }

    /// Whether the run has a report newer than `ms` before `nowNs` and an interface to read.
    func reportsFlowing(now: UInt64, within window: UInt64) -> Bool {
        guard !attached.isEmpty, let t = lastReportNs else { return false }
        return now < t || now - t <= window
    }

    // MARK: Steps

    mutating func beginStep(learning: Bool) {
        step = Recording()
        self.learning = learning
    }

    /// Whether a hands-still step's changes go into the noise mask (the window is open).
    mutating func setLearning(_ on: Bool) { learning = on }

    /// A hands-still step learns the mask afresh: what an earlier (superseded or restarted) attempt of it found moving, because
    /// a hand touched the pad, must not hide that control's presses for the rest of the run.
    mutating func clearNoise() {
        noise = [:]
        holding = Set(last.compactMap { key, bytes in
            interfaces[key.src]?.descriptor?.holdsPress(reportID: key.id, bytes: bytes) == true ? key : nil
        })
    }

    /// Whether any stream's newest report shows a press-class control held now (outside the noise mask).
    var pressHeld: Bool { !holding.isEmpty || triggers.values.contains { $0.down } }

    /// Closes the step's recording. `base` is the time zero of `t` (the window start, or the step's start before it); `endNs` the end.
    mutating func endStep(base: UInt64, endNs: UInt64) -> DevListenRecord {
        guard let r = step else { return DevListenRecord() }
        step = nil
        learning = false
        func ms(_ t: UInt64) -> Double { (t >= base ? Double(t - base) : -Double(base - t)) / 1e6 }
        var rec = DevListenRecord()
        rec.reports = r.samples.map { DevDeviceReport(n: $0.n, t: ms($0.tNs), src: $0.src, id: $0.id, hex: DevRawReport.hex($0.bytes)) }
        rec.dropped = r.dropped
        rec.reportCount = r.reportCount
        if r.reportCount > 1, let first = r.firstNs, r.lastNs > first {
            rec.reportsPerSecond = Double(r.reportCount - 1) / (Double(r.lastNs - first) / 1e9)
        }
        rec.presses = r.presses
        rec.pressed = r.pressed
        rec.movingBytes = r.moving
        rec.seconds = endNs > base ? Double(endNs - base) / 1e9 : 0
        rec.usbEvents = r.usb.map { var e = $0.1; e.t = ms($0.0); return e }
        rec.interfaceEvents = r.interfaceEvents.map { var e = $0.1; e.t = ms($0.0); return e }
        rec.audioEvents = r.audio.map { var e = $0.1; e.t = ms($0.0); return e }
        rec.audioDropped = r.audioDropped
        for key in r.streamOrder {
            guard let s = r.streams[key] else { continue }
            rec.summary.append(s.summary(key: key, firstData: firstDataByte(of: key)))
        }
        for key in r.learned.sorted(by: { ($0.src, $0.id) < ($1.src, $1.id) }) {
            if let m = noise[key] { rec.noise.append(DevNoiseEntry(src: key.src, id: key.id, mask: DevRawReport.hex(m))) }
        }
        return rec
    }

    var stepOpen: Bool { step != nil }

    /// What the open step has recorded so far, without its reports and summaries (cheap: the live `Seen` list reads it).
    func peek() -> DevListenRecord {
        guard let r = step else { return DevListenRecord() }
        var rec = DevListenRecord()
        rec.reportCount = r.reportCount
        rec.presses = r.presses
        rec.pressed = r.pressed
        rec.movingBytes = r.moving
        rec.audioEvents = r.audio.map(\.1)
        rec.audioDropped = r.audioDropped
        return rec
    }

    private func firstDataByte(of key: Key) -> Int {
        if let d = interfaces[key.src]?.descriptor { return d.firstDataByte }
        return key.id != 0 ? 1 : 0
    }

    // MARK: Reports

    /// The bytes of the stream's noise mask (nil = nothing learned there).
    func noiseMask(src: Int, id: Int) -> [UInt8]? { noise[Key(src: src, id: id)] }

    /// The byte ranges that move by themselves, over every stream ("bytes 16–27, 33"); empty when nothing was learned.
    func noiseText() -> String {
        var parts: [String] = []
        for key in noise.keys.sorted(by: { ($0.src, $0.id) < ($1.src, $1.id) }) {
            let t = HIDReportDescriptor.byteRangesText(noise[key] ?? [])
            if !t.isEmpty { parts.append(t) }
        }
        return parts.joined(separator: "; ")
    }

    /// Takes one report. `bytes` are the report as the callback gave it.
    @discardableResult
    mutating func report(src: Int, id: Int, bytes: [UInt8], tNs: UInt64) -> Ingested {
        let key = Key(src: src, id: id)
        totalReports += 1
        lastReportNs = max(lastReportNs ?? 0, tNs)
        countRate(src: src, tNs: tNs)
        let previous = last[key]
        last[key] = bytes
        var out = Ingested()
        let desc = interfaces[src]?.descriptor
        let layout = desc?.layout(forReport: id)
        var pressMask = layout?.pressMask ?? []
        var mask = noise[key] ?? []
        var changedBits: [UInt8] = []
        if let previous {
            let n = max(previous.count, bytes.count)
            changedBits = (0..<n).map { i in (i < previous.count ? previous[i] : 0) ^ (i < bytes.count ? bytes[i] : 0) }
            out.changed = changedBits.contains { $0 != 0 }
        }
        if out.changed {
            if learning {
                var learned = noise[key] ?? []
                if learned.count < changedBits.count { learned += [UInt8](repeating: 0, count: changedBits.count - learned.count) }
                for i in changedBits.indices { learned[i] |= changedBits[i] }
                noise[key] = learned
                mask = learned                   // everything that moved in a hands-still step is noise, this report too
                step?.learned.insert(key)
            }
            if pressMask.count < changedBits.count { pressMask += [UInt8](repeating: 0, count: changedBits.count - pressMask.count) }
            var pressChanged = false
            for i in changedBits.indices {
                let live = pressMask[i] & ~(i < mask.count ? mask[i] : 0)
                if changedBits[i] & live != 0 { pressChanged = true }
                if changedBits[i] & ~live != 0 { out.motion = true }
            }
            if pressChanged, let desc, let previous {
                out.presses = desc.pressChanges(reportID: id, old: previous, new: bytes, noise: mask.isEmpty ? nil : mask)
                if !out.presses.isEmpty { lastMoved = out.presses.prefix(3).map(\.text).joined(separator: " · ") }
            }
        }
        if let layout, previous == nil || out.changed {
            let edges = triggerEdges(key: key, fields: layout.fields, bytes: bytes, noise: mask, digitalDown: out.presses.contains { $0.down })
            if !edges.isEmpty {
                out.presses += edges
                lastMoved = out.presses.prefix(3).map(\.text).joined(separator: " · ")
            }
        }
        if previous == nil || out.changed {
            if let desc, desc.holdsPress(reportID: id, bytes: bytes, noise: mask.isEmpty ? nil : mask) { holding.insert(key) } else { holding.remove(key) }
        }
        let firstData = firstDataByte(of: key), every = sampleEvery(src: src), sequence = totalReports
        step?.take(key: key, bytes: bytes, tNs: tNs, previous: previous, out: out, sequence: sequence, firstData: firstData,
                   pressMask: layout?.pressMask ?? [], noise: mask, every: every)
        return out
    }

    /// The press and release of the trigger axes of one report. Nothing is said while a hands-still step learns, or for an axis the noise
    /// mask covers.
    private mutating func triggerEdges(key: Key, fields: [HIDField], bytes: [UInt8], noise: [UInt8], digitalDown: Bool) -> [HIDChange] {
        var out: [HIDChange] = []
        for f in fields {
            for e in 0..<f.count {
                guard let word = f.triggerName(ofElement: e) else { continue }
                let off = f.bitOffset + e * f.bitSize
                if HIDReportDescriptor.value(of: noise, bitOffset: off, bitSize: f.bitSize) != 0 { continue }
                let v = HIDReportDescriptor.value(of: bytes, bitOffset: off, bitSize: f.bitSize)
                let lo = f.logicalMin, range = f.logicalMax - f.logicalMin
                let tk = TriggerKey(key: key, offset: off)
                var st = triggers[tk] ?? TriggerState(restOK: v * 4 <= 4 * lo + range)
                if !st.restOK, triggers[tk] == nil {
                    st.down = v * 4 > 4 * lo + 3 * range
                    st.stick = !st.down
                }
                if st.stick { triggers[tk] = st; continue }
                if !st.restOK {
                    // Not at the low end when first seen: a stick (rests at half), or a trigger already held. Held near the top it counts
                    // as held (`pressHeld`), and once it comes back down it is a trigger like any other.
                    if st.down, v * 4 <= 4 * lo + range { st.restOK = true; st.down = false } else {
                        st.down = v * 4 > 4 * lo + 3 * range
                        triggers[tk] = st
                        continue
                    }
                }
                let offRest = v * 16 > 16 * lo + range
                if offRest && !st.pulling { st.pulling = true; st.digitalInPull = false }
                if !offRest { st.pulling = false }
                if st.pulling && digitalDown { st.digitalInPull = true }
                func change(_ down: Bool) -> HIDChange {
                    HIDChange(byte: off / 8, bit: off % 8, width: f.bitSize, name: "\(word) pulled past half",
                              from: down ? "off" : "on", to: down ? "on" : "off", down: down)
                }
                if !st.down, v * 2 > 2 * lo + range {
                    st.down = true
                    st.quiet = st.digitalInPull
                    if !st.quiet, !learning { out.append(change(true)) }
                } else if st.down, v * 4 < 4 * lo + range {
                    st.down = false
                    if !st.quiet, !learning { out.append(change(false)) }
                    st.quiet = false
                }
                triggers[tk] = st
            }
        }
        return out
    }

    private mutating func countRate(src: Int, tNs: UInt64) {
        var w = rates[src] ?? RateWindow(startNs: tNs)
        w.count += 1
        if tNs > w.startNs, tNs - w.startNs >= 1_000_000_000 {
            w.perSecond = Double(w.count) / (Double(tNs - w.startNs) / 1e9)
            w.startNs = tNs
            w.count = 0
        }
        rates[src] = w
    }

    /// Every Nth motion-only report is kept, so that about `analogKeptPerSecond` of them are.
    func sampleEvery(src: Int) -> Int {
        let rate = (rates[src]?.perSecond ?? 0) > 0 ? rates[src]!.perSecond : Self.assumedRate
        return max(1, Int((rate / Self.analogKeptPerSecond).rounded()))
    }

    /// What the live strip shows as the rate of the newest second, over all interfaces.
    var reportsPerSecond: Double { rates.values.reduce(0) { $0 + $1.perSecond } }

    /// The program names holding the attached interfaces open (every name once).
    var holders: [String] {
        var seen: [String] = []
        for src in attached {
            for p in interfaces[src]?.otherPrograms ?? [] where !seen.contains(p) { seen.append(p) }
        }
        return seen
    }

    // MARK: The step's recording

    private struct Recording {
        var samples: [Sample] = []
        var dropped = 0
        var reportCount = 0
        var firstNs: UInt64?
        var lastNs: UInt64 = 0
        var presses = 0
        var pressed: [DevListenRecord.PressCount] = []
        var moving: [Int: [Int]] = [:]
        var streams: [Key: Stream] = [:]
        var streamOrder: [Key] = []
        var usb: [(UInt64, DevUSBEvent)] = []
        var interfaceEvents: [(UInt64, DevInterfaceEvent)] = []
        var audio: [(UInt64, DevAudioEvent)] = []
        var audioDropped = 0
        var learned: Set<Key> = []
        var analogSeen: [Int: Int] = [:]
        var keptFirst: Set<Key> = []

        struct Sample { var n: Int; var tNs: UInt64; var src: Int; var id: Int; var bytes: [UInt8] }

        mutating func take(key: Key, bytes: [UInt8], tNs: UInt64, previous: [UInt8]?, out: Ingested, sequence: Int, firstData: Int,
                           pressMask: [UInt8], noise: [UInt8], every: Int) {
            reportCount += 1
            if firstNs == nil { firstNs = tNs }
            lastNs = max(lastNs, tNs)
            if streams[key] == nil { streamOrder.append(key) }
            streams[key, default: Stream()].add(bytes, previous: previous, firstData: firstData)
            // The moving bytes: those that changed in a bit that is not an unmasked press bit.
            if let previous, out.changed {
                for i in 0..<max(previous.count, bytes.count) where i >= firstData {
                    let a = i < previous.count ? previous[i] : 0, b = i < bytes.count ? bytes[i] : 0
                    let live = (i < pressMask.count ? pressMask[i] : 0) & ~(i < noise.count ? noise[i] : 0)
                    if (a ^ b) & ~live != 0, !(moving[key.src, default: []].contains(i)) { moving[key.src, default: []].append(i) }
                }
            }
            for c in out.presses {
                if let at = pressed.firstIndex(where: { $0.name == c.name }) {
                    if c.down { pressed[at].down += 1 } else { pressed[at].up += 1 }
                } else {
                    pressed.append(.init(name: c.name, down: c.down ? 1 : 0, up: c.down ? 0 : 1))
                }
                if c.down { presses += 1 }
            }
            let isFirst = keptFirst.insert(key).inserted
            let keep: Bool
            if !out.presses.isEmpty {
                keep = true
            } else if isFirst {
                keep = true
            } else if out.motion {
                let n = analogSeen[key.src, default: 0]
                analogSeen[key.src] = n + 1
                keep = n % max(every, 1) == 0
                if keep, samples.count >= DevListenRun.analogCap {
                    dropped += 1
                    return
                }
            } else {
                keep = false
            }
            guard keep else { return }
            if samples.count < DevRecorder.maxFramesPerStep {
                samples.append(Sample(n: sequence, tNs: tNs, src: key.src, id: key.id, bytes: bytes))
            } else {
                dropped += 1
            }
        }
    }

    /// The byte statistics of one stream over a step.
    private struct Stream {
        var reports = 0
        var changes: [Int] = []
        var minimum: [Int] = []
        var maximum: [Int] = []
        var first: [Int] = []
        var last: [Int] = []
        var head: [[UInt8]] = []
        var tail: [[UInt8]] = []

        mutating func add(_ bytes: [UInt8], previous: [UInt8]?, firstData: Int) {
            reports += 1
            if bytes.count > changes.count {
                let extra = bytes.count - changes.count
                changes += [Int](repeating: 0, count: extra)
                minimum += [Int](repeating: 255, count: extra)
                maximum += [Int](repeating: 0, count: extra)
                first += [Int](repeating: -1, count: extra)
                last += [Int](repeating: -1, count: extra)
            }
            for i in bytes.indices {
                let v = Int(bytes[i])
                if v < minimum[i] { minimum[i] = v }
                if v > maximum[i] { maximum[i] = v }
                if first[i] < 0 { first[i] = v }
                if let previous, i < previous.count, previous[i] != bytes[i] { changes[i] += 1 }
                last[i] = v
            }
            if head.count < DevListenRun.wholeReports { head.append(bytes) }
            tail.append(bytes)
            if tail.count > DevListenRun.wholeReports { tail.removeFirst() }
        }

        func summary(key: Key, firstData: Int) -> DevDeviceSummary {
            var bytes: [DevDeviceByte] = []
            for i in firstData..<max(changes.count, firstData) where first[i] >= 0 {
                bytes.append(DevDeviceByte(byte: i, changes: changes[i], min: minimum[i], max: maximum[i], first: first[i], last: last[i]))
            }
            return DevDeviceSummary(src: key.src, id: key.id, reports: reports, bytes: bytes,
                                    firstReports: head.map(DevRawReport.hex), lastReports: tail.map(DevRawReport.hex))
        }
    }
}

// MARK: - Words

enum DevListenText {
    /// "12 presses, 2 bytes moving by themselves, 250 reports/s" (the recorded verdict of a listen step).
    static func summary(_ r: DevListenRecord, learning: Bool) -> String {
        var parts: [String] = []
        parts.append("\(r.presses) press\(r.presses == 1 ? "" : "es")")
        let moving = r.movingByteCount
        if learning {
            parts.append("\(moving) byte\(moving == 1 ? "" : "s") moving by themselves")
        } else {
            parts.append("\(moving) byte\(moving == 1 ? "" : "s") changed besides presses")
        }
        if r.reportsPerSecond > 0 {
            parts.append("\(Int(r.reportsPerSecond.rounded())) reports/s")
        } else {
            parts.append("\(r.reportCount) report\(r.reportCount == 1 ? "" : "s")")
        }
        return parts.joined(separator: ", ")
    }

    /// "No press seen in 10 s" (a finding, not a failure).
    static func noPress(seconds: Double) -> String {
        "No press seen in \(seconds == seconds.rounded() ? String(Int(seconds)) : String(seconds)) s"
    }

    /// The `Seen` list under the step's title: what went down and up, which bytes moved, or that nothing did.
    static func seen(_ r: DevListenRecord, limit: Int = 5, audioLimit: Int = 3) -> [String] {
        var lines: [String] = []
        for p in r.pressed.prefix(limit) {
            var s = "\(p.name): went on \(p.down) time\(p.down == 1 ? "" : "s")"
            if p.up > 0 { s += ", off \(p.up)" }
            lines.append(s)
        }
        if r.pressed.count > limit { lines.append("and \(r.pressed.count - limit) more") }
        // Sound changes: the newest few, so a key held down does not push everything else off the list.
        let sound = r.audioEvents.count + r.audioDropped
        for e in r.audioEvents.suffix(audioLimit) { lines.append(DevAudioText.line(e)) }
        if sound > audioLimit { lines.append("and \(sound - audioLimit) earlier sound change\(sound - audioLimit == 1 ? "" : "s")") }
        let moved = r.movingBytes.keys.sorted().compactMap { src -> String? in
            let mask = bytesMask(r.movingBytes[src] ?? [])
            let t = HIDReportDescriptor.byteRangesText(mask)
            return t.isEmpty ? nil : t
        }
        if !moved.isEmpty { lines.append("Moving: " + moved.joined(separator: "; ")) }
        if lines.isEmpty { lines.append("Nothing moved yet.") }
        return lines
    }

    static func bytesMask(_ bytes: [Int]) -> [UInt8] {
        guard let top = bytes.max() else { return [] }
        var m = [UInt8](repeating: 0, count: top + 1)
        for b in bytes { m[b] = 1 }
        return m
    }
}

/// What the listening run's live line shows (refreshed with the live strip, at most 4 times a second).
struct DevListenLive: Equatable {
    var product = ""
    /// "1B1C:3A29" (several, separated by a space, when more than one product is attached).
    var ids = ""
    var interfaces = 0
    var reportsPerSecond = 0.0
    var holders = 0
    /// The last press change, then (after a hands-still step) what moves by itself; "" until there is something.
    var whatMoved = ""
    /// The step's `Seen` list.
    var seen: [String] = []
    /// Why the step has not started ("Waiting for the receiver's reports"); "" when it can.
    var waiting = ""
}
