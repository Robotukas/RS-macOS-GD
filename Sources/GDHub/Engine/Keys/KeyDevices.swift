import Foundation
import os

/// The driver's keyboard (slot 1) and mouse (slot 2): made when the driver connects (at the engine's start and after every reconnect, right
/// after the pad's place), let go and destroyed when the engine stops. Never made by a key press (docs/plans/driver-keyboard-mouse-plan.md).
///
/// Confined to `queue` (the engine's `vhidQueue`): every method is called on it, and nothing here blocks it: a create that answers "not ready"
/// (the device has not started yet; the driver keeps nothing) is tried again after 100 ms, up to five times, by a timer.
final class KeyDevices: @unchecked Sendable {
    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "engine")
    static let createRetryDelay: UInt64 = 100_000_000           // ns
    static let createRetryLimit = 5
    static let recreateDelay: UInt64 = 1_000_000_000            // ns, after a heartbeat said the devices are gone

    private let queue: DispatchQueue
    private let transport: PadTransport
    private let sink: DriverHIDSink
    private let scheduler: SinkScheduler
    private let capabilities: () -> UInt64
    private let keyboardSpec: () throws -> DeviceSpec
    private let mouseSpec: () throws -> DeviceSpec

    private(set) var keyboard = KeyDeviceState.off
    private(set) var mouse = KeyDeviceState.off
    private var connected = false
    private var generation = 0
    private var gaveUp: Set<DextProtocol.Slot> = []

    /// Called (on `queue`) when a device came up or went: the engine tells the poster which path it has and rewrites its status.
    var onChange: (() -> Void)?
    /// Called (on `queue`) when a device exists or stops existing: the core's heartbeat runs while any slot does.
    var onSlotsChange: (() -> Void)?

    init(queue: DispatchQueue, transport: PadTransport, sink: DriverHIDSink, scheduler: SinkScheduler,
         capabilities: @escaping () -> UInt64,
         keyboardSpec: @escaping () throws -> DeviceSpec = { try DriverHIDIdentities.keyboardSpec() },
         mouseSpec: @escaping () throws -> DeviceSpec = { try DriverHIDIdentities.mouseSpec() }) {
        self.queue = queue
        self.transport = transport
        self.sink = sink
        self.scheduler = scheduler
        self.capabilities = capabilities
        self.keyboardSpec = keyboardSpec
        self.mouseSpec = mouseSpec
    }

    /// Both devices are up: keys and mouse go out through them.
    var driverUp: Bool { keyboard == .on && mouse == .on }
    /// The driver's hello said it has both (the devices may not be up yet).
    var hasBits: Bool { connected && capabilities() & Self.bothBits == Self.bothBits }
    var driverConnected: Bool { connected }
    /// Some device exists: the heartbeat runs.
    var anySlot: Bool { keyboard == .on || mouse == .on }

    private static let bothBits = DextProtocol.Capability.keyboard | DextProtocol.Capability.pointer

    // MARK: Connection

    /// The driver connected (hello is done, the pad's place is handled): the devices the hello has bits for are made, the keyboard first.
    func transportConnected() {
        dispatchPrecondition(condition: .onQueue(queue))
        connected = true
        generation += 1
        gaveUp = []
        sink.deviceLost()
        let caps = capabilities()
        set(keyboard: caps & DextProtocol.Capability.keyboard != 0 ? .waiting : .off,
            mouse: caps & DextProtocol.Capability.pointer != 0 ? .waiting : .off)
        onChange?()                                             // also when nothing changed: the connection did
        createNext(attempt: 0, generation: generation)
    }

    /// The connection is gone: the driver destroyed the devices with it (and let go of every key).
    func transportLost() {
        dispatchPrecondition(condition: .onQueue(queue))
        connected = false
        generation += 1
        sink.deviceLost()
        set(keyboard: .off, mouse: .off)
        onChange?()
    }

    /// The engine stops: what the poster let go is sent, then each device gets its neutral and is destroyed.
    func shutdown() {
        dispatchPrecondition(condition: .onQueue(queue))
        generation += 1
        sink.drainPending()
        for slot in [DextProtocol.Slot.keyboard, .pointer] where state(of: slot) == .on {
            _ = transport.postNeutral(slot: slot.rawValue)
            _ = transport.destroyDevice(slot: slot.rawValue)
        }
        sink.deviceLost()
        set(keyboard: .off, mouse: .off)
    }

    // MARK: Heartbeat (the core's timer)

    /// The process was stalled: the driver's watchdog may have let go of what is down, so the sink sends it again.
    func heartbeatStalled() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard anySlot else { return }
        sink.resend()
    }

    /// A heartbeat said not ready or not permitted: the devices are gone. Marked lost; made again after a second if the connection is still there.
    func heartbeatFailed(kr: kern_return_t) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard anySlot else { return }
        Self.log.error("keyboard and mouse lost (heartbeat \(DextError(kr).description, privacy: .public))")
        sink.deviceLost()
        generation += 1
        gaveUp = []
        set(keyboard: keyboard == .off ? .off : .waiting, mouse: mouse == .off ? .off : .waiting)
        let gen = generation
        scheduler.after(Self.recreateDelay) { [weak self] in
            guard let self, self.generation == gen, self.connected else { return }
            self.createNext(attempt: 0, generation: gen)
        }
    }

    // MARK: Making them

    private func state(of slot: DextProtocol.Slot) -> KeyDeviceState {
        switch slot {
        case .keyboard: return keyboard
        case .pointer: return mouse
        case .pad: return .off
        }
    }

    private func set(keyboard k: KeyDeviceState, mouse m: KeyDeviceState) {
        let hadSlots = anySlot
        let changed = k != keyboard || m != mouse
        keyboard = k; mouse = m
        guard changed else { return }
        if anySlot != hadSlots { onSlotsChange?() }
        onChange?()
    }

    private func set(_ slot: DextProtocol.Slot, _ new: KeyDeviceState) {
        switch slot {
        case .keyboard: set(keyboard: new, mouse: mouse)
        case .pointer: set(keyboard: keyboard, mouse: new)
        case .pad: break
        }
    }

    /// Makes the next device that waits: the keyboard, then the mouse. A "not ready" is tried again after 100 ms (a timer, so nothing blocks).
    private func createNext(attempt: Int, generation gen: Int) {
        guard gen == generation, connected else { return }
        let next: DextProtocol.Slot? = [DextProtocol.Slot.keyboard, .pointer].first { state(of: $0) == .waiting && !gaveUp.contains($0) }
        guard let slot = next else { return }
        let spec: DeviceSpec
        do { spec = try (slot == .keyboard ? keyboardSpec() : mouseSpec()) } catch {
            Self.log.error("spec for slot \(slot.rawValue) invalid: \(String(describing: error), privacy: .public)")
            set(slot, .off)
            return createNext(attempt: 0, generation: gen)
        }
        let kr = transport.createDevice(spec)
        if kr == KERN_SUCCESS {
            Self.log.info("slot \(slot.rawValue) made")
            set(slot, .on)
            return createNext(attempt: 0, generation: gen)
        }
        if kr == DextProtocol.krNotReady {
            if attempt < Self.createRetryLimit {
                scheduler.after(Self.createRetryDelay) { [weak self] in self?.createNext(attempt: attempt + 1, generation: gen) }
                return
            }
            Self.log.error("slot \(slot.rawValue): the device did not start after \(Self.createRetryLimit) tries")
            gaveUp.insert(slot)
        } else {
            Self.log.error("createDevice slot \(slot.rawValue) failed: \(DextError(kr).description, privacy: .public)")
            set(slot, .off)
        }
        createNext(attempt: 0, generation: gen)
    }
}
