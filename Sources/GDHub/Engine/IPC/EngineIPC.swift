import Foundation

/// The wire of the engine link (controller-in-engine-plan, C2, built on engine-agent-plan §5): `NSXPCConnection` to the Mach
/// service the plist declares, two `@objc` methods that carry JSON, so a new command needs no new selector. Everything here
/// is Foundation only: the engine and the app both compile it, and the tests round-trip it without a live service.
enum EngineIPC {
    /// Bumped only for a change an older end cannot read. New commands and new fields are additive.
    static let version = 1
    static var machService: String { GDHubID.engineMachService }
    /// A read gets its answer within this long, else the asker is told "timeout" (a controller write may wait up to 60 s, so
    /// it is not a read: see `EngineCommand.Kind.operation`).
    static let readDeadline: TimeInterval = 3
    /// No operation may ask for a longer deadline than this (the longest run deadline today is 60 s).
    static let maxOperationDeadline: TimeInterval = 120

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try e.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }
}

/// Exported by the engine on every connection.
@objc protocol EngineXPC {
    /// `payload` is an `EngineCommand`, the reply an `EngineReply`.
    func request(_ payload: Data, reply: @escaping (Data) -> Void)
}

/// Exported by the app on the same connection.
@objc protocol EngineClientXPC {
    /// `payload` is an `EngineEvent`.
    func event(_ payload: Data)
}

/// An engine process, told apart from the next one that takes its place: its pid and the time it started (a pid is reused;
/// the pair is not, within the 2 s `ProcessLiveness` allows). `hello` carries it, and a client that sees another one after a
/// reconnect knows the engine restarted.
struct EngineInstanceID: Codable, Equatable, Hashable, Sendable, CustomStringConvertible {
    var pid: Int32
    var startedAtMs: Int64

    static func current() -> EngineInstanceID {
        let pid = getpid()
        let start = ProcessLiveness.startTime(pid: pid) ?? 0
        return EngineInstanceID(pid: pid, startedAtMs: Int64((start * 1000).rounded()))
    }

    var description: String { "\(pid)-\(startedAtMs)" }
}

/// The engine's answer to `hello`.
struct EngineHello: Codable, Equatable, Sendable {
    var ipcVersion: Int
    var instance: EngineInstanceID
    /// Whether this peer may send commands that change the controller (decided by `EnginePeerPolicy`).
    var mayChangeController: Bool
}

/// What a pad trial does with the pad's test pattern (`EngineCommand.padTrial`).
enum PadTrialPattern: String, Codable, Equatable, Sendable, CaseIterable {
    /// Stops a pattern that runs.
    case off
    /// The pattern once, without Guide.
    case once
    /// The pattern again and again (3 s apart), without Guide.
    case loop
    /// One press of Guide (about 300 ms).
    case guideOnce
}

