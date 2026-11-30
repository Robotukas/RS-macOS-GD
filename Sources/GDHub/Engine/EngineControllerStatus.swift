import Foundation

/// What the engine's receiver reader (interface 4) says about itself, for the status file. Counts are per input report id:
/// 0x01 Bragi replies, 0x03 software events, 0x11 consumer, anything else.
struct InterfaceFourState: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        case notStarted         // the engine has not started the reader (yet, or in a mode without one)
        case searching          // running, no matching interface present
        case open               // an interface with usage page 0xFF42 is open for input
        case openFailed         // matched, but the open was refused (`openResult` says why)
        case removed            // it was open and went away
        case stopped            // the engine is shutting down
    }

    var phase = Phase.notStarted
    /// The IOReturn of the device open: 0 on success, e.g. -536870174 (0xE00002E2, not permitted) when macOS wants Input
    /// Monitoring for this process. nil before the first open.
    var openResult: Int32?
    var openResultText: String?
    /// `IOHIDCheckAccess(listen event)` for this process: "granted", "denied" or "unknown" (never prompts).
    var inputMonitoring: String?
    var replies: UInt64 = 0
    var softwareEvents: UInt64 = 0
    var consumer: UInt64 = 0
    var other: UInt64 = 0

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        phase = try c.decodeIfPresent(Phase.self, forKey: .phase) ?? .notStarted
        openResult = try c.decodeIfPresent(Int32.self, forKey: .openResult)
        openResultText = try c.decodeIfPresent(String.self, forKey: .openResultText)
        inputMonitoring = try c.decodeIfPresent(String.self, forKey: .inputMonitoring)
        replies = try c.decodeIfPresent(UInt64.self, forKey: .replies) ?? 0
        softwareEvents = try c.decodeIfPresent(UInt64.self, forKey: .softwareEvents) ?? 0
        consumer = try c.decodeIfPresent(UInt64.self, forKey: .consumer) ?? 0
        other = try c.decodeIfPresent(UInt64.self, forKey: .other) ?? 0
    }

    var totalReports: UInt64 { replies &+ softwareEvents &+ consumer &+ other }
}

/// What the engine publishes about the controller's connection: `state/engine-controller-status.json`, next to the tap
/// status (`TapStatusReport`), written the same way (atomic rename, only when it changed, and every 30 s). In C2 the engine
/// holds no control channel and sends nothing; the file says that, whether the link is up, and what interface 4 delivers.
/// C3 adds battery, slot, sleep setting and the lease owner here.
struct EngineControllerStatus: Codable, Equatable, Sendable {
    static let schema = 1
    static let fileName = "state/engine-controller-status.json"

    var schema = EngineControllerStatus.schema
    var pid: Int32 = 0
    /// pid and process start time (see `EngineInstanceID`): a reader that saw another one knows the engine restarted.
    var instanceID = ""
    var protocolVersion = EngineIPC.version
    /// The engine's listener for the Mach service is running (false in a `--engine-foreground` run, which has none).
    var linkUp = false
    /// Open connections right now (app copies talking to the engine).
    var connections = 0
    /// True once the engine owns the Bragi channel (C3). Always false in C2.
    var holdsControlChannel = false
    var interfaceFour = InterfaceFourState()
    /// Seconds since 1970 at the write; the publisher sets it. Not part of "did it change".
    var updatedAt: Double = 0

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? EngineControllerStatus.schema
        pid = try c.decodeIfPresent(Int32.self, forKey: .pid) ?? 0
        instanceID = try c.decodeIfPresent(String.self, forKey: .instanceID) ?? ""
        protocolVersion = try c.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? EngineIPC.version
        linkUp = try c.decodeIfPresent(Bool.self, forKey: .linkUp) ?? false
        connections = try c.decodeIfPresent(Int.self, forKey: .connections) ?? 0
        holdsControlChannel = try c.decodeIfPresent(Bool.self, forKey: .holdsControlChannel) ?? false
        interfaceFour = try c.decodeIfPresent(InterfaceFourState.self, forKey: .interfaceFour) ?? InterfaceFourState()
        updatedAt = try c.decodeIfPresent(Double.self, forKey: .updatedAt) ?? 0
    }

    /// The report without what changes all the time: exact counts become "seen or not" and the write time goes. The
    /// publisher writes at once when this differs from the last write, and otherwise only at the 30 s rewrite.
    var significant: EngineControllerStatus {
        var r = self
        r.updatedAt = 0
        r.interfaceFour.replies = min(r.interfaceFour.replies, 1)
        r.interfaceFour.softwareEvents = min(r.interfaceFour.softwareEvents, 1)
        r.interfaceFour.consumer = min(r.interfaceFour.consumer, 1)
        r.interfaceFour.other = min(r.interfaceFour.other, 1)
        return r
    }

    func encoded() -> Data? {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try? e.encode(self)
    }

    static func decode(_ data: Data) -> EngineControllerStatus? {
        guard let r = try? JSONDecoder().decode(EngineControllerStatus.self, from: data), r.schema == schema else { return nil }
        return r
    }
}

