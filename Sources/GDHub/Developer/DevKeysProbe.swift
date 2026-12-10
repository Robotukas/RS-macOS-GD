import Foundation

// K1 of docs/plans/omega-keys-driver-plan.md (throwaway, removed after K1): what a Developer template's `keysProbe…` ops do. The app asks the probe
// dext itself (through `KeysProbeControlling`), never the engine and never the controller. Each op ends as a `DevControllerOpRecord`, so the run's report
// keeps what the probe said at that step: `note` is the one-line summary (who holds the receiver's interfaces, what was counted since the last status),
// `raw` the last packet of each byte 0 as hex.

final class DevKeysProbeRunner: @unchecked Sendable {
    /// The status op before this one (the baseline of "+N packets" and of the CPU share); nil after a crash or a new probe process.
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

    /// Puts the probe back to "not armed" at the end of a run. Best effort: a probe that is not there is nothing to put back.
    func disarm(wait: Bool) {
        let probe = self.probe
        if wait { _ = probe.disarm() } else { DispatchQueue.global(qos: .utility).async { _ = probe.disarm() } }
    }

    /// Does one probe op and says what the probe answered. Never throws; a probe that is not running is a refusal (status 1) with the reason as the note.
    func perform(_ spec: DevControllerOpSpec, tMs: Int) async -> DevControllerOpRecord {
        guard spec.isKeysProbeOp else { return DevControllerOpRecord(op: spec.op, status: DevEngineRunner.refused, tMs: tMs, note: "not a keys probe op") }
        let probe = self.probe
        let baseline = previous.get()
        let result: (record: DevControllerOpRecord, status: KeysProbeStatus?) = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: Self.run(spec, probe: probe, baseline: baseline, tMs: tMs))
            }
        }
        previous.update { p in
            if spec.op == "keysProbeStatus" { p = result.status ?? p } else if spec.op == "keysProbeCrash" || spec.op == "keysProbeTerminate" { p = nil }
        }
        return result.record
    }

    /// The op itself, on whatever queue calls it: pure of the runner's state (the baseline comes in, the new status goes out).
    static func run(_ spec: DevControllerOpSpec, probe: KeysProbeControlling, baseline: KeysProbeStatus?, tMs: Int) -> (record: DevControllerOpRecord, status: KeysProbeStatus?) {
        func answer(_ r: KeysProbeReply, ok: String) -> DevControllerOpRecord {
            DevControllerOpRecord(op: spec.op, status: r.ok ? ControllerOpStatus.ok : DevEngineRunner.refused, tMs: tMs,
                                  note: r.ok ? ok : (r.note ?? "the probe answered 0x" + String(UInt32(bitPattern: r.kr), radix: 16)))
        }
        switch spec.op {
        case "keysProbeArm":
            let n = spec.buffers ?? defaultBuffers
            return (answer(probe.arm(buffers: n), ok: "armed with \(n) read\(n == 1 ? "" : "s") in flight: the next link of the receiver is claimed"), nil)
        case "keysProbeDisarm":
            return (answer(probe.disarm(), ok: "disarmed: the next link of the receiver is left to Apple's driver"), nil)
        case "keysProbeTerminate":
            return (answer(probe.terminate(), ok: "terminated: the probe's services and roots end"), nil)
        case "keysProbeCrash":
            let r = probe.crashOnce()
            // The probe dies inside the call, so an error is the expected answer: recorded, never a failure of the step.
            return (DevControllerOpRecord(op: spec.op, status: ControllerOpStatus.ok, tMs: tMs,
                                          note: "the probe was told to crash itself once; its answer was 0x\(String(UInt32(bitPattern: r.kr), radix: 16)) (an error is expected: it died)"), nil)
        case "keysProbeStatus":
            let (r, s) = probe.status(second: false)
            guard let s else { return (answer(r, ok: ""), nil) }
            var note = KeysProbeWords.summary(s, since: baseline)
            let events = KeysProbeWords.events(s, last: 4)
            if !events.isEmpty { note += " | events: " + events }
            let (_, second) = probe.status(second: true)
            if let second { note += " | second root pid \(second.pid) (\(second.pid == s.pid ? "the same process" : "a process of its own"))" }
            var raw: [String] = []
            for i in s.interfaces where i.packets > 0 {
                for (b, rep) in i.reports.enumerated() where rep.count > 0 { raw.append("if\(i.slot == 0 ? 1 : 5) byte0 \(b == 7 ? "7+" : String(b)) len \(rep.lastLength): \(i.lastHex(bucket: b))") }
            }
            return (DevControllerOpRecord(op: spec.op, status: ControllerOpStatus.ok, tMs: tMs, raw: raw.isEmpty ? nil : raw, note: note), s)
        default:
            return (DevControllerOpRecord(op: spec.op, status: DevEngineRunner.refused, tMs: tMs, note: "unknown keys probe op"), nil)
        }
    }
}
