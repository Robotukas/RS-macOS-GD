import Foundation

/// What a command handler is told about the connection a command came on.
struct EngineCallContext: Sendable {
    var peer: EnginePeer
    /// What this connection holds; the handler registers a lease or a flag here (see `ConnectionScopedState`).
    var scope: ConnectionScopedState
    var mayChangeController: Bool
    /// Sends an event to this connection's peer only (the lease's early restore); not after the connection ended. Any thread.
    var push: @Sendable (EngineEvent) -> Void = { _ in }
}

/// An operation the engine was asked to run for a peer that may change the controller.
struct EngineOperation: Equatable, Sendable {
    var opID: String
    var name: String
    /// Seconds the result may take; the router reports "deadline" when it does not come.
    var deadline: TimeInterval
    /// What was asked, for the handler to carry out (nil for an operation made by hand, as the tests do).
    var command: EngineCommand? = nil
}

enum EngineOperationStart: Equatable, Sendable {
    case accepted
    case refused(String)
}

struct EngineOperationOutcome: Equatable, Sendable {
    var ok: Bool
    var detail: String?
    /// What a lease operation finished with; the router then reports `operationResult` instead of `operationFinished`.
    var result: EngineLeaseResult? = nil
}

/// What the engine does with a command. Both methods are called on the router's serial queue, in the order the commands were
/// sent, and must return quickly: a handler that has slow work hands it to its own actor in order (`ControlActor.post`
/// keeps the order) and answers from there. They never run on `vhidQueue`.
protocol EngineCommandHandler: AnyObject {
    /// A read. Answer through `reply`, once, from any thread; the router has answered "timeout" if it came after 3 s.
    func read(_ command: EngineCommand, context: EngineCallContext, reply: @escaping (EngineReply) -> Void)
    /// Starts an operation. `.accepted`: `finished` follows, once, from any thread. `.refused`: it never will.
    func begin(_ operation: EngineOperation, context: EngineCallContext,
               finished: @escaping (EngineOperationOutcome) -> Void) -> EngineOperationStart
}

/// One connection's side of the link: decodes what the peer sends and routes it. The rules (controller-in-engine-plan, C2):
/// - **Ordered.** `receive` may be called from any thread (XPC delivers on its own queues); everything then runs on `queue`,
///   one command at a time, so handlers see the commands in the order they were sent (consent before the next step's ops).
/// - **Deadlines.** A read is answered within `EngineIPC.readDeadline`. An operation is answered "accepted" at once and its
///   result is sent later as an event; if it does not finish within its own deadline the event says so.
/// - **Who may change the controller.** An operation from a peer the policy does not allow is refused before the handler
///   sees it.
/// - **Bound to the connection.** `connectionEnded()` releases whatever `scope` holds and stops reporting.
final class EngineRouter: @unchecked Sendable {
    let scope = ConnectionScopedState()
    private let peer: EnginePeer
    private let policy: EnginePeerPolicy
    private let instance: EngineInstanceID
    private let handler: EngineCommandHandler
    private let clock: IPCClock
    private let queue: DispatchQueue
    private let emit: (Data) -> Void
    // queue-confined
    private var ended = false
    private var inFlight: [String: () -> Void] = [:]          // opID -> cancels its deadline

    /// - Parameters:
    ///   - queue: serial; the engine's IPC queue (never `vhidQueue`).
    ///   - emit: sends an encoded `EngineEvent` to the peer.
    init(peer: EnginePeer, policy: EnginePeerPolicy, instance: EngineInstanceID, handler: EngineCommandHandler, clock: IPCClock,
         queue: DispatchQueue, emit: @escaping (Data) -> Void) {
        self.peer = peer
        self.policy = policy
        self.instance = instance
        self.handler = handler
        self.clock = clock
        self.queue = queue
        self.emit = emit
    }

    var mayChangeController: Bool { policy.mayChangeController(peer) }

    /// Any thread: sends an event to this connection's peer (not after the connection ended).
    func push(_ event: EngineEvent) {
        queue.async { [self] in
            guard !ended, let data = try? EngineIPC.encode(event) else { return }
            emit(data)
        }
    }

    /// Any thread. `reply` gets an encoded `EngineReply`, once.
    func receive(_ payload: Data, reply: @escaping (Data) -> Void) {
        queue.async { [self] in process(payload, reply: reply) }
    }

    /// Any thread: the connection is gone (invalidated). Releases what it held.
    func connectionEnded() {
        queue.async { [self] in
            guard !ended else { return }
            ended = true
            for cancel in inFlight.values { cancel() }
            inFlight.removeAll()
            scope.invalidate()
        }
    }

    // MARK: On `queue`

    private func answer(_ reply: @escaping (Data) -> Void, _ r: EngineReply) {
        reply((try? EngineIPC.encode(r)) ?? Data())
    }

