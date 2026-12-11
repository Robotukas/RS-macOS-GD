import Foundation
import IOKit

// K2c of docs/plans/omega-keys-driver-plan.md: the engine's lasting connection to the keys root of GDHub's own driver. Unlike `KeysProbeClient` (one call,
// one connection, for the command line and the measuring row) this one stays open: the driver pushes each report that matters to a feed registered on it,
// and the feed ends when the connection does. Everything the engine says to the driver is a read-side instruction: arm (a lease), masks, snapshot, kick,
// status. Nothing is ever sent to the controller.

// MARK: - The seam

/// What the keys root said in `hello`.
struct KeysHello: Equatable, Sendable {
    var protocolVersion: UInt64
    var build: Int
    var pid: Int
    /// The driver process instance (a new process has a new nonce).
    var nonce: UInt64
}

/// One open, greeted connection (protocol 2). The real one is `IOKitReceiverKeysConnection`; tests answer by hand.
protocol ReceiverKeysConnection: AnyObject {
    var hello: KeysHello { get }
    /// `(selector, scalars in, scalar outs wanted, structure capacity)`, as `KeysProbeCall`.
    func call(_ selector: UInt32, _ scalarsIn: [UInt64], scalarOutCount: Int, structOutCapacity: Int) -> KeysProbeReply
    /// Registers the feed (selector 5): `handler` is called on the engine's queue with the 8 words of each push.
    func registerFeed(_ handler: @escaping ([UInt64]) -> Void) -> KeysProbeReply
    func close()
}

/// What connecting came to.
enum ReceiverKeysConnect {
    case connected(ReceiverKeysConnection)
    /// The keys root is missing, or its hello answers another protocol than 2 (`build` when it said which build).
    case tooOld(build: Int?, note: String)
    /// Anything else: not opened, hello refused.
    case failed(note: String)
}

typealias ReceiverKeysConnector = (_ queue: DispatchQueue) -> ReceiverKeysConnect

// MARK: - The client

final class ReceiverKeysClient: @unchecked Sendable {
    /// The arm is a 10 s lease renewed this often (every tick), and the wake checks of D3 are this far apart.
    static let tickNs: UInt64 = UInt64(KeysProbeProtocol.renewSeconds) * 1_000_000_000
    static let wakeCheckNs: UInt64 = 3_000_000_000
    /// After a failed connect the next try is this many ticks later (the keys root answering protocol 1, or missing, does not change by itself).
    static let retryTicks = 5
    /// Reads in flight the arm asks for (the probe's default).
    static let buffers = 2

    /// One mask of selector 6.
    struct Mask: Equatable, Sendable {
        var slot: Int
        var reportID: Int
        var bytes: [UInt8]
    }

    /// The mask of the touch report: every bit of the bytes that can change what the pad says (`TouchLayout.significantBytes`), the same byte indices the
    /// driver's packets carry (byte 0 is the report ID, as IOHID's callback delivers it). nil when the report cannot be masked (its ID is above 7, or a
    /// significant byte lies beyond the 32 bytes a push carries): the driver then does not dedupe it and the engine decodes no touch from it.
    static func touchMask(_ layout: TouchLayout?) -> Mask? {
        guard let layout, (0..<KeysProbeProtocol.reportIDs).contains(layout.reportID) else { return nil }
        let significant = layout.significantBytes
        guard !significant.isEmpty, significant.allSatisfy({ $0 < KeysProbeProtocol.payloadBytes }), layout.length <= KeysProbeProtocol.payloadBytes else { return nil }
        var bytes = [UInt8](repeating: 0, count: KeysProbeProtocol.payloadBytes)
        for i in significant { bytes[i] = 0xFF }
        return Mask(slot: KeysProbeProtocol.Slot.if1, reportID: layout.reportID, bytes: bytes)
    }

    private let queue: DispatchQueue
    private let scheduler: SinkScheduler
    private let connector: ReceiverKeysConnector
    private let masks: [Mask]
    private let log: (String) -> Void

    /// The switch, read every tick.
    var wanted: () -> OmegaKeysPath = { .shared }
    /// The firmware memory, validated against the pin (nil: none yet, so the engine does not arm).
    var firmware: () -> ReceiverFirmwareMemory? = { nil }

