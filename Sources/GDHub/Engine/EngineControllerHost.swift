import Foundation
import os

/// Puts together the three things that make the controller "on" for the control channel: the linked receiver is active (report
/// 0x06 is arriving, `ControllerPresence`), interface 4 is present (its own HID interface, matched separately from interface 3), and
/// this engine's user is at the console. The control is told in the order the changes happened. Any thread.
final class ControllerOnGate: @unchecked Sendable {
    private let lock = NSLock()
    private var presenceActive = false
    private var interfaceFour = false
    private var console = true
    private var on = false
    private let apply: (Bool) -> Void

    /// `apply(on)` is called, under the gate's lock (so in order), each time the combined answer changes. It must not block.
    init(apply: @escaping (Bool) -> Void) { self.apply = apply }

    func setPresence(active: Bool) { change { presenceActive = active } }
    func setInterfaceFour(present: Bool) { change { interfaceFour = present } }
    func setConsole(allowed: Bool) { change { console = allowed } }

    var isOn: Bool { lock.lock(); defer { lock.unlock() }; return on }
    var consoleAllowed: Bool { lock.lock(); defer { lock.unlock() }; return console }

    private func change(_ body: () -> Void) {
        lock.lock(); defer { lock.unlock() }
        body()
        let next = presenceActive && interfaceFour && console
        guard next != on else { return }
        on = next
        apply(next)
    }
}

/// What a restore before the engine exits did.
enum EngineExitRestore: Equatable, Sendable {
    /// Nothing was changed, or the controller cannot be reached (a restore would not help; the in-flight file stays if one exists).
    case notNeeded
    case done
    /// Still running when the budget ran out; the next launch finishes it from the in-flight file.
    case timedOut
}

/// The engine's controller side (controller-in-engine-plan, C3a): the control channel and the takeover guard on `ControlActor`,
/// fed from the engine's own signals, and the one thing the app can ask of it over the link. The engine is the only sender: this
/// host's `send` is the interface-4 reader's output call, and nothing else in the engine writes to the controller.
///
/// - **On** = the linked receiver is active and interface 4 is present and this user is at the console (`ControllerOnGate`). The
///   control reads battery, sleep setting and slot when it turns on, every 60 s after, and gives the takeover its power-cycle
///   signal.
/// - **Status** goes out as `EngineControllerReadout` (what the control and the takeover show) through `statusFill`, and
///   `onChange` says "something changed" so the status file and the link events follow.
/// - **Restore triggers** the engine owns: the power cycle and launch (inside the takeover, from the "on" signal and the in-flight
///   file), Mac sleep and wake (`macWillSleep`, `macDidWake`), the menu's give-back (a link command), and the exit (`restoreBeforeExit`).
///
/// Nothing here touches the main thread, AppKit or `NSWorkspace` (`EngineIsolationTests` scans it).
final class EngineControllerHost: ControllerCommanding, @unchecked Sendable {
    let control: EnvisionProControl
    let takeover: ControllerTakeover
    /// Developer mode's lease, held for one link connection (C3b); the link's `ControllerLeasing` commands reach it.
    let leases: EngineLeaseRunner
    private let readout = Locked(EngineControllerReadout())
    private let gate: ControllerOnGate
    /// Something the status shows changed (any thread). Set before `start()`.
    var onChange: (() -> Void)?
    /// The control read the profile slot (every reading, also one that repeats the value; nil = cleared), with the time on
    /// `CLOCK_UPTIME_RAW` ns, on the control's actor. Developer mode in the app gets each one as a link event. Set before `start()`.
    var onProfileSlot: (@Sendable (Int?, UInt64) -> Void)?
    private let profileReadings = Locked(0)
    private let nowNs: @Sendable () -> UInt64

    /// - Parameters:
    ///   - send: the control's sender: one 64-byte output report on the actor. In the engine it is the interface-4 reader's.
    ///   - The rest are the takeover's and the control's own seams; the engine uses the defaults.
    init(send: @escaping @ControlActor ([UInt8]) -> Bool, lights: LightsDescription = .bundled,
         hardware: HardwareDescription = .bundled, store: ControllerInflightStore = ControllerInflightStore(),
         scheduler: ControlScheduler = .real, now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         pid: Int32 = getpid(), processStart: Double? = ProcessLiveness.startTime(),
         isProcessAlive: @escaping @Sendable (Int32, Double?) -> Bool = { ProcessLiveness.isAlive(pid: $0, processStart: $1) },
         nowNs: @escaping @Sendable () -> UInt64 = { LatencyMeter.nowNs() }) {
        let control = EnvisionProControl(lights: lights, scheduler: scheduler)
        let takeover = ControllerTakeover(control: control, hardware: hardware, store: store, scheduler: scheduler, now: now,
                                          pid: pid, processStart: processStart, isProcessAlive: isProcessAlive, nowNs: nowNs)
        self.control = control
        self.takeover = takeover
        self.nowNs = nowNs
        self.leases = EngineLeaseRunner(takeover: takeover)
        // The one console check that cannot be missed: a request is not sent while another user is at the console, whatever else
        // says the controller is on.
        let gate = ControllerOnGate { on in ControlActor.post { control.statusChanged(active: on) } }
        self.gate = gate
        control.send = { packet in gate.consoleAllowed ? send(packet) : false }
        control.setChannelLinked(false)                          // until interface 4 is present
        control.statusSink = { [weak self] status in
            guard let self else { return }
            self.readout.update { $0.apply(status) }
            // Every reading counts, a repeat of the value too: the counter moves (`ControllerStatusModel.receive`), the app is told.
            let moved = self.profileReadings.update { n -> Bool in
                let changed = n != status.profileReadings
                n = status.profileReadings
                return changed
            }
            if moved { self.onProfileSlot?(status.profileSlot, self.nowNs()) }
            self.onChange?()
        }
        takeover.statusSink = { [weak self] status in
            self?.readout.update { $0.apply(status) }
            self?.onChange?()
        }
    }

