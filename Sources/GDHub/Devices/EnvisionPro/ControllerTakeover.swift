import Foundation
import os

// The takeover guard (docs/plans/controller-tests-plan.md, "K1: channel" and the safety rules). A Developer run can ask for
// named operations on the controller's own channel (software mode, the lights, the key-assignment table); everything the
// controller is changed by is recorded, in memory and in an in-flight file, and one converging restore puts it all back from
// any state. The bytes come from the device's hardware description (`HardwareDescription`), never from the caller.
//
// This file, `ControllerInflight.swift` and `ProcessLiveness.swift` run on `ControlActor` (controller-in-engine-plan, C1b) and
// move into the engine process in C3, so they hold no UI object (no Combine, no `@Published`) and no main-thread call. What the
// screens read goes out as a `TakeoverStatus` through `statusSink`, and what comes in from the app (the Mac's sleep and wake, the
// menu, a Developer run) is posted to the actor in order.

/// A named operation a lease can ask for. Nothing else can be sent through a lease.
enum ControllerOp: Equatable, Codable, Sendable {
    /// Software mode (the controller hands lights and keys over to the app). Starts the keep-alive.
    case softwareMode
    /// Turns the keep-alive on or off. It runs only while software mode is held.
    case heartbeat(on: Bool)
    /// One colour per LED (the description's `leds`).
    case lights([LEDColor])
    /// Hands these keys (layout control ids from the description's key table) to the app: their bytes become `toApp`.
    case keysToApp([String])
    /// Sets these keys' bytes to `keep` (the key table's value for "the controller keeps the key's own job"). Same rules as
    /// `keysToApp`.
    case keysToController([String])
    case readKeyTable
    case readMode
    case readProfile
    /// Pauses (or resumes) the app's own periodic battery and profile reads.
    case quiet(on: Bool)
    /// The converging restore, as an operation.
    case restore
    /// The restore, except that the lighting handle is left open (the guard forgets it, so the controller does not count as changed
    /// because of it; a later restore closes it). Op spec `restore` with `keepLights: true`.
    case restoreKeepingLights
    /// While software mode is held, sends the lease's last lights again every N seconds (1...60); nil or 0 turns it off.
    case lightRewrite(every: Double?)

    var name: String {
        switch self {
        case .softwareMode: return "softwareMode"
        case .heartbeat: return "heartbeat"
        case .lights: return "lights"
        case .keysToApp: return "keysToApp"
        case .keysToController: return "keysToController"
        case .readKeyTable: return "readKeyTable"
        case .readMode: return "readMode"
        case .readProfile: return "readProfile"
        case .quiet: return "quiet"
        case .restore, .restoreKeepingLights: return "restore"
        case .lightRewrite: return "lightRewrite"
        }
    }

    /// Operations that change the controller: refused unless the owner said yes (`ControllerLease.grantConsent`).
    var changesController: Bool {
        switch self {
        case .softwareMode, .lights, .keysToApp, .keysToController, .lightRewrite: return true
        default: return false
        }
    }
}

/// The status of an operation; the controller's own statuses are non-negative (0 = accepted, anything else a refusal).
enum ControllerOpStatus {
    static let ok = 0
    /// Nothing came back.
    static let noReply = EnvisionProControl.Exchange.noReply
    /// Nothing was sent: the controller is not active, or the answering interface is not the linked controller's.
    static let notSent = EnvisionProControl.Exchange.notSent
    /// A write was asked for before the owner said yes.
    static let noConsent = -3
    /// The lease is over (restored early, or ended).
    static let leaseEnded = -4
    /// The operation cannot be done as asked (an unknown control, no accepted key table reading yet, nothing in the description).
    static let invalid = -5
}

/// One frame of an operation: what went out, what came back.
struct ControllerFrame: Equatable {
    /// What the frame was for ("open", "write", "close"...).
    var step: String
    /// The target and the command bytes (no report ID, no padding).
    var sent: [UInt8]
    var status: Int
    var reply: BragiPacket.Reply?

    var sentHex: String { ControllerTakeover.hex(sent) }
}

struct ControllerOpResult: Equatable {
    var op: String
    /// The frames sent, as hex, one after the other (" | " between frames).
    var sent: String
    /// 0 = accepted; any other value is a refusal (a controller status, or one of `ControllerOpStatus`).
    var status: Int
    /// Milliseconds since the lease began, when the operation started.
    var tMs: Int
    /// When the operation started, in `CLOCK_UPTIME_RAW` ns (`LatencyMeter.nowNs`, the same clock in every process): what a
    /// Developer run in another process (the app, with the lease in the engine) takes its own `tMs` from. 0 when not set.
    var startedAtNs: UInt64 = 0
    /// A property reading (`readMode`, `readProfile`).
    var value: UInt32?
    /// The raw replies worth keeping, as hex (`readKeyTable`: the probe's and the read's).
    var raw: [String] = []
    /// `readKeyTable`: the 32 bytes when they were accepted.
    var table: [UInt8]?
    /// `readKeyTable`: whether the reading passed the acceptance rule.
    var accepted: Bool?
    var note: String?
    var frames: [ControllerFrame] = []

    var isOK: Bool { status == ControllerOpStatus.ok }
}

enum ControllerRestoreReason: String, Equatable {
    /// The owner asked (a `restore` operation).
    case requested
    /// The owner is finishing (end of a run).
    case runEnd
    /// The controller went off and on while changed.
    case powerCycle
    case macSleep
    case macWake
    /// The next launch found a file of a dead process.
    case launch
    /// The Controller menu item.
    case menu
    case quit
    /// An earlier restore could not be confirmed: tried again when the controller was next active.
    case retry
    /// The engine that held the lease is not the one that was asked (the app raises it itself when the link's hello shows a new
    /// engine instance). Never produced by the guard.
    case engineRestarted

    /// The owner asked for it, so the lease goes on; every other reason ends the lease ("restored early").
    var isOwnerInitiated: Bool { self == .requested || self == .runEnd }
}

struct ControllerRestoreResult: Equatable {
    var ok: Bool
    /// What the read-back saw, in plain words.
    var readBack: String
    var note: String
    var reason: ControllerRestoreReason
    var wroteKeyTable = false
    /// `keepLights`: the lighting handle was not closed.
    var lightsHandleLeftOpen = false
    var frames: [ControllerFrame] = []
}

