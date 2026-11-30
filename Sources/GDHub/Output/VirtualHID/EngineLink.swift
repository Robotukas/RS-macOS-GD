import Foundation
import os

/// One way of reaching the engine: a connection that can send a message and get a reply, receives events, and says when the
/// engine's process went away (`onInterrupted`: the connection stays usable, launchd starts a new engine) or the connection
/// is dead (`onInvalidated`: make a new one). The real one is `XPCEngineTransport`; the tests use an in-process fake, so the
/// link's logic runs without a Mach service. Callbacks may come from any thread.
protocol EngineTransport: AnyObject, Sendable {
    var onEvent: ((Data) -> Void)? { get set }
    var onInterrupted: (() -> Void)? { get set }
    var onInvalidated: (() -> Void)? { get set }
    func resume()
    /// `reply` gets the reply bytes, or nil when the message could not be delivered.
    func send(_ payload: Data, reply: @escaping (Data?) -> Void)
    func invalidate()
}

/// The app's end of the link: connects to the engine at launch (engine mode only), says hello, keeps the connection alive with
/// back-off, and tells the app when the engine it talks to is a new one (controller-in-engine-plan, C2).
///
/// - **Hello** carries the engine's instance id. The link remembers the last one it saw, across reconnects; a different one
///   after a reconnect is `Signal.engineRestarted`, and whatever the app had asked the old engine to hold (a lease, an
///   "editing" level) is gone and must be asked again or given up.
/// - **Interruption** (the engine process died; launchd restarts it on demand): the connection object stays, hello is sent
///   again after 1 s.
/// - **Invalidation** (no such service yet, a bootout, the engine refused the connection): a new connection after the next
///   back-off step (1, 2, 4, 8, then every 15 s), reset by a successful hello.
/// - Every request has a client-side deadline too, so a caller is always answered.
///
/// All state lives on `queue` (serial); `onSignal` and `onEvent` are called on it.
final class EngineLink: @unchecked Sendable {
    enum State: Equatable {
        case stopped
        case connecting
        case up(EngineHello)
        case backingOff(seconds: TimeInterval)
    }

    enum Signal: Equatable {
        /// Hello answered (first connect, a reconnect, or after an interruption).
        case connected(EngineHello)
        /// The engine behind the link is not the one seen before.
        case engineRestarted(previous: EngineInstanceID, current: EngineInstanceID)
        /// The engine speaks another protocol version (`hello` was refused): the app and the engine builds differ.
        case versionMismatch(String)
        /// The connection broke (interrupted or invalidated).
        case lost
    }

