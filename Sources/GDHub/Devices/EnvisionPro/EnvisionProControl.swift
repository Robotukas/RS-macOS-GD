import Foundation
import os

/// Controller sleep setting as the app presents it.
enum SleepSetting: Hashable, Codable {
    case off
    case minutes(Int)

    /// On the wire (the engine's status file and the link): "off" or "minutes:30".
    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        if text == "off" { self = .off; return }
        if text.hasPrefix("minutes:"), let n = Int(text.dropFirst("minutes:".count)) { self = .minutes(n); return }
        throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown sleep setting \(text)"))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .off: try c.encode("off")
        case .minutes(let n): try c.encode("minutes:\(n)")
        }
    }

    /// The presets offered in the UI, in display order.
    static let presets: [SleepSetting] = [.off, .minutes(5), .minutes(10), .minutes(15), .minutes(30), .minutes(60)]

    var isPreset: Bool { Self.presets.contains(self) }

    /// Segment / menu label for a preset.
    var presetLabel: String {
        switch self {
        case .off: return "Off"
        case .minutes(let n): return "\(n) min"
        }
    }

    /// What is shown for the value the controller holds ("Custom (N min)" when it is not a preset).
    var displayText: String {
        isPreset ? presetLabel : "Custom (\(minutesValue) min)"
    }

    private var minutesValue: Int {
        if case .minutes(let n) = self { return n }
        return 0
    }

    /// Property writes that apply this setting, in order: (property, value).
    var propertyWrites: [(property: UInt8, value: UInt32)] {
        switch self {
        case .off:
            return [(BragiProperty.sleepEnabled, 0)]
        case .minutes(let n):
            return [(BragiProperty.sleepEnabled, 1), (BragiProperty.sleepTimerMs, UInt32(max(n, 0)) * 60_000)]
        }
    }

    /// Interprets what the controller reports. Timers that are not a whole number of minutes round to nearest.
    static func from(enabled: UInt32, timerMs: UInt32) -> SleepSetting {
        if enabled == 0 { return .off }
        return .minutes(Int((Double(timerMs) / 60_000).rounded()))
    }
}

enum BragiProperty {
    static let mode: UInt8 = 0x03
    static let sleepEnabled: UInt8 = 0x0D
    static let sleepTimerMs: UInt8 = 0x0E
    static let battery: UInt8 = 0x0F
}

enum BragiTarget {
    static let receiver: UInt8 = 0x08
    static let controller: UInt8 = 0x09
}

/// Pure packet encode / decode for the Corsair "Bragi" control channel.
enum BragiPacket {
    static let outputReportID: UInt8 = 0x02
    static let inputReportID: UInt8 = 0x01
    static let reportLength = 64
    static let cmdSet: UInt8 = 0x01
    static let cmdGet: UInt8 = 0x02
    static let statusOK: UInt8 = 0
    static let statusRejected: UInt8 = 9

    struct Reply: Equatable {
        /// Reply source: false = receiver (00), true = controller (01).
        let fromController: Bool
        let echo: UInt8
        let status: UInt8
        /// The first four bytes after the status, little endian (what a property GET answers with).
        let value: UInt32
        /// Everything after the status byte, up to the end of the report (the data of a handle read).
        var payload: [UInt8] = []
        var isOK: Bool { status == BragiPacket.statusOK }
        /// The whole report as it came: `01 <source> <echo> <status> <payload>`.
        var raw: [UInt8] { [BragiPacket.inputReportID, fromController ? 1 : 0, echo, status] + payload }
    }

    // Handle commands (a resource opened as a handle, then written or read; the numbers of the handles and resources are the
    // device description's).
    static let cmdClose: UInt8 = 0x05
    static let cmdWrite: UInt8 = 0x06
    static let cmdRead: UInt8 = 0x08
    static let cmdProbe: UInt8 = 0x09
    static let cmdOpen: UInt8 = 0x0D
    /// The commands that work on a handle: their replies can be slow (a flash write), so they have their own wait.
    static let handleCommands: Set<UInt8> = [0x0D, 0x05, 0x06, 0x07, 0x08, 0x09]
    static func isHandleCommand(_ command: UInt8) -> Bool { handleCommands.contains(command) }

