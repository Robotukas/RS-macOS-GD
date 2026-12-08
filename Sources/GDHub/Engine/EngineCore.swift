import Foundation
import os

/// The runtime half of the pad path: the dext connection, the pad sink, the keyboard and mouse devices (D8), the one heartbeat for every slot
/// that exists, the auto-publish policy and the recovery from a busy dext. Confined to `queue` (the engine's `vhidQueue`) and free of AppKit: the engine process never creates an
/// application object. Every method must be called on `queue`; callbacks run on `queue` too.
final class EngineCore: @unchecked Sendable {
    static let log = Logger(subsystem: "com.interlinked.gdhub", category: "engine")
    static let autoPublishKey = "vhid.pad.autoPublish"
    /// Seconds before the n-th `retry()` after the dext reported `.exclusive` or `.failed`; the last value repeats.
    static let retrySchedule: [Double] = [0.25, 0.5, 1, 2]

    let queue: DispatchQueue
    let dext: DextControlling
    let sink: VirtualPadSink
    /// The driver's keyboard and mouse (docs/plans/driver-keyboard-mouse-plan.md); nil where there are none (the tests').
    let keyDevices: KeyDevices?
    private let scheduler: SinkScheduler
    private let clock: () -> UInt64
    private let defaults: UserDefaults

    // Connection and publication policy
    private(set) var connection: DextClient.State = .stopped
    private(set) var padState: PadPublishState = .off
    private(set) var testPatternRunning = false
    /// The identity that is published now (nil: none, or one is being made), and a sentence the Developer status shows about the pad: why a
    /// PlayStation pad was replaced by the Xbox one, or that another pad with its IDs appeared (docs/plans/ps-pad-identity-plan.md, D4).
    private(set) var publishedIdentityID: String?
    private(set) var padNote: String?
    /// Called (on `queue`) when the published identity or the note changed: the engine tells the app and the status file.
    var onPadIdentity: ((_ id: String?, _ note: String?) -> Void)?
    /// Called (on `queue`) with each pad state, for the trial controller.
    var onPadStateForTrial: ((PadPublishState) -> Void)?
    private(set) var controllerActive = false
    /// PS5a (docs/plans/ps-pad-identity-plan.md): the identity of the controller that drives the pad, as `DriverPadIdentity` settled it, and whose
    /// it is (a `DeviceRegistry` id). Auto-publish uses it; it is never saved (`vhid.pad.identity` keeps meaning "the Envision's identity").
    private(set) var driverIdentity: PadIdentity?
    private(set) var driverIdentityDevice: String?
    /// True while a Developer pad trial runs (`PadTrialController` sets it, on `queue`): the trial's identity wins until it ends.
    var padTrialActive = false
    /// Called (on `queue`) when a pad trial ended and put the earlier pad back: the driver's identity applies again.
    var onPadTrialEnded: (() -> Void)?
    private(set) var autoPublishHeldOff = false
    private(set) var autoPublish: Bool

    // Mapping
    private(set) var mapping: ControlMapping
    private(set) var mappingRevision = 0

    // `.exclusive` / `.failed` recovery
    private var retryActive = false
    private var retryAttempts = 0
    private var retryTimer: SinkTimer?
    private var retryGeneration = 0

    // The one heartbeat (on `queue`): runs while any slot exists (the pad, the keyboard, the mouse), at the pad's period.
    private var heartbeatTimer: SinkTimer?
    private var lastHeartbeatAt: UInt64 = 0
    private var padWantsHeartbeat = false

    // Dev aids
    private var pendingTestPattern: Bool
    private let options: EngineOptions
    /// After a PlayStation pad is published: watches for another pad with its IDs (logs it and sets `padNote`; never unpublishes).
    private let conflictWatcher: PadConflictWatching?

    var onConnection: ((DextClient.State) -> Void)?
    var onPadState: ((PadPublishState) -> Void)?
    var onTestPattern: ((Bool) -> Void)?

    init(queue: DispatchQueue, dext: DextControlling, sink: VirtualPadSink, scheduler: SinkScheduler,
         defaults: UserDefaults = .standard, mapping: ControlMapping, options: EngineOptions = EngineOptions(),
         keyDevices: KeyDevices? = nil, clock: @escaping () -> UInt64 = VirtualPadSink.realClock,
         conflictWatcher: PadConflictWatching? = nil) {
        self.queue = queue
        self.conflictWatcher = conflictWatcher
        self.dext = dext
        self.sink = sink
        self.keyDevices = keyDevices
        self.clock = clock
        self.scheduler = scheduler
        self.defaults = defaults
        self.mapping = mapping
        self.options = options
        self.pendingTestPattern = options.testPattern
        sink.setInitialControllerActive(false)          // PS5a: no keep-alive until the driving controller is active
        self.autoPublish = (defaults.object(forKey: Self.autoPublishKey) as? Bool) ?? true
        dext.onState = { [weak self] new in self?.handleDextState(new) }
        // The heartbeat is the core's, not the pad sink's: a held key with no pad must not be let go by the driver's watchdog.
        sink.externalHeartbeat = true
        sink.onHeartbeatWanted = { [weak self] on in
            self?.padWantsHeartbeat = on
            self?.evaluateHeartbeat()
        }
        keyDevices?.onSlotsChange = { [weak self] in self?.evaluateHeartbeat() }
        sink.onPadState = { [weak self] new in self?.handlePadState(new) }
        sink.onTestPattern = { [weak self] on in
            self?.testPatternRunning = on
            self?.onTestPattern?(on)
        }
    }

