import Foundation
import os

/// The engine's end of Developer mode's controller lease (controller-in-engine-plan, C3b). One lease at a time, held for one
/// connection: the takeover guard (`ControllerTakeover.begin`) grants it, and this keeps the tie to the connection that asked.
///
/// - **Bound to the connection.** The lease is registered with `context.scope.hold`, so when the app's connection ends (quit, crash)
///   the lease ends with a restore. A normal `end` drops it.
/// - **In order.** Every method runs on `ControlActor`, called from `ControlActor.post` in the order the router handed the commands over.
/// - **An early restore** (power cycle, Mac sleep, the menu, SIGTERM) ends the lease inside the guard; this tells the owning connection
///   with `EngineEvent.restoredEarly` and forgets the tie.
///
/// Nothing here touches the main thread, AppKit or `NSWorkspace` (`EngineIsolationTests` scans it).
@ControlActor
final class EngineLeaseRunner {
    /// The key the lease is registered under in the connection's scope.
    nonisolated static let scopeKey = "controller-lease"
    nonisolated static let noLeaseText = "the run no longer holds the controller"

    private struct Held {
        let lease: ControllerLease
        let owner: ConnectionScopedState
    }

    private let takeover: ControllerTakeover
    /// The controller-hold: a run that changes the controller makes it give way first (`beginAfterHold`). nil in a test that has none.
    private let hold: ControllerHold?
    private var held: Held?
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "takeover")

    nonisolated init(takeover: ControllerTakeover, hold: ControllerHold? = nil) {
        self.takeover = takeover
        self.hold = hold
    }

    var hasLease: Bool { held != nil }

    private func lease(for scope: ConnectionScopedState) -> ControllerLease? {
        guard let h = held, h.owner === scope, !h.lease.isEnded else { return nil }
        return h.lease
    }

    /// nil = granted; else the refusal in the guard's own words.
    func begin(owner: String, context: EngineCallContext) -> String? {
        if let why = takeover.beginRefusal { return why }
        let scope = context.scope
        let push = context.push
        // The guard calls this on the actor when it gave the controller back for its own reason and ended the lease.
        let early: @Sendable (ControllerRestoreReason, ControllerRestoreResult) -> Void = { [weak self] reason, result in
            let runner = self
            ControlActor.post { runner?.leaseEndedEarly(scope: scope, reason: reason, result: result, push: push) }
        }
        guard let l = takeover.begin(owner: owner, onRestoredEarly: early) else {
            return takeover.beginRefusal ?? "The controller is not available for this run."
        }
        held = Held(lease: l, owner: scope)
        // The connection ending (the app quit or crashed) releases the lease; a late registration after it ended runs at once.
        scope.hold(Self.scopeKey) { [weak self] in
            ControlActor.post { self?.connectionEnded(scope) }
        }
        Self.log.notice("lease: begun for \(owner, privacy: .public)")
        return nil
    }

    /// `begin` for a Developer run that changes the controller: the hold (if it holds the controller) gives it back first, with a restore
    /// that is waited for, and does not set up again until the run's lease has been asked for; it sets up again when the run ends.
    func beginAfterHold(owner: String, context: EngineCallContext) async -> String? {
        guard let hold else { return begin(owner: owner, context: context) }
        await hold.yieldToDeveloper()
        let refusal = begin(owner: owner, context: context)
        hold.developerDone()
        return refusal
    }

    private func leaseEndedEarly(scope: ConnectionScopedState, reason: ControllerRestoreReason, result: ControllerRestoreResult,
                                 push: @Sendable (EngineEvent) -> Void) {
        guard let h = held, h.owner === scope else { return }
        held = nil
        scope.drop(Self.scopeKey)
        push(.restoredEarly(reason: reason.rawValue, record: EngineLeaseRestoreRecord(result)))
    }

    private func connectionEnded(_ scope: ConnectionScopedState) {
        guard let h = held, h.owner === scope else { return }
        held = nil
        Self.log.notice("lease: the connection ended; the lease ends with a restore")
        h.lease.end()
    }

    /// nil = done.
    func consent(context: EngineCallContext) -> String? {
        guard let l = lease(for: context.scope) else { return Self.noLeaseText }
        l.grantConsent()
        return nil
    }

    func suspendPowerCycleRestore(_ on: Bool, context: EngineCallContext) -> String? {
        guard let l = lease(for: context.scope) else { return Self.noLeaseText }
        l.suspendPowerCycleRestore(on)
        return nil
    }

    /// nil = done (also when there was no lease: ending twice is not an error).
    func end(context: EngineCallContext) -> String? {
        guard let h = held, h.owner === context.scope else { return nil }
        held = nil
        context.scope.drop(Self.scopeKey)
        h.lease.end()
        return nil
    }

    func perform(_ op: ControllerOp, context: EngineCallContext) async -> EngineLeaseResult {
        guard let l = lease(for: context.scope) else {
            var gone = ControllerOpResult(op: op.name, sent: "", status: ControllerOpStatus.leaseEnded, tMs: 0, note: Self.noLeaseText)
            gone.startedAtNs = LatencyMeter.nowNs()
            return .op(EngineLeaseOpRecord(gone))
        }
        return .op(EngineLeaseOpRecord(await l.perform(op)))
    }

    func restore(context: EngineCallContext) async -> EngineLeaseResult {
        guard let l = lease(for: context.scope) else {
            return .restore(EngineLeaseRestoreRecord(ControllerRestoreResult(ok: false, readBack: "", note: Self.noLeaseText, reason: .runEnd)))
        }
        return .restore(EngineLeaseRestoreRecord(await l.restore(reason: .runEnd)))
    }
}

extension EngineControllerHost: ControllerLeasing {
    func leaseBegin(owner: String, context: EngineCallContext, completion: @escaping @Sendable (String?) -> Void) {
        let leases = leases
        // A Developer run that changes the controller first has the hold give it back, and waits for that. A task per call on the actor
        // starts in the order of the posts, and the app sends its next command only after the answer to this.
        ControlActor.post { Task { completion(await leases.beginAfterHold(owner: owner, context: context)) } }
    }

    func leaseConsent(context: EngineCallContext, completion: @escaping @Sendable (String?) -> Void) {
        let leases = leases
        ControlActor.post { completion(leases.consent(context: context)) }
    }

    func leasePowerStepSuspend(_ on: Bool, context: EngineCallContext, completion: @escaping @Sendable (String?) -> Void) {
        let leases = leases
        ControlActor.post { completion(leases.suspendPowerCycleRestore(on, context: context)) }
    }

    func leaseEnd(context: EngineCallContext, completion: @escaping @Sendable (String?) -> Void) {
        let leases = leases
        ControlActor.post { completion(leases.end(context: context)) }
    }

    func leaseOp(_ op: ControllerOp, context: EngineCallContext, completion: @escaping @Sendable (EngineLeaseResult) -> Void) {
        let leases = leases
        // A task per call on the actor starts in the order of the posts; the app sends its next command only after the answer to this.
        ControlActor.post { Task { completion(await leases.perform(op, context: context)) } }
    }

    func leaseRestore(context: EngineCallContext, completion: @escaping @Sendable (EngineLeaseResult) -> Void) {
        let leases = leases
        ControlActor.post { Task { completion(await leases.restore(context: context)) } }
    }
}