enum EngineCommand: Codable, Equatable, Sendable {
    /// First message of a connection (and again after an interruption). A version that differs is answered `ok:false`.
    case hello(ipcVersion: Int)
    /// A read: the engine's controller status, as the status file has it.
    case readStatus
    /// A command that changes the controller. The engine answers "accepted" at once and reports the result later as
    /// `EngineEvent.operationFinished`, within `deadlineSeconds`. The generic form is kept for what C3b adds (Developer mode's
    /// lease and its steps); the typed operations below replace it where it fits.
    case controllerOp(opID: String, name: String, deadlineSeconds: Double)
    /// Applies a sleep preset to the controller (an operation: the sequence takes seconds). Only from the installed app.
    case applySleep(opID: String, setting: SleepSetting)
    /// The Controller menu's "Give the controller back its own settings" (an operation: a restore takes up to 10 s). Only from
    /// the installed app.
    case giveBack(opID: String)
    /// A Profile press just ended: the engine reads the slot soon. A read (it changes nothing); answered at once.
    case refreshProfile
    /// The Controller menu's "Let GDHub run the controller" (docs/plans/app-profiles-plan.md, P2): the engine stores the setting; on, it
    /// sets the hold up when the controller is on; off, it gives the controller back first (an operation: a restore takes seconds). Only
    /// from the installed app.
    case holdSetting(opID: String, on: Bool)
    /// The app's "editing" level (docs/plans/app-profiles-plan.md, P5): on while Mapping mode, a learn, Edit layout or a Developer run is open;
    /// the engine switches no profile while it is on. A level, not a command to change the controller, so it is answered at once like a read; it
    /// ends with the connection that set it. Only from the installed app. An engine that does not know it answers "unsupported command" and an older
    /// app never sends it: the protocol version stays 1.
    case setEditing(on: Bool)
    /// A Developer run is open (docs/plans/omega-plan.md, O7d): the level apart from `setEditing`, which Mapping and Profiles hold too. The engine's
    /// touchpad-as-trackpad works while Mapping is open and with GDHub in front, but not in a Developer run, which owns the mouse. Held like
    /// `setEditing`: answered at once, ends with the connection that set it, only from the installed app. Additive: an older engine answers
    /// "unsupported command" and the protocol version stays 1.
    case setDeveloperRun(on: Bool)
    /// Developer mode's row 24 (`keys-mouse-reach`, docs/plans/app-profiles-plan.md, "K"): if the engine may post keyboard and mouse events, it
    /// waits 5 s, types `gdhub`, moves the pointer in a 200 px square (10 steps a side, deltas set) and right-clicks. An operation (it takes
    /// over 6 s): answered "accepted" at once, the result comes as `operationFinished`; refused with a reason in words when the permission is
    /// missing. Only from the installed app. Additive: an older engine answers "unsupported command" and the protocol version stays 1.
    case postTestInput(opID: String)
    /// Row 24 version 3: like `postTestInput`, but after 5 s the engine types HID usage 0x35, a space (0x2C) and usage 0x64 (the keys whose
    /// characters depend on the keyboard type), with a short gap between presses. Same gates, answer and deadline. Additive.
    case postTestKeys(opID: String)
    /// Row 24 version 3: like `postTestInput`, but after 5 s the engine turns the wheel 5 steps up (the Wheel up output's step), 100 ms apart.
    /// Same gates, answer and deadline. Additive.
    case postTestWheel(opID: String)
    /// Developer mode's rows 22-24 (docs/plans/app-profiles-plan.md, "Templates"): the engine holds a set of test profiles for the run (Red, Blue,
    /// White; with `app`, a bundle id, that app has its own list) and composes from it instead of from the owner's profiles; off, or when the
    /// connection ends, everything is put back. The owner's profiles file is never written. A level like `setEditing`: answered at once, ends with
    /// the connection that set it, only from the installed app. Additive: an older engine answers "unsupported command" and the protocol version
    /// stays 1.
    case setTestProfiles(on: Bool, app: String?)
    /// The profile chip's menu, "Edit mapping" and a deleted profile's replacement (docs/plans/app-profiles-plan.md, "UI (P6)"): switch to profile `id` now,
    /// as a press of Profile + G would. The engine writes only its state file (`state/profiles-state.json`), never the profiles file. Not held by the
    /// editing level (the owner asked for it). Refused for an id that names no profile. Answered at once like a read; only from the installed app.
    /// Additive: an older engine answers "unsupported command" and the protocol version stays 1.
    case selectProfile(id: String)
    /// The same for a controller other than the Envision (docs/plans/omega-plan.md, O7): switch controller `device`'s (a `DeviceRegistry` id) active
    /// profile to `id` now. Each controller has its own profiles and its own active profile (V3-Q2), so the id names a profile of that controller;
    /// one that does not is refused. Answered like `selectProfile`. Additive: an older engine answers "unsupported command" and the protocol
    /// version stays 1.
    case selectDeviceProfile(device: String, id: String)
    /// Developer's "Hold a test key for 10 s" (docs/plans/driver-keyboard-mouse-plan.md, D8): the engine holds F18 (HID 0x6D) for `seconds`
    /// through the way keys go out now (the driver's keyboard, or events) and then lets go. It is how the stuck-key release is measured with
    /// `kill -STOP` on the engine, without anyone's hands. Answered at once (the key is down when it answers); refused with the reason in
    /// words when nothing can be sent. Only from the installed app. Additive: an older engine answers "unsupported command" and the protocol
    /// version stays 1.
    case holdTestKey(seconds: Double)
    /// Developer's PlayStation pad trial (docs/plans/ps-pad-identity-plan.md, D4). `identity` non-nil publishes that pad identity for this connection
    /// WITHOUT saving it (`vhid.pad.identity` and `vhid.pad.enabled` are never written, so an engine restart publishes the stored identity),
    /// after noting what was published before (an identity or no pad); `identity` nil puts that earlier state back. `pattern` starts or stops the
    /// pad's test pattern (without Guide) once the pad is published, or presses Guide once. Everything the trial set is undone when this
    /// connection ends. Answered when the pad is up (within `padTrialDeadline`), with the published identity in the reply. Only from the installed
    /// app. Additive: an older engine answers "unsupported command" and the protocol version stays 1.
    case padTrial(identity: String?, pattern: PadTrialPattern)
    /// A listening row's read-only interface lease (docs/plans/omega-plan.md V3.3): "let go of interface `interface` of device `device`" (a
    /// `DeviceRegistry` id). The engine's reader of that USB interface destroys it and answers only after that returned, so the row's own tap
    /// can open it; the reader opens it again under its retry rule when the lease is taken back or its connection ends. It is separate from the
    /// controller lease and from `DevInputPathControl`: no controller operation, no consent, nothing of the takeover or the hold. A listening
    /// row asks for it for every template whose match lists `usbInterfaces`. Answered like a read, for any peer. Additive: an older engine
    /// answers "unsupported command" and the protocol version stays 1.
    case releaseInterface(device: String, interface: Int)
    /// The row is over (Stop, the run's end, Back past the first step): the engine takes the interface back. Also answered like a read.
    case takeInterfaceBack(device: String, interface: Int)
    /// A Developer check's probe of the key silence (docs/plans/omega-plan.md V3.5, P2): the engine switches off the keys of the G-keys named in
    /// `controls` (control ids of the layout: "g1") on controller `device`'s receiver, whatever its readers do, until `controls` is empty (cleared),
    /// the connection ends, or the app asks again. Only those keys, never mid-press (a change waits for the key to be let go; the answer says so).
    /// A system change, so only from the installed app. Additive: an older engine answers "unsupported command" and the version stays 1.
    case keyMuteProbe(device: String, controls: [String])
    /// The input mirror (docs/plans/omega-plan.md V3-Q5, O3c): "send me controller `device`'s (a `DeviceRegistry` id) input as it changes". Answered
    /// like a read, for any peer (it reads, it changes nothing). From the answer on, the engine sends `EngineEvent.inputChanges` to this connection
    /// (see `EngineInputMirrorWire.swift`); it ends with `unsubscribeInput` and with the connection, and while no connection is subscribed the
    /// engine's pad path does nothing for it. Additive: an older engine answers "unsupported command" and the protocol version stays 1.
    case subscribeInput(device: String)
    /// Ends the subscription (answered ok also when there was none).
    case unsubscribeInput(device: String)
    /// The TrackPad Shifters' zones alone (docs/plans/omega-plan.md, O7h): like `subscribeInput`, but the engine sends this connection only the entries of the
    /// TrackPad Shifters (`EngineInputEntry.isZone`: which shifter decides with its zones and label, which zone is pressed), and the snapshot of them at
    /// the answer. It is for the strip on the Mac's screen, which stays subscribed all the time: while only zone subscribers exist, the engine's pad
    /// path does nothing for the mirror but its nil check (no frame is encoded). Answered like a read, for any peer. Independent of `subscribeInput`: a
    /// connection may have both. Additive: an older engine answers "unsupported command" and the protocol version stays 1.
    case subscribeZones(device: String)
    /// Ends it (answered ok also when there was none).
    case unsubscribeZones(device: String)

