import Foundation
import os

/// Developer mode's controller lease in engine mode (controller-in-engine-plan, C3b): the lease lives in the engine, held for this app's
/// link connection, and every call of the run is a command on the link. The engine runs them on its `ControlActor` in the order they
/// arrive; `DevSession` sends the next only after the answer to the one before (its lease chain), so consent, a step's ops, the restore
/// and the end reach the controller in the order the run core emitted them.
///
/// Only the installed app may change the controller (`EnginePeerPolicy`); a copy run from elsewhere is refused at `leaseBegin` with words
/// the picker shows. When the engine restarts mid-run (the link's hello shows a new instance id) the run gets `restoredEarly` with the
/// reason `engineRestarted`: the lease died with the old engine, and the new one puts the controller back from the in-flight file.
final class EngineLeaseSource: DevLeaseSource, @unchecked Sendable {
    /// Operation ids of the lease start with this, so the app can tell their `operationFinished` from the sleep preset's and give-back's.
    static let opPrefix = "lease-"
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "engine")

    private let link: EngineLink
    private let clock: IPCClock
    private let makeOpID: @Sendable () -> String
    private struct State {
        var hello: EngineHello?
        var current: EngineDeveloperLease?
    }
    private let state = Locked(State())

    init(link: EngineLink, clock: IPCClock = SystemIPCClock(),
         makeOpID: @escaping @Sendable () -> String = { EngineLeaseSource.opPrefix + UUID().uuidString }) {
        self.link = link
        self.clock = clock
        self.makeOpID = makeOpID
    }

    var startBlock: String? {
        guard let hello = state.get().hello, !hello.mayChangeController else { return nil }
        return Self.notInstalledText
    }

    static var notInstalledText: String {
        "This copy of GDHub is not the installed app (\(GDHubID.appExecutablePath)): the engine lets only the installed app change the controller, so steps that ask the controller for something cannot run here."
    }

    func begin(owner: String, onRestoredEarly: @escaping @Sendable (ControllerRestoreReason, ControllerRestoreResult) -> Void) async -> DevLeaseGrant {
        let reply = await link.request(.leaseBegin(owner: owner))
        guard reply.ok else { return .refused(Self.refusalText(reply.error)) }
        let lease = EngineDeveloperLease(source: self, link: link, clock: clock, makeOpID: makeOpID, onRestoredEarly: onRestoredEarly)
        state.update { $0.current = lease }
        return .granted(lease)
    }

    /// The engine's refusal, in words for the owner.
    static func refusalText(_ error: String?) -> String {
        switch error {
        case nil: return "The background engine did not answer."
        case let e? where e.hasPrefix("not allowed"): return notInstalledText
        case "engine not reachable"?, "timeout"?, "connection lost"?:
            return "The background engine did not answer (\(error ?? "")), so the controller cannot be asked for anything now."
        case let e?: return e
        }
    }

    fileprivate func forget(_ lease: EngineDeveloperLease) {
        state.update { if $0.current === lease { $0.current = nil } }
    }

    // MARK: From the link (any thread)

    /// An event of the link. True when it was about a lease operation (the caller does not pass it on to the sleep and give-back path).
    @discardableResult
    func handle(_ event: EngineEvent) -> Bool {
        switch event {
        case .operationResult(let opID, let result):
            state.get().current?.resolve(opID, .result(result))
            return true
        case .operationFinished(let opID, let ok, let detail) where opID.hasPrefix(Self.opPrefix):
            // No result: the engine's deadline ran out.
            if !ok { state.get().current?.resolve(opID, .noAnswer(detail == "deadline" ? "the engine did not finish in time" : (detail ?? "no answer"))) }
            return true
        case .restoredEarly(_, let record):
            state.get().current?.endedEarly(record.restoreReason, record.result)
            return true
        default:
            return false
        }
    }

    func noteSignal(_ signal: EngineLink.Signal) {
        switch signal {
        case .connected(let hello):
            state.update { $0.hello = hello }
        case .engineRestarted:
            Self.log.notice("lease: the engine restarted; the run's lease is gone")
            state.get().current?.engineRestarted()
        case .lost:
            state.get().current?.linkLost()
        case .versionMismatch:
            break
        }
    }
}