    /// A push of slot 0 that is next in sequence (or the first after a snapshot).
    var onPush: ((KeysPush) -> Void)?
    /// The driver's whole picture of the keys (after a gap, a new nonce, or a new connection): a replay for the feed.
    var onSnapshot: ((KeysSnapshot) -> Void)?
    /// The driver holds interface 1 (true) or no longer does (false).
    var onHeld: ((Bool) -> Void)?
    /// The driver's picture of slot 0 says it is not held (every status that says so), or the connection ended: a snapshot not yet replayed is stale,
    /// and whatever the feed still held down is let go (the feed closes; the mux tells the pad).
    var onFeedEnded: (() -> Void)?
    /// A tick has run (the switch may have changed what the engine says, even when the driver's facts did not).
    var onTicked: (() -> Void)?
    /// What the engine says of the driver side changed (`EngineKeysSource.decide`'s facts).
    var onFactsChanged: (() -> Void)?

    private(set) var facts = EngineKeysSource.DriverFacts()
    private var connection: ReceiverKeysConnection?
    private var timer: SinkTimer?
    private var started = false
    private var armed = false
    private var held = false
    private var knownNonce: UInt64 = 0
    private var lastSequence: UInt64?
    private var needsResync = false
    private var retryIn = 0
    private var lastPackets: UInt64 = 0
    /// Shared mode looks at the keys root once (at the first tick that finds it) for a claim left from a driver session before an engine restart.
    private var sharedLooked = false
    private var lastSlot: KeysProbeInterface?
    // K2f: the flow check of every tick while slot 0 is held.
    private var tickBaseline: UInt64?
    private var tickKicked = false
    private var tickStalled = false
    /// The arms sent (a test's and the log's count).
    private(set) var arms = 0
    private(set) var resyncs = 0
    private(set) var kicks = 0

    // D3: the flow check after a wake.
    private var wakeGeneration = 0
    private var wakeBaseline: UInt64?
    private var wakeKicked = false
    private var wakeStalled = false
    private var wakeTimer: SinkTimer?

    init(queue: DispatchQueue, scheduler: SinkScheduler, masks: [Mask] = [], connector: @escaping ReceiverKeysConnector = ReceiverKeysClient.ioKitConnector,
         log: @escaping (String) -> Void = { _ in }) {
        self.queue = queue
        self.scheduler = scheduler
        self.masks = masks
        self.connector = connector
        self.log = log
    }

    // MARK: Lifecycle

    /// Starts the tick. Nothing is connected or armed until the switch says `driver`.
    func start() {
        guard !started else { return }
        started = true
        timer = scheduler.every(Self.tickNs) { [weak self] in self?.tick() }
        tick()
    }

    func stop() {
        guard started else { return }
        started = false
        timer?.cancel(); timer = nil
        wakeTimer?.cancel(); wakeTimer = nil
        if armed { _ = connection?.call(KeysProbeProtocol.Selector.disarm, [], scalarOutCount: 0, structOutCapacity: 0); armed = false }
        dropConnection(note: nil)
    }

    /// The driver holds interface 1 right now (the last status).
    var isHeld: Bool { held }
    var isConnected: Bool { connection != nil }
    var isArmed: Bool { armed }

    // MARK: The tick (every 2 s)

    /// The whole policy, once per tick: read the switch; `shared` disarms and (once nothing is held) lets go of the connection; `driver` connects, arms
    /// interface 1 only (a 10 s lease, renewed here every time) with the remembered firmware, and reads the status.
    func tick() {
        tickBody()
        onTicked?()
    }

    private func tickBody() {
        let path = wanted()
        guard path == .driver else {
            if armed { disarmNow() }
            if connection == nil, !sharedLooked {
                // A claim can outlive an engine restart (the driver holds interface 1 until the controller's next off/on): look once, never arm, and
                // read the feed until the slot goes, exactly as after a switch back to shared.
                if retryIn > 0 { retryIn -= 1 } else if connect(forDriver: false) { sharedLooked = true } else { retryIn = Self.retryTicks - 1 }
            }
            if connection != nil {
                pollStatus()                                     // held: the driver keeps pushing until the controller's next off/on
                if connection != nil { flowCheck() }
                if !held { dropConnection(note: nil) }
            }
            setFacts { $0.tooOld = nil; $0.declinedFirmware = false; $0.stalled = $0.held && $0.stalled }
            return
        }
        if connection == nil {
            if retryIn > 0 { retryIn -= 1; return }
            guard connect(forDriver: true) else { retryIn = Self.retryTicks - 1; return }
        }
        guard let memory = firmware() else {
            // No firmware to hold the driver to: never arm (the shared reader records it first). A claim may still be held from before.
            pollStatus()
            if connection != nil { flowCheck() }
            return
        }
        arm(memory)
        pollStatus()
        if connection != nil { flowCheck() }
        if needsResync { resync() }
    }