/// What the screens show of the takeover: the main-actor mirror (`ControllerStatusModel`) gets a copy through
/// `ControllerTakeover.statusSink` whenever one of these changes.
struct TakeoverStatus: Equatable, Sendable {
    /// This copy of the app changed the controller and has not given it back yet.
    var isChanged = false
    /// Another running copy of the app holds the controller changed (its in-flight file names a live process).
    var externallyChanged = false
    /// The Controller menu shows "Give the controller back its own settings".
    var showsGiveBack = false
    /// True while the controller is changed (by this copy, or by another running copy, or a dead copy's file waits): the sleep
    /// setting is hidden everywhere and never applied.
    var sleepControlHidden = false
}

/// The one owner of the controller's changes. Created next to the control channel; reached from the Developer session through
/// `EnvisionProDevice.takeoverForDeveloper`. It runs on the control's actor, like the control, so it asks the control and the
/// control asks it (the read and apply gates) in plain calls.
@ControlActor
final class ControllerTakeover {
    /// The state as the screens see it; every change goes to `statusSink`.
    private(set) var status = TakeoverStatus()
    var isChanged: Bool { status.isChanged }
    var showsGiveBack: Bool { status.showsGiveBack }
    var sleepControlHidden: Bool { status.sleepControlHidden }
    /// Another running copy of the app holds the controller changed (its in-flight file names a live process).
    private(set) var externallyChanged = false
    /// Where the status goes on every change (called on the actor; the receiver hops to its own thread). Set once by the app
    /// before it posts `publishStatus()`.
    nonisolated(unsafe) var statusSink: (@Sendable (TakeoverStatus) -> Void)?
    /// The controller-hold's hooks (docs/plans/app-profiles-plan.md, P2), set once before the takeover has work; called on the actor.
    /// `onControlActiveChanged`: the controller turned on or off (after the takeover's own reaction to it). `onSettled`: a restore
    /// finished, or a lease ended with nothing left to restore: the hold looks again at whether it can set up.
    nonisolated(unsafe) var onControlActiveChanged: (@ControlActor (Bool) -> Void)?
    nonisolated(unsafe) var onSettled: (@ControlActor () -> Void)?

    nonisolated let control: EnvisionProControl
    nonisolated let hardware: HardwareDescription
    /// The controller this takeover guards (docs/plans/omega-plan.md §5). An in-flight file of another controller is never adopted, restored,
    /// shown as something to give back, or removed.
    nonisolated let deviceID: String
    private(set) var lease: ControllerLease?
    /// The controller-hold's lease is the one held (it keeps software mode, the key table and the bar colour for as long as it lives).
    var holdActive: Bool { lease.map { $0.isHold && !$0.isEnded } ?? false }
    /// A restore is running now (the second caller of `restore` gets its result).
    var restoreRunning: Bool { restoreTask != nil }
    private(set) var state = ControllerChangeState()
    /// Keep-alive frames sent in all, and those a target did not answer.
    private(set) var heartbeatsSent = 0
    private(set) var heartbeatsUnanswered = 0

    private let store: ControllerInflightStore
    /// The file at `store` names another controller (`refreshFile` found it): it is not ours, whatever process wrote it.
    private var foreignFile = false
    private let scheduler: ControlScheduler
    private let now: @Sendable () -> TimeInterval
    private let nowNs: @Sendable () -> UInt64
    private let pid: Int32
    private let processStart: Double?
    private let isProcessAlive: @Sendable (Int32, Double?) -> Bool
    /// Work the takeover has started and not finished (a restore, an op, a keep-alive turn): tests wait for it to be zero.
    private nonisolated let activity = OSAllocatedUnfairLock(initialState: 0)
    private var weWroteFile = false
    private var wasInactiveWhileChanged = false
    private var restoreTask: Task<ControllerRestoreResult, Never>?
    private var cancelHeartbeat: (() -> Void)?
    private var heartbeatInFlight = false
    private var cancelLightRewrite: (() -> Void)?
    private var lightRewriteInFlight = false
    /// The lighting handle a `keepLights` restore left open on the controller: not part of `state` (the controller does not count as
    /// changed because of it), closed by the next restore, forgotten when the controller is switched off.
    private var lightsLeftOpen: UInt8?

    private static let log = Logger(subsystem: GDHubID.subsystem, category: "takeover")

    /// Nonisolated so the app (main actor) can build it. Call `start()` on the actor once the app has wired it.
    nonisolated init(control: EnvisionProControl,
         hardware: HardwareDescription = .bundled,
         store: ControllerInflightStore = ControllerInflightStore(),
         deviceID: String = DeviceRegistry.envisionID,
         scheduler: ControlScheduler = .real,
         now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         pid: Int32 = getpid(),
         processStart: Double? = ProcessLiveness.startTime(),
         isProcessAlive: @escaping @Sendable (Int32, Double?) -> Bool = { ProcessLiveness.isAlive(pid: $0, processStart: $1) },
         nowNs: @escaping @Sendable () -> UInt64 = { LatencyMeter.nowNs() }) {
        self.nowNs = nowNs
        self.control = control
        self.hardware = hardware
        self.deviceID = deviceID
        self.store = store
        self.scheduler = scheduler
        self.now = now
        self.pid = pid
        self.processStart = processStart
        self.isProcessAlive = isProcessAlive
        // The control and the takeover share the actor: the gates and "the controller became active" are plain calls, made at the
        // moment the control reads or sends.
        control.readGate = { [weak self] in self?.backgroundReadsAllowed() ?? true }
        control.applyGate = { [weak self] in self?.sleepApplyAllowed() ?? true }
        control.holdActive = { [weak self] in self?.holdActive ?? false }
        control.onActiveChange = { [weak self] active in self?.controlActiveChanged(active) }
    }

    /// Looks at the in-flight file and, when the controller is already on, gives back what a dead copy left changed (launch). The
    /// app posts it once, right after building the takeover; a test calls it.
    func start() {
        refreshFile()
        if control.isActive { restoreIfOwed(reason: .launch) }
    }

    /// Sends the current status to the sink even if it has not changed (the screens' mirror asks once after it hooked in).
    func publishStatus() { statusSink?(status) }

    /// True when the takeover has no operation, restore or keep-alive turn running (timers that are waiting do not count).
    nonisolated var isIdle: Bool { activity.withLock { $0 } == 0 }

    /// Runs `body` as a task on the actor and counts it as activity until it is over.
    private func spawn(_ body: @escaping @ControlActor () async -> Void) {
        activity.withLock { $0 += 1 }
        Task { [activity] in
            await body()
            activity.withLock { $0 -= 1 }
        }
    }

