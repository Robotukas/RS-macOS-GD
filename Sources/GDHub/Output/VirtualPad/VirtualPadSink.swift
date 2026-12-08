import Foundation
import IOKit
import os

/// What the sink needs from the dext connection. `DextClient` conforms; tests use a fake. Every call runs on the
/// sink's queue.
protocol PadTransport: AnyObject {
    func createDevice(_ spec: DeviceSpec) -> kern_return_t
    /// T7: create the device, or adopt a live pinned one with the same spec. `padSource` is the dext's answer (1 user client,
    /// 2 tap). The default is `createDevice`: a transport without adoption never adopts.
    func createDevice2(_ spec: DeviceSpec) -> (kr: kern_return_t, adopted: Bool, padSource: UInt64)
    func destroyDevice(slot: UInt8) -> kern_return_t
    func post(slot: UInt8, report: [UInt8]) -> kern_return_t
    func postNeutral(slot: UInt8) -> kern_return_t
    func heartbeat() -> kern_return_t
}

extension PadTransport {
    func createDevice2(_ spec: DeviceSpec) -> (kr: kern_return_t, adopted: Bool, padSource: UInt64) {
        (createDevice(spec), false, UInt64(DextProtocol.PadSource.userClient.rawValue))
    }
}

extension DextClient: PadTransport {}

enum PadPublishState: Equatable {
    case off
    case publishing(String)         // wanted, waiting for the driver connection or for the device to appear
    case published(String)
    case blockedDuplicate(String)   // another HID device already has the identity's VID:PID (description)
    case error(String)
}

// MARK: - Time

/// Cancellable timer handed out by a `SinkScheduler`.
protocol SinkTimer: AnyObject {
    func cancel()
}

/// Timers for the sink. Production uses `DispatchSinkScheduler`; tests use a manual clock. Blocks run on the sink's
/// queue.
protocol SinkScheduler: AnyObject {
    /// One-shot timer. `strict` asks the system not to coalesce the wake-up with others (`DISPATCH_TIMER_STRICT`):
    /// used for the trailing flush that delivers the last state.
    @discardableResult func after(_ ns: UInt64, strict: Bool, _ block: @escaping () -> Void) -> SinkTimer
    @discardableResult func every(_ ns: UInt64, _ block: @escaping () -> Void) -> SinkTimer
}

extension SinkScheduler {
    @discardableResult func after(_ ns: UInt64, _ block: @escaping () -> Void) -> SinkTimer {
        after(ns, strict: false, block)
    }
}

final class DispatchSinkScheduler: SinkScheduler {
    private final class Timer: SinkTimer {
        let source: DispatchSourceTimer
        init(_ s: DispatchSourceTimer) { source = s }
        func cancel() { source.cancel() }
    }
    private let queue: DispatchQueue
    init(queue: DispatchQueue) { self.queue = queue }

    func after(_ ns: UInt64, strict: Bool, _ block: @escaping () -> Void) -> SinkTimer {
        let s = DispatchSource.makeTimerSource(flags: strict ? .strict : [], queue: queue)
        s.schedule(deadline: .now() + .nanoseconds(Int(ns)), leeway: .microseconds(100))
        // Strong capture on purpose: fire-and-forget callers drop the token, and the source must outlive it. The cycle
        // ends when the handler cancels the source.
        s.setEventHandler { s.cancel(); block() }
        s.resume()
        return Timer(s)
    }

    func every(_ ns: UInt64, _ block: @escaping () -> Void) -> SinkTimer {
        let s = DispatchSource.makeTimerSource(queue: queue)
        let leeway = max(ns / 10, 100_000)
        s.schedule(deadline: .now() + .nanoseconds(Int(ns)), repeating: .nanoseconds(Int(ns)), leeway: .nanoseconds(Int(leeway)))
        s.setEventHandler(handler: block)
        s.resume()
        return Timer(s)
    }
}

// MARK: - Duplicate-pad guard

/// Finds another HID device with the identity's VID:PID (design §5.4 step 8). A real Xbox controller (02E0), another
/// virtual driver, or a leftover of ours with a different serial would give hosts two controllers.
enum DuplicatePadGuard {
    /// Description of the first `IOHIDDevice` with this vendor and product whose serial is not `ownSerial`; nil if none.
    static func conflict(vendorID: UInt32, productID: UInt32, ownSerial: String = PadIdentity.serial) -> String? {
        let dict = IOServiceMatching("IOHIDDevice") as NSMutableDictionary
        dict["VendorID"] = Int(vendorID)
        dict["ProductID"] = Int(productID)
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, dict, &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        while case let svc = IOIteratorNext(it), svc != 0 {
            defer { IOObjectRelease(svc) }
            func prop(_ key: String) -> String? {
                IORegistryEntryCreateCFProperty(svc, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            }
            let serial = prop("SerialNumber")
            if serial == ownSerial { continue }
            let product = prop("Product") ?? "HID device"
            return "\(product)\(serial.map { " (serial \($0))" } ?? "")"
        }
        return nil
    }
}

// MARK: - Sink

/// Turns pad states into dext reports (design §5.4). Confined to `queue` (the app's `vhidQueue`); the only entry
/// point that may be called from any thread is `submit(frame:mapping:)`.
///
/// Delivery policy
/// - Send on change only: a state that equals the last sent one within the deadbands posts nothing.
/// - At most `maxRateHz` flushes per second. A state arriving inside the interval is coalesced and delivered by a
///   trailing flush, so the last state always goes out.
/// - A 500 ms heartbeat feeds the dext watchdog while the pad exists (the watchdog neutralises the pad after 2 s of
///   silence, and at rest nothing is posted).
/// - If the heartbeat timer fires much later than due, the process was stalled and the watchdog may have neutralised
///   the pad behind our back: the next state is re-sent in full.
final class VirtualPadSink: @unchecked Sendable {
    struct Config {
        var maxRateHz = 250.0
        var axisDeadband = 0.002
        var triggerDeadband = 0.002
        var heartbeatMs = 500
        /// Which translator turns frames into reports. `Config()` runs the shared C core; production reads the
        /// `xlateCore` key (`runtimeXlateCore`).
        var xlateCore = XlateCoreChoice.c
    }

    /// `UserDefaults` key for the runtime rate cap (Hz), read when the sink is built.
    static let maxRateKey = "vpadMaxRateHz"
    static let runtimeDefaultRateHz = 2000.0

