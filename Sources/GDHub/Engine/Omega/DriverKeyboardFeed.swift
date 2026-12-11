import Foundation
import os

/// K2c of docs/plans/omega-keys-driver-plan.md: the receiver's keyboard interface as GDHub's own driver pushes it, turned into the calls `KeyListReader`
/// makes (`onKeys`, `onTouch`, `onOpenChanged`) through the same `KeyboardReportDecoding`, so a report decodes the same through both sources. The
/// difference is how the interface is held: the driver holds it, nothing else receives its raw reports, and GDHub types every key itself: `isExclusive`
/// is true whenever it is open (O7l and O7m behave as tested: no key silence, every key typed).
///
/// - **Open** while the driver holds interface 1 (`setHeld(true)`, or a push, which says so) and the engine has a descriptor to decode with (the firmware
///   memory's, validated against the pin); **closed** when the driver lets go of it (the controller went off), the connection ends, or the engine
///   stops. A close tells `onOpenChanged(false)`, which makes the pad let go of every key.
/// - **The descriptor** is the memory's: there is no IOHID device to read it from. Without it nothing is decoded (`layoutKnown` false).
/// - **A snapshot** (a sequence gap, a new nonce, a new connection) replays the driver's last report of every ID: a key whose up was lost is let go, and
///   a report ID the driver has nothing for lets go of what was down in it.
/// - **A push's delay** (now minus the USB arrival time, mach ticks to nanoseconds) goes into `delays`, the engine's meter for the latency Plan K measures.
/// All on the engine's queue. Nothing here sends anything.
final class DriverKeyboardFeed: @unchecked Sendable {
    private let pin: KeyboardReportDecoding.Pin
    private var sources: [GKeySource]
    private var decoding: KeyboardReportDecoding?
    private var held = false
    private var pendingSnapshot: KeysSnapshot?
    /// The key reports whose last delivery was not empty, by report ID: what a close, a sleep or a snapshot has to let go of.
    private var downKeys: [Int: (bits: UInt8, usages: [Int])] = [:]
    private var touchActive = false
    private let nowTicks: () -> UInt64
    private let ticksToNs: (UInt64) -> UInt64

    /// The descriptor the decode runs on is the pinned one (false: none yet, so no key or touch is decoded).
    private(set) var layoutKnown = false
    private(set) var isOpen = false
    /// The driver holds the interface exclusively by construction: nothing else receives its reports.
    var isExclusive: Bool { isOpen }
    private(set) var delays = PushDelayMeter()

    /// The window so far (nil: no push since the last call); the next starts empty.
    func collectDelays() -> PushDelayMeter.Summary? { delays.collect() }
    /// Reports dropped for being longer than the 32 bytes a push carries (a watched report never is).
    private(set) var oversize: UInt64 = 0
    private(set) var decodedReports: UInt64 = 0
    private(set) var touchChanges: UInt64 = 0

    var onKeys: ((Int, UInt8, [Int]) -> Void)?
    var onTouch: ((TouchSample) -> Void)?
    var onOpenChanged: ((Bool) -> Void)?
    /// The layout's verdict changed (a descriptor was set or taken away).
    var onLayoutChanged: ((Bool) -> Void)?

    init(pin: KeyboardReportDecoding.Pin, sources: [GKeySource], nowTicks: @escaping () -> UInt64 = { mach_absolute_time() },
         ticksToNs: @escaping (UInt64) -> UInt64 = DriverKeyboardFeed.machTicksToNs) {
        self.pin = pin
        self.sources = sources
        self.nowTicks = nowTicks
        self.ticksToNs = ticksToNs
    }