    // MARK: Hex

    /// `09 0D 00 01`: uppercase pairs with spaces.
    nonisolated static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }

    // MARK: Owner

    /// Why `begin` would say no right now, or nil when it would say yes.
    var beginRefusal: String? {
        refreshFile()
        if lease != nil { return "Another run already holds the controller" }
        if externallyChanged { return "Another copy of GDHub has changed the controller" }
        if state.isChanged { return "The controller is not back to its own settings yet; use Controller > Give the controller back its own settings" }
        return nil
    }

    /// Starts a lease; nil when there is one already, when another copy holds the controller, or when the controller is still
    /// changed from before.
    func begin(owner: String, onRestoredEarly: (@Sendable (ControllerRestoreReason, ControllerRestoreResult) -> Void)? = nil) -> ControllerLease? {
        guard beginRefusal == nil else { return nil }
        let l = ControllerLease(owner: owner, takeover: self, startedAt: now())
        l.onRestoredEarly = onRestoredEarly
        lease = l
        // The copy belongs to the lease: a new lease reads its own.
        state.keyTableCopy = nil
        state.keyTableCopyRead = nil
        Self.log.notice("takeover: lease begun for \(owner, privacy: .public)")
        return l
    }

    fileprivate func end(_ l: ControllerLease) {
        guard lease === l else { return }
        l.markEnded()
        lease = nil
        cancelHeartbeatTimer()
        cancelLightRewriteTimer()
        if state.isChanged {
            // The owner left without giving the controller back: do it now.
            spawn { _ = await self.restore(reason: .runEnd) }
        } else {
            state.keyTableCopy = nil
            state.keyTableCopyRead = nil
            updateHold()
            onSettled?()
        }
    }

    // MARK: Gates the control asks (plain calls: the control is on this actor)

    private func backgroundReadsAllowed() -> Bool {
        refreshFile()
        if externallyChanged { return false }
        if lease?.quiet == true { return false }
        return true
    }

    private func sleepApplyAllowed() -> Bool {
        refreshFile()
        // The controller-hold is a change the sleep preset is written inside (without the closing mode-1 step).
        return !externallyChanged && (!state.isChanged || holdActive)
    }

    // MARK: The file

    /// Looks at the in-flight file (a stat and a process check). A file of this process is ours; of another live process:
    /// that copy owns the controller; of a dead process: this copy takes over its state and restores once the controller is
    /// active. A file that cannot be read is removed.
    func refreshFile() {
        defer { updateHold() }
        foreignFile = false
        guard store.exists else { externallyChanged = false; return }
        guard let f = store.read() else {
            store.remove()
            externallyChanged = false
            Self.log.notice("takeover: removed an unreadable in-flight file")
            return
        }
        // Another controller's file is none of this takeover's business: nothing is adopted or restored from it, and it is left where it is.
        guard f.deviceID == deviceID else {
            foreignFile = true
            externallyChanged = false
            Self.log.notice("takeover: the in-flight file belongs to another controller (\(f.deviceID, privacy: .public)); left alone")
            return
        }
        // Ours only when the start time matches too: a new process can be given the pid of the one that crashed.
        if f.pid == pid, Self.sameStart(f.processStart, processStart) { return }
        if isProcessAlive(f.pid, f.processStart) {
            if !externallyChanged { Self.log.notice("takeover: another copy (pid \(f.pid)) holds the controller; this copy leaves it alone") }
            externallyChanged = true
            return
        }
        externallyChanged = false
        guard !state.isChanged, lease == nil else { return }
        Self.log.notice("takeover: found the in-flight file of a process that is gone; this copy gives the controller back")
        state = f.state
        weWroteFile = false
        writeFile()          // ours from here on, so no other copy takes it
    }

    /// Two process start times name the same process (within 2 s, as `DevInputPathControl` judges); an unknown one counts as the same.
    nonisolated static func sameStart(_ a: Double?, _ b: Double?) -> Bool {
        guard let a, let b else { return true }
        return abs(a - b) <= 2
    }

    private func writeFile() {
        // The file at this path names another controller: it is not overwritten (nor removed, `persist` removes only what this copy wrote).
        if foreignFile {
            Self.log.error("takeover: the in-flight file belongs to another controller; this copy's change is not recorded over it")
            return
        }
        do {
            try store.write(ControllerInflightFile(pid: pid, processStart: processStart, state: state, deviceID: deviceID))
            weWroteFile = true
        } catch {
            Self.log.error("takeover: could not write the in-flight file: \(String(describing: error), privacy: .public)")
        }
    }

    /// Called after every change of `state`: the file follows it (written while changed, removed when not).
    private func persist() {
        if state.isChanged {
            writeFile()
        } else if weWroteFile {
            store.remove()
            weWroteFile = false
        }
        updateHold()
    }

    private func updateHold() {
        let changed = state.isChanged
        let fileOfDeadOther = store.exists && !externallyChanged && !foreignFile
        let next = TakeoverStatus(isChanged: changed, externallyChanged: externallyChanged,
                                  showsGiveBack: changed || fileOfDeadOther,
                                  // The hold's own change, and its own file, do not hide the sleep presets: they are written inside it.
                                  sleepControlHidden: ((changed || fileOfDeadOther) && !holdActive) || externallyChanged)
        if next != status {
            status = next
            statusSink?(next)
        }
    }

    // MARK: Operations

    fileprivate func perform(_ op: ControllerOp, for l: ControllerLease) async -> ControllerOpResult {
        activity.withLock { $0 += 1 }
        defer { activity.withLock { $0 -= 1 } }
        let rewriteWasOn = l.lightRewriteEvery != nil
        let startedNs = nowNs()
        var out = await performOp(op, for: l)
        out.startedAtNs = startedNs
        if out.status != ControllerOpStatus.noConsent, out.status != ControllerOpStatus.leaseEnded {
            attachRewriteCounts(&out, op: op, lease: l, wasOn: rewriteWasOn)
        }
        return out
    }

    /// The next op after some light rewrites (and `lightRewrite` off) says how many there were since the last report.
    private func attachRewriteCounts(_ out: inout ControllerOpResult, op: ControllerOp, lease l: ControllerLease, wasOn: Bool) {
        let sent = l.lightRewritesSent - l.reportedRewritesSent
        let refused = l.lightRewritesRefused - l.reportedRewritesRefused
        var isOff = false
        if case .lightRewrite(let every) = op, (every ?? 0) == 0 { isOff = true }
        guard sent + refused > 0 || (isOff && wasOn) else { return }
        l.reportedRewritesSent = l.lightRewritesSent
        l.reportedRewritesRefused = l.lightRewritesRefused
        let words = "\(sent) rewrite\(sent == 1 ? "" : "s"), \(refused) refused"
        out.note = [out.note, words].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "; ")
    }

    private func performOp(_ op: ControllerOp, for l: ControllerLease) async -> ControllerOpResult {
        let started = Int((now() - l.startedAt) * 1000)
        func result(_ status: Int, _ note: String? = nil) -> ControllerOpResult {
            ControllerOpResult(op: op.name, sent: "", status: status, tMs: started, note: note)
        }
        guard lease === l, !l.isEnded else { return result(ControllerOpStatus.leaseEnded, "the run no longer holds the controller") }
        if op.changesController, !l.hasConsent {
            Self.log.error("takeover: \(op.name, privacy: .public) refused, no consent")
            return result(ControllerOpStatus.noConsent, "the owner has not said yes to changing the controller")
        }
        switch op {
        case .quiet(let on):
            l.quiet = on
            return result(ControllerOpStatus.ok)
        case .heartbeat(let on):
            l.heartbeatOn = on
            updateHeartbeat()
            return result(ControllerOpStatus.ok)
        case .lightRewrite(let every):
            if let every, every != 0 {
                guard (1...60).contains(every) else { return result(ControllerOpStatus.invalid, "lightRewrite needs 0 (off) or 1...60 seconds") }
                l.lightRewriteEvery = every
            } else {
                l.lightRewriteEvery = nil
            }
            updateLightRewrite()
            return result(ControllerOpStatus.ok, l.lightRewriteEvery.map { "every \(Self.secondsWords($0)) s" } ?? "off")
        case .restore, .restoreKeepingLights:
            let keep = op == .restoreKeepingLights
            let r = await restore(reason: .requested, keepLights: keep)
            var out = result(r.ok ? ControllerOpStatus.ok : 1, r.note)
            out.frames = r.frames
            out.sent = out.frames.map(\.sentHex).joined(separator: " | ")
            out.raw = [r.readBack]
            return out
        default:
            // The turn is the control's (one request at a time); what is done in it is this class's.
            let gone = result(ControllerOpStatus.leaseEnded)
            return await control.runExclusive { [weak self] _ in
                guard let self else { return gone }
                return await self.executeOnItsTurn(op, started: started, lease: l)
            }
        }
    }

    private func executeOnItsTurn(_ op: ControllerOp, started: Int, lease l: ControllerLease) async -> ControllerOpResult {
        // The lease may have ended while this waited its turn (a restore ahead of it).
        guard lease === l, !l.isEnded else {
            return ControllerOpResult(op: op.name, sent: "", status: ControllerOpStatus.leaseEnded, tMs: started,
                                      note: "the run no longer holds the controller")
        }
        return await execute(op, started: started, lease: l)
    }

    private func execute(_ op: ControllerOp, started: Int, lease l: ControllerLease) async -> ControllerOpResult {
        var frames: [ControllerFrame] = []
        var out = ControllerOpResult(op: op.name, sent: "", status: ControllerOpStatus.ok, tMs: started)
        func invalid(_ why: String) -> ControllerOpResult {
            out.status = ControllerOpStatus.invalid; out.note = why; return out
        }
        guard let targets = hardware.targets else { return invalid("the device description has no targets") }

        switch op {
        case .softwareMode:
            guard let mode = hardware.mode else { return invalid("the device description has no mode") }
            let before = state.softwareMode
            state.softwareMode = true
            persist()               // before the send: a crash in between must still give the controller back
            let ex = await send("set mode", target: targets.controller,
                                command: BragiPacket.setCommand(property: mode.property, value: mode.software), frames: &frames)
            if ex.status != ControllerOpStatus.noReply, !ex.isOK {
                state.softwareMode = before          // refused or never sent: nothing changed
                persist()
            }
            out.status = ex.status
            updateHeartbeat()
            updateLightRewrite()

        case .readMode:
            guard let mode = hardware.mode else { return invalid("the device description has no mode") }
            let ex = await send("get mode", target: targets.controller,
                                command: BragiPacket.getCommand(property: mode.property), frames: &frames)
            out.status = ex.status
            if ex.isOK { out.value = ex.reply?.value }

        case .readProfile:
            guard let read = control.profileReadTarget else { return invalid("the lights description has no profile read") }
            let ex = await send("get profile", target: read.target,
                                command: BragiPacket.getCommand(property: read.property), frames: &frames)
            out.status = ex.status
            if ex.isOK, let v = ex.reply?.value {
                out.value = v
                control.noteProfileReading(v)
            }

        case .lights(let colors):
            guard let lighting = hardware.lighting else { return invalid("the device description has no lighting") }
            guard colors.count == lighting.leds else { return invalid("lights needs \(lighting.leds) colours, got \(colors.count)") }
            let handle = lighting.handle
            // A lease that set up again after the controller lapsed out of software mode opens the handle afresh: the controller may
            // have dropped it.
            let reopen = l.lightsNeedReopen
            l.lightsNeedReopen = false
            if reopen || !state.opened.contains(handle) {
                if !state.opened.contains(handle) { state.opened.append(handle) }
                persist()
                let open = await closeThenOpen(handle: handle, resource: lighting.resource, target: targets.controller, frames: &frames)
                if !open.isOK {
                    if open.status != ControllerOpStatus.noReply { forget(handle: handle) }
                    out.status = open.status
                    break
                }
            }
            let data = Self.planar(colors, minValue: lighting.minValue)
            guard let command = BragiPacket.writeCommand(handle: handle, data: data) else { return invalid("the colours do not fit one frame") }
            let ex = await send("write", target: targets.controller, command: command, frames: &frames)
            out.status = ex.status
            if ex.isOK { l.lastLights = colors }

        case .keysToApp(let ids), .keysToController(let ids):
            guard let kt = hardware.keyTable else { return invalid("the device description has no key table") }
            // Only a reading the controller really gave (and the acceptance rule passed) is ever written back, so only then is a
            // key changed: there is no default table to fall back to.
            guard state.keyTableCopyRead == true, let copy = state.keyTableCopy, copy.count == kt.length else {
                return invalid("the key table could not be read, so nothing is handed over")
            }
            let unknown = ids.filter { kt.keys[$0] == nil }
            guard unknown.isEmpty, !ids.isEmpty else {
                return invalid(ids.isEmpty ? "no keys named" : "not in the key table: \(unknown.joined(separator: ", "))")
            }
            let value: UInt8
            if case .keysToApp = op { value = kt.toApp } else { value = kt.keep }
            for id in ids { l.keyBytes[id] = value }
            // The read copy with the bytes of the named keys changed and nothing else.
            var table = copy
            for (id, v) in l.keyBytes { if let byte = kt.keys[id] { table[byte] = v } }
            out.status = await writeKeyTable(table, keyTable: kt, target: targets.controller, frames: &frames)

        case .readKeyTable:
            guard let kt = hardware.keyTable else { return invalid("the device description has no key table") }
            let r = await readKeyTable(keyTable: kt, target: targets.controller, frames: &frames)
            out.status = r.status
            out.raw = r.raw
            out.table = r.table
            out.accepted = r.status == ControllerOpStatus.notSent ? nil : r.table != nil
            out.note = r.note
            if r.status != ControllerOpStatus.notSent, state.keyTableCopyRead == nil {
                // The first read of a lease sets the copy, and only an accepted reading is a copy: a reading that failed leaves
                // none (the table is then never written, so there is nothing to put back). Later reads are never adopted.
                state.keyTableCopy = r.table
                state.keyTableCopyRead = r.table != nil
                if state.isChanged { persist() }
            }

        case .heartbeat, .quiet, .restore, .restoreKeepingLights, .lightRewrite:
            break                       // handled before the queue
        }
        out.frames = frames
        out.sent = frames.map(\.sentHex).joined(separator: " | ")
        return out
    }

    /// Red of every LED, then green, then blue; a value below `minValue` is raised to it.
    nonisolated static func planar(_ colors: [LEDColor], minValue: UInt8) -> [UInt8] {
        colors.map { max($0.r, minValue) } + colors.map { max($0.g, minValue) } + colors.map { max($0.b, minValue) }
    }

    /// A key-table reading is accepted only when it is the table's length and every byte is the description's `keep` or `toApp`
    /// (no byte has a value of its own that is demanded: the controller's table is put back as it was read). Returns the table,
    /// or nil with the reason.
    nonisolated static func acceptKeyTable(_ payload: [UInt8], keyTable kt: HardwareDescription.KeyTable) -> (table: [UInt8]?, why: String?) {
        guard payload.count >= kt.length else { return (nil, "the reply holds \(payload.count) bytes, the table has \(kt.length)") }
        let table = Array(payload.prefix(kt.length))
        if let bad = table.firstIndex(where: { $0 != kt.keep && $0 != kt.toApp }) {
            return (nil, "byte \(bad) is \(table[bad]), not \(kt.keep) or \(kt.toApp)")
        }
        return (table, nil)
    }

    // MARK: Frame helpers (inside the queue's turn)

    private func send(_ step: String, target: UInt8, command: [UInt8], frames: inout [ControllerFrame]) async -> EnvisionProControl.Exchange {
        let ex = await control.exchange(target: target, command: command)
        frames.append(ControllerFrame(step: step, sent: ex.sent, status: ex.status, reply: ex.reply))
        return ex
    }

    /// Close first (a handle left open by a crashed run would refuse the open; its reply is noted, never judged), then open.
    /// Returns the open's answer.
    private func closeThenOpen(handle: UInt8, resource: UInt8, target: UInt8, frames: inout [ControllerFrame]) async -> EnvisionProControl.Exchange {
        _ = await send("close", target: target, command: BragiPacket.closeCommand(handle: handle), frames: &frames)
        return await send("open", target: target, command: BragiPacket.openCommand(handle: handle, resource: resource), frames: &frames)
    }

    private func forget(handle: UInt8) {
        guard state.opened.contains(handle) else { return }
        state.opened.removeAll { $0 == handle }
        persist()
    }

    /// Writes the whole key table: close-then-open, write, close. The state says "written" and "open" before the first frame.
    private func writeKeyTable(_ table: [UInt8], keyTable kt: HardwareDescription.KeyTable, target: UInt8,
                               frames: inout [ControllerFrame]) async -> Int {
        guard let command = BragiPacket.writeCommand(handle: kt.handle, data: table) else { return ControllerOpStatus.invalid }
        let wroteBefore = state.keyTableWritten
        state.keyTableWritten = true
        if !state.opened.contains(kt.handle) { state.opened.append(kt.handle) }
        persist()
        let open = await closeThenOpen(handle: kt.handle, resource: kt.resource, target: target, frames: &frames)
        guard open.isOK else {
            // Nothing was written: the table is as it was (unless the open got no answer, then it is not known).
            if open.status != ControllerOpStatus.noReply {
                state.keyTableWritten = wroteBefore
                forget(handle: kt.handle)
            }
            return open.status
        }
        let write = await send("write", target: target, command: command, frames: &frames)
        let close = await send("close", target: target, command: BragiPacket.closeCommand(handle: kt.handle), frames: &frames)
        if close.isOK { forget(handle: kt.handle) } else { persist() }
        return write.status
    }

    private struct TableRead {
        var status: Int
        var table: [UInt8]?
        var raw: [String]
        var note: String?
    }

    /// Close-then-open, probe, read, close. The raw replies of the probe and the read are kept; acceptance is
    /// `acceptKeyTable`. `status` is the first frame that failed, else the read's.
    private func readKeyTable(keyTable kt: HardwareDescription.KeyTable, target: UInt8, frames: inout [ControllerFrame]) async -> TableRead {
        let open = await closeThenOpen(handle: kt.handle, resource: kt.resource, target: target, frames: &frames)
        guard open.isOK else {
            return TableRead(status: open.status, table: nil, raw: [], note: "the controller did not open the key table")
        }
        let probe = await send("probe", target: target, command: BragiPacket.probeCommand(handle: kt.handle), frames: &frames)
        let read = await send("read", target: target, command: BragiPacket.readCommand(handle: kt.handle), frames: &frames)
        _ = await send("close", target: target, command: BragiPacket.closeCommand(handle: kt.handle), frames: &frames)
        let raw = [probe.reply, read.reply].compactMap { $0.map { Self.hex($0.raw) } }
        guard read.isOK, let reply = read.reply else {
            return TableRead(status: read.status, table: nil, raw: raw, note: "the controller did not answer the read")
        }
        let accepted = Self.acceptKeyTable(reply.payload, keyTable: kt)
        return TableRead(status: read.status, table: accepted.table, raw: raw,
                         note: accepted.why.map { "the reading was not accepted: \($0)" })
    }

    // MARK: Keep-alive

    private func updateHeartbeat() {
        cancelHeartbeatTimer()
        guard let hb = hardware.heartbeat, !hb.targets.isEmpty, let l = lease, !l.isEnded, l.heartbeatOn, state.softwareMode else { return }
        cancelHeartbeat = scheduler.after(hb.intervalSeconds) { [weak self] in
            guard let self else { return }
            self.cancelHeartbeat = nil
            self.heartbeatTick()
        }
    }

    private func cancelHeartbeatTimer() {
        cancelHeartbeat?()
        cancelHeartbeat = nil
    }

    private func heartbeatTick() {
        guard let hb = hardware.heartbeat, let l = lease, !l.isEnded, l.heartbeatOn, state.softwareMode else { return }
        if !heartbeatInFlight, control.isActive {
            heartbeatInFlight = true
            let channel = control
            spawn { [weak self] in
                // The frames go out in the control's turn, between its other requests.
                await channel.runExclusive(busy: false) { control in
                    for target in hb.targets {
                        let ex = await control.exchange(target: target, command: [hb.command])
                        self?.noteHeartbeat(target: target, sent: ex.status != ControllerOpStatus.notSent, replied: ex.reply != nil)
                    }
                }
                self?.heartbeatInFlight = false
            }
        }
        updateHeartbeat()
    }

    private func noteHeartbeat(target: UInt8, sent: Bool, replied: Bool) {
        guard sent else { return }
        heartbeatsSent += 1
        if !replied {
            heartbeatsUnanswered += 1
            Self.log.info("takeover: keep-alive to target \(target) not answered (not an error)")
        }
    }

    // MARK: Light rewrite

    nonisolated static func secondsWords(_ s: Double) -> String { s == s.rounded() ? "\(Int(s))" : "\(s)" }

    /// The timer runs while the lease asked for rewrites and software mode is held; a tick with no colours written yet sends nothing.
    private func updateLightRewrite() {
        cancelLightRewriteTimer()
        guard let l = lease, !l.isEnded, let every = l.lightRewriteEvery, state.softwareMode else { return }
        cancelLightRewrite = scheduler.after(every) { [weak self] in
            guard let self else { return }
            self.cancelLightRewrite = nil
            self.lightRewriteTick()
        }
    }

    private func cancelLightRewriteTimer() {
        cancelLightRewrite?()
        cancelLightRewrite = nil
    }

    private func lightRewriteTick() {
        guard let l = lease, !l.isEnded, l.lightRewriteEvery != nil, state.softwareMode else { return }
        if !lightRewriteInFlight, control.isActive, l.lastLights != nil {
            lightRewriteInFlight = true
            let channel = control
            spawn { [weak self] in
                await channel.runExclusive(busy: false) { _ in
                    await self?.lightRewriteOnItsTurn(lease: l)
                }
                self?.lightRewriteInFlight = false
            }
        }
        updateLightRewrite()
    }

    /// The rewrite itself, in the control's turn.
    private func lightRewriteOnItsTurn(lease l: ControllerLease) async {
        // Whatever happened while this waited its turn (a restore, a new colour, the rewrite turned off) decides now.
        guard lease === l, !l.isEnded, l.lightRewriteEvery != nil, state.softwareMode,
              let colors = l.lastLights, let lighting = hardware.lighting, let targets = hardware.targets,
              state.opened.contains(lighting.handle),
              let command = BragiPacket.writeCommand(handle: lighting.handle,
                                                     data: Self.planar(colors, minValue: lighting.minValue)) else { return }
        let ex = await control.exchange(target: targets.controller, command: command)
        if ex.status == ControllerOpStatus.notSent { return }
        if ex.isOK { l.lightRewritesSent += 1 } else {
            l.lightRewritesRefused += 1
            Self.log.info("takeover: light rewrite not accepted (status \(ex.status))")
        }
    }

    // MARK: Restore

    /// The converging restore (plan rule 5). Runs once at a time: a second caller gets the running one's result. `keepLights`
    /// does everything but close the lighting handle.
    @discardableResult
    func restore(reason: ControllerRestoreReason, keepLights: Bool = false) async -> ControllerRestoreResult {
        if let running = restoreTask { return await running.value }
        activity.withLock { $0 += 1 }
        defer { activity.withLock { $0 -= 1 } }
        cancelHeartbeatTimer()
        cancelLightRewriteTimer()
        let task = Task { await self.runRestore(reason: reason, keepLights: keepLights) }
        restoreTask = task
        let result = await task.value
        restoreTask = nil
        finishRestore(result)
        return result
    }

    private func runRestore(reason: ControllerRestoreReason, keepLights: Bool) async -> ControllerRestoreResult {
        guard control.isActive, control.channelLinked else {
            return ControllerRestoreResult(
                ok: false, readBack: "not read back",
                note: "The controller is off or not linked, so nothing was sent. It is put back as soon as the controller is on again.",
                reason: reason)
        }
        return await control.runExclusive { [weak self] _ in
            guard let self else { return ControllerRestoreResult(ok: false, readBack: "", note: "", reason: reason) }
            return await self.restoreSequence(reason: reason, keepLights: keepLights)
        }
    }

    private func finishRestore(_ r: ControllerRestoreResult) {
        if r.ok {
            state.softwareMode = false
            state.keyTableWritten = false
            state.opened = []
            lightsLeftOpen = r.lightsHandleLeftOpen ? hardware.lighting?.handle : nil
            lease?.afterRestore()
            persist()
        } else {
            Self.log.error("takeover: restore (\(r.reason.rawValue, privacy: .public)) not confirmed: \(r.note, privacy: .public)")
            updateHold()
        }
        if !r.reason.isOwnerInitiated, let l = lease {
            lease = nil
            l.markEnded()
            l.onRestoredEarly?(r.reason, r)         // on this actor: the owner hands it to its own thread
        }
        if r.ok, lease == nil {
            state.keyTableCopy = nil
            state.keyTableCopyRead = nil
        }
        onSettled?()
    }

    /// Read the mode and, if this lease wrote the table, the table; enter software mode only when a write is needed; write
    /// the copy back only when the table was written here and the reading differs; close the handles this lease opened (a
    /// refusal is noted, not fatal); hardware mode; read back.
    private func restoreSequence(reason: ControllerRestoreReason, keepLights: Bool) async -> ControllerRestoreResult {
        var frames: [ControllerFrame] = []
        var notes: [String] = []
        var result = ControllerRestoreResult(ok: false, readBack: "", note: "", reason: reason)
        guard let targets = hardware.targets, let mode = hardware.mode else {
            result.note = "The device description has no targets or mode, so nothing could be put back."
            return result
        }
        let controller = targets.controller
        let kt = hardware.keyTable
        let wroteTable = state.keyTableWritten

        // 1. what the controller is in now, and the table if it was changed
        let mode0 = await getMode(mode, controller, &frames)
        var tableNow: TableRead?
        if wroteTable, let kt { tableNow = await readKeyTable(keyTable: kt, target: controller, frames: &frames) }

        // 2. software mode and the copy back, only if the table needs it
        if wroteTable, let kt {
            if state.keyTableCopyRead == true, let copy = state.keyTableCopy, copy.count == kt.length {
                let same = tableNow?.table == copy
                if !same {
                    if mode0 != mode.software {
                        state.softwareMode = true
                        persist()
                        let ex = await send("set mode (to write)", target: controller,
                                            command: BragiPacket.setCommand(property: mode.property, value: mode.software), frames: &frames)
                        if !ex.isOK { notes.append("software mode was not accepted before the key table write (status \(ex.status))") }
                    }
                    let status = await writeKeyTable(copy, keyTable: kt, target: controller, frames: &frames)
                    result.wroteKeyTable = true
                    if status != 0 { notes.append("the key table write was not accepted (status \(status))") }
                    if tableNow?.table == nil { notes.append("the table could not be read first, so the saved copy was written") }
                }
            } else {
                notes.append("there is no saved copy of the key table to put back")
            }
        }

        // 3. close what this lease opened
        // A handle an earlier `keepLights` restore left open is closed by the next restore that does not keep it.
        let lightsHandle = hardware.lighting?.handle
        let openedLights = lightsHandle.map { state.opened.contains($0) } ?? false
        let leftOver = lightsHandle != nil && lightsLeftOpen == lightsHandle
        let lightsChanged = openedLights || leftOver
        var toClose = state.opened
        if keepLights {
            toClose.removeAll { $0 == lightsHandle }
            result.lightsHandleLeftOpen = openedLights || leftOver
        } else if leftOver, let lightsHandle, !toClose.contains(lightsHandle) {
            toClose.append(lightsHandle)
        }
        for h in toClose.sorted() {
            let ex = await send("close", target: controller, command: BragiPacket.closeCommand(handle: h), frames: &frames)
            if !ex.isOK { notes.append("closing handle \(h) was answered with \(ex.status == ControllerOpStatus.noReply ? "nothing" : "status \(ex.status)")") }
        }

        // 4. hardware mode, once more if it is refused (not at all when nothing was changed and it is the controller's own)
        if state.isChanged || mode0 != mode.hardware {
            var setBack = await send("set mode", target: controller,
                                     command: BragiPacket.setCommand(property: mode.property, value: mode.hardware), frames: &frames)
            if !setBack.isOK {
                setBack = await send("set mode (again)", target: controller,
                                     command: BragiPacket.setCommand(property: mode.property, value: mode.hardware), frames: &frames)
            }
            if !setBack.isOK { notes.append("hardware mode was not accepted (status \(setBack.status))") }
        }

        // 5. read back
        let mode1 = await getMode(mode, controller, &frames)
        var readBack: [String] = []
        let modeOK = mode1 == mode.hardware
        readBack.append(modeOK ? "mode: the controller's own" : "mode: \(mode1.map { "\($0)" } ?? "no answer"), expected \(mode.hardware)")
        var tableOK = true
        if wroteTable, let kt {
            let after = await readKeyTable(keyTable: kt, target: controller, frames: &frames)
            if let t = after.table, state.keyTableCopyRead == true, let copy = state.keyTableCopy {
                tableOK = t == copy
                readBack.append(tableOK ? "key table: as it was" : "key table: differs from the saved copy")
            } else {
                readBack.append("key table: could not be read back")
            }
        }
        if keepLights {
            readBack.append(result.lightsHandleLeftOpen ? "lights handle left open" : "no lights handle was open")
        } else if leftOver {
            readBack.append("lights handle closed (left open before)")
        }
        result.ok = modeOK && tableOK
        result.readBack = readBack.joined(separator: "; ")
        if !result.ok {
            notes.append("The controller could not be confirmed back. Switch it off and on to reset the lights; the key table needs iCUE if it stays changed. GDHub tries again when the controller is next on.")
        }
        if lightsChanged, !keepLights { notes.append("The lights show the controller's own rainbow until Profile is pressed once round (3 presses).") }
        result.note = notes.joined(separator: "; ")
        result.frames = frames
        return result
    }

    private func getMode(_ mode: HardwareDescription.Mode, _ target: UInt8, _ frames: inout [ControllerFrame]) async -> UInt32? {
        let ex = await send("get mode", target: target, command: BragiPacket.getCommand(property: mode.property), frames: &frames)
        return ex.isOK ? ex.reply?.value : nil
    }

    // MARK: Triggers

    /// The controller became active or inactive. Going off and on while changed is a power cycle: restore, unless the owner
    /// suspended that (its own power step). A failed restore is tried again at the next active controller.
    private func controlActiveChanged(_ active: Bool) {
        controlActiveChangedBody(active)
        onControlActiveChanged?(active)
    }

    private func controlActiveChangedBody(_ active: Bool) {
        if !active {
            if state.isChanged { wasInactiveWhileChanged = true }
            lightsLeftOpen = nil            // a switched-off controller forgets its handles
            return
        }
        refreshFile()
        let cycled = wasInactiveWhileChanged
        wasInactiveWhileChanged = false
        let ownersCycle = lease?.powerCycleSuspended == true || lease?.powerStepEndedWhileOff == true
        lease?.powerStepEndedWhileOff = false
        guard state.isChanged else { return }
        if ownersCycle {
            Self.log.notice("takeover: the controller came back from the owner's power step; not restoring")
            return
        }
        restoreIfOwed(reason: cycled ? .powerCycle : (lease == nil ? .launch : .retry))
    }

    /// Starts a restore (without waiting) when something is owed and the controller is active.
    /// `completion` (on the actor) is called when that restore is over, or at once when nothing was started.
    private func restoreIfOwed(reason: ControllerRestoreReason, completion: (@ControlActor () -> Void)? = nil) {
        refreshFile()
        guard state.isChanged, !externallyChanged, control.isActive else { completion?(); return }
        spawn {
            _ = await self.restore(reason: reason)
            completion?()
        }
    }

    /// The Mac is about to sleep: a best-effort restore. The engine posts this to the actor from the power notification, so it
    /// starts at once and in order with everything else posted. `completion` tells the caller (which waits a short, fixed time for
    /// it) that the restore is over.
    func macWillSleep(completion: (@ControlActor () -> Void)? = nil) {
        restoreIfOwed(reason: .macSleep, completion: completion)
    }

    /// The Mac woke: restore when something is still owed and the controller is active (otherwise the next active controller
    /// does it).
    func macDidWake() {
        restoreIfOwed(reason: .macWake)
    }

    /// The Controller menu item: gives the controller back its own settings, from this copy's state or from the file's copy.
    /// `completion` (on the actor) says whether the controller was confirmed back; false at once when another copy holds it.
    func giveBack(completion: (@ControlActor (Bool) -> Void)? = nil) {
        refreshFile()
        guard !externallyChanged else { completion?(false); return }
        spawn {
            let r = await self.restore(reason: .menu)
            completion?(r.ok)
        }
    }

    /// Cmd-Q: true when a restore must run before the app ends (changed, and the controller can be reached).
    var needsRestoreBeforeQuit: Bool {
        refreshFile()
        return state.isChanged && !externallyChanged && control.isActive && control.channelLinked
    }

    fileprivate func setPowerCycleSuspended(_ on: Bool, for l: ControllerLease) {
        guard lease === l else { return }
        l.powerCycleSuspended = on
        // The run hears that the controller is back before this channel does (both follow the device's status, this channel a
        // main-queue turn later), so the run's power step can end while the controller is still off here. The "active" that
        // follows is the end of the owner's own power cycle, not a reason to restore (H6's first run, 2026-11-29).
        l.powerStepEndedWhileOff = !on && !control.isActive
        if on { wasInactiveWhileChanged = false }
    }
}