    /// The cap GDHub runs with: `vpadMaxRateHz` clamped to 60…4000, 2000 when unset or not a finite number.
    /// The default is twice the receiver's 1 kHz report rate on purpose: a cap equal to the source rate parks about half
    /// of the jittered frames for the flush timer and can only delay them.
    /// `Config()` itself stays at 250 Hz so the unit tests keep their meaning.
    static func runtimeMaxRateHz(defaults: UserDefaults = .standard) -> Double {
        guard let v = (defaults.object(forKey: maxRateKey) as? NSNumber)?.doubleValue, v.isFinite else { return runtimeDefaultRateHz }
        return min(max(v, 60), 4000)
    }

    /// `UserDefaults` key selecting the translator, read when the sink is built: `defaults write com.interlinked.gdhub
    /// xlateCore -string swift` runs the original Swift mapper and builder; any other value or none runs the C core.
    static let xlateCoreKey = "xlateCore"

    static func runtimeXlateCore(defaults: UserDefaults = .standard) -> XlateCoreChoice {
        (defaults.string(forKey: xlateCoreKey)?.lowercased() == "swift") ? .swift : .c
    }

    /// Queue-confined counters, read by the Driver menu's status poller.
    struct Stats: Equatable {
        var statesChanged = 0       // states that passed the deadband test
        var flushes = 0             // flushes that posted at least one report
        var posts = 0               // reports posted to the transport
        var keepAlives = 0          // keep-alive re-sends of a PlayStation pad (not in `posts`)
    }

    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "vhid")
    static let identitySwitchGap: UInt64 = 300_000_000          // ns
    static let recreateDelay: UInt64 = 1_000_000_000            // ns, after a lost device
    static let createRetryDelay: UInt64 = 400_000_000           // ns, after the dext answered Busy to createDevice2 (it removed an orphan)
    static let createRetryLimit = 5
    static let enabledKey = "vhid.pad.enabled"
    static let identityKey = "vhid.pad.identity"
    private static let slot = DextProtocol.Slot.pad.rawValue

    private let queue: DispatchQueue
    private let transport: PadTransport
    private let defaults: UserDefaults
    private let clock: () -> UInt64
    private let scheduler: SinkScheduler
    private let config: Config
    private let duplicateCheck: (PadIdentity) -> String?
    /// Latency meter (plan §3); written on `queue`, read by the status poller on `queue`.
    let meter: LatencyMeter

    var onPadState: ((PadPublishState) -> Void)?       // called on queue
    var onTestPattern: ((Bool) -> Void)?               // called on queue; true while the pattern runs
    private(set) var state: PadPublishState = .off
    private(set) var stats = Stats()

    private var desired: PadIdentity?
    private var connected = false
    private var created = false                         // a device exists in the dext for `createdIdentity`
    private var createdIdentity: PadIdentity?
    private var createdSpecBytes: [UInt8]?              // the encoded DeviceSpec of the created device (GDHM targets its CRC)

    // C translator (queue-confined). The blob is compiled from the mapping on the first frame after any mapping, identity
    // or device change; `xlateCache.core == nil` means the Swift path runs for that mapping.
    private struct XlateCache { var mapping: ControlMapping; var identityID: String; var core: XlateCore? }
    private var xlateCache: XlateCache?
    /// Queue-confined: the Swift mapper's sources table for the remaps last seen (`ControlMapping.sourcesByOutput`).
    private var swiftSources: (outputs: [String: ControlOutput], own: [String], table: [PadOutput: [String]])?
    private var xlateRevision: UInt32 = 0
    private var xlateNote: String
    private var generation = 0                          // invalidates delayed create/retry closures
    private var createRetries = 0

    // Frame mailbox (any thread). Controller frames arrive at ~1 kHz, mostly identical at rest; identical frames are
    // dropped before they cost a queue hop, and a busy queue only ever processes the newest frame.
    private struct Mailbox {
        /// The newest frame, the mapping it came with and its echo word (`EchoState.step` of that report).
        var slot: (frame: GamepadFrame, mapping: ControlMapping, word: UInt32)?
        var tK: UInt64 = 0, tC: UInt64 = 0          // oldest stamp since the last drain; valid while `slot` is set
        var last: (frame: GamepadFrame, revision: Int)?
        var drainScheduled = false
        var received = 0
        var gateClosed = false                      // T7: the driver's tap drives the pad; the engine posts nothing
        // The rule that hides a remapped paddle or SAX key's own button (`EchoFilter`). One state steps on EVERY report
        // `submit` gets, also while the gate is closed and before the duplicate drop, so what the filter has seen never
        // depends on how many reports were coalesced or dropped. The parameters are the mapping's `echoParams`, worked out
        // when `revision` changes; the state is reset only when they change (never by `setDriverDrives`,
        // `resetDeliveryState` or a rebuilt `xlateCache`).
        var echo = EchoState()
        var echoParams = EchoParams.none
        var echoRevision: Int?
    }
    private let mailbox = OSAllocatedUnfairLock(initialState: Mailbox())

    // Delivery state
    private var pending: PadState?
    private var pendingStamp: LatencyStamp?             // oldest input behind `pending`
    private var lastSentState: PadState?                // nil: unknown, the next state is sent whatever it is
    private var lastSentBytes: [UInt8: [UInt8]] = [:]
    private var lastPostAt: UInt64?
    private var pendingCore: XlateCore?                 // set when `pending` came from the C core (it builds the bytes too)
    private var flushTimer: SinkTimer?
    private var heartbeatTimer: SinkTimer?
    private var lastHeartbeatTickAt: UInt64 = 0
    private var lastPostErrorLogAt: UInt64 = 0

    // Keep-alive and stamping (docs/plans/ps-pad-identity-plan.md, D3). Queue-confined; used only for an identity that asks for them.
    private var keepAliveTimer: SinkTimer?
    private var keepAliveGeneration = 0
    private var keepAliveDueAt: UInt64 = 0
    private var lastAnyPostAt: UInt64?                  // the last post of ANY kind (change or keep-alive): the silence is measured from it
    private var systemAsleep = false
    /// PS5a (docs/plans/ps-pad-identity-plan.md, PS1-F1's mitigation): the controller that drives the pad is active. An explicit input, set by the
    /// engine core from the arbiter's status; a sink nobody tells (the app's own, the tests') behaves as before, true.
    private var controllerActive = true
    private var stampSequence: UInt8 = 0
    private var stampTimestamp: UInt32 = 0
    private var stampStartedAt: UInt64 = 0
    /// A keep-alive that fires later than this was late for a stall, not a tick: it sends the neutral instead.
    static let keepAliveStallNs: UInt64 = 2_000_000_000

