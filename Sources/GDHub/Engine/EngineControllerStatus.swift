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

/// How the engine sends keys and mouse right now (docs/plans/driver-keyboard-mouse-plan.md, D8).
enum KeysPath: String, Codable, Equatable, Sendable {
    /// The driver's keyboard and mouse are up: every key and mouse output goes out through them, and needs no macOS permission.
    case driver
    /// The driver has them (hello said so) but they are not up yet (the engine just started or reconnected).
    case waitingForDriver
    /// No driver keyboard and mouse (an older driver, or none connected but macOS lets GDHub post): events, which need the permission.
    case events
    /// Nothing can be sent: no driver connection and no permission.
    case none

    /// The path from what the engine knows: the driver connection, whether its hello had both device bits, whether both devices are up, and
    /// the macOS permission to post events.
    static func decide(driverConnected: Bool, deviceBits: Bool, devicesUp: Bool, permission: Bool) -> KeysPath {
        if driverConnected, deviceBits { return devicesUp ? .driver : .waitingForDriver }
        return (driverConnected || permission) ? .events : .none
    }

    /// The status strip's permission line is for the paths that go through macOS's permission (and for none, where that is all there is).
    var needsPermission: Bool { self == .events || self == .none }
}

/// One of the driver's two devices, as the status says it.
enum KeyDeviceState: String, Codable, Equatable, Sendable {
    case on, waiting, off

    var menuWord: String { self == .on ? "on" : (self == .waiting ? "waiting" : "off") }
}

/// What the screens show of the controller, as the engine's control channel and takeover know it (controller-in-engine-plan, C3):
/// battery, sleep setting, the profile slot with a reading counter, busy, the last error, and what the takeover says about who
/// has changed the controller. It is the union of `ControlStatus` and `TakeoverStatus`, in one Codable value, so the app's
/// `ControllerStatusModel` is fed the same fields whether they come from a local control (in-app) or from the engine.
struct EngineControllerReadout: Codable, Equatable, Sendable {
    var batteryPercent: Double?
    var sleepSetting: SleepSetting?
    var profileSlot: Int?
    /// Counts every assignment of `profileSlot`, a reading that repeats the value too (Developer mode is told each one).
    var profileReadings = 0
    var isBusy = false
    var lastError: String?
    /// The engine's own takeover has changed the controller and has not given it back yet.
    var isChanged = false
    /// Another running copy holds the controller changed (its in-flight file names a live process).
    var externallyChanged = false
    var showsGiveBack = false
    var sleepControlHidden = false
    /// The controller-hold (docs/plans/app-profiles-plan.md, P2): the setting, its state and note, and the bar colour it shows.
    var hold = HoldReadout()
    /// The active profile (docs/plans/app-profiles-plan.md, P4): its id, name and colour. nil in a status from an engine that has none.
    var profile: ProfileReadout?
    /// The app in front, as the engine's watcher sees it (docs/plans/app-profiles-plan.md, P4): bundle id and name. nil before it has seen one,
    /// and in a status from an engine that has no watcher.
    var frontApp: FrontAppReadout?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hold = try c.decodeIfPresent(HoldReadout.self, forKey: .hold) ?? HoldReadout()
        profile = try c.decodeIfPresent(ProfileReadout.self, forKey: .profile)
        frontApp = try c.decodeIfPresent(FrontAppReadout.self, forKey: .frontApp)
        batteryPercent = try c.decodeIfPresent(Double.self, forKey: .batteryPercent)
        sleepSetting = try c.decodeIfPresent(SleepSetting.self, forKey: .sleepSetting)
        profileSlot = try c.decodeIfPresent(Int.self, forKey: .profileSlot)
        profileReadings = try c.decodeIfPresent(Int.self, forKey: .profileReadings) ?? 0
        isBusy = try c.decodeIfPresent(Bool.self, forKey: .isBusy) ?? false
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        isChanged = try c.decodeIfPresent(Bool.self, forKey: .isChanged) ?? false
        externallyChanged = try c.decodeIfPresent(Bool.self, forKey: .externallyChanged) ?? false
        showsGiveBack = try c.decodeIfPresent(Bool.self, forKey: .showsGiveBack) ?? false
        sleepControlHidden = try c.decodeIfPresent(Bool.self, forKey: .sleepControlHidden) ?? false
    }

    mutating func apply(_ s: ControlStatus) {
        batteryPercent = s.batteryPercent
        sleepSetting = s.sleepSetting
        profileSlot = s.profileSlot
        profileReadings = s.profileReadings
        isBusy = s.isBusy
        lastError = s.lastError
    }

    mutating func apply(_ s: TakeoverStatus) {
        isChanged = s.isChanged
        externallyChanged = s.externallyChanged
        showsGiveBack = s.showsGiveBack
        sleepControlHidden = s.sleepControlHidden
    }
}