    /// The most data one write frame holds: the report ID, the target and `06 <handle> <length LE32>` come first.
    static let maxWriteData = reportLength - 2 - 6

    /// The command bytes (after the target) of each handle command; the frames below wrap them like every other request.

    /// `0D <handle> <resource>`.
    static func openCommand(handle: UInt8, resource: UInt8) -> [UInt8] { [cmdOpen, handle, resource] }

    /// `05 01 <handle>`.
    static func closeCommand(handle: UInt8) -> [UInt8] { [cmdClose, 0x01, handle] }

    /// `06 <handle> <length LE32> <data>`; nil when the data does not fit one frame.
    static func writeCommand(handle: UInt8, data: [UInt8]) -> [UInt8]? {
        guard data.count <= maxWriteData else { return nil }
        return [cmdWrite, handle] + le32(UInt32(data.count)) + data
    }

    /// `09 <handle>`.
    static func probeCommand(handle: UInt8) -> [UInt8] { [cmdProbe, handle] }

    /// `08 <handle>`.
    static func readCommand(handle: UInt8) -> [UInt8] { [cmdRead, handle] }

    /// `01 <property> 00 <value LE32>`.
    static func setCommand(property: UInt8, value: UInt32) -> [UInt8] { [cmdSet, property, 0x00] + le32(value) }

    /// `02 <property>`.
    static func getCommand(property: UInt8) -> [UInt8] { [cmdGet, property] }

    static func open(target: UInt8, handle: UInt8, resource: UInt8) -> [UInt8] {
        frame(target: target, command: openCommand(handle: handle, resource: resource))
    }

    static func close(target: UInt8, handle: UInt8) -> [UInt8] {
        frame(target: target, command: closeCommand(handle: handle))
    }

    /// Nil when the data does not fit one frame.
    static func write(target: UInt8, handle: UInt8, data: [UInt8]) -> [UInt8]? {
        writeCommand(handle: handle, data: data).map { frame(target: target, command: $0) }
    }

    static func probe(target: UInt8, handle: UInt8) -> [UInt8] {
        frame(target: target, command: probeCommand(handle: handle))
    }

    static func read(target: UInt8, handle: UInt8) -> [UInt8] {
        frame(target: target, command: readCommand(handle: handle))
    }

    /// The keep-alive: the one command byte of the device description, to one target.
    static func heartbeat(target: UInt8, command: UInt8) -> [UInt8] {
        frame(target: target, command: [command])
    }

    static func get(target: UInt8, property: UInt8) -> [UInt8] {
        frame(target: target, command: getCommand(property: property))
    }

    static func set(target: UInt8, property: UInt8, value: UInt32) -> [UInt8] {
        frame(target: target, command: setCommand(property: property, value: value))
    }

    /// `02 <target> <command…>` zero-padded to 64 bytes (report ID included).
    static func frame(target: UInt8, command: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: reportLength)
        out[0] = outputReportID
        out[1] = target
        for (i, b) in command.enumerated() where 2 + i < reportLength { out[2 + i] = b }
        return out
    }

    static func le32(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }

    /// Decodes `01 <00|01> <echo> <status> <value LE…>`; `bytes` includes the report ID.
    static func decode(_ bytes: [UInt8]) -> Reply? {
        guard bytes.count >= 4, bytes[0] == inputReportID, bytes[1] <= 1 else { return nil }
        var value: UInt32 = 0
        for i in 0..<4 where 4 + i < bytes.count { value |= UInt32(bytes[4 + i]) << UInt32(8 * i) }
        return Reply(fromController: bytes[1] == 1, echo: bytes[2], status: bytes[3], value: value,
                     payload: Array(bytes.dropFirst(4)))
    }

    /// Does `reply` answer a request sent to `target` with command byte `command`?
    static func matches(_ reply: Reply, target: UInt8, command: UInt8) -> Bool {
        reply.fromController == (target == BragiTarget.controller) && reply.echo == command
    }
}