    private func arm(_ memory: ReceiverFirmwareMemory) {
        guard let c = connection else { return }
        let r = c.call(KeysProbeProtocol.Selector.arm,
                       [UInt64(KeysProbeProtocol.Mask.if1), UInt64(Self.buffers), UInt64(KeysProbeProtocol.leaseMaxMs), UInt64(memory.bcdDevice), UInt64(memory.descriptorLength)],
                       scalarOutCount: 1, structOutCapacity: 0)
        if r.ok {
            arms += 1
            armed = true
        } else {
            dropConnection(note: "the keys driver stopped answering the arm (\(r.note ?? "kr \(r.kr)"))")
        }
    }

    private func disarmNow() {
        _ = connection?.call(KeysProbeProtocol.Selector.disarm, [], scalarOutCount: 0, structOutCapacity: 0)
        armed = false
    }

    // MARK: Connecting

    private func connect(forDriver: Bool) -> Bool {
        switch connector(queue) {
        case .tooOld(let build, let note):
            guard forDriver else { return false }               // shared mode says nothing of a driver it does not want
            setFacts { $0.tooOld = (build, note); $0.build = build ?? $0.build }
            log("keys driver: not usable: \(note)")
            return false
        case .failed(let note):
            guard forDriver else { return false }
            setFacts { $0.tooOld = (nil, note) }
            log("keys driver: not usable: \(note)")
            return false
        case .connected(let c):
            // The masks first (touch deduped in the driver), then the feed, then the whole picture: a push that comes in between is repaired by the snapshot.
            for m in masks {
                let words = (0..<4).map { w in (0..<8).reduce(UInt64(0)) { $0 | UInt64(m.bytes[8 * w + $1]) << (8 * UInt64($1)) } }
                let r = c.call(KeysProbeProtocol.Selector.setMasks, [UInt64(m.slot), UInt64(m.reportID)] + words, scalarOutCount: 0, structOutCapacity: 0)
                guard r.ok else { c.close(); if forDriver { setFacts { $0.tooOld = (c.hello.build, "setMasks refused: \(r.note ?? "kr \(r.kr)")") } }; return false }
            }
            let fr = c.registerFeed { [weak self] words in self?.handle(words: words) }
            guard fr.ok else { c.close(); if forDriver { setFacts { $0.tooOld = (c.hello.build, "the feed could not be registered: \(fr.note ?? "kr \(fr.kr)")") } }; return false }
            connection = c
            knownNonce = c.hello.nonce
            lastSequence = nil
            needsResync = false
            setFacts { $0.tooOld = nil; $0.build = c.hello.build }
            resync(reason: "new connection")
            return true
        }
    }

    private func dropConnection(note: String?) {
        let wasHeld = held
        connection?.close()
        connection = nil
        armed = false
        held = false
        lastSequence = nil
        wakeGeneration += 1
        wakeTimer?.cancel(); wakeTimer = nil
        wakeBaseline = nil; wakeKicked = false; wakeStalled = false
        lastSlot = nil; tickBaseline = nil; tickKicked = false; tickStalled = false
        if wasHeld { onHeld?(false) }
        onFeedEnded?()
        setFacts {
            $0.held = false; $0.stalled = false
            if let note { $0.tooOld = ($0.build, note); retryIn = Self.retryTicks - 1 }
        }
        if let note { log("keys driver: \(note)") }
    }

    // MARK: The feed