    // MARK: Lifecycle

    /// Starts the dext client and arms the dev aids.
    func start() {
        dispatchPrecondition(condition: .onQueue(queue))
        dext.start()
        if let id = options.publishPad {
            if let identity = PadIdentity.named(id) { sink.publish(identity, persist: false) }
            else { Self.log.error("--publish-pad: unknown identity \(id, privacy: .public)") }
        }
        if let s = options.unpublishAfter {
            scheduler.after(UInt64(s * 1e9)) { [weak self] in self?.sink.unpublish(persist: false) }
        }
        if let sw = options.switchPadAfter {
            if let identity = PadIdentity.named(sw.identity) {
                scheduler.after(UInt64(sw.seconds * 1e9)) { [weak self] in self?.sink.publish(identity, persist: false) }
            } else {
                Self.log.error("--switch-pad-after: unknown identity \(sw.identity, privacy: .public)")
            }
        }
    }

    /// Destroys the pad and closes the connection (SIGTERM, uninstall).
    func shutdown() {
        dispatchPrecondition(condition: .onQueue(queue))
        cancelRetry()
        autoPublishHeldOff = true           // the unpublish below must not trigger an auto-publish
        keyDevices?.shutdown()              // what the poster let go is sent, then each device is neutral and destroyed
        sink.shutdown()
        heartbeatTimer?.cancel(); heartbeatTimer = nil
        dext.stop()
    }

    /// Neutral pad now.
    func neutral() {
        dispatchPrecondition(condition: .onQueue(queue))
        sink.neutral()
    }

    /// The Mac is going to sleep: the pad goes neutral, then a PlayStation pad's keep-alive stops.
    func macWillSleep() {
        dispatchPrecondition(condition: .onQueue(queue))
        sink.systemWillSleep()
    }

    /// The Mac woke: the keep-alive starts again.
    func macDidWake() {
        dispatchPrecondition(condition: .onQueue(queue))
        sink.systemDidWake()
    }

    // MARK: Dext connection

    func handleDextState(_ new: DextClient.State) {
        dispatchPrecondition(condition: .onQueue(queue))
        if new != connection { Self.log.notice("connection: \(String(describing: new), privacy: .public)") }
        connection = new
        switch new {
        case .connected:
            cancelRetry()
            sink.transportConnected()
            keyDevices?.transportConnected()        // after hello and the pad's place: slot 1, then slot 2, if hello has the bits
        default:
            sink.transportLost()
            keyDevices?.transportLost()
        }
        switch new {
        case .exclusive, .failed:
            startRetry()
        case .rejected:
            cancelRetry()
            Self.log.error("dext refused this process (not signed by team 79XF6HYX8A); not retrying")
        case .protocolMismatch(let d):
            cancelRetry()
            Self.log.error("dext protocol v\(d) differs from this build; install the matching driver. Not retrying")
        case .connected, .stopped:
            cancelRetry()
        case .waitingForService:
            break           // part of a retry attempt, or the initial wait: the retry loop keeps its own schedule
        }
        onConnection?(new)
        evaluateAutoPublish()
    }

    private var isConnected: Bool { if case .connected = connection { return true } else { return false } }

    private func startRetry() {
        guard !retryActive else { return }
        retryActive = true
        retryAttempts = 0
        scheduleNextRetry()
    }

    private func cancelRetry() {
        retryActive = false
        retryAttempts = 0
        retryGeneration += 1
        retryTimer?.cancel(); retryTimer = nil
    }

    private func scheduleNextRetry() {
        guard retryActive else { return }
        let delay = Self.retrySchedule[min(retryAttempts, Self.retrySchedule.count - 1)]
        let gen = retryGeneration
        retryTimer = scheduler.after(UInt64(delay * 1e9)) { [weak self] in
            guard let self, self.retryActive, self.retryGeneration == gen else { return }
            self.retryTimer = nil
            self.retryAttempts += 1
            let n = self.retryAttempts
            if n <= 5 || n % 30 == 0 { Self.log.notice("exclusive: retry #\(n)") }
            self.dext.retry()
            // A successful attempt reported `.connected` from inside `retry()` and ended the loop.
            if self.retryActive, !self.isConnected { self.scheduleNextRetry() }
        }
    }