/// Delayed work on the control's actor, behind a seam so tests drive the control's waits (request timeout, the pause after a
/// timeout, the press-triggered read) with a clock they advance themselves instead of sleeping. `after` returns a closure
/// that cancels the work if it has not run yet.
struct ControlScheduler {
    var after: @ControlActor (_ delay: TimeInterval, _ work: @escaping @ControlActor () -> Void) -> () -> Void

    static let real = ControlScheduler { delay, work in ControlActor.after(delay, work) }
}

/// What the screens show of the control channel. The control hands a copy to its sink (`EnvisionProControl.statusSink`)
/// whenever one of these changes; it never holds a UI object itself.
struct ControlStatus: Equatable, Sendable {
    var batteryPercent: Double?
    var sleepSetting: SleepSetting?
    /// The controller's active onboard profile slot (0, 1, 2 ... in the order of the lights description's slots); nil while
    /// the controller is not active, before the first read, or when the description has no profile read. A failed read or a
    /// value outside the description's slots keeps the last value.
    var profileSlot: Int?
    /// Counts every assignment of `profileSlot`, a reading that repeats the value too: Developer mode needs to see a
    /// repeated reading, which a plain copy of the value would not show.
    var profileReadings = 0
    var isBusy = false
    var lastError: String?
}

/// Serial request/response client for the controller's control channel, and the controller state it reads (battery, sleep
/// timer, active profile slot). It runs on `ControlActor` and holds no UI object: the screens read a mirror that the
/// `statusSink` feeds.
@ControlActor
final class EnvisionProControl {
    /// The state as the screens see it; every change goes to `statusSink`.
    private(set) var status = ControlStatus()
    var batteryPercent: Double? { status.batteryPercent }
    var sleepSetting: SleepSetting? { status.sleepSetting }
    var profileSlot: Int? { status.profileSlot }
    var isBusy: Bool { status.isBusy }
    var lastError: String? { status.lastError }

    // Wiring and settings: set once by the app (or by a test between two awaits), before the control has work, and read on the
    // actor. They are `nonisolated(unsafe)` so that the app's setup (on the main actor) can assign them in plain code.
    /// Sends a 64-byte output report (ID first) on the actor. Returns false if there is no control interface or the send failed.
    nonisolated(unsafe) var send: (@ControlActor ([UInt8]) -> Bool)?
    /// Where the status goes on every change (called on the actor; the receiver hops to its own thread).
    nonisolated(unsafe) var statusSink: (@Sendable (ControlStatus) -> Void)?
    nonisolated(unsafe) var timeout: TimeInterval = 0.6
    nonisolated(unsafe) var batteryRefreshInterval: TimeInterval = 60
    /// After a request times out the next one waits this long, and replies that arrive meanwhile are dropped: a Bragi reply
    /// carries no property id, so a late answer would be credited to the next request.
    nonisolated(unsafe) var strayDrain: TimeInterval = 0.3
    /// Handle commands (open, write, read, close, probe) wait this long for their answer and, after a timeout, drop replies
    /// for `handleDrain`: a flash write answers slowly, and its late reply must not be credited to the next request.
    nonisolated(unsafe) var handleTimeout: TimeInterval = 2
    nonisolated(unsafe) var handleDrain: TimeInterval = 1
    /// How long after a Profile release the slot is read (several releases inside the window give one read).
    nonisolated(unsafe) var profilePressDelay: TimeInterval = 0.25
    /// When the slot has not moved after that read, one more read this long after it.
    nonisolated(unsafe) var profileFollowUpDelay: TimeInterval = 1.0
    /// What the device's lights are (read target and property of the profile slot, the slots themselves).
    nonisolated let lights: LightsDescription
    private let scheduler: ControlScheduler

    /// Whether background reads (battery, profile slot, the first read after the controller turns on) may go out now. The
    /// takeover says no while a Developer run asked for quiet and while another copy of the app has changed the controller.
    /// Asked at the moment of the read, so it may look at the in-flight file; the takeover is on this actor, so it answers in place.
    nonisolated(unsafe) var readGate: @ControlActor () -> Bool = { true }
    /// Whether the sleep setting may be applied now (no while the controller is changed).
    nonisolated(unsafe) var applyGate: @ControlActor () -> Bool = { true }
    /// True while the controller-hold keeps the controller in software mode (the takeover says so). The 60 s reads of the onboard slot
    /// and the read after a Profile release stop meanwhile (in software mode Profile does not step the slot, and the bar shows the
    /// hold's colour), and a sleep preset is written without the closing mode-1 step.
    nonisolated(unsafe) var holdActive: @ControlActor () -> Bool = { false }
    /// Called after the controller became active or inactive (the takeover watches for a power cycle).
    nonisolated(unsafe) var onActiveChange: (@ControlActor (Bool) -> Void)?