    static let machTicksToNs: (UInt64) -> UInt64 = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        let numer = UInt64(tb.numer), denom = UInt64(max(tb.denom, 1))
        return { $0 &* numer / denom }
    }()

    // MARK: Setup

    /// The descriptor bytes the firmware memory holds (already validated against the pin), or nil. An open feed whose descriptor goes away closes.
    func setDescriptor(_ descriptor: Data?) {
        let made = KeyboardReportDecoding.make(descriptor: descriptor, pin: pin, sources: sources)
        let before = layoutKnown
        if case .success(let d) = made { decoding = d; layoutKnown = true } else { decoding = nil; layoutKnown = false }
        if before != layoutKnown { onLayoutChanged?(layoutKnown) }
        if decoding == nil { closeFeed() } else { openIfReady() }
    }

    /// The G-key sources changed (a key learned for a G-key): the next report is read with them.
    func setSources(_ sources: [GKeySource]) {
        guard sources != self.sources else { return }
        self.sources = sources
        decoding?.setSources(sources)
    }

    // MARK: The driver holds the interface, or lets go

    func setHeld(_ now: Bool) {
        if !now { pendingSnapshot = nil }                       // a snapshot waiting for a claim that is not there is stale, whatever `held` was
        guard now != held else { return }
        held = now
        if now { openIfReady() } else { closeFeed() }
    }

    private func openIfReady() {
        guard held, decoding != nil, !isOpen else { return }
        isOpen = true
        onOpenChanged?(true)
        if let s = pendingSnapshot { pendingSnapshot = nil; replay(s) }
    }

    /// The feed is over (the slot went, the connection died, the engine stops): the pad lets go of every key, and the next claim starts from nothing.
    private func closeFeed() {
        pendingSnapshot = nil
        downKeys = [:]
        touchActive = false
        decoding?.resetTouch()
        guard isOpen else { return }
        isOpen = false
        onOpenChanged?(false)
    }

    /// The engine switched away from the driver feed for good (stop).
    func close() {
        held = false
        closeFeed()
    }

    // MARK: Pushes

    /// One report the driver pushed (slot 0). The first push after a claim starts from nothing: what was down before it is let go first.
    func receive(_ push: KeysPush) {
        if !held { held = true }
        openIfReady()
        guard isOpen, decoding != nil else { return }
        if push.length > KeysProbeProtocol.payloadBytes || push.payload.count != push.length { oversize &+= 1; return }
        if push.isFirstAfterStart { releaseEverything() }
        let now = nowTicks()
        if now >= push.arrivalTicks { delays.record(ns: ticksToNs(now - push.arrivalTicks)) }
        deliver(reportID: push.reportID, bytes: push.payload)
    }

    private func deliver(reportID: Int, bytes: [UInt8]) {
        guard decoding != nil else { return }
        if UInt32(reportID) == decoding!.touchReportID {
            guard let sample = bytes.withUnsafeBufferPointer({ decoding!.touchChange($0) }) else { return }
            touchActive = sample.anyDown || sample.click
            touchChanges &+= 1
            onTouch?(sample)
            return
        }
        guard decoding!.watchesKeys(reportID: UInt32(reportID)), let decoded = decoding!.keys(reportID: reportID, bytes: bytes) else { return }
        decodedReports &+= 1
        if decoded.bits == 0, decoded.keys.isEmpty { downKeys[reportID] = nil } else { downKeys[reportID] = (decoded.bits, decoded.keys) }
        onKeys?(reportID, decoded.bits, decoded.keys)
    }

    // MARK: Snapshots

    /// The driver's whole picture. Replayed at once when open; otherwise when it opens.
    func receive(snapshot: KeysSnapshot) {
        guard isOpen else { pendingSnapshot = snapshot; return }
        replay(snapshot)
    }

    private func replay(_ snapshot: KeysSnapshot) {
        guard decoding != nil, let slot = snapshot.slots.first else { return }
        let touchID = decoding!.touchReportID
        for id in 0..<KeysProbeProtocol.reportIDs {
            let entry = id < slot.entries.count ? slot.entries[id] : nil
            if UInt32(id) == touchID {
                if let e = entry, e.payload.count == e.length, e.length <= KeysProbeProtocol.payloadBytes {
                    deliver(reportID: id, bytes: e.payload)
                } else if touchActive {
                    letGoTouch()
                }
            } else if decoding!.watchesKeys(reportID: UInt32(id)) {
                if let e = entry, e.payload.count == e.length, e.length <= KeysProbeProtocol.payloadBytes {
                    deliver(reportID: id, bytes: e.payload)
                } else if downKeys[id] != nil {
                    downKeys[id] = nil
                    onKeys?(id, 0, [])
                }
            }
        }
    }

    // MARK: Letting go

    /// Every key and finger this feed delivered and has not been told the end of is let go: before sleep, and when a new claim begins.
    func letGoAll() { releaseEverything() }

    private func releaseEverything() {
        let ids = downKeys.keys.sorted()
        downKeys = [:]
        for id in ids { onKeys?(id, 0, []) }
        if touchActive { letGoTouch() }
        decoding?.resetTouch()
    }

    private func letGoTouch() {
        touchActive = false
        decoding?.resetTouch()
        guard decoding?.touchLayout != nil else { return }
        onTouch?(.idle)
    }
}

/// The delay between a report's USB arrival (the driver's stamp) and its delivery to the engine, for the engine's meter. One window per log line.
struct PushDelayMeter: Sendable {
    private var microseconds: [UInt32] = []
    private(set) var dropped: UInt64 = 0
    static let capacity = 20_000

    struct Summary: Equatable, Sendable {
        var n: Int
        var p50Ms: Double
        var p99Ms: Double
        var maxMs: Double
        var dropped: UInt64

        var logText: String {
            String(format: "keys-push n=%d p50/p99/max %.2f/%.2f/%.2f ms", n, p50Ms, p99Ms, maxMs) + (dropped > 0 ? " unmeasured=\(dropped)" : "")
        }
    }

    mutating func record(ns: UInt64) {
        guard microseconds.count < Self.capacity else { dropped &+= 1; return }
        microseconds.append(UInt32(clamping: ns / 1000))
    }

    /// The window so far (nil: no push), and the next window starts empty.
    mutating func collect() -> Summary? {
        defer { microseconds.removeAll(keepingCapacity: true); dropped = 0 }
        guard !microseconds.isEmpty else { return nil }
        let sorted = microseconds.sorted()
        func at(_ q: Double) -> Double { Double(sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))]) / 1000 }
        return Summary(n: sorted.count, p50Ms: at(0.5), p99Ms: at(0.99), maxMs: Double(sorted[sorted.count - 1]) / 1000, dropped: dropped)
    }
}