    /// A push (on the engine's queue). Only interface 1's slot is read. A gap in the sequence, a new nonce or the first push of a connection is repaired by
    /// the snapshot before the push counts: what the snapshot already holds is not applied twice.
    func handle(words: [UInt64]) {
        guard connection != nil, let p = KeysPush(words: words), p.slot == KeysProbeProtocol.Slot.if1 else { return }
        if let last = lastSequence, p.nonce == knownNonce {
            if p.sequence <= last { return }                     // older than what a snapshot or an earlier push already told
            if p.sequence != last &+ 1 { resync(reason: "gap in the pushes: expected \(last &+ 1), got \(p.sequence)") }
        } else if p.nonce != knownNonce {
            resync(reason: "new driver process: push sequence \(p.sequence)")
        } else {
            resync(reason: "first push after connecting: sequence \(p.sequence)")
        }
        if let last = lastSequence, p.nonce == knownNonce, p.sequence <= last { return }
        lastSequence = p.sequence
        knownNonce = p.nonce
        if !held { held = true; setFacts { $0.held = true }; onHeld?(true) }   // a push means the driver holds the interface
        onPush?(p)
    }

    /// Asks for the driver's whole picture and gives it to the feed (a lost push, a new nonce, a new connection).
    func resync(reason: String? = nil) {
        guard let c = connection else { return }
        resyncs += 1
        let r = c.call(KeysProbeProtocol.Selector.snapshot, [], scalarOutCount: 0, structOutCapacity: KeysProbeProtocol.Snap.size)
        guard r.ok, let s = KeysSnapshot(bytes: r.bytes), let slot = s.slots.first else {
            if let reason { log("keys driver: snapshot resync failed (\(reason)); asked again at the next tick") }
            needsResync = true
            return
        }
        if let reason { log("keys driver: snapshot resync (\(reason)), snapshot at sequence \(slot.sequence)") }
        needsResync = false
        knownNonce = s.nonce
        lastSequence = slot.sequence
        onSnapshot?(s)
    }

    // MARK: The status (every tick)

    private func pollStatus() {
        guard let c = connection else { return }
        let r = c.call(KeysProbeProtocol.Selector.status, [], scalarOutCount: 0, structOutCapacity: KeysProbeProtocol.statusSize)
        guard r.ok, let s = KeysProbeStatus(bytes: r.bytes) else {
            dropConnection(note: "the keys driver stopped answering the status (\(r.note ?? "kr \(r.kr)"))")
            return
        }
        if s.nonce != knownNonce, s.nonce != c.hello.nonce {
            // A new driver process under this connection: the old feed is gone with it. Start over at the next tick.
            dropConnection(note: nil)
            return
        }
        applyStatus(s)
    }

    private func applyStatus(_ s: KeysProbeStatus) {
        let slot = s.interface(KeysProbeProtocol.Slot.if1)
        let nowHeld = slot?.present ?? false
        let declined = !nowHeld && wanted() == .driver && [.firmware, .descriptor].contains(slot?.lastDecline ?? .none)
        if let p = slot?.packets {
            if let base = wakeBaseline, p > base { wakeStalled = false; wakeBaseline = nil; wakeKicked = false }
            lastPackets = p
        }
        lastSlot = nowHeld ? slot : nil
        if !nowHeld { tickBaseline = nil; tickKicked = false; tickStalled = false }
        let stalled = nowHeld && ((slot?.stalled ?? false) || wakeStalled || tickStalled)
        let changedHeld = nowHeld != held
        held = nowHeld
        setFacts { $0.held = nowHeld; $0.declinedFirmware = declined; $0.stalled = stalled }
        if changedHeld {
            if !nowHeld { lastSequence = nil }
            onHeld?(nowHeld)
        }
        // Not held: every key the feed delivered is up at once, and a snapshot waiting for a claim that never came is stale.
        if !nowHeld { onFeedEnded?() }
    }

    // MARK: The flow check (every tick while held)

