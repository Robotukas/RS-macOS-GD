import Foundation

// K1b of docs/plans/omega-keys-driver-plan.md: what a Developer template's `keysProbe…` ops do. The app asks the keys driver (the keys root of GDHub's
// own driver) itself (through `KeysProbeControlling`), never the engine and never the controller. Each op ends as a `DevControllerOpRecord`, so the run's
// report keeps what the driver said at that step: `note` is the one-line summary (who holds the receiver's interfaces, what was counted since the last status),
// `raw` the counts per byte 0 and what was passed on.

final class DevKeysProbeRunner: @unchecked Sendable {
    /// The status op before this one (the baseline of "+N packets" and of the CPU share); nil after a terminate or a new driver process.
    private let previous = Locked<KeysProbeStatus?>(nil)
    private let chosen: Locked<KeysProbeControlling?>

    /// K2d: where `keysPath` writes the switch (the app's own defaults; tests pass a suite of their own).
    private let defaults: UserDefaults
    /// K2d: what the engine's status says of the Omega's keys now (`keysPathStatus`); set by the session, nil = this copy has no engine status.
    private let engineKeys = Locked<(@Sendable () async -> EngineKeysSource?)?>(nil)
    /// K2d: the run switched the keys to the driver (`keysPath driver`) and has not put them back.
    private let driverWritten = Locked(false)
    /// K2d: the arm is a 10 s lease; the row renews it this often after its arm step, until the disarm, Stop, Back past the arm or the app closes.
    let renewEvery: TimeInterval
    private let renewer = Locked<DispatchSourceTimer?>(nil)
    private let renewalCount = Locked(0)

    init(probe: KeysProbeControlling? = nil, defaults: UserDefaults = .standard, renewEvery: TimeInterval = 2) {
        chosen = Locked(probe)
        self.defaults = defaults
        self.renewEvery = renewEvery
    }

    /// How often the lease was renewed since the arm (tests).
    var renewals: Int { renewalCount.get() }
    var isRenewing: Bool { renewer.get() != nil }
    var keysPathIsDriver: Bool { driverWritten.get() }

    /// The session says how to read the engine's keys source, unless a test did already.
    func setEngineKeysIfUnset(_ read: @escaping @Sendable () async -> EngineKeysSource?) {
        engineKeys.update { if $0 == nil { $0 = read } }
    }