    // Test pattern
    private var patternTimer: SinkTimer?
    private var patternStartNs: UInt64 = 0
    private var patternLoop = false
    private var patternGuide = true
    private var guideTimer: SinkTimer?

    static func realClock() -> UInt64 { LatencyMeter.nowNs() }

    init(queue: DispatchQueue, transport: PadTransport,
         clock: @escaping () -> UInt64 = VirtualPadSink.realClock,
         scheduler: SinkScheduler? = nil,
         config: Config = Config(),
         defaults: UserDefaults = .standard,
         duplicateCheck: ((PadIdentity) -> String?)? = nil) {
        self.queue = queue
        self.transport = transport
        self.clock = clock
        self.scheduler = scheduler ?? DispatchSinkScheduler(queue: queue)
        self.config = config
        self.defaults = defaults
        self.meter = LatencyMeter(clock: clock)
        self.duplicateCheck = duplicateCheck ?? { id in
            DuplicatePadGuard.conflict(vendorID: id.vendorID, productID: id.productID, ownSerial: id.serialNumber)
        }
        xlateNote = config.xlateCore == .c ? "c" : "swift (xlateCore=swift)"
        Self.log.notice("xlate core: \(self.xlateNote, privacy: .public)")
    }

    /// The identity and encoded spec of the device that exists now: what a GDHM mapping pushed to the driver must target.
    /// nil without a device. Queue-confined.
    var axisDeadband: Double { config.axisDeadband }
    var triggerDeadband: Double { config.triggerDeadband }
    var createdPad: (identity: PadIdentity, spec: [UInt8])? {
        guard created, let id = createdIdentity, let spec = createdSpecBytes else { return nil }
        return (id, spec)
    }

    /// T7: what the dext said when the device was created: adopted (a live pinned pad became ours) and who drives it then. Queue-confined.
    private(set) var createdAdopted = false
    private(set) var createdPadSource = UInt64(DextProtocol.PadSource.userClient.rawValue)
    /// True while the device in force is a pad this process adopted from the driver's tap (the supervisor's startup stay-LIVE cue).
    /// Forgotten with the device: a destroyed, lost or re-created one was not adopted.
    var createdAdoptedTapPad: Bool { created && createdAdopted && createdPadSource == UInt64(DextProtocol.PadSource.tap.rawValue) }
    private func forgetCreatedOrigin() {
        createdAdopted = false
        createdPadSource = UInt64(DextProtocol.PadSource.userClient.rawValue)
    }
    /// True while the driver's tap drives the pad: the engine posts nothing (the posting gate). Queue-confined.
    private(set) var driverDrives = false
    var onDriveChange: ((Bool) -> Void)?
    /// Called when the SINK opens the gate on its own (connection lost or restored, the device destroyed): the supervisor learns that
    /// LIVE ended without having asked for it. (`setDriverDrives` is the supervisor's own call and does not use it.)
    var onGateForcedOpen: (() -> Void)?

    /// The posting gate (plan 6.2). `true`: the driver's tap drives the pad, so the engine stops posting and discards whatever it
    /// was holding. `false`: the pad is the engine's again (fallback, INERT, the connection went away): the delivery state is
    /// forgotten and the next controller frame (the stream is full-state at ~955/s) is posted in full, so a button held across the
    /// switch is not lost and a state the pad already shows is not deduped away. Called by the supervisor right after the dext's
    /// answer, on this queue; the dext's own switch (source + neutral) happens inside that call, during which this queue posts nothing.
    func setDriverDrives(_ on: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard on != driverDrives else { return }
        driverDrives = on
        mailbox.withLock { $0.gateClosed = on }
        pending = nil; pendingCore = nil; pendingStamp = nil
        flushTimer?.cancel(); flushTimer = nil
        if on {
            stopKeepAlive()                         // the driver drives: the engine posts nothing, a keep-alive included
            stopPattern(neutral: false)             // the test pattern needs source UC; NO neutral here: the driver posted its own at the switch, and a forced one would set its hold
        } else {
            resetDeliveryState()                    // also clears the mailbox's last frame; the heartbeat is restarted below
            if created { startHeartbeat() }
        }
        Self.log.notice("posting gate: \(on ? "closed, the driver drives the pad" : "open, the engine posts", privacy: .public)")
        onDriveChange?(on)
    }

    /// Which translator is running, as logged: "c", "swift (xlateCore=swift)" or "swift (fallback, <reason>)". Queue-confined.
    var xlateStatus: String { xlateNote }

    var isPatternRunning: Bool { patternTimer != nil }
    /// The identity the sink wants published (requested, whether or not it exists yet), or nil when no pad is wanted. Queue-confined.
    var desiredIdentity: PadIdentity? { desired }
    var isPublished: Bool { created }

    private var intervalNs: UInt64 { UInt64(1e9 / max(config.maxRateHz, 1)) }

    // MARK: Publish / unpublish

    /// Design §5.4 `setEnabled`: publish `identity` (or switch to it), or unpublish.
    func setEnabled(_ on: Bool, identity: PadIdentity, persist: Bool = true) {
        if on { publish(identity, persist: persist) } else { unpublish(persist: persist) }
    }

    /// Publishes `identity`, or switches to it (destroy, 300 ms gap, create). Waits for the connection if needed.
    func publish(_ identity: PadIdentity, persist: Bool = true) {
        dispatchPrecondition(condition: .onQueue(queue))
        if persist {
            defaults.set(true, forKey: Self.enabledKey)
            defaults.set(identity.id, forKey: Self.identityKey)
        }
        desired = identity
        generation += 1
        if created, createdIdentity != identity {
            stopPattern()
            destroyCurrent()
            setState(.publishing(identity.id))
            let gen = generation
            scheduler.after(Self.identitySwitchGap) { [weak self] in
                guard let self, self.generation == gen else { return }
                self.createIfWanted()
            }
            return
        }
        if created { setState(.published(identity.id)); return }
        setState(.publishing(identity.id))
        createIfWanted()
    }

    func unpublish(persist: Bool = true) {
        dispatchPrecondition(condition: .onQueue(queue))
        if persist { defaults.set(false, forKey: Self.enabledKey) }
        desired = nil
        generation += 1
        stopPattern()
        if created { _ = transport.postNeutral(slot: Self.slot) }
        destroyCurrent()
        setState(.off)
    }

