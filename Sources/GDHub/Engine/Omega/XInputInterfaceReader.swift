import Foundation
import os

// The engine's reader of a game pad's Xbox-protocol interface (docs/plans/omega-plan.md V3.3), written apart from the app's listening tap
// (`DevUSBInterfaceTap`, main actor, main run loop): no main actor, no run loop. Everything here is confined to the engine's `vhidQueue`.
// This file is the logic: matching, the layout guard, retries, presence hooks and the lease. It makes no IOKit call; the backend it is
// given (`XInputUSBBackend`; the real one is `XInputUSBHostBackend`, the only file with the IOUSBHost calls) does, so a fake backend tests
// termination in the middle of a read, error storms, a new match and a refused open.
//
// It shares only pure pieces with the app's tap: `DevUSBInterfaceSelect.matches` (the class triple) and `.readableEndpoint` (the endpoint walk).

/// One USB interface of the receiver as the registry shows it.
struct XInputInterfaceInfo: Equatable {
    /// The registry entry id of the interface service: what `open` takes.
    var interfaceID: UInt64
    /// The registry entry id of the USB device it belongs to (`onDeviceLeft` names it).
    var deviceID: UInt64
    var usb: DevUSBInterfaceClass
    /// The class names of the services below the interface in the registry (a driver, or another program's connection). Empty: nothing.
    var heldBy: [String]

    init(interfaceID: UInt64, deviceID: UInt64, usb: DevUSBInterfaceClass, heldBy: [String] = []) {
        self.interfaceID = interfaceID; self.deviceID = deviceID; self.usb = usb; self.heldBy = heldBy
    }
}

/// What an open interface tells besides its packets.
enum XInputUSBEvent: Equatable {
    /// The interface service is terminating (unplugged, the switch moved, another program or a VM took the receiver, the Mac sleeps).
    case terminated
    /// A read was aborted and the reader did not ask for it.
    case aborted
    /// A read ended with an error status (in words).
    case failed(String)
}

/// An interface that is open for reading its interrupt IN endpoint. Everything on the engine's queue.
protocol XInputUSBOpened: AnyObject {
    /// The interface's endpoints as its descriptors list them.
    var endpoints: [DevUSBEndpoint] { get }
    /// Starts reading `endpoint` and keeps reading until `destroy()`. `onPacket` is called on the queue with the bytes (valid only during
    /// the call: they are read in place from the USB buffer) and the time (ns, `LatencyMeter` clock) of the completion.
    func read(_ endpoint: DevUSBReadableEndpoint, onPacket: @escaping (UnsafeBufferPointer<UInt8>, UInt64) -> Void) throws
    /// Gives the interface back. Once: a second call does nothing. No callback is delivered after it returns.
    func destroy()
}

/// What the reader needs of the machine: which interfaces of the receiver are there, and a way to open one for reading.
protocol XInputUSBBackend: AnyObject {
    /// An interface of the watched device appeared (on the queue).
    var onInterface: ((XInputInterfaceInfo) -> Void)? { get set }
    /// A USB device went away (its registry entry id).
    var onDeviceLeft: ((UInt64) -> Void)? { get set }
    func start(vendorId: Int, productId: Int)
    func stop()
    /// Opens the interface for reading. Throws when it cannot (somebody else holds it, the system refuses). `onEvent` is called on the
    /// queue for what happens to the open interface; never after `destroy()`.
    func open(interface id: UInt64, onEvent: @escaping (XInputUSBEvent) -> Void) throws -> XInputUSBOpened
}

/// The reader's counts, for the meter line and the tests.
struct XInputReaderCounters: Equatable {
    var packets: UInt64 = 0
    /// Packets that were not the 20-byte input message (another type, or too short): counted, never fed to presence.
    var refused: UInt64 = 0
    var opens = 0
    var refusedOpens = 0
    var closes = 0
}

