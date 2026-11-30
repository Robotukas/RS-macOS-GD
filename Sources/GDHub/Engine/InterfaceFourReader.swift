import Foundation
import IOKit
import IOKit.hid
import os

/// Counts what the linked receiver's interface 4 delivers, per input report id. Pure, so the counting is tested without a
/// device: 0x01 Bragi replies, 0x03 software events, 0x11 consumer, anything else.
struct InterfaceFourCounters: Equatable, Sendable {
    static let replyID: UInt32 = 0x01
    static let softwareEventID: UInt32 = 0x03
    static let consumerID: UInt32 = 0x11

    private(set) var replies: UInt64 = 0
    private(set) var softwareEvents: UInt64 = 0
    private(set) var consumer: UInt64 = 0
    private(set) var other: UInt64 = 0

    /// True the first time this kind of report is seen (the reader logs it once).
    @discardableResult
    mutating func record(reportID: UInt32) -> Bool {
        switch reportID {
        case Self.replyID: replies &+= 1; return replies == 1
        case Self.softwareEventID: softwareEvents &+= 1; return softwareEvents == 1
        case Self.consumerID: consumer &+= 1; return consumer == 1
        default: other &+= 1; return other == 1
        }
    }

    func fill(_ state: inout InterfaceFourState) {
        state.replies = replies
        state.softwareEvents = softwareEvents
        state.consumer = consumer
        state.other = other
    }
}