    /// Called when the dext connection (re)appears. Restores a persisted or requested publication; the device is
    /// created again from `desired` after a dext restart or reconnect.
    func transportConnected() {
        dispatchPrecondition(condition: .onQueue(queue))
        openGate()
        connected = true
        resetDeliveryState()
        created = false; createdIdentity = nil          // a new connection starts with no devices
        forgetCreatedOrigin()
        if desired == nil, defaults.bool(forKey: Self.enabledKey) {
            desired = PadIdentity.named(defaults.string(forKey: Self.identityKey) ?? "") ?? .default
        }
        if let d = desired { setState(.publishing(d.id)); createIfWanted() }
    }

    /// Called when the connection is gone: the dext destroyed our devices with the user client.
    func transportLost() {
        dispatchPrecondition(condition: .onQueue(queue))
        openGate()
        connected = false
        created = false; createdIdentity = nil
        forgetCreatedOrigin()
        generation += 1
        stopPattern()
        resetDeliveryState()
        if let d = desired { setState(.publishing(d.id)) }
    }

    func shutdown() {
        dispatchPrecondition(condition: .onQueue(queue))
        unpublish(persist: false)
    }

    private func createIfWanted() {
        guard connected, !created, let id = desired else { return }
        if let other = duplicateCheck(id) {
            Self.log.error("not publishing \(id.id, privacy: .public): another device has \(String(id.vendorID, radix: 16), privacy: .public):\(String(id.productID, radix: 16), privacy: .public): \(other, privacy: .public)")
            setState(.blockedDuplicate(other))
            return
        }
        do {
            let spec = try id.spec()
            let c = transport.createDevice2(spec)
            let kr = c.kr
            if kr == DextProtocol.krBusy, createRetries < Self.createRetryLimit {
                // The dext removed a pinned pad that has another spec (or the old one is still going away): the HID system needs
                // the same gap as an identity switch before the new device can appear.
                createRetries += 1
                let gen = generation
                setState(.publishing(id.id))
                scheduler.after(Self.createRetryDelay) { [weak self] in
                    guard let self, self.generation == gen else { return }
                    self.createIfWanted()
                }
                return
            }
            guard kr == KERN_SUCCESS else {
                createRetries = 0                       // the tries are used up (or it was another error): the next publish counts afresh
                let e = DextError(kr)
                Self.log.error("createDevice \(id.id, privacy: .public) failed: \(e.description, privacy: .public)")
                setState(.error("\(id.id): \(e.description)"))
                return
            }
            createRetries = 0
            created = true; createdIdentity = id
            createdSpecBytes = try? spec.encoded()
            stampSequence = 0; stampTimestamp = 0; stampStartedAt = clock()      // one counter per created pad
            createdAdopted = c.adopted
            createdPadSource = c.padSource
            resetDeliveryState()
            if c.adopted {
                // A live pinned pad with this spec became ours: it already shows the controller (the driver's tap has been driving
                // it), so no neutral is posted and nothing is assumed about what it shows.
                lastSentState = nil
                lastSentBytes = [:]
                Self.log.notice("adopted the pad \(id.id, privacy: .public) (source \(c.padSource))")
            } else {
                _ = transport.postNeutral(slot: Self.slot)
                lastSentState = .neutral
                lastSentBytes = neutralBytes(id)
            }
            startHeartbeat()
            Self.log.info("published \(id.id, privacy: .public)")
            setState(.published(id.id))
        } catch {
            Self.log.error("spec for \(id.id, privacy: .public) invalid: \(String(describing: error), privacy: .public)")
            setState(.error("\(id.id): \(error)"))
        }
    }

    private func destroyCurrent() {
        if created { _ = transport.destroyDevice(slot: Self.slot) }       // the dext leaves LIVE first: source UC, neutral, INERT, destroy
        openGate()
        created = false; createdIdentity = nil; createdSpecBytes = nil
        forgetCreatedOrigin()
        resetDeliveryState()
    }

    /// Forgets everything about what was sent and stops the timers tied to a device.
    func resetDeliveryState() {
        xlateCache = nil                            // the device (hence the spec the blob targets) may be a different one
        pendingCore = nil
        mailbox.withLock { $0.last = nil }          // frames dropped while no device existed must not hide a held state
        pending = nil
        pendingStamp = nil
        lastSentState = nil
        lastSentBytes = [:]
        lastPostAt = nil
        lastAnyPostAt = nil
        flushTimer?.cancel(); flushTimer = nil
        guideTimer?.cancel(); guideTimer = nil
        stopHeartbeat()                             // also stops the keep-alive
    }

    private func neutralBytes(_ id: PadIdentity) -> [UInt8: [UInt8]] {
        Dictionary(uniqueKeysWithValues: id.reports(for: .neutral).map { ($0.id, $0.bytes) })
    }

    private func setState(_ s: PadPublishState) {
        guard s != state else { return }
        state = s
        onPadState?(s)
    }

    // MARK: Heartbeat

    /// True when the engine core owns the heartbeat (one timer for every slot that exists: the pad, the keyboard, the mouse). The sink then
    /// starts no timer of its own: it says through `onHeartbeatWanted` when a pad exists and answers the core's `heartbeatStalled` and
    /// `heartbeatFailed`. Off, as in the app's in-app mode and in the sink's own tests, the sink runs its own timer, as before.
    var externalHeartbeat = false {
        didSet {
            guard externalHeartbeat != oldValue else { return }
            heartbeatTimer?.cancel(); heartbeatTimer = nil
            if externalHeartbeat, created { onHeartbeatWanted?(true) }
        }
    }
    /// Called (on the queue) when a pad's heartbeat starts or stops being wanted, while `externalHeartbeat` is set.
    var onHeartbeatWanted: ((Bool) -> Void)?
    /// The pad's heartbeat period: the core runs its timer at it.
    var heartbeatPeriodNs: UInt64 { UInt64(config.heartbeatMs) * 1_000_000 }

    private func startHeartbeat() {
        stopHeartbeat()
        startKeepAliveIfWanted()
        if externalHeartbeat { onHeartbeatWanted?(true); return }
        lastHeartbeatTickAt = clock()
        let interval = heartbeatPeriodNs
        heartbeatTimer = scheduler.every(interval) { [weak self] in self?.heartbeatTick(interval: interval) }
    }

    private func stopHeartbeat() {
        stopKeepAlive()
        heartbeatTimer?.cancel(); heartbeatTimer = nil
        if externalHeartbeat { onHeartbeatWanted?(false) }
    }

    // MARK: Keep-alive and stamping (docs/plans/ps-pad-identity-plan.md, D3)