    // MARK: Heartbeat

    /// Starts or stops the timer: it runs while any slot exists. On `queue`.
    private func evaluateHeartbeat() {
        let want = padWantsHeartbeat || (keyDevices?.anySlot ?? false)
        if want, heartbeatTimer == nil {
            lastHeartbeatAt = clock()
            let interval = sink.heartbeatPeriodNs
            heartbeatTimer = scheduler.every(interval) { [weak self] in self?.heartbeatTick(interval: interval) }
        } else if !want, let t = heartbeatTimer {
            t.cancel(); heartbeatTimer = nil
        }
    }

    private func heartbeatTick(interval: UInt64) {
        let now = clock()
        if lastHeartbeatAt != 0, now &- lastHeartbeatAt > interval * 3 {
            // The process was stalled (SIGSTOP, debugger, heavy load): the driver's watchdog may have let go of every slot while the sinks
            // still believe their last state is on them. Each re-sends.
            let gapMs = (now &- lastHeartbeatAt) / 1_000_000
            sink.heartbeatStalled(gapMs: gapMs)
            keyDevices?.heartbeatStalled()
        }
        lastHeartbeatAt = now
        let kr = sink.sendHeartbeat()
        if kr == DextProtocol.krNotReady || kr == DextProtocol.krNotPermitted {
            sink.heartbeatFailed(kr: kr)
            keyDevices?.heartbeatFailed(kr: kr)
        }
    }

    /// Whether the heartbeat timer runs (for the tests).
    var heartbeatRunning: Bool { heartbeatTimer != nil }

    // MARK: Pad and controller

    private func handlePadState(_ new: PadPublishState) {
        let old = padState
        if new != old { Self.log.notice("pad: \(String(describing: new), privacy: .public)") }
        padState = new
        if case .blockedDuplicate(let other) = new, let wanted = sink.desiredIdentity, wanted.fallsBackToDefault, wanted != PadIdentity.default {
            // Another pad has the PlayStation identity's IDs: publish the Xbox pad instead and say why (never two pads with one identity).
            let note = "\(wanted.familyName) pad not published: another device has \(String(format: "%04X:%04X", wanted.vendorID, wanted.productID)) (\(other)). The Xbox pad runs instead."
            Self.log.error("\(note, privacy: .public)")
            setPadNote(note)
            onPadState?(new)
            sink.publish(PadIdentity.default, persist: false)
            return
        }
        onPadState?(new)
        updateIdentity(for: new)
        onPadStateForTrial?(new)
        startPatternIfRequested(new)
        if new == .off, old != .off { evaluateAutoPublish() }
    }

    private func setPadNote(_ note: String?) {
        guard note != padNote else { return }
        padNote = note
        onPadIdentity?(publishedIdentityID, padNote)
    }

    /// The published identity follows the pad's state: `.published(id)` names it; off, a block and an error mean none; `.publishing` (a
    /// switch in progress) changes nothing. An engine event and the status carry it.
    private func updateIdentity(for state: PadPublishState) {
        var id = publishedIdentityID
        switch state {
        case .published(let published): id = published
        case .off, .blockedDuplicate, .error: id = nil
        case .publishing: return
        }
        // The note stays while the Xbox pad stands in for a refused PlayStation pad; the next explicit publish, a put-back or an unpublish clears it.
        if id != publishedIdentityID {
            publishedIdentityID = id
            watchForConflicts(identityID: id)
            onPadIdentity?(id, padNote)
        }
    }

    private func watchForConflicts(identityID: String?) {
        guard let conflictWatcher else { return }
        if let id = identityID, let identity = PadIdentity.named(id), identity.fallsBackToDefault {
            conflictWatcher.watch(identity: identity) { [weak self] description in
                guard let self else { return }
                self.queue.async {
                    guard self.publishedIdentityID == identity.id else { return }
                    let note = "Another device with \(String(format: "%04X:%04X", identity.vendorID, identity.productID)) appeared (\(description)): the pad stays published; hosts may see two controllers."
                    Self.log.error("\(note, privacy: .public)")
                    self.setPadNote(note)
                }
            }
        } else {
            conflictWatcher.watch(identity: nil) { _ in }
        }
    }

    private func startPatternIfRequested(_ s: PadPublishState) {
        guard case .published = s, pendingTestPattern else { return }
        pendingTestPattern = false
        scheduler.after(1_000_000_000) { [weak self] in self?.sink.runTestPattern(loop: true) }
    }