    // Developer mode's controller lease (C3b). The lease lives in the engine, on `ControlActor`, bound to the connection that began it;
    // every command below changes (or may change) the controller, so only the installed app is let through (`EnginePeerPolicy`).
    // They run in the order sent: the answer to one is the app's cue to send the next.
    /// Asks for the lease. Answered `ok`, or `ok:false` with the refusal in words (`ControllerTakeover.beginRefusal`'s).
    case leaseBegin(owner: String)
    /// The owner said yes in the app: writes are allowed from now on.
    case leaseConsent
    /// One operation of the lease. Accepted at once; the record comes as `EngineEvent.operationResult` within 60 s.
    case leaseOp(opID: String, op: ControllerOp)
    /// The converging restore at the run's end (the lease goes on afterwards). Accepted at once; the record comes as an event within 10 s.
    case leaseRestore(opID: String)
    /// The owner's power step starts (`on`) or ends: the controller going off and on meanwhile is not a reason to restore.
    case leasePowerStepSuspend(on: Bool)
    /// Gives the lease up; a controller that is still changed is restored.
    case leaseEnd

    enum Kind: Equatable { case hello, read, operation, lease }

    var kind: Kind {
        switch self {
        case .hello: return .hello
        case .readStatus, .refreshProfile, .setEditing, .setDeveloperRun, .setTestProfiles, .selectProfile, .selectDeviceProfile, .keyMuteProbe, .holdTestKey, .padTrial, .releaseInterface,
             .takeInterfaceBack, .subscribeInput, .unsubscribeInput, .subscribeZones, .unsubscribeZones: return .read
        case .controllerOp, .applySleep, .giveBack, .holdSetting, .leaseOp, .leaseRestore, .postTestInput, .postTestKeys, .postTestWheel: return .operation
        case .leaseBegin, .leaseConsent, .leasePowerStepSuspend, .leaseEnd: return .lease
        }
    }