    // Two values that the app and the tests read from any thread; behind locks, written only through the functions below.
    private nonisolated let activeFlag = OSAllocatedUnfairLock(initialState: false)
    private nonisolated let linkedFlag = OSAllocatedUnfairLock(initialState: true)

    /// Requests queued or in flight (`enqueue` counts them, the end of each takes it off).
    private nonisolated let outstanding = OSAllocatedUnfairLock(initialState: 0)

    /// True when no request is queued or in flight. Tests wait for it; nothing in the app does.
    nonisolated var isIdle: Bool { outstanding.withLock { $0 } == 0 }

    /// True while the controller is active (set by `statusChanged`).
    nonisolated var isActive: Bool { activeFlag.withLock { $0 } }

    /// Whether the control interface that answers is the linked controller's (the app sets this from the HID monitor's device
    /// list; true where there is only one). Nothing from the takeover is sent while it is false.
    nonisolated var channelLinked: Bool { linkedFlag.withLock { $0 } }
    nonisolated func setChannelLinked(_ linked: Bool) { linkedFlag.withLock { $0 = linked } }

    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "control")

    private struct Pending {
        let id: Int
        let target: UInt8
        let command: UInt8
        let continuation: CheckedContinuation<BragiPacket.Reply?, Never>
        let cancelTimeout: () -> Void
    }

    private var pending: Pending?
    private var nextId = 0
    private var chain: Task<Void, Never>?
    private var queuedOps = 0
    private var cancelRefreshTimer: (() -> Void)?
    /// True from a request's timeout until `strayDrain` has passed: replies are dropped and the next request waits.
    private var draining = false
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []
    private var cancelDrain: (() -> Void)?
    private var cancelProfileDebounce: (() -> Void)?
    private var cancelProfileFollowUp: (() -> Void)?

    /// Nonisolated so the app (main actor) can build it; it only stores what it is given.
    nonisolated init(lights: LightsDescription = .bundled, scheduler: ControlScheduler = .real) {
        self.lights = lights
        self.scheduler = scheduler
    }

    /// Changes the status and hands the new one to the sink, if it differs from the old.
    private func update(_ change: (inout ControlStatus) -> Void) {
        let before = status
        change(&status)
        if status != before { statusSink?(status) }
    }

    // MARK: Lifecycle

    /// The controller became active (`active`) or stopped being active (off, asleep, not linked).
    func statusChanged(active: Bool) {
        guard active != isActive else { return }
        activeFlag.withLock { $0 = active }
        if active {
            Self.log.info("controller active: reading sleep, battery and profile")
            enqueue { control in
                guard control.readsAllowed() else { return }
                await control.readAll()
            }
            // A real timer on the actor's own queue (not the scheduler): the tests' clock does not drive it, as before.
            cancelRefreshTimer = ControlActor.every(batteryRefreshInterval) { [weak self] in self?.refreshPeriodic() }
        } else {
            cancelRefreshTimer?()
            cancelRefreshTimer = nil
            cancelProfileDebounce?(); cancelProfileDebounce = nil
            cancelProfileFollowUp?(); cancelProfileFollowUp = nil
            update {
                $0.batteryPercent = nil
                $0.sleepSetting = nil
                $0.profileSlot = nil
                $0.profileReadings += 1
                $0.lastError = nil
            }
            Self.log.info("controller not active: cleared values")
        }
        onActiveChange?(active)
    }

    /// Routes an input report; returns true if it answered the request in flight.
    func handleInputReport(_ bytes: [UInt8]) -> Bool {
        if draining, pending == nil, BragiPacket.decode(bytes) != nil { return true }     // a stray answer to a timed-out request
        guard let p = pending, let reply = BragiPacket.decode(bytes),
              BragiPacket.matches(reply, target: p.target, command: p.command) else { return false }
        pending = nil
        p.cancelTimeout()
        p.continuation.resume(returning: reply)
        return true
    }

    // MARK: Public operations

    /// The read gate, with a log line when it says no.
    private func readsAllowed() -> Bool {
        if readGate() { return true }
        Self.log.info("background read skipped: the controller is held by the takeover or another copy")
        return false
    }

    func refreshBattery() {
        guard isActive else { return }
        enqueue { control in
            guard control.readsAllowed() else { return }
            if let v = await control.getValue(BragiProperty.battery) { control.setBattery(v) }
        }
    }

    /// The 60 s tick: battery and profile slot, one request after the other in the serial queue.
    func refreshPeriodic() {
        guard isActive else { return }
        enqueue { control in
            guard control.readsAllowed() else { return }
            if let v = await control.getValue(BragiProperty.battery) { control.setBattery(v) }
            await control.readProfile()
        }
    }

    /// A Profile press just ended: read the slot once `profilePressDelay` after the last release (releases inside the window
    /// give one read), and once more `profileFollowUpDelay` after that read if the value had not moved. Does nothing when the
    /// controller is not active or the description has no profile read.
    func refreshProfileSoon() {
        guard isActive, profileRead != nil, !holdActive() else { return }
        cancelProfileDebounce?()
        cancelProfileFollowUp?(); cancelProfileFollowUp = nil
        cancelProfileDebounce = scheduler.after(profilePressDelay) { [weak self] in
            guard let self else { return }
            self.cancelProfileDebounce = nil
            guard self.isActive, !self.holdActive() else { return }
            self.enqueue { control in
                guard control.isActive, control.readsAllowed() else { return }
                let before = control.profileSlot
                await control.readProfile()
                if control.isActive, control.profileSlot == before { control.scheduleProfileFollowUp() }
            }
        }
    }

    private func scheduleProfileFollowUp() {
        cancelProfileFollowUp?()
        cancelProfileFollowUp = scheduler.after(profileFollowUpDelay) { [weak self] in
            guard let self else { return }
            self.cancelProfileFollowUp = nil
            guard self.isActive, !self.holdActive() else { return }
            self.enqueue { control in
                guard control.readsAllowed() else { return }
                await control.readProfile()
            }
        }
    }

    /// Applies a sleep preset. `completion` (on the actor) says whether it was done and the controller is back in its own mode; it
    /// is called at once with false when nothing was started (the controller is not active, or the gate says no).
    func apply(_ setting: SleepSetting, completion: (@ControlActor (Bool) -> Void)? = nil) {
        guard isActive, applyGate() else { completion?(false); return }
        enqueue {
            let ok = await $0.runApply(setting)
            completion?(ok)
        }
    }

    // MARK: Serialisation

    /// `busy: false` keeps the item out of `isBusy` (the keep-alive must not make a spinner flicker every few seconds).
    private func enqueue(busy: Bool = true, _ op: @escaping @ControlActor (EnvisionProControl) async -> Void) {
        if busy {
            queuedOps += 1
            update { $0.isBusy = true }
        }
        outstanding.withLock { $0 += 1 }
        let previous = chain
        chain = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await op(self)
            self.outstanding.withLock { $0 -= 1 }
            if busy {
                self.queuedOps -= 1
                if self.queuedOps == 0 { self.update { $0.isBusy = false } }
            }
        }
    }

    private func request(target: UInt8, command: [UInt8]) async -> BragiPacket.Reply? {
        await requestDetailed(target: target, command: command).reply
    }

    /// One request; `sent` is false when the frame could not be handed to the interface (nothing can come back then).
    /// Handle commands wait `handleTimeout` and drain for `handleDrain`; everything else uses `timeout` and `strayDrain`.
    private func requestDetailed(target: UInt8, command: [UInt8]) async -> (reply: BragiPacket.Reply?, sent: Bool) {
        // After a timeout the last request's answer may still be on its way: let it come and be dropped first.
        if draining { await withCheckedContinuation { drainWaiters.append($0) } }
        let packet = BragiPacket.frame(target: target, command: command)
        let handleOp = BragiPacket.isHandleCommand(command[0])
        let wait = handleOp ? handleTimeout : timeout
        let drain = handleOp ? handleDrain : strayDrain
        var wasSent = true
        let reply: BragiPacket.Reply? = await withCheckedContinuation { cont in
            nextId += 1
            let id = nextId
            let cancel = scheduler.after(wait) { [weak self] in
                guard let self, let p = self.pending, p.id == id else { return }
                self.pending = nil
                self.beginDrain(drain)
                p.continuation.resume(returning: nil)
            }
            pending = Pending(id: id, target: target, command: command[0], continuation: cont, cancelTimeout: cancel)
            guard send?(packet) == true else {
                // Not sent: nothing can come back, so no drain either.
                wasSent = false
                if let p = pending, p.id == id { pending = nil; cancel(); cont.resume(returning: nil) }
                return
            }
        }
        return (reply, wasSent)
    }

    // MARK: The takeover's way in

    /// One answered (or unanswered) frame of the takeover: what went out (`target` then the command bytes, no report ID and
    /// no padding), what came back, and the status the caller judges by.
    struct Exchange: Equatable {
        var sent: [UInt8]
        var reply: BragiPacket.Reply?
        /// The reply's status; `noReply` when nothing came back; `notSent` when nothing went out.
        var status: Int
        static let noReply = -1
        static let notSent = -2
        var isOK: Bool { status == 0 }
    }

    /// Sends one frame for the takeover and waits for its answer. Only inside `runExclusive` (the queue's turn). Nothing is
    /// sent while the controller is not active, or when the answering interface is not the linked controller's.
    func exchange(target: UInt8, command: [UInt8]) async -> Exchange {
        let sentBytes = [target] + command
        guard isActive, channelLinked else { return Exchange(sent: sentBytes, reply: nil, status: Exchange.notSent) }
        let r = await requestDetailed(target: target, command: command)
        guard r.sent else { return Exchange(sent: sentBytes, reply: nil, status: Exchange.notSent) }
        guard let reply = r.reply else {
            Self.log.error("takeover frame \(sentBytes.map { String($0, radix: 16) }.joined(separator: " "), privacy: .public): no reply")
            return Exchange(sent: sentBytes, reply: nil, status: Exchange.noReply)
        }
        return Exchange(sent: sentBytes, reply: reply, status: Int(reply.status))
    }

    /// Runs `body` as one item of the serial queue, between the other requests, and returns what it returns. A multi-frame
    /// sequence (close, open, write) is one body, so nothing else is sent in between.
    func runExclusive<T>(busy: Bool = true, _ body: @escaping @ControlActor (EnvisionProControl) async -> T) async -> T {
        await withCheckedContinuation { cont in
            enqueue(busy: busy) { control in cont.resume(returning: await body(control)) }
        }
    }

    /// A profile-slot reading taken by the takeover (a Developer run's `readProfile`): published like the periodic one.
    func noteProfileReading(_ raw: UInt32) { setProfileSlot(raw) }

    /// The description's profile read (target and property), nil when it has none.
    nonisolated var profileReadTarget: (target: UInt8, property: UInt8)? { profileRead }

    private func beginDrain(_ duration: TimeInterval) {
        draining = true
        cancelDrain?()
        cancelDrain = scheduler.after(duration) { [weak self] in
            guard let self else { return }
            self.cancelDrain = nil
            self.draining = false
            let waiters = self.drainWaiters
            self.drainWaiters = []
            for w in waiters { w.resume() }
        }
    }

    private func getValue(_ property: UInt8, target: UInt8 = BragiTarget.controller) async -> UInt32? {
        guard let r = await request(target: target, command: [BragiPacket.cmdGet, property]) else {
            Self.log.error("GET \(property, format: .hex) no reply")
            return nil
        }
        guard r.isOK else {
            Self.log.error("GET \(property, format: .hex) status \(r.status)")
            return nil
        }
        return r.value
    }

    private func setValue(_ property: UInt8, _ value: UInt32) async -> Bool {
        guard let r = await request(target: BragiTarget.controller,
                                    command: [BragiPacket.cmdSet, property, 0x00] + BragiPacket.le32(value)) else {
            Self.log.error("SET \(property, format: .hex)=\(value) no reply")
            return false
        }
        if !r.isOK { Self.log.error("SET \(property, format: .hex)=\(value) rejected, status \(r.status)") }
        return r.isOK
    }

    /// Per mille, as the controller reports it; anything outside 0...1000 is no reading (the last value stays).
    static let batteryRange: ClosedRange<UInt32> = 0...1000

    private func setBattery(_ tenths: UInt32) {
        guard isActive else { return }
        guard Self.batteryRange.contains(tenths) else {
            Self.log.error("battery value \(tenths) is out of range; ignored")
            return
        }
        update { $0.batteryPercent = Double(tenths) / 10 }
        Self.log.info("battery \(Double(tenths) / 10, format: .fixed(precision: 1))%")
    }

    // MARK: Profile slot

    /// The Bragi target and property of the active profile slot, from the lights description; nil when it has none.
    private nonisolated var profileRead: (target: UInt8, property: UInt8)? {
        guard let p = lights.profile, let t = p.readTarget, let prop = p.readProperty,
              let target = UInt8(exactly: t), let property = UInt8(exactly: prop), !p.slots.isEmpty else { return nil }
        return (target, property)
    }

    private func readProfile() async {
        guard isActive, !holdActive(), let read = profileRead else { return }
        if let v = await getValue(read.property, target: read.target) { setProfileSlot(v) }
    }

    /// A value outside the description's slots is no reading, and a read that finishes after the controller went quiet
    /// brings nothing back.
    private func setProfileSlot(_ raw: UInt32) {
        guard isActive else { return }
        guard let slots = lights.profile?.slots.count, let slot = Int(exactly: raw), slot < slots else {
            Self.log.error("profile slot value \(raw) is outside the described slots; ignored")
            return
        }
        if profileSlot != slot { Self.log.info("profile slot \(slot)") }
        update { $0.profileSlot = slot; $0.profileReadings += 1 }
    }

    // MARK: Sequences

    private func readAll() async {
        let enabled = await getValue(BragiProperty.sleepEnabled)
        let timer = await getValue(BragiProperty.sleepTimerMs)
        if let battery = await getValue(BragiProperty.battery) { setBattery(battery) }
        await readProfile()
        guard isActive else { return }
        if let enabled, let timer {
            let s = SleepSetting.from(enabled: enabled, timerMs: timer)
            update { $0.sleepSetting = s; $0.lastError = nil }
            Self.log.info("sleep enabled=\(enabled) timer=\(timer) ms -> \(s.displayText, privacy: .public)")
        } else {
            update { $0.lastError = "Could not read the controller's sleep setting" }
        }
    }

    private func runApply(_ setting: SleepSetting) async -> Bool {
        guard isActive else { return false }
        // Also covers an apply queued before the takeover began.
        guard applyGate() else {
            Self.log.notice("sleep setting not applied: the controller is changed (a Developer run or another copy of the app holds it)")
            return false
        }
        // Under the controller-hold the controller is already in software mode and has to stay there: the preset is written without
        // the closing mode-1 step.
        let underHold = holdActive()
        Self.log.info("applying sleep setting \(setting.displayText, privacy: .public)\(underHold ? " (under the hold)" : "", privacy: .public)")
        var failure: String?
        if await setValue(BragiProperty.mode, 2) {
            for w in setting.propertyWrites where failure == nil {
                if !(await setValue(w.property, w.value)) { failure = "The controller did not accept the sleep setting" }
            }
        } else {
            failure = "The controller did not accept the change"
        }
        // Always return to hardware mode, retrying once (not under the hold: software mode is what it keeps).
        if !underHold {
            var restored = await setValue(BragiProperty.mode, 1)
            if !restored { restored = await setValue(BragiProperty.mode, 1) }
            if !restored {
                failure = (failure.map { $0 + "; " } ?? "") + "could not restore hardware mode"
                Self.log.error("hardware mode NOT restored")
            }
        }
        await readAll()
        if let failure { update { $0.lastError = failure } }
        if let mode = await getValue(BragiProperty.mode) {
            Self.log.info("mode after apply: \(mode)")
        }
        return failure == nil
    }
}