/// One owner's hold on the controller: consent, the key-table copy, quiet and the keep-alive are per lease. It lives on the
/// control's actor; the owner (Developer mode, on the main actor) reaches it with `await`, in the order it sends.
@ControlActor
final class ControllerLease {
    let owner: String
    fileprivate let startedAt: TimeInterval
    private weak var takeover: ControllerTakeover?
    private(set) var hasConsent = false
    private(set) var isEnded = false
    fileprivate var quiet = false
    fileprivate var heartbeatOn = true
    fileprivate var powerCycleSuspended = false
    /// The owner's power step ended while the control channel still had the controller off: the next "active" is that cycle's.
    fileprivate var powerStepEndedWhileOff = false
    /// The byte each changed key has been given so far (`toApp` or `keep`); the table written is the read copy with these bytes.
    fileprivate var keyBytes: [String: UInt8] = [:]
    /// `lightRewrite`: how often the last colours are sent again (seconds), nil = off; the colours the last accepted `lights` wrote;
    /// the sends and the refusals so far (and how many of them an op result has already told).
    /// The lease of the controller-hold (owner "profiles"): the sleep preset and the status treat it as a change that is meant to stay.
    var isHold: Bool { owner == ControllerLease.holdOwner }
    nonisolated static let holdOwner = "profiles"
    /// The next `lights` opens the lighting handle afresh (the hold set up again after a lapse).
    fileprivate var lightsNeedReopen = false
    /// The hold set up again after the controller lapsed out of software mode: the next colour write opens its handle again, and
    /// the rewrite starts over.
    func prepareForSetUpAgain() { lightsNeedReopen = true; lightRewriteEvery = nil }
    fileprivate var lightRewriteEvery: Double?
    fileprivate var lastLights: [LEDColor]?
    fileprivate(set) var lightRewritesSent = 0
    fileprivate(set) var lightRewritesRefused = 0
    fileprivate var reportedRewritesSent = 0
    fileprivate var reportedRewritesRefused = 0
    /// Called when the controller was given back for a reason other than the owner's own request (a power cycle, the Mac's
    /// sleep, the menu item, Cmd-Q): the run ends itself. The lease is over by then. Called on the actor, so the owner hands it
    /// to its own thread; `ControllerTakeover.begin` takes it as an argument for an owner that is not on the actor.
    var onRestoredEarly: (@Sendable (ControllerRestoreReason, ControllerRestoreResult) -> Void)?

