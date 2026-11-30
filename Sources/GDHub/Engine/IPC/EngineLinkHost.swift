import Foundation

/// One connection as the host tracks it. The XPC glue (`EngineXPCListener`) and the in-process fake of the tests both drive it
/// the same way: `receive` for each message, `close` when the connection ends.
final class EngineLinkSession: @unchecked Sendable {
    let router: EngineRouter
    private weak var host: EngineLinkHost?
    private let closed = Once()

    fileprivate init(router: EngineRouter, host: EngineLinkHost) {
        self.router = router
        self.host = host
    }

    /// Any thread.
    func receive(_ payload: Data, reply: @escaping (Data) -> Void) { router.receive(payload, reply: reply) }

    /// Any thread; safe to call more than once (an interruption and an invalidation may both arrive).
    func close() {
        guard closed.claim() else { return }
        router.connectionEnded()
        host?.sessionClosed(self)
    }
}

/// The engine's end of the link without any XPC in it: one router per connection, all on one serial queue, and a count of the
/// open connections for the status file. `EngineXPCListener` feeds it from NSXPC; the tests feed it directly.
final class EngineLinkHost: @unchecked Sendable {
    let instance: EngineInstanceID
    private let handler: EngineCommandHandler
    private let policy: EnginePeerPolicy
    private let clock: IPCClock
    private let queue: DispatchQueue
    private let open = Locked(0)
    private let sessions = Locked<[ObjectIdentifier: EngineLinkSession]>([:])
    /// Called (on any thread) when the number of open connections changed.
    var onConnectionsChanged: (() -> Void)?

    /// - Parameter queue: serial; every command of every connection runs on it. Not `vhidQueue`.
    init(instance: EngineInstanceID = .current(), handler: EngineCommandHandler, policy: EnginePeerPolicy = .standard,
         clock: IPCClock = SystemIPCClock(),
         queue: DispatchQueue = DispatchQueue(label: "com.interlinked.gdhub.ipc", qos: .userInitiated)) {
        self.instance = instance
        self.handler = handler
        self.policy = policy
        self.clock = clock
        self.queue = queue
    }

    var connectionCount: Int { open.get() }

    /// A connection was accepted. `emit` sends an encoded event to its peer.
    func openSession(peer: EnginePeer, emit: @escaping (Data) -> Void) -> EngineLinkSession {
        let router = EngineRouter(peer: peer, policy: policy, instance: instance, handler: handler, clock: clock, queue: queue,
                                  emit: emit)
        let session = EngineLinkSession(router: router, host: self)
        open.update { $0 += 1 }
        sessions.update { $0[ObjectIdentifier(session)] = session }
        onConnectionsChanged?()
        return session
    }

    fileprivate func sessionClosed(_ session: EngineLinkSession) {
        sessions.update { _ = $0.removeValue(forKey: ObjectIdentifier(session)) }
        open.update { $0 = max(0, $0 - 1) }
        onConnectionsChanged?()
    }

    /// Any thread: sends `event` to every open connection (each on its router's queue, in the order of the calls).
    func broadcast(_ event: EngineEvent) {
        let all = sessions.get().values
        for s in all { s.router.push(event) }
    }
}

/// What the engine's controller side does for the link's commands (controller-in-engine-plan, C3a). Every method may be called
/// from the router's queue and returns at once; the work runs on `ControlActor`, in the order of the calls, and `completion`
/// follows from there. `EngineControllerHost` is the real one; the tests use a fake.
protocol ControllerCommanding: AnyObject, Sendable {
    /// `completion(ok, detail)` once the sleep preset is applied (or refused).
    func applySleep(_ setting: SleepSetting, completion: @escaping @Sendable (Bool, String?) -> Void)
    /// `completion(ok, detail)` once the controller is confirmed back (or not).
    func giveBack(completion: @escaping @Sendable (Bool, String?) -> Void)
    func refreshProfileSoon()
}

/// The engine's handler: it answers the read of the controller status, runs the controller commands through `commands`, and
/// refuses them when the engine holds no control channel (a `--engine-foreground` run).
final class EngineControllerHandler: EngineCommandHandler {
    private let status: () -> EngineControllerStatus
    private let commands: ControllerCommanding?

    init(status: @escaping () -> EngineControllerStatus, commands: ControllerCommanding? = nil) {
        self.status = status
        self.commands = commands
    }

    func read(_ command: EngineCommand, context: EngineCallContext, reply: @escaping (EngineReply) -> Void) {
        switch command {
        case .readStatus:
            reply(EngineReply(ok: true, status: status()))
        case .refreshProfile:
            guard let commands else { return reply(.failure("the engine does not hold the controller")) }
            commands.refreshProfileSoon()
            reply(EngineReply(ok: true))
        default:
            reply(.failure("unsupported command"))
        }
    }

    func begin(_ operation: EngineOperation, context: EngineCallContext,
               finished: @escaping (EngineOperationOutcome) -> Void) -> EngineOperationStart {
        guard let commands else { return .refused("the engine does not hold the controller") }
        switch operation.command {
        case .applySleep(_, let setting):
            commands.applySleep(setting) { ok, detail in finished(EngineOperationOutcome(ok: ok, detail: detail)) }
            return .accepted
        case .giveBack:
            commands.giveBack { ok, detail in finished(EngineOperationOutcome(ok: ok, detail: detail)) }
            return .accepted
        default:
            return .refused("unsupported operation")
        }
    }
}