    static let backoff: [TimeInterval] = [1, 2, 4, 8, 15]
    static let helloAfterInterruption: TimeInterval = 1
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "engine")

    private let makeTransport: () -> EngineTransport
    private let clock: IPCClock
    private let queue: DispatchQueue
    private let backoff: [TimeInterval]
    var onSignal: ((Signal) -> Void)?
    var onEvent: ((EngineEvent) -> Void)?

    // queue-confined
    private(set) var state = State.stopped
    private var transport: EngineTransport?
    private var generation = 0                       // a callback of an older transport or timer is ignored
    private var attempts = 0
    private var lastInstance: EngineInstanceID?
    private var cancelTimer: (() -> Void)?

    init(makeTransport: @escaping () -> EngineTransport, clock: IPCClock = SystemIPCClock(),
         queue: DispatchQueue = DispatchQueue(label: "com.interlinked.gdhub.enginelink", qos: .userInitiated),
         backoff: [TimeInterval] = EngineLink.backoff) {
        self.makeTransport = makeTransport
        self.clock = clock
        self.queue = queue
        self.backoff = backoff
    }

    /// Any thread.
    func start() { queue.async { [self] in if state == .stopped { connect() } } }

    /// Any thread.
    func stop() {
        queue.async { [self] in
            generation += 1
            cancelTimer?(); cancelTimer = nil
            transport?.invalidate(); transport = nil
            state = .stopped
        }
    }

    /// Any thread. `completion` is called once, on `queue`: with the engine's reply, or `ok:false` ("engine not reachable",
    /// "timeout", "connection lost") when there is none.
    func send(_ command: EngineCommand, completion: @escaping (EngineReply) -> Void) {
        queue.async { [self] in
            guard let transport, case .up = state else { return completion(.failure("engine not reachable")) }
            request(command, on: transport, generation: generation, completion: completion)
        }
    }

    // MARK: On `queue`

    private func request(_ command: EngineCommand, on transport: EngineTransport, generation gen: Int,
                         completion: @escaping (EngineReply) -> Void) {
        guard let payload = try? EngineIPC.encode(command) else { return completion(.failure("cannot encode the command")) }
        let once = Once()
        let cancel = clock.schedule(after: EngineIPC.readDeadline) { [weak self] in
            self?.queue.async { if once.claim() { completion(.failure("timeout")) } }
        }
        transport.send(payload) { [weak self] data in
            cancel()
            self?.queue.async {
                guard once.claim() else { return }
                guard let data, let reply = try? EngineIPC.decode(EngineReply.self, from: data) else {
                    return completion(.failure("connection lost"))
                }
                completion(reply)
            }
        }
    }

    private func connect() {
        generation += 1
        let gen = generation
        cancelTimer?(); cancelTimer = nil
        state = .connecting
        let t = makeTransport()
        t.onEvent = { [weak self] data in self?.queue.async { self?.received(data, generation: gen) } }
        t.onInterrupted = { [weak self] in self?.queue.async { self?.interrupted(generation: gen) } }
        t.onInvalidated = { [weak self] in self?.queue.async { self?.invalidated(generation: gen) } }
        transport = t
        t.resume()
        hello(on: t, generation: gen)
    }

    private func hello(on t: EngineTransport, generation gen: Int) {
        request(.hello(ipcVersion: EngineIPC.version), on: t, generation: gen) { [weak self] reply in
            guard let self, gen == self.generation else { return }
            guard reply.ok, let hello = reply.hello else {
                let why = reply.error ?? "no hello in the reply"
                if why.hasPrefix("unsupported ipcVersion") {
                    Self.log.error("link: hello refused: \(why, privacy: .public)")
                    self.onSignal?(.versionMismatch(why))
                } else {
                    Self.log.notice("link: hello failed: \(why, privacy: .public)")
                }
                return self.retryLater(dropTransport: true)
            }
            self.attempts = 0
            self.state = .up(hello)
            if let previous = self.lastInstance, previous != hello.instance {
                Self.log.notice("link: engine restarted (\(previous.description, privacy: .public) -> \(hello.instance.description, privacy: .public))")
                self.onSignal?(.engineRestarted(previous: previous, current: hello.instance))
            }
            self.lastInstance = hello.instance
            Self.log.notice("link: up, engine \(hello.instance.description, privacy: .public), protocol \(hello.ipcVersion), may change the controller: \(hello.mayChangeController)")
            self.onSignal?(.connected(hello))
        }
    }

    private func received(_ data: Data, generation gen: Int) {
        guard gen == generation, let event = try? EngineIPC.decode(EngineEvent.self, from: data) else { return }
        onEvent?(event)
    }

    /// The engine process went away; the connection is still good and launchd starts a new engine when it is used.
    private func interrupted(generation gen: Int) {
        guard gen == generation, state != .stopped, let t = transport else { return }
        Self.log.notice("link: interrupted; saying hello again in \(Self.helloAfterInterruption, privacy: .public) s")
        onSignal?(.lost)
        state = .connecting
        cancelTimer?()
        cancelTimer = clock.schedule(after: Self.helloAfterInterruption) { [weak self] in
            self?.queue.async {
                guard let self, gen == self.generation, self.state == .connecting else { return }
                self.hello(on: t, generation: gen)
            }
        }
    }

    private func invalidated(generation gen: Int) {
        guard gen == generation, state != .stopped else { return }
        Self.log.notice("link: connection invalidated")
        onSignal?(.lost)
        retryLater(dropTransport: true)
    }

    private func retryLater(dropTransport: Bool) {
        generation += 1                                                  // callbacks of the dropped transport are stale
        let gen = generation
        if dropTransport { transport?.invalidate(); transport = nil }
        let wait = backoff[min(attempts, backoff.count - 1)]
        attempts += 1
        state = .backingOff(seconds: wait)
        cancelTimer?()
        cancelTimer = clock.schedule(after: wait) { [weak self] in
            self?.queue.async {
                guard let self, gen == self.generation, case .backingOff = self.state else { return }
                self.connect()
            }
        }
    }
}

extension EngineLink {
    /// `send` for an async caller: the engine's reply, or `ok:false` ("engine not reachable", "timeout", "connection lost") when there is none.
    func request(_ command: EngineCommand) async -> EngineReply {
        await withCheckedContinuation { (cont: CheckedContinuation<EngineReply, Never>) in
            send(command) { cont.resume(returning: $0) }
        }
    }
}