/// The engine's own receive-only open of the linked receiver's interface 4 (the one with usage page 0xFF42, which carries the
/// Bragi replies) for the controller-in-engine plan, C2. It checks what this process is allowed to do and counts what arrives.
/// It sends nothing: there is no output-report call in this file, and a source test keeps it that way; the app is still the
/// only sender until C3.
///
/// The manager only enumerates (VID 0x1B1C, PID 0x3A08, on its own serial queue, like `GamepadHIDReader`): no run loop, no main
/// thread. Each matched device is checked for the control page and only that one is opened, non-exclusively (`kIOHIDOptionsTypeNone`,
/// never seized), so the receiver's keyboard and gamepad interfaces are not opened by this reader. The open result is the
/// device's own, which is what says whether macOS wants Input Monitoring for the engine.
final class InterfaceFourReader: @unchecked Sendable {
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "engine")
    static let vendorID = 0x1B1C
    static let productID = 0x3A08
    static let controlUsagePage = 0xFF42

    private let queue: DispatchQueue
    private let lock = NSLock()
    private var state = InterfaceFourState()           // guarded by `lock`
    private var counters = InterfaceFourCounters()     // guarded by `lock`
    private var manager: IOHIDManager?                 // `queue`
    private var contexts: [ObjectIdentifier: DeviceContext] = [:]   // `queue`
    private var stopped = false                        // `queue`

    /// Called on `queue` when something the status file shows (other than a count) changed.
    var onChange: (() -> Void)?

    init(queue: DispatchQueue = DispatchQueue(label: "com.interlinked.gdhub.interface4", qos: .userInitiated)) {
        self.queue = queue
    }

    /// A copy of the state with the current counts. Any thread.
    func snapshot() -> InterfaceFourState {
        lock.lock(); defer { lock.unlock() }
        var s = state
        counters.fill(&s)
        return s
    }

    /// Pure: does this device's usage-pair list carry the control page? (`HIDMonitor` asks the same of the same property.)
    static func hasControlPage(usagePairs: [[String: Any]]) -> Bool {
        usagePairs.contains { ($0[kIOHIDDeviceUsagePageKey as String] as? Int) == controlUsagePage }
    }

    /// The text for an IOReturn in the status file and the log.
    static func describe(_ r: IOReturn) -> String {
        let hex = "0x" + String(UInt32(bitPattern: r), radix: 16)
        switch UInt32(bitPattern: r) {
        case 0: return "success"
        case 0xE00002E2: return "not permitted (\(hex)): Input Monitoring may be needed for the engine"
        case 0xE00002C1: return "not privileged (\(hex))"
        case 0xE00002C5: return "exclusive access (\(hex)): another process has it open exclusively"
        case 0xE00002C0: return "not found (\(hex))"
        default: return hex
        }
    }

    /// `IOHIDCheckAccess` for listening to input: granted, denied or unknown. It never prompts.
    static func inputMonitoringAccess() -> String {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: return "granted"
        case kIOHIDAccessTypeDenied: return "denied"
        default: return "unknown"
        }
    }

    /// Any thread; returns at once. The work is on `queue`.
    func start() {
        queue.async { [self] in
            guard manager == nil, !stopped else { return }
            update { $0.phase = .searching; $0.inputMonitoring = Self.inputMonitoringAccess() }
            let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey: Self.vendorID, kIOHIDProductIDKey: Self.productID] as CFDictionary)
            let ctx = Unmanaged.passRetained(self).toOpaque()          // released by the manager's cancel handler
            IOHIDManagerRegisterDeviceMatchingCallback(mgr, { ctx, _, _, device in
                guard let ctx else { return }
                Unmanaged<InterfaceFourReader>.fromOpaque(ctx).takeUnretainedValue().deviceMatched(device)
            }, ctx)
            IOHIDManagerRegisterDeviceRemovalCallback(mgr, { ctx, _, _, device in
                guard let ctx else { return }
                Unmanaged<InterfaceFourReader>.fromOpaque(ctx).takeUnretainedValue().deviceRemoved(device)
            }, ctx)
            IOHIDManagerSetDispatchQueue(mgr, queue)
            IOHIDManagerSetCancelHandler(mgr) { Unmanaged<InterfaceFourReader>.fromOpaque(ctx).release() }
            IOHIDManagerActivate(mgr)
            manager = mgr
            Self.log.notice("interface 4: reader started (receiver \(String(Self.vendorID, radix: 16), privacy: .public):\(String(Self.productID, radix: 16), privacy: .public), page 0xFF42, receive only), input monitoring: \(self.snapshot().inputMonitoring ?? "?", privacy: .public)")
            onChange?()
        }
    }

    /// Any thread; waits until the work is done (SIGTERM calls it before the process exits).
    func stop() {
        queue.sync { [self] in
            guard !stopped else { return }
            stopped = true
            for (_, c) in contexts { c.cancel() }
            contexts.removeAll()
            if let mgr = manager { IOHIDManagerCancel(mgr); manager = nil }
            let s = snapshot()
            update { $0.phase = .stopped }
            Self.log.notice("interface 4: reader stopped; reports seen: replies \(s.replies) events \(s.softwareEvents) consumer \(s.consumer) other \(s.other)")
            onChange?()
        }
    }

    // MARK: On `queue`

    private func update(_ body: (inout InterfaceFourState) -> Void) {
        lock.lock(); defer { lock.unlock() }
        body(&state)
    }

    private func deviceMatched(_ device: IOHIDDevice) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !stopped else { return }
        let pairs = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Any]] ?? []
        guard Self.hasControlPage(usagePairs: pairs) else { return }        // not interface 4: not opened
        let key = ObjectIdentifier(device)
        guard contexts[key] == nil else { return }
        // The manager's own reference is already activated on its queue, and IOKit asserts ("Device has already been
        // activated/cancelled") on a callback registered on it afterwards: the C2 install of 2026-11-30 crashed the engine at
        // launch that way. This reader opens its own reference to the same service instead, and schedules that one.
        guard let own = IOHIDDeviceCreate(kCFAllocatorDefault, IOHIDDeviceGetService(device)) else {
            update { $0.phase = .openFailed; $0.openResultText = "could not make a reference to the device" }
            Self.log.error("interface 4: IOHIDDeviceCreate failed")
            onChange?()
            return
        }
        let r = IOHIDDeviceOpen(own, IOOptionBits(kIOHIDOptionsTypeNone))
        let text = Self.describe(r)
        update { $0.openResult = r; $0.openResultText = text }
        guard r == kIOReturnSuccess else {
            update { $0.phase = .openFailed }
            Self.log.error("interface 4: open failed: \(text, privacy: .public) (input monitoring: \(self.snapshot().inputMonitoring ?? "?", privacy: .public))")
            onChange?()
            return
        }
        let c = DeviceContext(owner: self, device: own)
        contexts[key] = c
        // Retained until the device's cancel handler has run; the report buffer lives as long as the context. All on `own`,
        // which nothing else has scheduled: register, queue, cancel handler, then activate, in that order.
        let raw = Unmanaged.passRetained(c).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(own, c.buffer, DeviceContext.bufferSize, { ctx, _, _, _, reportID, report, length in
            guard let ctx else { return }
            Unmanaged<DeviceContext>.fromOpaque(ctx).takeUnretainedValue().owner?.handle(reportID: reportID, length: length)
        }, raw)
        IOHIDDeviceSetDispatchQueue(own, queue)
        IOHIDDeviceSetCancelHandler(own) { Unmanaged<DeviceContext>.fromOpaque(raw).release() }
        IOHIDDeviceActivate(own)
        update { $0.phase = .open }
        Self.log.notice("interface 4: open for input (\(text, privacy: .public))")
        onChange?()
    }

    private func deviceRemoved(_ device: IOHIDDevice) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let c = contexts.removeValue(forKey: ObjectIdentifier(device)) else { return }
        c.cancel()
        if contexts.isEmpty, !stopped { update { $0.phase = .removed } }
        Self.log.notice("interface 4: removed")
        onChange?()
    }

    /// An input report. Rare (replies to the app's requests, software events, consumer keys): no hot path, but still only a
    /// lock, a count and, the first time of each kind, one log line.
    private func handle(reportID: UInt32, length: CFIndex) {
        lock.lock()
        let first = counters.record(reportID: reportID)
        lock.unlock()
        if first {
            Self.log.notice("interface 4: first report 0x\(String(reportID, radix: 16), privacy: .public) (\(length) bytes)")
            onChange?()
        }
    }

    /// Keeps the report buffer and the device alive for the callbacks; cancelled once.
    private final class DeviceContext {
        static let bufferSize = 4096
        weak var owner: InterfaceFourReader?
        let device: IOHIDDevice
        let buffer: UnsafeMutablePointer<UInt8>
        private var cancelled = false

        init(owner: InterfaceFourReader, device: IOHIDDevice) {
            self.owner = owner
            self.device = device
            buffer = .allocate(capacity: Self.bufferSize)
            buffer.initialize(repeating: 0, count: Self.bufferSize)
        }

        func cancel() {
            guard !cancelled else { return }
            cancelled = true
            IOHIDDeviceCancel(device)
        }

        deinit { buffer.deallocate() }
    }
}