/// The run's lease, held in the engine. Every call is a command; a result that comes later is an event (`EngineLeaseSource.handle`).
final class EngineDeveloperLease: DevControllerLeasing, @unchecked Sendable {
    enum Outcome {
        case result(EngineLeaseResult)
        /// The engine would not take the command (not the installed app, no such lease, the link has no engine).
        case refused(String)
        /// Accepted, but no result came in time.
        case noAnswer(String)
        /// The lease is over (restored early, the engine restarted).
        case gone(String)
    }

    /// The app waits this long past the engine's own deadline before it gives up on an event that never came.
    static let clientGrace: TimeInterval = 5

    private weak var source: EngineLeaseSource?
    private let link: EngineLink
    private let clock: IPCClock
    private let makeOpID: @Sendable () -> String
    private let onRestoredEarly: @Sendable (ControllerRestoreReason, ControllerRestoreResult) -> Void
    private let pending = Locked<[String: (Outcome) -> Void]>([:])
    private let over = Locked<String?>(nil)                 // why the lease is over, once it is
    private let origin: Locked<UInt64>

    fileprivate init(source: EngineLeaseSource, link: EngineLink, clock: IPCClock, makeOpID: @escaping @Sendable () -> String,
                     onRestoredEarly: @escaping @Sendable (ControllerRestoreReason, ControllerRestoreResult) -> Void) {
        self.source = source
        self.link = link
        self.clock = clock
        self.makeOpID = makeOpID
        self.onRestoredEarly = onRestoredEarly
        self.origin = Locked(LatencyMeter.nowNs())
    }

    // MARK: DevControllerLeasing

    func markRunStart(atNs: UInt64) { origin.update { $0 = atNs } }

    func grantConsent() async {
        if over.get() != nil { return }
        let reply = await link.request(.leaseConsent)
        if !reply.ok { Self.log.notice("lease: consent not taken: \(reply.error ?? "?", privacy: .public)") }
    }

    func perform(_ op: ControllerOp) async -> ControllerOpResult {
        let id = makeOpID()
        let outcome = await operation(id, .leaseOp(opID: id, op: op), deadline: EngineCommand.leaseOpDeadline)
        switch outcome {
        case .result(.op(let record)):
            return record.result(originNs: origin.get())
        case .result(.restore):
            return failure(op, ControllerOpStatus.noReply, "the engine answered with something else than this op's result")
        case .refused(let why):
            return failure(op, ControllerOpStatus.notSent, why)
        case .noAnswer(let why):
            return failure(op, ControllerOpStatus.noReply, why)
        case .gone(let why):
            return failure(op, ControllerOpStatus.leaseEnded, why)
        }
    }

    func restoreAtRunEnd() async -> ControllerRestoreResult {
        let id = makeOpID()
        let outcome = await operation(id, .leaseRestore(opID: id), deadline: EngineCommand.leaseRestoreDeadline)
        switch outcome {
        case .result(.restore(let record)): return record.result
        case .result(.op): return notRestored("the engine answered with something else than the restore's result")
        case .refused(let why): return notRestored("the engine did not take the restore: \(why)")
        case .noAnswer(let why): return notRestored(why)
        case .gone(let why): return notRestored(why)
        }
    }

    func suspendPowerCycleRestore(_ on: Bool) async {
        if over.get() != nil { return }
        let reply = await link.request(.leasePowerStepSuspend(on: on))
        if !reply.ok { Self.log.notice("lease: power step not taken: \(reply.error ?? "?", privacy: .public)") }
    }

