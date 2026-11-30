import XCTest
@testable import GDHub

/// Time that only moves when a test moves it: the link's deadlines and back-offs run without waiting. Work runs on the
/// thread that calls `advance` (the router and the link hop to their queues themselves).
final class FakeIPCClock: IPCClock, @unchecked Sendable {
    private struct Item { var id: Int; var due: Double; var work: @Sendable () -> Void }
    private let lock = NSLock()
    private var now = 0.0
    private var items: [Item] = []
    private var nextID = 0

    func schedule(after seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) -> () -> Void {
        lock.lock(); defer { lock.unlock() }
        nextID += 1
        let id = nextID
        items.append(Item(id: id, due: now + seconds, work: work))
        return { [weak self] in
            guard let self else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            self.items.removeAll { $0.id == id }
        }
    }

    var pendingCount: Int { lock.lock(); defer { lock.unlock() }; return items.count }

    /// Moves time on and runs what falls due, earliest first (a timer set by a timer that fires inside the window runs too).
    func advance(by seconds: TimeInterval) {
        lock.lock()
        let target = now + seconds
        lock.unlock()
        while true {
            lock.lock()
            guard let next = items.filter({ $0.due <= target }).min(by: { ($0.due, $0.id) < ($1.due, $1.id) }) else {
                now = target
                lock.unlock()
                return
            }
            items.removeAll { $0.id == next.id }
            now = max(now, next.due)
            lock.unlock()
            next.work()
        }
    }
}

/// What the engine side does in the tests: records every command it gets (in the order it gets them) and answers as told.
final class FakeEngineHandler: EngineCommandHandler, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    var onRead: (EngineCommand, EngineCallContext, @escaping (EngineReply) -> Void) -> Void = { _, _, reply in reply(EngineReply(ok: true)) }
    var onBegin: (EngineOperation, EngineCallContext, @escaping (EngineOperationOutcome) -> Void) -> EngineOperationStart = { _, _, _ in .accepted }

    var calls: [String] { lock.lock(); defer { lock.unlock() }; return log }

    func read(_ command: EngineCommand, context: EngineCallContext, reply: @escaping (EngineReply) -> Void) {
        lock.lock(); log.append("read \(command)"); lock.unlock()
        onRead(command, context, reply)
    }

    func begin(_ operation: EngineOperation, context: EngineCallContext,
               finished: @escaping (EngineOperationOutcome) -> Void) -> EngineOperationStart {
        lock.lock(); log.append("begin \(operation.opID)"); lock.unlock()
        return onBegin(operation, context, finished)
    }
}

/// A launchd and an engine in one process: hands out transports that talk to the current `EngineLinkHost` without any XPC,
/// and can restart the engine under them (a new host, so a new instance id) or take it away.
final class FakeLaunchd: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var host: EngineLinkHost?
    private var transports: [InProcessTransport] = []
    var peer: EnginePeer
    private(set) var transportsMade = 0

    init(host: EngineLinkHost?, peer: EnginePeer = EnginePeer(pid: 4242, executablePath: GDHubID.appExecutablePath)) {
        self.host = host
        self.peer = peer
    }

    func makeTransport() -> EngineTransport {
        let t = InProcessTransport(launchd: self)
        lock.lock(); transports.append(t); transportsMade += 1; lock.unlock()
        return t
    }

    /// The engine process dies and `newHost` (another process, another instance id) takes its place; nil: no engine at all.
    func restartEngine(with newHost: EngineLinkHost?) {
        lock.lock()
        host = newHost
        let live = transports
        lock.unlock()
        for t in live { t.engineWentAway() }
    }

    fileprivate func current() -> EngineLinkHost? { lock.lock(); defer { lock.unlock() }; return host }
}

final class InProcessTransport: EngineTransport, @unchecked Sendable {
    var onEvent: ((Data) -> Void)?
    var onInterrupted: (() -> Void)?
    var onInvalidated: (() -> Void)?
    private weak var launchd: FakeLaunchd?
    private let lock = NSLock()
    private var session: EngineLinkSession?
    private(set) var invalidated = false

    fileprivate init(launchd: FakeLaunchd) { self.launchd = launchd }

    func resume() {}

    func send(_ payload: Data, reply: @escaping (Data?) -> Void) {
        lock.lock()
        if invalidated { lock.unlock(); return reply(nil) }
        if session == nil, let launchd, let host = launchd.current() {
            session = host.openSession(peer: launchd.peer) { [weak self] data in self?.onEvent?(data) }
        }
        let s = session
        lock.unlock()
        guard let s else {
            // No engine to reach: NSXPC invalidates the connection when the service cannot be looked up.
            reply(nil)
            onInvalidated?()
            return
        }
        s.receive(payload) { reply($0) }
    }

    func invalidate() {
        lock.lock()
        invalidated = true
        let s = session
        session = nil
        lock.unlock()
        s?.close()                                          // the engine's side of the connection ends too
    }

    /// The engine process went away: its side of this connection is gone; the connection object stays usable.
    fileprivate func engineWentAway() {
        lock.lock()
        let s = session
        session = nil
        let dead = invalidated
        lock.unlock()
        s?.close()
        if !dead { onInterrupted?() }
    }
}

/// Runs queues until their queued work (and what that queued) is done.
func drain(_ queues: [DispatchQueue], rounds: Int = 4) {
    for _ in 0..<rounds { for q in queues { q.sync {} } }
}