    // MARK: Signals from the engine (any thread; each returns at once)

    /// The gamepad interface's presence (`ControllerPresence.onChange`, on `vhidQueue`).
    func presenceChanged(_ status: ControllerStatus) {
        gate.setPresence(active: status == .active)
        onChange?()
    }

    /// Interface 4 appeared or went away (the reader's queue).
    func interfaceFourChanged(present: Bool) {
        control.setChannelLinked(present)
        gate.setInterfaceFour(present: present)
        onChange?()
    }

    /// This user is at the console, or is not (`ConsoleUserGate.onChange`).
    func consoleChanged(allowed: Bool) {
        gate.setConsole(allowed: allowed)
        onChange?()
    }

    /// A Bragi reply (report 0x01 of interface 4). Posted in the order the reader got them.
    func controlReply(_ bytes: [UInt8]) {
        let control = control
        ControlActor.post { _ = control.handleInputReport(bytes) }
    }

    /// The Profile button was released (`GamepadHIDReader.onProfileReleased`): the control reads the slot soon.
    func profileReleased() {
        let control = control
        ControlActor.post { control.refreshProfileSoon() }
    }

    /// The takeover looks at its in-flight file and gives back what a dead copy left (launch). Call once the wiring is done.
    func start() {
        let takeover = takeover
        ControlActor.post {
            takeover.start()
            takeover.publishStatus()
        }
    }

    /// The Mac is about to sleep: a best-effort restore. `finished` is called when it is over (at once when nothing is owed); the
    /// caller waits for it only as long as its own budget.
    func macWillSleep(finished: @escaping @Sendable () -> Void) {
        let takeover = takeover
        ControlActor.post { takeover.macWillSleep { finished() } }
    }

    /// The Mac woke: restore if something is still owed and the controller is on (otherwise the next "on" does it).
    func macDidWake() {
        let takeover = takeover
        ControlActor.post { takeover.macDidWake() }
    }

    /// The engine is about to exit (SIGTERM): give the controller back its own settings if it is changed and can be reached, waiting
    /// at most `budget` seconds. Blocks the calling thread (never the actor's, never `vhidQueue`).
    func restoreBeforeExit(budget: TimeInterval) -> EngineExitRestore {
        let done = DispatchSemaphore(value: 0)
        let outcome = Locked(EngineExitRestore.notNeeded)
        let takeover = takeover
        ControlActor.post {
            guard takeover.needsRestoreBeforeQuit else { done.signal(); return }
            Task {
                await takeover.restore(reason: .quit)
                outcome.update { $0 = .done }
                done.signal()
            }
        }
        if done.wait(timeout: .now() + budget) == .timedOut { return .timedOut }
        return outcome.get()
    }

    // MARK: Status

    /// Fills the controller parts of the engine's status report.
    func statusFill(_ r: inout EngineControllerStatus) {
        r.holdsControlChannel = true
        r.controllerOn = gate.isOn
        r.consoleUser = gate.consoleAllowed
        r.controller = readout.get()
    }

    // MARK: ControllerCommanding (the link's commands)

    func applySleep(_ setting: SleepSetting, completion: @escaping @Sendable (Bool, String?) -> Void) {
        let control = control
        ControlActor.post {
            control.apply(setting) { ok in
                completion(ok, ok ? nil : (control.lastError ?? "the sleep setting was not applied: the controller is not on, or it is changed"))
            }
        }
    }

    func giveBack(completion: @escaping @Sendable (Bool, String?) -> Void) {
        let takeover = takeover
        ControlActor.post {
            takeover.giveBack { ok in
                if ok { completion(true, nil); return }
                completion(false, takeover.externallyChanged
                    ? "another copy of GDHub holds the controller"
                    : "the controller could not be confirmed back; it is put back when it is next on")
            }
        }
    }

    func refreshProfileSoon() { profileReleased() }
}

/// The order of what the engine does on SIGTERM (bootout on every install, logout, `kickstart -k`), as one testable list
/// (controller-in-engine-plan, C3a, item 7): the controller first, because its restore needs interface 4 and the control's actor;
/// then the volume keys; then the readers, the link and the status writer; then the pad, last, and the exit.
struct EngineShutdownSequence {
    /// The restore's own budget (the plist's `ExitTimeOut` is 10 s: this, the volume keys' 1 s and the pad's teardown fit inside).
    static let controllerRestoreBudget: TimeInterval = 4

    var restoreController: (_ budget: TimeInterval) -> Void
    var clearVolumeKeys: () -> Void
    /// Interface 4, the link's listener, the status writer's last report.
    var stopEndpoints: () -> Void
    /// The gamepad reader, then the tap's INERT, then the pad and the dext connection.
    var destroyPad: () -> Void

    func run() {
        restoreController(Self.controllerRestoreBudget)
        clearVolumeKeys()
        stopEndpoints()
        destroyPad()
    }
}
