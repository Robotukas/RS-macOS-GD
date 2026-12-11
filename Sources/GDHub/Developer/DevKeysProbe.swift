import Foundation

// K1b of docs/plans/omega-keys-driver-plan.md: what a Developer template's `keysProbe…` ops do. The app asks the keys driver (the keys root of GDHub's
// own driver) itself (through `KeysProbeControlling`), never the engine and never the controller. Each op ends as a `DevControllerOpRecord`, so the run's
// report keeps what the driver said at that step: `note` is the one-line summary (who holds the receiver's interfaces, what was counted since the last status),
// `raw` the counts per byte 0 and what was passed on.

final class DevKeysProbeRunner: @unchecked Sendable {
    /// The status op before this one (the baseline of "+N packets" and of the CPU share); nil after a terminate or a new driver process.
    private let previous = Locked<KeysProbeStatus?>(nil)
    private let chosen: Locked<KeysProbeControlling?>

    init(probe: KeysProbeControlling? = nil) { chosen = Locked(probe) }

    private var probe: KeysProbeControlling {
        chosen.update { c in
            if let c { return c }
            let real = KeysProbeClient()
            c = real
            return real
        }
    }

    /// A new run starts from nothing.
    func reset() { previous.update { $0 = nil } }

    static let defaultBuffers = 2

    /// Puts the keys driver back to "not armed" at the end of a run. Best effort: a driver that is not there is nothing to put back.
    func disarm(wait: Bool) {
        let probe = self.probe
        if wait { _ = probe.disarm() } else { DispatchQueue.global(qos: .utility).async { _ = probe.disarm() } }
    }

    /// Does one keys-driver op and says what the driver answered. Never throws; a driver that is not running is a refusal (status 1) with the reason as the note.
    func perform(_ spec: DevControllerOpSpec, tMs: Int) async -> DevControllerOpRecord {
        guard spec.isKeysProbeOp else { return DevControllerOpRecord(op: spec.op, status: DevEngineRunner.refused, tMs: tMs, note: "not a keys driver op") }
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
        return result.record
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