    /// Renews the arm every `renewEvery` seconds with the arm step's own arguments. Replaces an earlier renewal.
    func startRenewing(buffers: Int) {
        stopRenewing()
        renewalCount.update { $0 = 0 }
        let probe = self.probe
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + renewEvery, repeating: renewEvery)
        timer.setEventHandler { [renewalCount] in
            _ = probe.armForProbe(buffers: buffers)
            renewalCount.update { $0 += 1 }
        }
        renewer.update { $0 = timer }
        timer.resume()
    }

    func stopRenewing() {
        let timer = renewer.update { t -> DispatchSourceTimer? in defer { t = nil }; return t }
        timer?.cancel()
    }

    /// Puts the switch back to shared if this run set it to the driver. Synchronous: it is one defaults write, so it is safe while the app quits.
    func putKeysPathBack() {
        guard driverWritten.update({ w -> Bool in defer { w = false }; return w }) else { return }
        OmegaKeysPath.write(.shared, defaults: defaults)
    }

    private var probe: KeysProbeControlling {
        chosen.update { c in
            if let c { return c }
            let real = KeysProbeClient()
            c = real
            return real
        }
    }

    /// A new run starts from nothing.
    func reset() { previous.update { $0 = nil }; stopRenewing() }

    static let defaultBuffers = 2

    /// Puts the keys driver back to "not armed" at the end of a run. Best effort: a driver that is not there is nothing to put back.
    func disarm(wait: Bool) {
        stopRenewing()
        let probe = self.probe
        if wait { _ = probe.disarm() } else { DispatchQueue.global(qos: .utility).async { _ = probe.disarm() } }
    }

    /// Does one keys-driver op and says what the driver answered. Never throws; a driver that is not running is a refusal (status 1) with the reason as the note.
    func perform(_ spec: DevControllerOpSpec, tMs: Int) async -> DevControllerOpRecord {
        guard spec.isKeysProbeOp else { return DevControllerOpRecord(op: spec.op, status: DevEngineRunner.refused, tMs: tMs, note: "not a keys driver op") }
        if spec.op == "keysPath" { return performKeysPath(spec, tMs: tMs) }
        if spec.op == "keysPathStatus" { return await performKeysPathStatus(tMs: tMs) }
        let probe = self.probe
        let baseline = previous.get()
        let result: (record: DevControllerOpRecord, status: KeysProbeStatus?) = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: Self.run(spec, probe: probe, baseline: baseline, tMs: tMs))
            }
        }
        previous.update { p in
            if spec.op == "keysProbeStatus" { p = result.status ?? p } else if spec.op == "keysProbeTerminate" { p = nil }
        }
        // The arm is a lease: the row renews it until the disarm (or whatever else ends the row).
        if result.record.status == ControllerOpStatus.ok {
            if spec.op == "keysProbeArm" { startRenewing(buffers: spec.buffers ?? Self.defaultBuffers) }
            else if spec.op == "keysProbeDisarm" || spec.op == "keysProbeTerminate" { stopRenewing() }
        }
        return result.record
    }

    // MARK: K2d: the switch and what the engine says of it

    private func performKeysPath(_ spec: DevControllerOpSpec, tMs: Int) -> DevControllerOpRecord {
        switch spec.path {
        case "driver":
            OmegaKeysPath.write(.driver, defaults: defaults)
            driverWritten.update { $0 = true }
            return DevControllerOpRecord(op: spec.op, status: ControllerOpStatus.ok, tMs: tMs,
                                         note: "the switch now says GDHub's driver: the engine reads it within 2 s, and the driver takes the keys at the next controller off/on (it goes back to shared at the end of the row)")
        case "shared":
            OmegaKeysPath.write(.shared, defaults: defaults)
            driverWritten.update { $0 = false }
            return DevControllerOpRecord(op: spec.op, status: ControllerOpStatus.ok, tMs: tMs,
                                         note: "the switch now says shared: the engine reads it within 2 s, and the driver lets go at the next controller off/on")
        default:
            return DevControllerOpRecord(op: spec.op, status: DevEngineRunner.refused, tMs: tMs, note: "keysPath needs path driver or shared")
        }
    }

    /// Writes down the switch, the engine's `keysSource` with its reason, and what the keys driver counts of the reports it pushed to the engine (its slot 0,
    /// interface 1). The engine's own status carries no count of keys and touches (it would be rewritten at every key), so the count is the driver's.
    private func performKeysPathStatus(tMs: Int) async -> DevControllerOpRecord {
        let wants = OmegaKeysPath.current(defaults: defaults)
        let source = await engineKeys.get()?()
        let probe = self.probe
        let status: (reply: KeysProbeReply, status: KeysProbeStatus?) = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: probe.status()) }
        }
        var note = "switch: \(wants.rawValue)"
        if let source {
            note += " | engine says keys source \(source.kind.rawValue)" + (source.reason.map { " (\($0))" } ?? "") + (source.driverBuild.map { ", driver build \($0)" } ?? "")
        } else {
            note += " | the engine's status has no keys source (no engine, or an older one)"
        }
        var raw: [String] = []
        if let s = status.status {
            note += " | keys driver build \(s.build), feed \(s.feedRegistered ? "registered" : "not registered"), armed \(s.armed ? "yes" : "no")"
            if let i = s.interface(0) {
                note += ", interface 1 \(i.present ? "held" : "not held"): \(i.pushes) reports pushed to the engine, \(i.dedupeSkips) repeats skipped"
                raw.append("if1 byte0 \(KeysProbeWords.reportCounts(i)); pushes \(i.pushes), skipped \(i.dedupeSkips), seq \(i.pushSequence), cut \(i.cutReads)")
            }
        } else {
            note += " | the keys driver's status could not be read: \(status.reply.note ?? "no answer")"
        }
        return DevControllerOpRecord(op: "keysPathStatus", status: ControllerOpStatus.ok, tMs: tMs, raw: raw.isEmpty ? nil : raw, note: note)
    }

    /// The op itself, on whatever queue calls it: pure of the runner's state (the baseline comes in, the new status goes out).
    static func run(_ spec: DevControllerOpSpec, probe: KeysProbeControlling, baseline: KeysProbeStatus?, tMs: Int) -> (record: DevControllerOpRecord, status: KeysProbeStatus?) {
        func answer(_ r: KeysProbeReply, ok: String) -> DevControllerOpRecord {
            DevControllerOpRecord(op: spec.op, status: r.ok ? ControllerOpStatus.ok : DevEngineRunner.refused, tMs: tMs,
                                  note: r.ok ? ok : (r.note ?? "the keys driver answered 0x" + String(UInt32(bitPattern: r.kr), radix: 16)))
        }
        switch spec.op {
        case "keysProbeArm":
            let n = spec.buffers ?? defaultBuffers
            // Interfaces 1 and 5, firmware and descriptor not checked, the longest lease (10 s). The lease is renewed by whoever armed: the row does not do it
            // yet (K2d), so a link that comes more than 10 s after this op is not claimed.
            return (answer(probe.armForProbe(buffers: n), ok: "armed with \(n) read\(n == 1 ? "" : "s") in flight: the next link of the receiver is claimed within the \(KeysProbeProtocol.leaseMaxMs / 1000) s lease (GDHub's own mapping and pad output stop while it is held)"), nil)
        case "keysProbeDisarm":
            return (answer(probe.disarm(), ok: "disarmed: the next link of the receiver is left to Apple's driver"), nil)
        case "keysProbeTerminate":
            return (answer(probe.terminate(), ok: "terminated: the keys driver's interface services and keys root end"), nil)
        case "keysProbeStatus":
            let (r, s) = probe.status()
            guard let s else { return (answer(r, ok: ""), nil) }
            var note = KeysProbeWords.summary(s, since: baseline)
            let events = KeysProbeWords.events(s, last: 4)
            if !events.isEmpty { note += " | events: " + events }
            note += " | keys process pid \(s.pid)"
            var raw: [String] = []
            for i in s.interfaces where i.packets > 0 {
                raw.append("if\(i.slot == 0 ? 1 : 5) byte0 \(KeysProbeWords.reportCounts(i)); pushes \(i.pushes), skipped \(i.dedupeSkips), seq \(i.pushSequence), cut \(i.cutReads)")
            }
            return (DevControllerOpRecord(op: spec.op, status: ControllerOpStatus.ok, tMs: tMs, raw: raw.isEmpty ? nil : raw, note: note), s)
        default:
            return (DevControllerOpRecord(op: spec.op, status: DevEngineRunner.refused, tMs: tMs, note: "unknown keys driver op"), nil)
        }
    }
}