    /// True while a keep-alive timer is armed (for the tests).
    var keepAliveRunning: Bool { keepAliveTimer != nil }

    /// Whether the keep-alive may run now: a created pad whose identity asks for one, the driver not driving it (the posting gate is open), the
    /// Mac awake and the driving controller active (PS5a: a controller that is off or asleep gives the Mac its sleep back).
    private var keepAliveWanted: Bool {
        created && createdIdentity?.keepAlive != nil && !driverDrives && !systemAsleep && controllerActive
    }

    /// The driving controller's presence (PS5a): true while it is active. The keep-alive stops when it goes false (asleep, disconnected, or
    /// nobody drives) and starts again when it goes true. The caller has already sent the neutral that goes with a controller going quiet.
    func setControllerActive(_ on: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard on != controllerActive else { return }
        controllerActive = on
        if on { startKeepAliveIfWanted() } else { stopKeepAlive() }
    }

    /// The engine core's start state, set once while it is built and before anything runs: no controller is active yet (the sink alone, which
    /// nobody tells, assumes one).
    func setInitialControllerActive(_ on: Bool) { controllerActive = on }

    /// True while the last state sent (or waiting to go out) is not the neutral one: a button, stick or trigger is in use. Queue-confined.
    var padInUse: Bool { (pending ?? lastSentState).map { $0 != .neutral } ?? false }

    private func startKeepAliveIfWanted() {
        guard keepAliveTimer == nil, keepAliveWanted, let silence = createdIdentity?.keepAlive?.silenceNs else { return }
        scheduleKeepAlive(after: silence)
    }

    private func scheduleKeepAlive(after ns: UInt64) {
        keepAliveGeneration += 1
        let gen = keepAliveGeneration
        keepAliveDueAt = clock() &+ ns
        keepAliveTimer = scheduler.after(ns, strict: true) { [weak self] in self?.keepAliveFired(gen) }
    }

    private func stopKeepAlive() {
        keepAliveGeneration += 1
        keepAliveTimer?.cancel(); keepAliveTimer = nil
    }

    /// One timer, re-armed after each fire: it wakes at most once per silence period (125 times a second at 8 ms), and only posts when nothing
    /// else did. It calls the transport's post directly: the rate cap, the equal-frame drop and `lastPostAt` (the cap's clock) are untouched.
    private func keepAliveFired(_ gen: Int) {
        guard gen == keepAliveGeneration else { return }
        keepAliveTimer = nil
        guard keepAliveWanted, let id = createdIdentity, let ka = id.keepAlive else { return }
        let now = clock()
        let late = now > keepAliveDueAt ? now &- keepAliveDueAt : 0
        if late > Self.keepAliveStallNs {
            // The process was stalled: the driver's watchdog may have neutralised the pad meanwhile, so what was last sent is not what it shows.
            // Send the neutral (never a stale held state) and forget what was sent, so the next controller frame goes out in full.
            Self.log.info("keep-alive fired \(late / 1_000_000) ms late: sending the neutral")
            if let neutral = id.reports(for: .neutral).first(where: { $0.id == ka.reportID }) {
                guard postStamped(neutral.bytes, reportID: neutral.id, identity: id) else { return }
                stats.keepAlives += 1
            }
            lastSentState = nil
            lastSentBytes = [:]
            mailbox.withLock { $0.last = nil }
            scheduleKeepAlive(after: ka.silenceNs)
            return
        }
        if let last = lastAnyPostAt, now &- last < ka.silenceNs {
            scheduleKeepAlive(after: ka.silenceNs &- (now &- last))
            return
        }
        let bytes = lastSentBytes[ka.reportID] ?? neutralBytes(id)[ka.reportID]
        if let bytes {
            guard postStamped(bytes, reportID: ka.reportID, identity: id) else { return }
            stats.keepAlives += 1
        }
        scheduleKeepAlive(after: ka.silenceNs)
    }

    /// Posts a copy of `bytes` with the identity's stamped fields filled in (sequence +1, timestamps from the post time), and notes the post for
    /// the keep-alive's silence. The caller's bytes (the kept last report, the dedupe) stay unstamped. False: the post failed.
    private func postStamped(_ bytes: [UInt8], reportID: UInt8, identity id: PadIdentity) -> Bool {
        var out = bytes
        let now = clock()
        if let st = id.stamping, st.reportID == reportID {
            stampSequence &+= 1
            var ts = UInt32(truncatingIfNeeded: Int64((Double(now &- stampStartedAt) / 1e6 * st.unitsPerMs).rounded(.down)))
            if ts <= stampTimestamp, stampSequence > 1 { ts = stampTimestamp &+ 1 }       // only ever grows
            stampTimestamp = ts
            if st.sequenceOffset < out.count { out[st.sequenceOffset] = stampSequence }
            for at in st.timestampOffsets where at + 4 <= out.count {
                out[at] = UInt8(ts & 0xFF); out[at + 1] = UInt8((ts >> 8) & 0xFF)
                out[at + 2] = UInt8((ts >> 16) & 0xFF); out[at + 3] = UInt8((ts >> 24) & 0xFF)
            }
        }
        let kr = transport.post(slot: Self.slot, report: out)
        lastAnyPostAt = now
        guard kr == KERN_SUCCESS else { postFailed(kr, reportID: reportID); return false }
        return true
    }

    /// The Mac is going to sleep: the pad goes neutral, then the keep-alive stops (it must not post into a sleeping system).
    func systemWillSleep() {
        dispatchPrecondition(condition: .onQueue(queue))
        // Only a PlayStation pad (an identity with a keep-alive) goes neutral here, and only while the engine posts. The Xbox pad keeps its
        // behaviour at sleep exactly, and a forced neutral while the driver drives would set the driver's hold (see `setDriverDrives`).
        if createdIdentity?.keepAlive != nil && !driverDrives { neutral(force: false) }
        systemAsleep = true
        stopKeepAlive()
    }

    /// The Mac woke: the keep-alive starts again where it was wanted.
    func systemDidWake() {
        dispatchPrecondition(condition: .onQueue(queue))
        systemAsleep = false
        startKeepAliveIfWanted()
    }

    private func heartbeatTick(interval: UInt64) {
        guard created else { return }
        let now = clock()
        if lastHeartbeatTickAt != 0, now &- lastHeartbeatTickAt > interval * 3 {
            heartbeatStalled(gapMs: (now &- lastHeartbeatTickAt) / 1_000_000)
        }
        lastHeartbeatTickAt = now
        heartbeatFailed(kr: transport.heartbeat())
    }