    /// The controller's status changed. Not active (asleep, receiver idle, gone): the pad goes neutral but stays
    /// published. Becoming active may auto-publish.
    func controllerStatus(_ status: ControllerStatus) {
        dispatchPrecondition(condition: .onQueue(queue))
        controllerActive = (status == .active)
        if status != .active { sink.neutral(force: false) }       // LIVE: the driver's silence / Stop neutrals cover it
        sink.setControllerActive(status == .active)               // PS5a: a PlayStation pad's keep-alive runs only while the driver is active
        evaluateAutoPublish(retryBlocked: true)
    }

    func setAutoPublish(_ on: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard on != autoPublish else { return }
        autoPublish = on
        defaults.set(on, forKey: Self.autoPublishKey)
        evaluateAutoPublish(retryBlocked: true)
    }

    /// An explicit publish clears the hold-off an earlier unpublish set.
    func publish(_ identity: PadIdentity) {
        dispatchPrecondition(condition: .onQueue(queue))
        autoPublishHeldOff = false
        setPadNote(nil)
        sink.publish(identity)
    }

    /// A trial's publish (docs/plans/ps-pad-identity-plan.md, D4): like `publish`, but nothing is saved, so an engine restart publishes the
    /// stored identity again.
    func publishTrial(_ identity: PadIdentity) {
        dispatchPrecondition(condition: .onQueue(queue))
        autoPublishHeldOff = false
        setPadNote(nil)
        sink.publish(identity, persist: false)
    }

    /// A trial's "no pad" (it was none before): unpublishes without saving, and holds auto-publish off as `held` says.
    func unpublishTrial(heldOff: Bool) {
        dispatchPrecondition(condition: .onQueue(queue))
        setPadNote(nil)
        autoPublishHeldOff = true
        sink.unpublish(persist: false)
        autoPublishHeldOff = heldOff
        if !heldOff { evaluateAutoPublish() }
    }

    /// The identity a controller that drives the pad has when it declares none: what the engine used before there were identities per
    /// controller, the saved `vhid.pad.identity`, else `PadIdentity.default`.
    var storedIdentity: PadIdentity { PadIdentity.named(defaults.string(forKey: VirtualPadSink.identityKey) ?? "") ?? .default }

    /// PS5a: the driving controller's identity is settled. Only notes it (auto-publish uses it, the status says whose it is); the pad changes
    /// through `publishForDriver`.
    func setDriverIdentity(_ identity: PadIdentity, forDevice device: String?) {
        dispatchPrecondition(condition: .onQueue(queue))
        let changed = driverIdentity != identity || driverIdentityDevice != device
        driverIdentity = identity
        driverIdentityDevice = device
        if changed { onPadIdentity?(publishedIdentityID, padNote) }
    }

    /// The device whose identity the published pad is: set while the pad shows exactly the identity the driving controller settled on; nil
    /// while a trial, a refused-publish fallback or a hand-published identity runs.
    var padIdentityDevice: String? {
        guard let d = driverIdentity, publishedIdentityID == d.id else { return nil }
        return driverIdentityDevice
    }

    /// PS5a: switches the pad to the driving controller's identity (destroy, 300 ms, create: the sink's own path). Never saved.
    func publishForDriver(_ identity: PadIdentity) {
        dispatchPrecondition(condition: .onQueue(queue))
        setPadNote(nil)
        sink.publish(identity, persist: false)
    }

    /// A pad trial ended (`PadTrialController`).
    func padTrialEnded() {
        dispatchPrecondition(condition: .onQueue(queue))
        onPadTrialEnded?()
    }

    /// An explicit unpublish holds auto-publish off until the next `publish` or an engine restart.
    func unpublish() {
        dispatchPrecondition(condition: .onQueue(queue))
        setPadNote(nil)
        autoPublishHeldOff = true
        sink.unpublish()
    }

    /// Publishes the persisted (or default) identity when the policy says so. `retryBlocked` also retries a pad that a
    /// duplicate device blocked.
    func evaluateAutoPublish(retryBlocked: Bool = false) {
        guard autoPublish, controllerActive, !autoPublishHeldOff, isConnected else { return }
        let blocked: Bool = { if case .blockedDuplicate = padState { return true } else { return false } }()
        guard padState == .off || (retryBlocked && blocked) else { return }
        let id = driverIdentity ?? storedIdentity
        Self.log.notice("auto-publish: controller connected, publishing \(id.id, privacy: .public)")
        sink.publish(id, persist: false)
    }

    // MARK: Mapping

    /// Replaces the mapping (a learn or remap result written by the GUI). Equal mappings change nothing.
    func setMapping(_ m: ControlMapping) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard m != mapping else { return }
        mapping = m
        mappingRevision &+= 1
        Self.log.notice("mapping reloaded (rev \(self.mappingRevision))")
    }
}