    func end() async {
        // A lease that is over (restored early, the engine gone) has nothing to give up. A normal end tells the engine, which restores
        // whatever is still changed.
        let wasOver = over.update { why -> Bool in
            let was = why != nil
            if !was { why = "the run ended" }
            return was
        }
        source?.forget(self)
        failPending(.gone("the run ended"))
        if wasOver { return }
        let reply = await link.request(.leaseEnd)
        if !reply.ok { Self.log.notice("lease: end not taken: \(reply.error ?? "?", privacy: .public)") }
    }

    // MARK: From the link

    func resolve(_ opID: String, _ outcome: Outcome) {
        let take = pending.update { $0.removeValue(forKey: opID) }
        take?(outcome)
    }

    /// The engine gave the controller back for its own reason and ended the lease (the power cycle, the Mac's sleep, the menu).
    func endedEarly(_ reason: ControllerRestoreReason, _ result: ControllerRestoreResult) {
        let first = over.update { why -> Bool in
            guard why == nil else { return false }
            why = "the controller was given back early"
            return true
        }
        guard first else { return }
        source?.forget(self)
        failPending(.gone("the controller was given back early"))
        onRestoredEarly(reason, result)
    }

    /// The engine is not the one that held the lease: the lease died with it. The new engine restores from the in-flight file once the
    /// controller is on.
    func engineRestarted() {
        endedEarly(.engineRestarted, ControllerRestoreResult(
            ok: false, readBack: "not read back",
            note: "The background engine restarted during the run, so it could not be asked to give the controller back. The new engine puts it back when the controller is on, or use Controller > Give the controller back its own settings.",
            reason: .engineRestarted))
    }

    /// The connection broke: nothing that is waiting for the engine will be answered.
    func linkLost() { failPending(.gone("the link to the engine was lost")) }

    // MARK: Plumbing

    private static let log = Logger(subsystem: GDHubID.subsystem, category: "engine")

    private func failPending(_ outcome: Outcome) {
        let all = pending.update { p -> [(Outcome) -> Void] in
            defer { p = [:] }
            return Array(p.values)
        }
        for resolve in all { resolve(outcome) }
    }

    /// Sends an accepted-then-event command and waits for its result: the event, the engine's refusal, or the deadline (the engine's own
    /// plus a grace, in case the event is lost).
    private func operation(_ opID: String, _ command: EngineCommand, deadline: TimeInterval) async -> Outcome {
        if let why = over.get() { return .gone(why) }
        return await withCheckedContinuation { (cont: CheckedContinuation<Outcome, Never>) in
            let once = Once()
            let cancel = Locked<(() -> Void)?>(nil)
            let resolve: (Outcome) -> Void = { [pending] outcome in
                guard once.claim() else { return }
                pending.update { _ = $0.removeValue(forKey: opID) }
                cancel.get()?()
                cont.resume(returning: outcome)
            }
            pending.update { $0[opID] = resolve }
            cancel.update { $0 = clock.schedule(after: deadline + Self.clientGrace) { resolve(.noAnswer("the engine did not answer in time")) } }
            // The lease may have ended between the check above and the registration.
            if let why = over.get() { return resolve(.gone(why)) }
            // The event may beat the reply across the connection: whichever comes first decides; a refusal is only ever a reply.
            link.send(command) { reply in
                if !reply.ok { resolve(.refused(reply.error ?? "no answer")) }
            }
        }
    }

    private func failure(_ op: ControllerOp, _ status: Int, _ note: String) -> ControllerOpResult {
        let now = LatencyMeter.nowNs()
        let from = origin.get()
        return ControllerOpResult(op: op.name, sent: "", status: status, tMs: now >= from ? Int((now - from) / 1_000_000) : 0,
                                  startedAtNs: now, note: note)
    }

    private func notRestored(_ note: String) -> ControllerRestoreResult {
        ControllerRestoreResult(ok: false, readBack: "not read back", note: note, reason: .runEnd)
    }
}