    /// One heartbeat to the driver (the core's timer calls it). Queue-confined.
    func sendHeartbeat() -> kern_return_t { transport.heartbeat() }

    /// The process was stalled (SIGSTOP, debugger, heavy load): the dext watchdog may have neutralised the pad while the sink still believes the
    /// last state is on it. The next state is sent in full.
    func heartbeatStalled(gapMs: UInt64) {
        guard created else { return }
        Self.log.info("heartbeat gap \(gapMs) ms: re-sending state")
        lastSentState = nil
        lastSentBytes = [:]
        mailbox.withLock { $0.last = nil }          // identical controller frames must reach the sink again
    }

    /// What a heartbeat answered: not ready or not permitted means the device is gone.
    func heartbeatFailed(kr: kern_return_t) {
        if kr == DextProtocol.krNotReady || kr == DextProtocol.krNotPermitted { deviceLost(kr: kr) }
    }

    // MARK: Posting

    /// Number of controller frames handed to `submit(frame:mapping:revision:)`, including dropped duplicates.
    var framesReceived: Int { mailbox.withLock { $0.received } }

    /// Frame entry point. Callable from any thread; the work happens on the sink's queue. `revision` identifies the
    /// mapping: bump it whenever the mapping changes, because a frame equal to the previous one is dropped only while
    /// the revision is unchanged too.
    ///
    /// `tK` / `tC` are the report's kernel timestamp and the HID callback's entry time (nanoseconds, `LatencyMeter.nowNs`
    /// timeline; 0 = unknown). Frames coalesced before a drain keep the oldest pair.
    func submit(frame: GamepadFrame, mapping: ControlMapping, revision: Int = 0, tK: UInt64 = 0, tC: UInt64 = 0) {
        let schedule: Bool = mailbox.withLock { m in
            m.received += 1
            if m.echoRevision != revision {                  // the mapping changed: new parameters, a fresh state only if they differ
                m.echoRevision = revision
                let params = mapping.echoParams
                if params != m.echoParams { m.echoParams = params; m.echo.reset() }
            }
            // In software mode (report 0x06 byte 15 bit 0x02, which the controller-hold sets) the controller adds no echo for a paddle
            // or SAX key (H3), so there is nothing to hide: the rule steps with nothing hidden, so its state stays fresh and it never
            // freezes a button that is really held. The bit is read per frame, so a lapse back to the controller's own mode (the echo
            // returns) is filtered again from the next report.
            let word = frame.softwareModeBit ? m.echo.step(.none, frame: frame) : m.echo.step(m.echoParams, frame: frame)
            if m.gateClosed { return false }            // the driver drives the pad: nothing to post, nothing to remember
            if let l = m.last, l.frame == frame, l.revision == revision { return false }
            m.last = (frame, revision)
            if m.slot == nil { m.tK = tK; m.tC = tC }
            m.slot = (frame, mapping, word)
            if m.drainScheduled { return false }
            m.drainScheduled = true
            return true
        }
        if schedule { queue.async { [self] in drainMailbox() } }
    }

    private func drainMailbox() {
        let tD = clock()
        let item = mailbox.withLock { m -> (frame: GamepadFrame, mapping: ControlMapping, word: UInt32, tK: UInt64, tC: UInt64)? in
            m.drainScheduled = false
            defer { m.slot = nil }
            guard let s = m.slot else { return nil }
            return (s.frame, s.mapping, s.word, m.tK, m.tC)
        }
        if let item {
            // Unstamped frames (tests, anything not from the timestamped HID callback) count from the drain.
            let stamp = LatencyStamp(tK: item.tK == 0 ? tD : item.tK, tC: item.tC == 0 ? tD : item.tC, tD: tD)
            handle(frame: item.frame, mapping: item.mapping, word: item.word, stamp: stamp)
        }
    }