    private func process(_ payload: Data, reply: @escaping (Data) -> Void) {
        guard !ended else { return answer(reply, .failure("connection closed")) }
        guard let command = try? EngineIPC.decode(EngineCommand.self, from: payload) else {
            return answer(reply, .failure("unsupported command"))
        }
        let context = EngineCallContext(peer: peer, scope: scope, mayChangeController: mayChangeController,
                                        push: { [weak self] event in self?.push(event) })
        switch command {
        case .hello(let version):
            guard version == EngineIPC.version else {
                return answer(reply, .failure("unsupported ipcVersion \(version)"))
            }
            answer(reply, EngineReply(ok: true, hello: EngineHello(ipcVersion: EngineIPC.version, instance: instance,
                                                                    mayChangeController: context.mayChangeController)))
        case .readStatus, .refreshProfile, .releaseInterface, .takeInterfaceBack, .subscribeInput, .unsubscribeInput, .subscribeZones, .unsubscribeZones:
            read(command, context: context, reply: reply)
        case .setEditing, .setDeveloperRun, .setTestProfiles, .selectProfile, .selectDeviceProfile, .keyMuteProbe, .holdTestKey, .padTrial:
            guard context.mayChangeController else {
                return answer(reply, .failure("not allowed: this app copy may only read the controller"))
            }
            read(command, context: context, reply: reply)
        case .controllerOp(let opID, let name, let deadlineSeconds):
            operation(EngineOperation(opID: opID, name: name,
                                      deadline: min(max(deadlineSeconds, 0.1), EngineIPC.maxOperationDeadline), command: command),
                      context: context, reply: reply)
        case .applySleep(let opID, _):
            operation(EngineOperation(opID: opID, name: "applySleep", deadline: EngineCommand.applySleepDeadline, command: command),
                      context: context, reply: reply)
        case .giveBack(let opID):
            operation(EngineOperation(opID: opID, name: "giveBack", deadline: EngineCommand.giveBackDeadline, command: command),
                      context: context, reply: reply)
        case .holdSetting(let opID, _):
            operation(EngineOperation(opID: opID, name: "holdSetting", deadline: EngineCommand.holdSettingDeadline, command: command),
                      context: context, reply: reply)
        case .postTestInput(let opID):
            operation(EngineOperation(opID: opID, name: "postTestInput", deadline: EngineCommand.postTestInputDeadline, command: command),
                      context: context, reply: reply)
        case .postTestKeys(let opID):
            operation(EngineOperation(opID: opID, name: "postTestKeys", deadline: EngineCommand.postTestInputDeadline, command: command),
                      context: context, reply: reply)
        case .postTestWheel(let opID):
            operation(EngineOperation(opID: opID, name: "postTestWheel", deadline: EngineCommand.postTestInputDeadline, command: command),
                      context: context, reply: reply)
        case .leaseOp(let opID, _):
            operation(EngineOperation(opID: opID, name: "leaseOp", deadline: EngineCommand.leaseOpDeadline, command: command),
                      context: context, reply: reply)
        case .leaseRestore(let opID):
            operation(EngineOperation(opID: opID, name: "leaseRestore", deadline: EngineCommand.leaseRestoreDeadline, command: command),
                      context: context, reply: reply)
        case .leaseBegin, .leaseConsent, .leasePowerStepSuspend, .leaseEnd:
            // Answered like a read (3 s), but only for the peer that may change the controller: a refusal is in words the picker shows.
            guard context.mayChangeController else {
                return answer(reply, .failure("not allowed: this app copy may only read the controller"))
            }
            read(command, context: context, reply: reply)
        }
    }

    private func read(_ command: EngineCommand, context: EngineCallContext, reply: @escaping (Data) -> Void) {
        let once = Once()
        let cancel = clock.schedule(after: command.replyDeadline) { [weak self] in
            self?.queue.async { if once.claim() { self?.answer(reply, .failure("timeout")) } }
        }
        handler.read(command, context: context) { [weak self] r in
            cancel()
            if once.claim() { self?.answer(reply, r) }
        }
    }

    private func operation(_ op: EngineOperation, context: EngineCallContext, reply: @escaping (Data) -> Void) {
        guard context.mayChangeController else {
            return answer(reply, .failure("not allowed: this app copy may only read the controller"))
        }
        guard !op.opID.isEmpty, inFlight[op.opID] == nil else {
            return answer(reply, .failure("operation id is empty or already running"))
        }
        let start = handler.begin(op, context: context) { [weak self] outcome in
            self?.queue.async { self?.finish(op.opID, outcome) }
        }
        switch start {
        case .refused(let why):
            answer(reply, .failure(why))
        case .accepted:
            // The deadline runs from here; `finished` may already be queued behind this turn, which is why it finds the entry.
            inFlight[op.opID] = clock.schedule(after: op.deadline) { [weak self] in
                self?.queue.async { self?.finish(op.opID, EngineOperationOutcome(ok: false, detail: "deadline")) }
            }
            answer(reply, EngineReply(ok: true, accepted: true, opID: op.opID))
        }
    }

    private func finish(_ opID: String, _ outcome: EngineOperationOutcome) {
        guard let cancel = inFlight.removeValue(forKey: opID) else { return }         // already finished, or the connection ended
        cancel()
        let event: EngineEvent = outcome.result.map { .operationResult(opID: opID, result: $0) }
            ?? .operationFinished(opID: opID, ok: outcome.ok, detail: outcome.detail)
        guard !ended, let data = try? EngineIPC.encode(event) else { return }
        emit(data)
    }
}
