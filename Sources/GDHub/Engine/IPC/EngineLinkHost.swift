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
    /// `completion(ok, detail)` once the setting is stored and, turning it off, the controller is given back.
    func setHold(_ on: Bool, completion: @escaping @Sendable (Bool, String?) -> Void)
}

extension ControllerCommanding {
    /// A commander that has no hold (a test's) refuses.
    func setHold(_ on: Bool, completion: @escaping @Sendable (Bool, String?) -> Void) { completion(false, "this engine has no controller hold") }
}

/// What the engine does for Developer mode's keys-and-mouse test (`EngineCommand.postTestInput`). `OutputPoster` is the real one.
protocol InputTesting: AnyObject, Sendable {
    /// nil: accepted, and `completion(ok, detail)` follows once the test has run (or stopped). Else the refusal in words, and no completion.
    func runTestInput(completion: @escaping (Bool, String?) -> Void) -> String?
    /// `EngineCommand.postTestKeys` and `.postTestWheel`: the same, for the position keys and for the wheel.
    func runTestKeys(completion: @escaping (Bool, String?) -> Void) -> String?
    func runTestWheel(completion: @escaping (Bool, String?) -> Void) -> String?
    /// `EngineCommand.holdTestKey`: holds F18 for `seconds`, then lets go. nil: the key is down; else the refusal in words.
    func holdTestKey(seconds: Double) -> String?
}

extension InputTesting {
    func runTestKeys(completion: @escaping (Bool, String?) -> Void) -> String? { "this engine does not type test keys" }
    func runTestWheel(completion: @escaping (Bool, String?) -> Void) -> String? { "this engine does not turn a test wheel" }
    func holdTestKey(seconds: Double) -> String? { "this engine does not hold a test key" }
}

extension OutputPoster: InputTesting {}

/// What the engine does with the app's "Developer run" level (`EngineCommand.setDeveloperRun`): held for the connection like the editing level.
/// `EditingLevel` (with its own key) is the real one.
protocol DeveloperRunSetting: AnyObject, Sendable {
    func setEditing(_ on: Bool, context: EngineCallContext)
}

/// What the engine does with the app's "editing" level (docs/plans/app-profiles-plan.md, P5): it is held for the connection in `context` and
/// ends with it. `EditingLevel` is the real one.
protocol EditingLevelSetting: AnyObject, Sendable {
    func setEditing(_ on: Bool, context: EngineCallContext)
}

/// What the engine does when the app asks for a profile (`EngineCommand.selectProfile`). `ProfileSwitcher` is the real one.
protocol ProfileSelecting: AnyObject, Sendable {
    /// nil = taken (the switch itself follows on the switcher's queue); else the refusal in words.
    func selectProfile(id: String) -> String?
}

/// What the engine does for a Developer check's probe of the key silence (`EngineCommand.keyMuteProbe`): the probe belongs to the connection in `context`
/// and is cleared when that ends. `EngineKeyMuteProbe` is the real one.
protocol KeyMuteProbing: AnyObject, Sendable {
    /// `controls` empty clears. The reply: ok with a note in words, or the refusal in words.
    func keyMuteProbe(device: String, controls: [String], context: EngineCallContext) -> EngineReply
}

/// What the engine does for a PlayStation pad trial (`EngineCommand.padTrial`, docs/plans/ps-pad-identity-plan.md, D4): the trial belongs to the
/// connection in `context` and is undone when that ends. `PadTrialController` is the real one.
protocol PadTrialing: AnyObject, Sendable {
    /// `reply` is called once, from any thread: ok with the published identity, or the refusal in words.
    func padTrial(identity: String?, pattern: PadTrialPattern, context: EngineCallContext, reply: @escaping (EngineReply) -> Void)
}