    /// Touch reports arrive about 850 a second even at rest, so two ticks (4 s) without a packet mean the reads stopped. A held slot whose packet count has
    /// not moved since the last tick, or that the driver flags "reads idle", gets one kick (reads only); if the next tick still shows no movement the
    /// status says stalled. Movement clears it. (The wake check below runs its own timing and keeps this one out of its way.)
    private func flowCheck() {
        guard held, let slot = lastSlot, connection != nil else { return }
        let packets = slot.packets
        let moved = tickBaseline.map { packets != $0 } ?? true
        tickBaseline = packets
        if wakeBaseline != nil { return }                         // the after-wake check is on it
        if moved && !slot.readsIdle {
            tickKicked = false
            if tickStalled { tickStalled = false; refreshStalled() }
            return
        }
        if !tickKicked {
            tickKicked = true
            kicks += 1
            _ = connection?.call(KeysProbeProtocol.Selector.kick, [UInt64(KeysProbeProtocol.Mask.if1)], scalarOutCount: 1, structOutCapacity: 0)
        } else if !tickStalled {
            tickStalled = true
            refreshStalled()
        }
    }

    private func refreshStalled() {
        let stalled = held && ((lastSlot?.stalled ?? false) || wakeStalled || tickStalled)
        setFacts { $0.stalled = stalled }
    }

    // MARK: Sleep and wake (D3)

    /// Before sleep: nothing held is waited for; a wake check in flight is forgotten.
    func willSleep() {
        wakeGeneration += 1
        wakeTimer?.cancel(); wakeTimer = nil
        wakeBaseline = nil; wakeKicked = false
    }

    /// After a wake: 3 s later, if the slot is held and its packet count has not moved, kick once (reads only); if it has still not moved 3 s after that,
    /// the status says stalled (and says so no more as soon as a packet comes).
    func didWake() {
        guard connection != nil, held else { return }
        wakeGeneration += 1
        let generation = wakeGeneration
        pollStatus()
        guard connection != nil, held else { return }
        wakeBaseline = lastPackets
        wakeKicked = false
        wakeStalled = false
        scheduleWakeCheck(generation)
    }

    private func scheduleWakeCheck(_ generation: Int) {
        wakeTimer?.cancel()
        wakeTimer = scheduler.after(Self.wakeCheckNs) { [weak self] in self?.wakeCheck(generation) }
    }

    private func wakeCheck(_ generation: Int) {
        guard generation == wakeGeneration, connection != nil else { return }
        pollStatus()
        guard generation == wakeGeneration, let base = wakeBaseline, held else { return }
        if lastPackets > base { return }                         // applyStatus has cleared the check
        if !wakeKicked {
            wakeKicked = true
            kicks += 1
            _ = connection?.call(KeysProbeProtocol.Selector.kick, [UInt64(KeysProbeProtocol.Mask.if1)], scalarOutCount: 1, structOutCapacity: 0)
            scheduleWakeCheck(generation)
        } else {
            wakeStalled = true
            setFacts { $0.stalled = true }
        }
    }

    // MARK: Facts

    private func setFacts(_ change: (inout EngineKeysSource.DriverFacts) -> Void) {
        let before = facts
        change(&facts)
        if facts != before { onFactsChanged?() }
    }
}

extension KeysProbeProtocol {
    /// The slots of the driver's interfaces.
    enum Slot {
        static let if1 = 0, if5 = 1
    }
}

// MARK: - The real connection

extension ReceiverKeysClient {
    /// Finds the keys root, opens a lasting connection and says hello at protocol 2. A root that is not there, or answers another protocol, is `tooOld`
    /// (the app says "this driver is too old"); a refusal or a failed open is `failed`.
    static let ioKitConnector: ReceiverKeysConnector = { queue in
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, KeysProbeClient.matching())
        guard svc != 0 else { return .tooOld(build: nil, note: "the keys driver is not running (no keys root): the driver with the receiver-keys path is not installed or not approved") }
        defer { IOObjectRelease(svc) }
        var conn: io_connect_t = 0
        let open = IOServiceOpen(svc, mach_task_self_, KeysProbeProtocol.userClientType, &conn)
        guard open == KERN_SUCCESS else { return .failed(note: "IOServiceOpen failed: 0x\(String(UInt32(bitPattern: open), radix: 16))") }
        var helloIn: [UInt64] = [KeysProbeProtocol.version]
        var helloOut = [UInt64](repeating: 0, count: 4)
        var helloN: UInt32 = 4
        let hr = IOConnectCallScalarMethod(conn, KeysProbeProtocol.Selector.hello, &helloIn, 1, &helloOut, &helloN)
        guard hr == KERN_SUCCESS else {
            IOServiceClose(conn)
            let words = UInt32(bitPattern: hr) == 0xE000_02E2 ? "the keys driver refused hello: this copy is not signed by the driver's team" : "hello failed"
            return .failed(note: "\(words) (0x\(String(UInt32(bitPattern: hr), radix: 16)))")
        }
        guard helloN >= 1, helloOut[0] == KeysProbeProtocol.version else {
            IOServiceClose(conn)
            let build = helloN >= 2 ? Int(helloOut[1]) : nil
            return .tooOld(build: build, note: "the keys driver speaks protocol \(helloOut[0]), this build speaks \(KeysProbeProtocol.version)")
        }
        let hello = KeysHello(protocolVersion: helloOut[0], build: helloN >= 2 ? Int(helloOut[1]) : 0, pid: helloN >= 3 ? Int(helloOut[2]) : 0,
                              nonce: helloN >= 4 ? helloOut[3] : 0)
        return .connected(IOKitReceiverKeysConnection(connect: conn, hello: hello, queue: queue))
    }
}