    /// Queue-confined body of the frame path. While the test pattern runs, frames are ignored.
    /// `word` is the report's echo word, stepped in `submit` (never here: a second state would see only the reports that
    /// survived coalescing). It is applied to the frame first, so both translators map the cleaned report; 0 (nothing
    /// hidden, or called without one) leaves the frame as it is. A mapping that hides an echo is not expressible in the
    /// driver's GDHM v1 blob, so it runs on the Swift mapper (until the C core takes version 2).
    func handle(frame raw: GamepadFrame, mapping: ControlMapping, word: UInt32 = 0, stamp: LatencyStamp? = nil) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard created, !isPatternRunning, !driverDrives else { return }
        var frame = EchoFilter.apply(word, to: raw)
        // The fingers reach only a pad whose report has touch fields (a DualSense's); any other identity drops them here, so a finger moving
        // costs it nothing (the frame equals what it was without them).
        if !frame.touch.isEmpty, createdIdentity?.supportsTouch != true { frame.touch = .none }
        // A frame with pad outputs from TrackPad Shifter zones (O7f) goes through the Swift mapper, which adds them; the C translator does not know them.
        if frame.zonePad == 0, let core = xlateCore(for: mapping) {
            let pad = core.eval(frame)                  // already snapped by the C core
            let same = lastSentState.map { core.unchanged(pad, XlateCore.pad(from: $0)) } ?? false
            deliver(XlateCore.state(from: pad), unchanged: same, core: core, stamp: stamp)
        } else {
            if swiftSources?.outputs != mapping.outputs || swiftSources?.own != mapping.extraControlIDs {      // rebuilt only when the remaps change, not per frame
                swiftSources = (mapping.outputs, mapping.extraControlIDs, mapping.sourcesByOutput())
            }
            submit(state: PassthroughPadMapper.padState(frame, mapping, sources: swiftSources!.table), stamp: stamp)
        }
    }

    /// The C translator for `mapping`, or nil when the Swift path runs (key says so, or the mapping or blob is refused;
    /// the reason is logged once).
    private func xlateCore(for mapping: ControlMapping) -> XlateCore? {
        guard config.xlateCore == .c, let id = createdIdentity else { return nil }
        if let c = xlateCache, c.identityID == id.id, c.mapping == mapping { return c.core }
        xlateRevision &+= 1
        var core: XlateCore?
        var note = "c"
        if let spec = createdSpecBytes {
            switch MapBlobEncoder.encode(mapping, identity: id, spec: spec, revision: xlateRevision,
                                         axisDeadband: config.axisDeadband, triggerDeadband: config.triggerDeadband) {
            case .unsupported(let why):
                note = "swift (fallback, mapping not expressible in GDHM v1: \(why))"
            case .blob(let blob):
                do { core = try XlateCore(blob: blob, spec: spec) }
                catch { note = "swift (fallback, \(error))" }
            }
        } else {
            note = "swift (fallback, device spec unavailable)"
        }
        xlateCache = XlateCache(mapping: mapping, identityID: id.id, core: core)
        if note != xlateNote {
            xlateNote = note
            Self.log.notice("xlate core: \(note, privacy: .public)")
        }
        return core
    }

    /// Delivers `state` subject to the deadband, the rate cap and send-on-change.
    func submit(state raw: PadState, stamp: LatencyStamp? = nil) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard created, let identity = createdIdentity else { return }
        var raw = raw
        if !identity.supportsTouch { raw.touch = .none }
        let s = snapped(raw)
        deliver(s, unchanged: lastSentState.map { unchanged(s, $0) } ?? false, core: nil, stamp: stamp)
    }

    /// `s` is already snapped. `unchanged`: it would not change what the host has. `core` is the C translator that
    /// produced it (it also builds the bytes), nil for the Swift path.
    private func deliver(_ s: PadState, unchanged same: Bool, core: XlateCore?, stamp: LatencyStamp?) {
        if same {
            // Back to what the host already has: drop whatever was waiting for the trailing flush.
            pending = nil
            pendingStamp = nil
            flushTimer?.cancel(); flushTimer = nil
            return
        }
        stats.statesChanged += 1
        let now = clock()
        meter.noteChanged()
        if pending != nil { meter.noteCoalesced() }
        pending = s
        pendingCore = core
        // A coalesced state is attributed to the oldest input still waiting. Unstamped states (test pattern, tests)
        // count from now.
        if pendingStamp == nil { pendingStamp = stamp ?? LatencyStamp(tK: now, tC: now, tD: now) }
        if let last = lastPostAt, now < last &+ intervalNs {
            if flushTimer == nil {
                let due = last &+ intervalNs
                flushTimer = scheduler.after(due &- now, strict: true) { [weak self] in self?.flushTimerFired() }
            }
            return
        }
        flush()
    }

    private func flushTimerFired() {
        flushTimer = nil
        // Never post early: if the timer fired before the interval elapsed, wait out the remainder.
        let now = clock()
        if let last = lastPostAt, now < last &+ intervalNs, pending != nil {
            flushTimer = scheduler.after(last &+ intervalNs &- now, strict: true) { [weak self] in self?.flushTimerFired() }
            return
        }
        flush()
    }

    /// Posts the reports of `pending` whose bytes changed.
    private func flush() {
        guard let s = pending, created, let id = createdIdentity else { return }
        pending = nil
        let core = pendingCore
        pendingCore = nil
        let stamp = pendingStamp
        pendingStamp = nil
        flushTimer?.cancel(); flushTimer = nil
        let tS = clock()
        var posted = false
        let reports = core.map { $0.reports(XlateCore.pad(from: s)) } ?? id.reports(for: s)
        for r in reports where lastSentBytes[r.id] != r.bytes {
            if id.stamping != nil {
                guard postStamped(r.bytes, reportID: r.id, identity: id) else { return }
            } else {
                let kr = transport.post(slot: Self.slot, report: r.bytes)
                guard kr == KERN_SUCCESS else {
                    postFailed(kr, reportID: r.id)
                    return
                }
            }
            lastSentBytes[r.id] = r.bytes
            stats.posts += 1
            posted = true
        }
        lastSentState = s
        if posted {
            let tR = clock()
            lastPostAt = tS             // the cap spaces post STARTS; measuring from tR would add the IOConnect time to every gap
            stats.flushes += 1
            if let stamp { meter.record(tK: stamp.tK, tC: stamp.tC, tD: stamp.tD, tS: tS, tR: tR) }
        }
    }

    private func postFailed(_ kr: kern_return_t, reportID: UInt8) {
        let now = clock()
        if now &- lastPostErrorLogAt > 1_000_000_000 {          // at most one line per second
            lastPostErrorLogAt = now
            Self.log.error("post 0x\(String(reportID, radix: 16), privacy: .public) failed: \(DextError(kr).description, privacy: .public)")
        }
        if kr == DextProtocol.krNotReady || kr == DextProtocol.krNotPermitted { deviceLost(kr: kr) }
    }

    /// The device is gone: mark it unpublished and re-create it once after 1 s (design §5.4 step 5).
    private func deviceLost(kr: kern_return_t) {
        guard created, let id = createdIdentity else { return }
        stopPattern()
        created = false; createdIdentity = nil
        forgetCreatedOrigin()
        resetDeliveryState()
        generation += 1
        setState(.publishing(id.id))
        let gen = generation
        scheduler.after(Self.recreateDelay) { [weak self] in
            guard let self, self.generation == gen else { return }
            self.createIfWanted()
        }
    }

    /// Opens the gate without announcing it (the connection or the device is gone; there is nothing to resume yet).
    private func openGate() {
        guard driverDrives else { return }
        driverDrives = false
        mailbox.withLock { $0.gateClosed = false }
        Self.log.notice("posting gate: open (connection or device gone)")
        onDriveChange?(false)
        onGateForcedOpen?()
    }

    /// Resets the echo filter's state explicitly (docs/plans/omega-plan.md §4, a change of driver): the sink resets it by itself only when the
    /// mapping's echo parameters differ, and two controllers under one profile library can have equal ones. Any thread.
    func resetEchoState() {
        mailbox.withLock { $0.echo.reset() }
    }

    /// Neutral pad now: used when the controller sleeps or disconnects, on system sleep, on app termination and when
    /// the test pattern stops. Anything waiting for a trailing flush is discarded.
    ///
    /// While the driver drives the pad (LIVE) the controller going quiet is the driver's business (its silence neutral and its Stop
    /// neutral), and a neutral request from here would set the driver's hold and could keep the tap's frames away after the
    /// controller returns. So only `force` (system sleep, where the hold is wanted and the wake resumes LIVE) is sent then.
    func neutral(force: Bool = true) {
        dispatchPrecondition(condition: .onQueue(queue))
        if driverDrives && !force { return }
        if driverDrives { Self.log.notice("hold: neutral requested while the driver drives the pad (the driver holds its frames back)") }
        mailbox.withLock { $0.last = nil }          // the next frame must be processed even if it equals the last
        pending = nil
        pendingCore = nil
        pendingStamp = nil
        flushTimer?.cancel(); flushTimer = nil
        guard created, let id = createdIdentity else { return }
        _ = transport.postNeutral(slot: Self.slot)
        lastSentState = .neutral
        lastSentBytes = neutralBytes(id)
    }

    // MARK: Quantisation

    private func snapped(_ s: PadState) -> PadState {
        Self.snapped(s, axisDeadband: config.axisDeadband, triggerDeadband: config.triggerDeadband)
    }

    /// The Swift deadband. The C core's `gdx_eval` must equal this bit for bit (the parity tests call it as the oracle).
    static func snapped(_ s: PadState, axisDeadband: Double, triggerDeadband: Double) -> PadState {
        var s = s
        func ax(_ v: Double) -> Double { abs(v) < axisDeadband ? 0 : v }
        func tr(_ v: Double) -> Double { v < triggerDeadband ? 0 : v }
        s.lx = ax(s.lx); s.ly = ax(s.ly); s.rx = ax(s.rx); s.ry = ax(s.ry)
        s.lt = tr(s.lt); s.rt = tr(s.rt)
        return s
    }

    /// True when `s` would not change what the host sees. Moves onto an end stop (±1, trigger 1) always count, so a
    /// full deflection is never left one deadband short; moves back to 0 count because `snapped` makes the
    /// difference at least one deadband.
    private func unchanged(_ s: PadState, _ last: PadState) -> Bool {
        Self.unchanged(s, last, axisDeadband: config.axisDeadband, triggerDeadband: config.triggerDeadband)
    }

    static func unchanged(_ s: PadState, _ last: PadState, axisDeadband ad: Double, triggerDeadband td: Double) -> Bool {
        func same(_ a: Double, _ b: Double, _ db: Double) -> Bool {
            if a == b { return true }
            if abs(a) >= 1 { return false }
            return abs(a - b) < db
        }
        return s.buttons == last.buttons && s.touch == last.touch
            && same(s.lx, last.lx, ad) && same(s.ly, last.ly, ad)
            && same(s.rx, last.rx, ad) && same(s.ry, last.ry, ad)
            && same(s.lt, last.lt, td) && same(s.rt, last.rt, td)
    }

    // MARK: Test pattern

    /// Pattern segments in order: each button 300 ms (A B X Y LB RB View Menu LS RS Guide), D-pad N E S W 250 ms,
    /// LT ramp, RT ramp, left-stick circle, right-stick circle, then neutral. Without Guide (a PlayStation trial: the PS button reaches the
    /// programs) the Guide segment is left out.
    private static let buttonOrder: [PadButtons] = [.a, .b, .x, .y, .lb, .rb, .view, .menu, .ls, .rs, .guide]
    private static let dpadOrder: [PadButtons] = [.dpadUp, .dpadRight, .dpadDown, .dpadLeft]
    private static let buttonMs = 300, dpadMs = 250, rampMs = 700, circleMs = 1000

    private static func buttons(guide: Bool) -> [PadButtons] { guide ? buttonOrder : buttonOrder.filter { $0 != .guide } }

    static var testPatternDurationMs: Int { testPatternDurationMs(guide: true) }

    static func testPatternDurationMs(guide: Bool) -> Int {
        buttons(guide: guide).count * buttonMs + dpadOrder.count * dpadMs + 2 * rampMs + 2 * circleMs
    }

    /// The pad state `ms` milliseconds into the pattern; nil once it has finished.
    static func testPatternState(atMs ms: Int, guide: Bool = true) -> PadState? {
        guard ms >= 0, ms < testPatternDurationMs(guide: guide) else { return nil }
        let order = buttons(guide: guide)
        var t = ms
        var s = PadState()
        if t < order.count * buttonMs { s.buttons = order[t / buttonMs]; return s }
        t -= order.count * buttonMs
        if t < dpadOrder.count * dpadMs { s.buttons = dpadOrder[t / dpadMs]; return s }
        t -= dpadOrder.count * dpadMs
        if t < rampMs { s.lt = Double(t) / Double(rampMs - 1); return s }
        t -= rampMs
        if t < rampMs { s.rt = Double(t) / Double(rampMs - 1); return s }
        t -= rampMs
        let angle = 2 * Double.pi * Double(t % circleMs) / Double(circleMs)
        if t < circleMs { s.lx = cos(angle); s.ly = sin(angle); return s }
        s.rx = cos(angle); s.ry = sin(angle)
        return s
    }

    /// Feeds the pattern at 100 Hz. `loop` repeats it with a 3 s pause until stopped. Neutral on stop.
    func runTestPattern(loop: Bool = false, guide: Bool = true) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard created, patternTimer == nil, !driverDrives else { return }      // the pattern needs source UC; refused while the driver drives
        patternLoop = loop
        patternGuide = guide
        patternStartNs = clock()
        patternTimer = scheduler.every(10_000_000) { [weak self] in self?.patternTick() }
        Self.log.info("test pattern started (\(Self.testPatternDurationMs(guide: guide)) ms, loop=\(loop), guide=\(guide))")
        onTestPattern?(true)
    }

    func stopTestPattern() {
        dispatchPrecondition(condition: .onQueue(queue))
        stopPattern()
    }

    private func patternTick() {
        let elapsed = Int((clock() &- patternStartNs) / 1_000_000)
        if patternLoop {
            let e = elapsed % (Self.testPatternDurationMs(guide: patternGuide) + 3000)      // 3 s of neutral between loops
            submit(state: Self.testPatternState(atMs: e, guide: patternGuide) ?? .neutral)
        } else if let s = Self.testPatternState(atMs: elapsed, guide: patternGuide) {
            submit(state: s)
        } else {
            stopPattern()
        }
    }

    /// One press of Guide (the PS button) of about 300 ms, then neutral: a PlayStation trial's separate step. Refused while the driver drives
    /// the pad, while a pattern runs, or without a pad.
    @discardableResult
    func pressGuideOnce() -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        guard created, patternTimer == nil, guideTimer == nil, !driverDrives else { return false }
        submit(state: PadState(buttons: .guide))
        guideTimer = scheduler.after(Self.guidePressNs) { [weak self] in
            guard let self else { return }
            self.guideTimer = nil
            self.submit(state: .neutral)
        }
        return true
    }
    static let guidePressNs: UInt64 = 300_000_000

    private func stopPattern(neutral sendNeutral: Bool = true) {
        if let g = guideTimer { g.cancel(); guideTimer = nil; if sendNeutral { neutral() } }
        guard let t = patternTimer else { return }
        t.cancel()
        patternTimer = nil
        if sendNeutral { neutral() }
        Self.log.info("test pattern stopped")
        onTestPattern?(false)
    }
}