/// What the engine does for a listening row's read-only interface lease (`EngineCommand.releaseInterface`, `.takeInterfaceBack`). The lease
/// belongs to the connection in `context` and ends with it. It touches no controller: it is not `ControllerLeasing`.
protocol InterfaceLeasing: AnyObject, Sendable {
    /// `reply` is called once, from any thread, after the engine's reader has destroyed the interface (ok), or with the refusal in words.
    func releaseInterface(device: String, interface: Int, context: EngineCallContext, reply: @escaping (EngineReply) -> Void)
    /// The row is over: the interface is taken back (the reader opens it again under its retry rule). `reply` once.
    func takeInterfaceBack(device: String, interface: Int, context: EngineCallContext, reply: @escaping (EngineReply) -> Void)
}

/// What the engine does for the input mirror (`EngineCommand.subscribeInput`, `.unsubscribeInput`; docs/plans/omega-plan.md V3-Q5): the subscription belongs to
/// the connection in `context` and ends with it. It is a read, for any peer. `EngineInputMirrors` is the real one.
protocol InputMirrorServing: AnyObject, Sendable {
    /// `reply` is called once, from any thread, when the subscription is in place (ok), or with the refusal in words.
    func subscribe(device: String, context: EngineCallContext, reply: @escaping (EngineReply) -> Void)
    /// `reply` once; ok also when this connection had no subscription.
    func unsubscribe(device: String, context: EngineCallContext, reply: @escaping (EngineReply) -> Void)
    /// The zones-only subscription (`EngineCommand.subscribeZones`, O7h): the TrackPad Shifters' entries and nothing else. Same rules.
    func subscribeZones(device: String, context: EngineCallContext, reply: @escaping (EngineReply) -> Void)
    func unsubscribeZones(device: String, context: EngineCallContext, reply: @escaping (EngineReply) -> Void)
}

/// What the engine does with Developer mode's test profiles (`EngineCommand.setTestProfiles`): the set is held for the connection in `context` and
/// ends with it. `EngineProfiles` is the real one.
protocol TestProfileSetting: AnyObject, Sendable {
    /// nil = done; else the refusal in words.
    func setTestProfiles(on: Bool, app: String?, context: EngineCallContext) -> String?
}

/// What the engine's controller side does for Developer mode's lease (controller-in-engine-plan, C3b). Like `ControllerCommanding`: each
/// method returns at once, the work runs on `ControlActor` in the order of the calls (the router's order for one connection), and the
/// completion follows from there. The lease belongs to the connection in `context` (`context.scope`): when that ends, the lease ends with
/// a restore, and a command from another connection finds no lease.
protocol ControllerLeasing: AnyObject, Sendable {
    /// nil = granted; else the refusal in words.
    func leaseBegin(owner: String, context: EngineCallContext, completion: @escaping @Sendable (String?) -> Void)
    /// nil = done; else why not (this connection holds no lease).
    func leaseConsent(context: EngineCallContext, completion: @escaping @Sendable (String?) -> Void)
    func leaseOp(_ op: ControllerOp, context: EngineCallContext, completion: @escaping @Sendable (EngineLeaseResult) -> Void)
    func leaseRestore(context: EngineCallContext, completion: @escaping @Sendable (EngineLeaseResult) -> Void)
    func leasePowerStepSuspend(_ on: Bool, context: EngineCallContext, completion: @escaping @Sendable (String?) -> Void)
    func leaseEnd(context: EngineCallContext, completion: @escaping @Sendable (String?) -> Void)
}

/// The engine's handler: it answers the read of the controller status, runs the controller commands through `commands` and the lease
/// through `leases`, and refuses them when the engine holds no control channel (a `--engine-foreground` run).
final class EngineControllerHandler: EngineCommandHandler {
    private let status: () -> EngineControllerStatus
    private let commands: ControllerCommanding?
    private let leases: ControllerLeasing?
    private let editing: EditingLevelSetting?
    private let developerRun: DeveloperRunSetting?
    private let input: InputTesting?
    private let testProfiles: TestProfileSetting?
    private let selecting: ProfileSelecting?
    /// Another controller's switcher, by its `DeviceRegistry` id (`EngineCommand.selectDeviceProfile`).
    private let deviceSelecting: [String: ProfileSelecting]
    private let padTrials: PadTrialing?
    private let interfaces: InterfaceLeasing?
    private let keyProbes: KeyMuteProbing?
    private let mirrors: InputMirrorServing?