/// The lasting connection: calls are synchronous; the feed's completions come on the engine's queue (the notification port's dispatch queue).
final class IOKitReceiverKeysConnection: ReceiverKeysConnection, @unchecked Sendable {
    let hello: KeysHello
    private var connect: io_connect_t
    private let queue: DispatchQueue
    private var port: IONotificationPortRef?
    private var handler: (([UInt64]) -> Void)?
    private var retainedForCallbacks: Unmanaged<IOKitReceiverKeysConnection>?
    private var closed = false

    init(connect: io_connect_t, hello: KeysHello, queue: DispatchQueue) {
        self.connect = connect
        self.hello = hello
        self.queue = queue
    }

    func call(_ selector: UInt32, _ scalarsIn: [UInt64], scalarOutCount: Int, structOutCapacity: Int) -> KeysProbeReply {
        guard !closed else { return .failure(kIOReturnNotAttached, "the connection is closed") }
        return KeysProbeClient.invoke(connect, selector, scalarsIn, scalarOutCount, structOutCapacity)
    }

    private static let callback: IOAsyncCallback = { refcon, result, args, numArgs in
        guard let refcon, let args, result == kIOReturnSuccess else { return }
        let me = Unmanaged<IOKitReceiverKeysConnection>.fromOpaque(refcon).takeUnretainedValue()
        guard !me.closed else { return }
        me.handler?((0..<Int(numArgs)).map { UInt64(UInt(bitPattern: args[$0])) })
    }

    func registerFeed(_ handler: @escaping ([UInt64]) -> Void) -> KeysProbeReply {
        guard !closed else { return .failure(kIOReturnNotAttached, "the connection is closed") }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return .failure(kIOReturnNoResources, "no notification port") }
        IONotificationPortSetDispatchQueue(port, queue)
        self.port = port
        self.handler = handler
        let retained = Unmanaged.passRetained(self)               // balanced in close(), after the queue has drained
        retainedForCallbacks = retained
        var ref = [io_user_reference_t](repeating: 0, count: Int(kOSAsyncRef64Count))
        ref[Int(kIOAsyncCalloutFuncIndex)] = io_user_reference_t(UInt(bitPattern: unsafeBitCast(Self.callback, to: Int.self)))
        ref[Int(kIOAsyncCalloutRefconIndex)] = io_user_reference_t(UInt(bitPattern: retained.toOpaque()))
        let kr = IOConnectCallAsyncScalarMethod(connect, KeysProbeProtocol.Selector.registerFeed, IONotificationPortGetMachPort(port), &ref,
                                                UInt32(kOSAsyncRef64Count), nil, 0, nil, nil)
        guard kr == KERN_SUCCESS else { return KeysProbeReply(kr: kr, note: "registerFeed returned 0x\(String(UInt32(bitPattern: kr), radix: 16))") }
        return KeysProbeReply(kr: kr)
    }

    func close() {
        guard !closed else { return }
        closed = true
        handler = nil
        if let port { IONotificationPortDestroy(port); self.port = nil }
        if connect != 0 { IOServiceClose(connect); connect = 0 }
        if let retained = retainedForCallbacks {
            retainedForCallbacks = nil
            queue.async { retained.release() }                       // a completion already queued on `queue` still finds the object
        }
    }

    deinit { if connect != 0 { IOServiceClose(connect) } }
}
