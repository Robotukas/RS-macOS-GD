import Foundation

// What Developer mode asks of the controller's lease, so one session runs on either (controller-in-engine-plan, C3b): in-app mode keeps
// the local `ControllerLease` (the takeover guard on `ControlActor` in this process), engine mode uses the lease the engine holds for
// this app's link connection (`EngineDeveloperLease`). The surface is what the local lease offered after C1b: every call is `async`, and
// DevSession sends them one after the other in one chain, so the order the run core emitted them is the order they reach the controller.

protocol DevControllerLeasing: AnyObject {
    /// The owner said yes in the app: writes are allowed from now on (never before).
    func grantConsent() async
    func perform(_ op: ControllerOp) async -> ControllerOpResult
    /// The converging restore at the run's end; the lease goes on afterwards.
    func restoreAtRunEnd() async -> ControllerRestoreResult
    /// While on, the controller going off and on is not a reason to restore (the owner's own power step).
    func suspendPowerCycleRestore(_ on: Bool) async
    /// Gives the lease up; a controller that is still changed is restored.
    func end() async
    /// The run's t0 (`LatencyMeter.nowNs`): an op's `tMs` counts from it. The local lease counts from its own start and ignores this.
    func markRunStart(atNs: UInt64)
}

extension ControllerLease: DevControllerLeasing {
    func restoreAtRunEnd() async -> ControllerRestoreResult { await restore(reason: .runEnd) }
    nonisolated func markRunStart(atNs: UInt64) {}
}

/// What a lease begins from: the local takeover, or the link to the engine.
enum DevLeaseGrant {
    case granted(DevControllerLeasing)
    /// Why not, in words the picker shows.
    case refused(String)
}

protocol DevLeaseSource: AnyObject, Sendable {
    /// Asks for the lease. `onRestoredEarly` is called (on any thread) when the controller was given back for a reason of its own and the
    /// lease is over.
    func begin(owner: String, onRestoredEarly: @escaping @Sendable (ControllerRestoreReason, ControllerRestoreResult) -> Void) async -> DevLeaseGrant
    /// Why a template that asks the controller for something cannot start from this copy, when that is already known (nil otherwise).
    var startBlock: String? { get }
}