    init(status: @escaping () -> EngineControllerStatus, commands: ControllerCommanding? = nil, leases: ControllerLeasing? = nil,
         editing: EditingLevelSetting? = nil, input: InputTesting? = nil, testProfiles: TestProfileSetting? = nil,
         selecting: ProfileSelecting? = nil, padTrials: PadTrialing? = nil, interfaces: InterfaceLeasing? = nil,
         inputMirrors: InputMirrorServing? = nil,
         deviceSelecting: [String: ProfileSelecting] = [:], developerRun: DeveloperRunSetting? = nil, keyProbes: KeyMuteProbing? = nil) {
        self.developerRun = developerRun
        self.mirrors = inputMirrors
        self.keyProbes = keyProbes
        self.deviceSelecting = deviceSelecting
        self.padTrials = padTrials
        self.interfaces = interfaces
        self.status = status
        self.commands = commands
        self.leases = leases
        self.editing = editing
        self.input = input
        self.testProfiles = testProfiles
        self.selecting = selecting
    }

    func read(_ command: EngineCommand, context: EngineCallContext, reply: @escaping (EngineReply) -> Void) {
        switch command {
        case .readStatus:
            reply(EngineReply(ok: true, status: status()))
        case .refreshProfile:
            guard let commands else { return reply(.failure("the engine does not hold the controller")) }
            commands.refreshProfileSoon()
            reply(EngineReply(ok: true))
        case .setEditing(let on):
            guard let editing else { return reply(.failure("this engine does not switch profiles")) }
            editing.setEditing(on, context: context)
            reply(EngineReply(ok: true))
        case .setDeveloperRun(let on):
            guard let developerRun else { return reply(.failure("this engine does not keep a Developer run level")) }
            developerRun.setEditing(on, context: context)
            reply(EngineReply(ok: true))
        case .setTestProfiles(let on, let app):
            guard let testProfiles else { return reply(.failure("this engine does not switch profiles")) }
            reply(Self.answer(testProfiles.setTestProfiles(on: on, app: app, context: context)))
        case .selectProfile(let id):
            guard let selecting else { return reply(.failure("this engine does not switch profiles")) }
            reply(Self.answer(selecting.selectProfile(id: id)))
        case .keyMuteProbe(let device, let controls):
            guard let keyProbes else { return reply(.failure("this engine has no key silence to check")) }
            reply(keyProbes.keyMuteProbe(device: device, controls: controls, context: context))
        case .selectDeviceProfile(let device, let id):
            guard let selector = deviceSelecting[device] else { return reply(.failure("this engine does not switch the profiles of \(device)")) }
            reply(Self.answer(selector.selectProfile(id: id)))
        case .padTrial(let identity, let pattern):
            guard let padTrials else { return reply(.failure("this engine has no pad trial")) }
            padTrials.padTrial(identity: identity, pattern: pattern, context: context, reply: reply)
        case .releaseInterface(let device, let interface):
            guard let interfaces else { return reply(.failure("this engine does not read an interface that could be released")) }
            interfaces.releaseInterface(device: device, interface: interface, context: context, reply: reply)
        case .takeInterfaceBack(let device, let interface):
            guard let interfaces else { return reply(.failure("this engine does not read an interface that could be released")) }
            interfaces.takeInterfaceBack(device: device, interface: interface, context: context, reply: reply)
        case .subscribeInput(let device):
            guard let mirrors else { return reply(.failure("this engine does not read a controller's input for the app")) }
            mirrors.subscribe(device: device, context: context, reply: reply)
        case .unsubscribeInput(let device):
            guard let mirrors else { return reply(EngineReply(ok: true)) }
            mirrors.unsubscribe(device: device, context: context, reply: reply)
        case .subscribeZones(let device):
            guard let mirrors else { return reply(.failure("this engine does not read a controller's input for the app")) }
            mirrors.subscribeZones(device: device, context: context, reply: reply)
        case .unsubscribeZones(let device):
            guard let mirrors else { return reply(EngineReply(ok: true)) }
            mirrors.unsubscribeZones(device: device, context: context, reply: reply)
        case .holdTestKey(let seconds):
            guard let input else { return reply(.failure("this engine does not send keys or mouse")) }
            reply(Self.answer(input.holdTestKey(seconds: seconds)))
        case .leaseBegin(let owner):
            guard let leases else { return reply(.failure("the engine does not hold the controller")) }
            leases.leaseBegin(owner: owner, context: context) { refusal in reply(Self.answer(refusal)) }
        case .leaseConsent:
            guard let leases else { return reply(.failure("the engine does not hold the controller")) }
            leases.leaseConsent(context: context) { why in reply(Self.answer(why)) }
        case .leasePowerStepSuspend(let on):
            guard let leases else { return reply(.failure("the engine does not hold the controller")) }
            leases.leasePowerStepSuspend(on, context: context) { why in reply(Self.answer(why)) }
        case .leaseEnd:
            guard let leases else { return reply(.failure("the engine does not hold the controller")) }
            leases.leaseEnd(context: context) { why in reply(Self.answer(why)) }
        default:
            reply(.failure("unsupported command"))
        }
    }