    /// Seconds an operation may take before the result event says "deadline".
    static let applySleepDeadline: TimeInterval = 30
    static let giveBackDeadline: TimeInterval = 20
    static let holdSettingDeadline: TimeInterval = 20
    /// The 5 s wait, 5 keys, 40 pointer steps and the click (about 7 s), with room.
    static let postTestInputDeadline: TimeInterval = 30
    /// A lease for a Developer run that changes the controller waits while the controller-hold gives the controller back (a restore of
    /// up to 10 s), so its answer gets longer than a read's.
    static let leaseBeginDeadline: TimeInterval = 15
    /// A pad trial waits for the pad to be up (an identity switch is a destroy, a 0.3 s gap and a create, up to about 2.3 s with the driver's retries).
    static let padTrialDeadline: TimeInterval = 8

    /// How long the answer to this command may take, on both ends of the link.
    var replyDeadline: TimeInterval {
        if case .leaseBegin = self { return Self.leaseBeginDeadline }
        if case .padTrial = self { return Self.padTrialDeadline }
        return EngineIPC.readDeadline
    }
    /// The run's own deadlines (`DevRunCore.Timing`): an op 60 s, the run's restore 10 s.
    static let leaseOpDeadline: TimeInterval = 60
    static let leaseRestoreDeadline: TimeInterval = 10
}

struct EngineReply: Codable, Equatable, Sendable {
    var ok: Bool
    var error: String?
    /// An operation was taken: its result comes as an event carrying `opID`.
    var accepted = false
    var opID: String?
    var hello: EngineHello?
    var status: EngineControllerStatus?
    /// The pad identity published when a pad trial answered (nil: none is up), and the sentence about the pad if there is one (a refused
    /// PlayStation pad that the Xbox pad replaced, another pad with its IDs).
    var padIdentity: String?
    var padNote: String?
    /// What the engine says in words about a command that was taken (the key silence's probe: "set", or "waits for G1 to be let go"). Additive.
    var note: String?

    init(ok: Bool, error: String? = nil, accepted: Bool = false, opID: String? = nil, hello: EngineHello? = nil,
         status: EngineControllerStatus? = nil, padIdentity: String? = nil, padNote: String? = nil, note: String? = nil) {
        self.note = note
        self.padIdentity = padIdentity
        self.padNote = padNote
        self.ok = ok
        self.error = error
        self.accepted = accepted
        self.opID = opID
        self.hello = hello
        self.status = status
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        accepted = try c.decodeIfPresent(Bool.self, forKey: .accepted) ?? false
        opID = try c.decodeIfPresent(String.self, forKey: .opID)
        hello = try c.decodeIfPresent(EngineHello.self, forKey: .hello)
        status = try c.decodeIfPresent(EngineControllerStatus.self, forKey: .status)
        padIdentity = try c.decodeIfPresent(String.self, forKey: .padIdentity)
        padNote = try c.decodeIfPresent(String.self, forKey: .padNote)
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }

    static func failure(_ message: String) -> EngineReply { EngineReply(ok: false, error: message) }
}

enum EngineEvent: Codable, Equatable, Sendable {
    /// The result of an accepted operation: `ok:false` with `detail` "deadline" when it did not finish in time.
    case operationFinished(opID: String, ok: Bool, detail: String?)
    /// The engine's controller status changed in a way the screens show (the same report the status file holds): sent to every
    /// connection, so the app does not wait for the file. The file stays the source for a display-only copy.
    case controllerStatus(EngineControllerStatus)
    /// The result of an accepted lease operation (`leaseOp`, `leaseRestore`). A deadline still comes as `operationFinished` with
    /// `ok:false` and "deadline", since there is no result then.
    case operationResult(opID: String, result: EngineLeaseResult)
    /// The guard gave the controller back for a reason of its own (a power cycle, the Mac's sleep, the menu, SIGTERM): the lease is
    /// over and the run ends. Sent to the connection that held the lease only. `reason` is `ControllerRestoreReason.rawValue`.
    case restoredEarly(reason: String, record: EngineLeaseRestoreRecord)
    /// The engine read the controller's profile slot (nil = cleared), with the time on `CLOCK_UPTIME_RAW` ns. Every reading, also one
    /// that repeats the value: Developer mode is told each one. Sent to every connection.
    case profileSlot(slot: Int?, tNs: UInt64)
    /// The published pad identity changed (docs/plans/ps-pad-identity-plan.md, D4): `id` is the identity now published (nil: no pad), `note` the
    /// sentence about the pad if there is one. Sent to every connection; the app's Developer reader and judge follow it, never the defaults
    /// key. An app that does not know it never sees it from an older engine.
    case padIdentity(id: String?, note: String?)
    /// The input mirror (`EngineCommand.subscribeInput`): changes of controller `device`'s input, in the order the engine saw them, each entry with its
    /// engine time. Sent only to a connection that subscribed. An app that does not know it never gets it from an older engine; an older app
    /// ignores an event it cannot decode.
    case inputChanges(device: String, entries: [EngineInputEntry])
}