/// One controller the engine reads for the pad, as the status file says it (docs/plans/omega-plan.md §4). Present only while more than one
/// controller is registered.
struct EngineDeviceStatus: Codable, Equatable, Sendable {
    /// A `DeviceRegistry` id.
    var id: String
    /// `ControllerStatus.rawValue`.
    var status: String
    /// This controller drives GDHub's game pad now.
    var driving: Bool
    /// False after a layout guard said no ("unknown layout"): the device is not decoded.
    var layoutKnown: Bool
    /// This controller's own active profile (docs/plans/omega-plan.md, V3-Q2) and the app the engine sees in front, which picks the profile of
    /// a game: what its page's profile chip shows (additive; nil from an older engine).
    var profile: ProfileReadout?
    var frontApp: FrontAppReadout?
    /// The controller's keyboard interface is held exclusively by the engine (docs/plans/omega-plan.md, O7m): nothing else receives its raw keys, and the app's
    /// own read of it gets nothing (its Input monitor then shows the engine's mirror). false: shared (the key silence is the way its keys are held back); nil:
    /// not open, or an older engine.
    var keysExclusive: Bool?
    /// The engine wants this controller's Xbox-protocol (game pad) interface (docs/plans/omega-plan.md, O7o): its reader runs, the receiver showed the
    /// interface, and no Developer listening row has leased it. True while the engine's own open is still being refused or retried: the app's Input
    /// monitor then does not open that interface itself (it reads the engine's input mirror), so nothing of the app's is ever in the engine's way. nil: an
    /// older engine, or it does not read this controller.
    var padWanted: Bool?
    /// Where this controller's keys come from (docs/plans/omega-keys-driver-plan.md, K2c): the keys driver, or macOS's own HID driver beside the engine's reader,
    /// and why not the driver when that is what the switch asks for. nil: an older engine, or a controller whose keys have no driver path.
    var keysSource: EngineKeysSource?
}

/// What the engine publishes about the controller's connection: `state/engine-controller-status.json`, next to the tap
/// status (`TapStatusReport`), written the same way (atomic rename, only when it changed, and every 30 s), and pushed to the app
/// as a link event on every significant change. From C3 the engine holds the control channel (`holdsControlChannel`) and the file
/// carries what the app shows of the controller (`controller`); a display-only copy of the app reads it from the file.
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
    /// True when the engine owns the Bragi channel (C3); false in a `--engine-foreground` run, which sends nothing.
    var holdsControlChannel = false
    /// The control channel is on: the linked receiver is active and interface 4 is present (and this user is at the console).
    var controllerOn = false
    /// This engine's user is the console user (fast user switching): only then does the engine send to the controller.
    var consoleUser = true
    var interfaceFour = InterfaceFourState()
    /// Keys and mouse (docs/plans/app-profiles-plan.md, "K"): some control of the mapping in force sends a key, a mouse button, a wheel step or
    /// a stick choice, so the engine needs macOS's permission to post events.
    var keysNeeded = false
    /// `CGPreflightPostEventAccess()` as the engine last read it (at its start, then every 5 s while `keysNeeded`). While false the engine posts
    /// nothing, and the screens say so with a button that opens that list in Privacy & Security (`PostEventPermission.listName`). An engine without keys never sets it.
    var keysAllowed = false
    /// How keys and mouse go out (`KeysPath`); `keysAllowed` is "keys can be sent now" (true on the driver path). nil in a file of an older engine.
    var keysPath: KeysPath?
    /// The driver's keyboard (slot 1) and mouse (slot 2): the Developer-only Driver menu shows them. Off in a file of an older engine.
    var keyboardDevice = KeyDeviceState.off
    var mouseDevice = KeyDeviceState.off
    /// What the app shows of the controller (battery, slot, sleep setting, who changed it).
    var controller = EngineControllerReadout()
    /// The pad identity published now (nil: none, or one is being made) and a sentence about the pad (a refused PlayStation pad replaced by the
    /// Xbox pad, another pad with its IDs). The app's Developer reader and judge follow `padIdentity`; Developer shows `padNote`.
    var padIdentity: String?
    var padNote: String?
    /// Whose identity `padIdentity` is (a `DeviceRegistry` id): the controller that drives the pad, while the pad shows its identity (additive; nil
    /// with the Envision alone, during a pad trial and while a refused PlayStation pad is replaced by the Xbox one).
    var padIdentityDevice: String?
    /// Every controller the engine reads for the pad, with who drives it (additive; nil while the Envision is the only one registered).
    var devices: [EngineDeviceStatus]?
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
        controllerOn = try c.decodeIfPresent(Bool.self, forKey: .controllerOn) ?? false
        consoleUser = try c.decodeIfPresent(Bool.self, forKey: .consoleUser) ?? true
        controller = try c.decodeIfPresent(EngineControllerReadout.self, forKey: .controller) ?? EngineControllerReadout()
        interfaceFour = try c.decodeIfPresent(InterfaceFourState.self, forKey: .interfaceFour) ?? InterfaceFourState()
        keysNeeded = try c.decodeIfPresent(Bool.self, forKey: .keysNeeded) ?? false
        keysAllowed = try c.decodeIfPresent(Bool.self, forKey: .keysAllowed) ?? false
        keysPath = try? c.decodeIfPresent(KeysPath.self, forKey: .keysPath)
        keyboardDevice = (try? c.decodeIfPresent(KeyDeviceState.self, forKey: .keyboardDevice)) ?? .off
        mouseDevice = (try? c.decodeIfPresent(KeyDeviceState.self, forKey: .mouseDevice)) ?? .off
        padIdentity = try? c.decodeIfPresent(String.self, forKey: .padIdentity)
        padNote = try? c.decodeIfPresent(String.self, forKey: .padNote)
        padIdentityDevice = try? c.decodeIfPresent(String.self, forKey: .padIdentityDevice)
        devices = try? c.decodeIfPresent([EngineDeviceStatus].self, forKey: .devices)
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
    private var lastAnnounced: EngineControllerStatus?
    private var timer: DispatchSourceTimer?
    /// Called on `queue` with the report whenever its significant part differs from the one announced before (the first report
    /// too), after it was built: the engine pushes it to the app as a link event, so the app does not wait for the file.
    var onSignificantChange: ((EngineControllerStatus) -> Void)?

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
        if lastAnnounced?.significant != r.significant {
            lastAnnounced = r
            onSignificantChange?(r)
        }
        if write(r) { lastWritten = r }
        else {
            lastWritten = nil                                   // not written: the next change or retry writes it
            queue.asyncAfter(deadline: .now() + retryAfter) { [weak self] in self?.flush(force: false) }
        }
    }
}
