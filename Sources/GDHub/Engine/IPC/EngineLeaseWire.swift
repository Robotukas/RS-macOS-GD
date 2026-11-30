import Foundation

// What Developer mode's controller lease says over the link (controller-in-engine-plan, C3b). Foundation only: the engine and the app
// both compile it. The lease itself lives in the engine (`ControllerLease` on `ControlActor`); these are the results the run reads.

/// The result of one lease operation, as the engine saw it. The start is an absolute time on `CLOCK_UPTIME_RAW` (`LatencyMeter.nowNs`,
/// the same clock in every process), so the app can place it on the run's own timeline; `tMs` (ms since the engine's lease began) is
/// kept for what reads the record without a run.
struct EngineLeaseOpRecord: Codable, Equatable, Sendable {
    var op: String
    /// The frames sent, as hex, one after the other (" | " between frames).
    var sent: String
    var status: Int
    var startedAtNs: UInt64
    var tMs: Int
    var value: UInt32?
    var raw: [String]
    var table: [UInt8]?
    var accepted: Bool?
    var note: String?

    init(_ r: ControllerOpResult) {
        op = r.op; sent = r.sent; status = r.status; startedAtNs = r.startedAtNs; tMs = r.tMs
        value = r.value; raw = r.raw; table = r.table; accepted = r.accepted; note = r.note
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        op = try c.decode(String.self, forKey: .op)
        sent = try c.decodeIfPresent(String.self, forKey: .sent) ?? ""
        status = try c.decode(Int.self, forKey: .status)
        startedAtNs = try c.decodeIfPresent(UInt64.self, forKey: .startedAtNs) ?? 0
        tMs = try c.decodeIfPresent(Int.self, forKey: .tMs) ?? 0
        value = try c.decodeIfPresent(UInt32.self, forKey: .value)
        raw = try c.decodeIfPresent([String].self, forKey: .raw) ?? []
        table = try c.decodeIfPresent([UInt8].self, forKey: .table)
        accepted = try c.decodeIfPresent(Bool.self, forKey: .accepted)
        note = try c.decodeIfPresent(String.self, forKey: .note)
    }

    /// The result the run core is given. `tMs` counts from `originNs` (the run's t0) when the engine said when the op started and
    /// the origin is known; otherwise the engine's own figure stays. An op that started before the origin counts as 0.
    func result(originNs: UInt64?) -> ControllerOpResult {
        var r = ControllerOpResult(op: op, sent: sent, status: status, tMs: tMs, startedAtNs: startedAtNs, value: value, raw: raw,
                                   table: table, accepted: accepted, note: note)
        if let originNs, startedAtNs != 0 {
            r.tMs = startedAtNs >= originNs ? Int((startedAtNs - originNs) / 1_000_000) : 0
        }
        return r
    }
}

/// What a restore found, as the engine saw it (the run's own restore, or the guard's early one).
struct EngineLeaseRestoreRecord: Codable, Equatable, Sendable {
    var ok: Bool
    var readBack: String
    var note: String
    /// `ControllerRestoreReason.rawValue`.
    var reason: String
    var wroteKeyTable: Bool
    var lightsHandleLeftOpen: Bool

    init(_ r: ControllerRestoreResult) {
        ok = r.ok; readBack = r.readBack; note = r.note; reason = r.reason.rawValue
        wroteKeyTable = r.wroteKeyTable; lightsHandleLeftOpen = r.lightsHandleLeftOpen
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        readBack = try c.decodeIfPresent(String.self, forKey: .readBack) ?? ""
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? ControllerRestoreReason.requested.rawValue
        wroteKeyTable = try c.decodeIfPresent(Bool.self, forKey: .wroteKeyTable) ?? false
        lightsHandleLeftOpen = try c.decodeIfPresent(Bool.self, forKey: .lightsHandleLeftOpen) ?? false
    }

    var restoreReason: ControllerRestoreReason { ControllerRestoreReason(rawValue: reason) ?? .requested }

    var result: ControllerRestoreResult {
        var r = ControllerRestoreResult(ok: ok, readBack: readBack, note: note, reason: restoreReason)
        r.wroteKeyTable = wroteKeyTable
        r.lightsHandleLeftOpen = lightsHandleLeftOpen
        return r
    }
}

/// What an accepted lease operation finished with (`EngineEvent.operationResult`).
enum EngineLeaseResult: Codable, Equatable, Sendable {
    case op(EngineLeaseOpRecord)
    case restore(EngineLeaseRestoreRecord)
}
