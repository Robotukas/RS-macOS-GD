import Foundation
import os

/// The pad shows the identity of the controller that drives it (docs/plans/ps-pad-identity-plan.md, PS5a: "the owner, 2026-12-08 12:33"). The
/// identity is data of the controller (`DeviceDescription.padIdentity`); a controller without one, or with one this build does not know, has
/// what the engine used before (the saved `vhid.pad.identity`, else `PadIdentity.default`). Nothing here names a device.
///
/// - **When the driver changes** (`driverChanged`, called by the arbiter's effects, first), the pad's wanted identity becomes the new driver's.
///   With no pad wanted (nothing published) it is only noted, and auto-publish uses it: nothing is replugged.
/// - **Churn guard.** A published pad changes identity only after the new driver has driven for 2 s (the arbiter's re-arm notion) with nothing
///   held; any press, a new driver or a pad trial restarts the wait. While it waits the pad keeps its identity and the new driver's frames go
///   to it. Quick switches back and forth therefore change nothing.
/// - **Never during a Developer pad trial** (`EngineCore.padTrialActive`): the trial's identity wins until it ends; then the driver's identity
///   applies again, after the same guard.
/// - **Nothing is saved:** the switch is `EngineCore.publishForDriver` (`persist: false`), so `vhid.pad.identity` keeps meaning "the
///   Envision's identity". A refused PlayStation pad still falls back to Xbox (`EngineCore.handlePadState`).
///
/// Confined to the engine's `vhidQueue`. Made only when more than one controller drives the pad: with the Envision alone nothing changes.
final class DriverPadIdentity {
    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "engine")
    /// How often a waiting switch looks at the pad (a press restarts the 2 s; the check is off while nothing waits).
    static let checkNs: UInt64 = 100_000_000
    /// The pad must have been quiet this long: the arbiter's re-arm time.
    static let quietNs = PadArbiter.rearmAfterNs

    private let core: EngineCore
    private let scheduler: SinkScheduler
    private let clock: () -> UInt64
    /// The identity a device declares (nil: none, or an unknown id).
    private let declared: (String) -> PadIdentity?

    private var driver: String?
    private var waiting: (device: String, identity: PadIdentity)?
    private var quietSince: UInt64 = 0
    private var wasDisturbed = false
    private var timer: SinkTimer?
    /// Identity switches this made (for the log and the tests).
    private(set) var switches = 0

    init(core: EngineCore, scheduler: SinkScheduler, clock: @escaping () -> UInt64 = VirtualPadSink.realClock,
         declared: @escaping (String) -> PadIdentity?) {
        self.core = core
        self.scheduler = scheduler
        self.clock = clock
        self.declared = declared
        core.onPadTrialEnded = { [weak self] in self?.evaluate() }
    }

    /// The identity a device's pad has: its declared one, else the engine's stored or default one.
    func identity(forDevice id: String) -> PadIdentity { declared(id) ?? core.storedIdentity }

    /// The driver changed (`nil`: nobody drives). Called by the arbiter's effects before anything else of the change runs.
    func driverChanged(from: String?, to: String?) {
        dispatchPrecondition(condition: .onQueue(core.queue))
        driver = to
        evaluate()
    }

    private func evaluate() {
        cancelWait()
        guard let device = driver else { return }             // nobody drives: the pad keeps what it has
        let wanted = identity(forDevice: device)
        guard let desired = core.sink.desiredIdentity else {
            // No pad is wanted, so nothing is replugged: auto-publish makes the driver's. (A trial that holds the pad off is waited out.)
            if core.padTrialActive { return startWait(device, wanted) }
            core.setDriverIdentity(wanted, forDevice: device)
            return
        }
        if desired == wanted, !core.padTrialActive {
            core.setDriverIdentity(wanted, forDevice: device)
            return
        }
        startWait(device, wanted)
    }

    private func startWait(_ device: String, _ identity: PadIdentity) {
        waiting = (device, identity)
        quietSince = clock()
        wasDisturbed = false
        timer = scheduler.every(Self.checkNs) { [weak self] in self?.check() }
    }

    private func cancelWait() {
        waiting = nil
        timer?.cancel(); timer = nil
    }

    private func check() {
        guard let w = waiting else { return cancelWait() }
        let now = clock()
        if core.padTrialActive || core.sink.padInUse { quietSince = now; wasDisturbed = true; return }
        if wasDisturbed { quietSince = now; wasDisturbed = false }        // the 2 s count from the first look at a quiet pad, never earlier
        guard now &- quietSince >= Self.quietNs else { return }
        cancelWait()
        core.setDriverIdentity(w.identity, forDevice: w.device)
        guard let desired = core.sink.desiredIdentity else { return }       // the pad went away meanwhile: auto-publish makes it
        if desired != w.identity {
            switches += 1
            Self.log.notice("pad: \(w.device, privacy: .public) has driven for 2 s: publishing its identity \(w.identity.id, privacy: .public) (not saved)")
            core.publishForDriver(w.identity)
        }
    }
}