    private static func answer(_ refusal: String?) -> EngineReply {
        refusal.map { .failure($0) } ?? EngineReply(ok: true)
    }

    func begin(_ operation: EngineOperation, context: EngineCallContext,
               finished: @escaping (EngineOperationOutcome) -> Void) -> EngineOperationStart {
        if case .leaseOp(_, let op)? = operation.command {
            guard let leases else { return .refused("the engine does not hold the controller") }
            leases.leaseOp(op, context: context) { r in finished(EngineOperationOutcome(ok: true, detail: nil, result: r)) }
            return .accepted
        }
        if case .postTestInput? = operation.command {
            guard let input else { return .refused("this engine does not send keys or mouse") }
            if let refusal = input.runTestInput(completion: { ok, detail in finished(EngineOperationOutcome(ok: ok, detail: detail)) }) {
                return .refused(refusal)
            }
            return .accepted
        }
        if case .postTestKeys? = operation.command {
            guard let input else { return .refused("this engine does not send keys or mouse") }
            if let refusal = input.runTestKeys(completion: { ok, detail in finished(EngineOperationOutcome(ok: ok, detail: detail)) }) {
                return .refused(refusal)
            }
            return .accepted
        }
        if case .postTestWheel? = operation.command {
            guard let input else { return .refused("this engine does not send keys or mouse") }
            if let refusal = input.runTestWheel(completion: { ok, detail in finished(EngineOperationOutcome(ok: ok, detail: detail)) }) {
                return .refused(refusal)
            }
            return .accepted
        }
        if case .leaseRestore? = operation.command {
            guard let leases else { return .refused("the engine does not hold the controller") }
            leases.leaseRestore(context: context) { r in finished(EngineOperationOutcome(ok: true, detail: nil, result: r)) }
            return .accepted
        }
        guard let commands else { return .refused("the engine does not hold the controller") }
        switch operation.command {
        case .applySleep(_, let setting):
            commands.applySleep(setting) { ok, detail in finished(EngineOperationOutcome(ok: ok, detail: detail)) }
            return .accepted
        case .giveBack:
            commands.giveBack { ok, detail in finished(EngineOperationOutcome(ok: ok, detail: detail)) }
            return .accepted
        case .holdSetting(_, let on):
            commands.setHold(on) { ok, detail in finished(EngineOperationOutcome(ok: ok, detail: detail)) }
            return .accepted
        default:
            return .refused("unsupported operation")
        }
    }
}