final class XInputInterfaceReader: @unchecked Sendable {
    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "engine")
    /// The wait before the n-th try after a refused open or a read that ended; the last value repeats.
    static let backoffNs: [UInt64] = [500_000_000, 1_000_000_000, 2_000_000_000, 5_000_000_000]

    private let queue: DispatchQueue
    private let backend: XInputUSBBackend
    private let scheduler: SinkScheduler
    private let match: DevUSBInterfaceMatch
    private let vendorId: Int
    private let productId: Int
    private let packetBytes: Int

    private struct Current {
        let info: XInputInterfaceInfo
        let opened: XInputUSBOpened
        let generation: Int
    }
    private var current: Current?
    private var known: [UInt64: XInputInterfaceInfo] = [:]
    private var generation = 0
    private var backoffStep = 0
    private var retryTimer: SinkTimer?
    private var leases = 0
    private var started = false
    private var failureLogged = false
    private(set) var counters = XInputReaderCounters()
    /// The layout guard said no (the interface's IN endpoint is not the size the description names): not decoded until it is matched again.
    private(set) var layoutKnown = true

    /// Called on the queue with each accepted packet as a canonical frame (buttons 1-11), the completion time and the packet's
    /// fingerprint (`XInputPadDecoder.fingerprint`: equal packets have equal ones). The hot path.
    var onFrame: ((GamepadFrame, UInt64, UInt64) -> Void)?
    /// Called on the queue with true when the interface is open and being read, false when it is gone (once per change).
    var onOpenChanged: ((Bool) -> Void)?

    init(queue: DispatchQueue, backend: XInputUSBBackend, scheduler: SinkScheduler, match: DevUSBInterfaceMatch,
         vendorId: Int, productId: Int, packetBytes: Int) {
        self.queue = queue
        self.backend = backend
        self.scheduler = scheduler
        self.match = match
        self.vendorId = vendorId
        self.productId = productId
        self.packetBytes = packetBytes
    }

    var isOpen: Bool { current != nil }
    var isLeased: Bool { leases > 0 }

    /// On the queue.
    func start() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !started else { return }
        started = true
        backend.onInterface = { [weak self] info in self?.interfaceArrived(info) }
        backend.onDeviceLeft = { [weak self] id in self?.deviceLeft(id) }
        backend.start(vendorId: vendorId, productId: productId)
    }

    /// On the queue. Closes the interface (once) and stops watching.
    func stop() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard started else { return }
        started = false
        retryTimer?.cancel(); retryTimer = nil
        close(retry: false, why: "the engine is stopping")
        backend.onInterface = nil
        backend.onDeviceLeft = nil
        backend.stop()
        known = [:]
    }

    // MARK: The read-only interface lease (for a listening row)

    /// Whether a lease on interface number `n` makes sense: that interface is known (open or seen), or none is known yet (the lease then
    /// only keeps the reader from opening it).
    func canLease(interface n: Int) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        return known.isEmpty || known.values.contains { $0.usb.number == n }
    }

    /// On the queue. A listening row asked the engine to let go of the interface: it is destroyed (and `onOpenChanged(false)` told) before
    /// `done` is called, and it is not opened again until every lease is taken back.
    func lease(done: () -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        leases += 1
        retryTimer?.cancel(); retryTimer = nil
        close(retry: false, why: "a listening row asked for the interface")
        done()
    }

    /// On the queue. The row is over (Stop, the end, Back, the connection lost): the interface is opened again under the retry rule.
    func takeBack() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard leases > 0 else { return }
        leases -= 1
        guard leases == 0, started, current == nil else { return }
        backoffStep = 0
        if let info = known.values.sorted(by: { $0.interfaceID < $1.interfaceID }).first { scheduleRetry(info) }
    }

    // MARK: Matching

    private func interfaceArrived(_ info: XInputInterfaceInfo) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard started, DevUSBInterfaceSelect.matches(info.usb, specs: [match]) else {
            if started { Self.log.notice("xinput: interface \(DevUSBInterfaceSelect.words(info.usb), privacy: .public) of the receiver: seen, not read") }
            return
        }
        known[info.interfaceID] = info
        guard leases == 0, current == nil, current?.info.interfaceID != info.interfaceID else { return }
        retryTimer?.cancel(); retryTimer = nil
        backoffStep = 0
        layoutKnown = true
        tryOpen(info)
    }

    private func deviceLeft(_ deviceID: UInt64) {
        dispatchPrecondition(condition: .onQueue(queue))
        for (id, info) in known where info.deviceID == deviceID { known[id] = nil }
        if current?.info.deviceID == deviceID { close(retry: false, why: "the interface went away") }
        if known.isEmpty { retryTimer?.cancel(); retryTimer = nil }
    }

    // MARK: Opening and reading

    private func tryOpen(_ info: XInputInterfaceInfo) {
        generation += 1
        let gen = generation
        let opened: XInputUSBOpened
        do {
            opened = try backend.open(interface: info.interfaceID, onEvent: { [weak self] event in self?.event(event, generation: gen) })
        } catch {
            counters.refusedOpens += 1
            if !failureLogged {
                failureLogged = true
                let held = info.heldBy.isEmpty ? "" : " (held by \(info.heldBy.joined(separator: ", ")))"
                Self.log.error("xinput: interface \(DevUSBInterfaceSelect.words(info.usb), privacy: .public) open refused: \(DevUSBInterfaceSelect.words(error), privacy: .public)\(held, privacy: .public); trying again")
            }
            scheduleRetry(info)
            return
        }
        guard let endpoint = DevUSBInterfaceSelect.readableEndpoint(opened.endpoints), endpoint.maxPacketSize == packetBytes else {
            opened.destroy()
            layoutKnown = false
            Self.log.error("xinput: interface \(DevUSBInterfaceSelect.words(info.usb), privacy: .public) has no interrupt IN endpoint of \(self.packetBytes) bytes: unknown layout, not read")
            return
        }
        current = Current(info: info, opened: opened, generation: gen)
        do {
            try opened.read(endpoint, onPacket: { [weak self] bytes, t in self?.packet(bytes, t, generation: gen) })
        } catch {
            current = nil
            opened.destroy()
            counters.refusedOpens += 1
            if !failureLogged {
                failureLogged = true
                Self.log.error("xinput: interface \(DevUSBInterfaceSelect.words(info.usb), privacy: .public) opened but not read: \(DevUSBInterfaceSelect.words(error), privacy: .public); trying again")
            }
            scheduleRetry(info)
            return
        }
        counters.opens += 1
        Self.log.notice("xinput: interface \(DevUSBInterfaceSelect.words(info.usb), privacy: .public) open: success (IN endpoint 0x\(String(endpoint.address, radix: 16), privacy: .public), \(endpoint.maxPacketSize) bytes)")
        onOpenChanged?(true)
    }

    /// The hot path: decode in place, then hand the frame on. A packet of a destroyed interface is ignored.
    private func packet(_ bytes: UnsafeBufferPointer<UInt8>, _ t: UInt64, generation gen: Int) {
        guard let c = current, c.generation == gen else { return }
        guard let frame = XInputPadDecoder.decode(bytes) else { counters.refused &+= 1; return }
        counters.packets &+= 1
        if backoffStep != 0 || failureLogged { backoffStep = 0; failureLogged = false }   // it reads: the next trouble is a new streak
        onFrame?(frame, t, XInputPadDecoder.fingerprint(bytes))
    }

    private func event(_ e: XInputUSBEvent, generation gen: Int) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let c = current, c.generation == gen else { return }
        switch e {
        case .terminated:
            known[c.info.interfaceID] = nil
            close(retry: false, why: "the interface is terminating")
        case .aborted:
            close(retry: true, why: "a read was aborted")
        case .failed(let text):
            close(retry: true, why: "a read failed: \(text)")
        }
    }

    /// Destroys the open interface once, tells the owner it is gone (presence asleep, the last packet reset) and, with `retry`, waits and
    /// opens it again. Nothing touches the destroyed interface afterwards: its callbacks are ignored by generation.
    private func close(retry: Bool, why: String) {
        guard let c = current else { return }
        current = nil
        c.opened.destroy()
        counters.closes += 1
        Self.log.notice("xinput: interface \(DevUSBInterfaceSelect.words(c.info.usb), privacy: .public) closed: \(why, privacy: .public)")
        onOpenChanged?(false)
        if retry, started, leases == 0, known[c.info.interfaceID] != nil { scheduleRetry(c.info) }
    }

    private func scheduleRetry(_ info: XInputInterfaceInfo) {
        guard started, leases == 0 else { return }
        let delay = Self.backoffNs[min(backoffStep, Self.backoffNs.count - 1)]
        backoffStep += 1
        retryTimer?.cancel()
        retryTimer = scheduler.after(delay) { [weak self] in
            guard let self, self.started, self.leases == 0, self.current == nil, let info = self.known[info.interfaceID] else { return }
            self.retryTimer = nil
            self.tryOpen(info)
        }
    }
}
