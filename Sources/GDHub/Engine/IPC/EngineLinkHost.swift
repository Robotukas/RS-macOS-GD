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
        host?.sessionClosed()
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
        open.update { $0 += 1 }
        onConnectionsChanged?()
        return EngineLinkSession(router: router, host: self)
    }

    fileprivate func sessionClosed() {
        open.update { $0 = max(0, $0 - 1) }
        onConnectionsChanged?()
    }
}

/// The engine's handler in C2: it answers the read of its status, and refuses every operation (the engine holds no control
/// channel yet, and the app stays the only sender).
final class EngineControllerHandler: EngineCommandHandler {
    private let status: () -> EngineControllerStatus

    init(status: @escaping () -> EngineControllerStatus) { self.status = status }

    func read(_ command: EngineCommand, context: EngineCallContext, reply: @escaping (EngineReply) -> Void) {
        switch command {
        case .readStatus: reply(EngineReply(ok: true, status: status()))
        default: reply(.failure("unsupported command"))
        }
    }

    func begin(_ operation: EngineOperation, context: EngineCallContext,
               finished: @escaping (EngineOperationOutcome) -> Void) -> EngineOperationStart {
        .refused("the engine does not change the controller yet")
    }
}