    fileprivate init(owner: String, takeover: ControllerTakeover, startedAt: TimeInterval) {
        self.owner = owner; self.takeover = takeover; self.startedAt = startedAt
    }

    /// The owner said yes in the app: writes are allowed from now on (never before).
    func grantConsent() { hasConsent = true }

    /// The key table as the first read of this lease saw it, when that reading was accepted; nil before a read and after a
    /// reading that was not accepted (the table is never written then).
    var keyTableCopy: [UInt8]? { takeover?.state.keyTableCopy }
    /// True when the first read was accepted (the copy exists); false when it was not (no copy); nil before a read.
    var keyTableCopyWasRead: Bool? { takeover?.state.keyTableCopyRead }
    /// What the controller has changed, as the guard knows it.
    var isChanged: Bool { takeover?.state.isChanged ?? false }

    func perform(_ op: ControllerOp) async -> ControllerOpResult {
        guard let takeover else {
            return ControllerOpResult(op: op.name, sent: "", status: ControllerOpStatus.leaseEnded, tMs: 0)
        }
        return await takeover.perform(op, for: self)
    }

    /// The converging restore, at the owner's request. The lease goes on afterwards.
    func restore(reason: ControllerRestoreReason = .requested, keepLights: Bool = false) async -> ControllerRestoreResult {
        guard let takeover else {
            return ControllerRestoreResult(ok: false, readBack: "", note: "the run no longer holds the controller", reason: reason)
        }
        return await takeover.restore(reason: reason, keepLights: keepLights)
    }

    /// While on, the controller going off and on is not a reason to restore (the owner's own power step). Turning it off
    /// leaves nothing queued.
    func suspendPowerCycleRestore(_ on: Bool) { takeover?.setPowerCycleSuspended(on, for: self) }

    /// Gives the lease up. A controller that is still changed is restored.
    func end() { takeover?.end(self) }

    fileprivate func markEnded() { isEnded = true; powerCycleSuspended = false; powerStepEndedWhileOff = false }

    /// After a good restore: the keep-alive and the changed keys start from nothing again.
    fileprivate func afterRestore() { heartbeatOn = true; keyBytes = [:]; lightRewriteEvery = nil; lastLights = nil }
}