/// Reads and writes the file. Writes are atomic; the directory is created on demand.
struct EngineControllerStatusStore {
    let url: URL

    static let standard = EngineControllerStatusStore(url: MappingStore.defaultURL(fileName: EngineControllerStatus.fileName))

    /// True when the file now holds `report`.
    @discardableResult
    func write(_ report: EngineControllerStatus) -> Bool {
        guard let data = report.encoded() else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    func read() -> EngineControllerStatus? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return EngineControllerStatus.decode(data)
    }
}

/// Keeps the file true. The engine tells it "something changed" (from any thread) and it pulls the whole report from `build`
/// on its own queue: a change in `significant` is written at once, a change in the counts alone waits for the periodic
/// rewrite (every 30 s, unconditionally, so a deleted file or a lost write heals). A failed write is retried once.
final class EngineControllerStatusPublisher: @unchecked Sendable {
    static let rewriteEvery: TimeInterval = 30
    private let queue: DispatchQueue
    private let build: () -> EngineControllerStatus
    private let write: (EngineControllerStatus) -> Bool
    private let now: () -> Double
    private let retryAfter: TimeInterval
    private var lastWritten: EngineControllerStatus?
    private var timer: DispatchSourceTimer?

    init(queue: DispatchQueue, store: EngineControllerStatusStore = .standard, retryAfter: TimeInterval = 2,
         now: @escaping () -> Double = { Date().timeIntervalSince1970 },
         build: @escaping () -> EngineControllerStatus, write: ((EngineControllerStatus) -> Bool)? = nil) {
        self.queue = queue
        self.build = build
        self.write = write ?? { store.write($0) }
        self.now = now
        self.retryAfter = retryAfter
    }

    /// Any thread: the state changed; write now if the significant part differs from the last write.
    func changed() {
        queue.async { [self] in flush(force: false) }
    }

    func start(every seconds: TimeInterval = EngineControllerStatusPublisher.rewriteEvery) {
        queue.async { [self] in
            guard timer == nil else { return }
            flush(force: true)                                  // the file exists as soon as the engine is up
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + seconds, repeating: seconds, leeway: .milliseconds(200))
            t.setEventHandler { [weak self] in self?.flush(force: true) }
            t.resume()
            timer = t
        }
    }

    /// Writes one last report (the interface is stopped) and ends the timer. Blocks until it is written.
    func stop() {
        queue.sync {
            timer?.cancel(); timer = nil
            flush(force: true)
        }
    }

    /// On `queue`.
    func flush(force: Bool) {
        var r = build()
        if !force, let last = lastWritten, last.significant == r.significant { return }
        r.updatedAt = now()
        if write(r) { lastWritten = r }
        else {
            lastWritten = nil                                   // not written: the next change or retry writes it
            queue.asyncAfter(deadline: .now() + retryAfter) { [weak self] in self?.flush(force: false) }
        }
    }
}
