import Foundation

// What a Developer run asks of the background engine that is not about the controller's own channel (docs/plans/app-profiles-plan.md, rows 22-25):
// the test profiles (`testSet`, `testSetEnd`) and the keys and mouse test (`postTestInput`). They go over the link, take no lease and change
// nothing on the controller. The record of each lands in the step's attempt like a controller op's, so the report shows what the engine answered.

protocol DevEngineOps: AnyObject, Sendable {
    /// The engine holds a set of test profiles for the run (`app`: a bundle id that gets its own list), or puts the owner's back (`on: false`).
    /// `completion` is called once: `(true, nil)`, or `(false, why)`.
    func setTestProfiles(on: Bool, app: String?, completion: @escaping @Sendable (Bool, String?) -> Void)
    /// After 5 s the engine types `gdhub`, moves the pointer in a square and right-clicks. `completion` is called once, when it has run (or at once
    /// with the reason when the engine will not).
    func postTestInput(completion: @escaping @Sendable (Bool, String?) -> Void)
    /// After 5 s the engine types HID usage 0x35, a space and usage 0x64 (keys whose characters depend on the keyboard type).
    func postTestKeys(completion: @escaping @Sendable (Bool, String?) -> Void)
    /// After 5 s the engine turns the wheel 5 steps up, 100 ms apart.
    func postTestWheel(completion: @escaping @Sendable (Bool, String?) -> Void)
    /// Developer ▸ "Hold a test key for 10 s": the engine holds F18 for `seconds`, then lets go. `completion` is called once, when the key is down
    /// (or at once with the reason).
    func holdTestKey(seconds: Double, completion: @escaping @Sendable (Bool, String?) -> Void)
    /// The PlayStation pad trial (`EngineCommand.padTrial`): `identity` non-nil publishes that pad for this connection without saving it and sets the
    /// test pattern; nil puts the earlier pad back. `completion(true, words)` says what the engine answered (the pad now published, and its note);
    /// `(false, why)` when it refused or did not answer (an older engine: "unsupported command").
    func padTrial(identity: String?, pattern: PadTrialPattern, completion: @escaping @Sendable (Bool, String?) -> Void)
    /// The key silence's probe (`EngineCommand.keyMuteProbe`): the engine switches off the keys of the G-keys `controls` names on `device`'s receiver
    /// (none clears). `completion(true, words)` says what the engine did ("set", "set once the held G-key is let go"); `(false, why)` when it refused.
    func keyMuteProbe(device: String, controls: [String], completion: @escaping @Sendable (Bool, String?) -> Void)
}

extension DevEngineOps {
    func postTestKeys(completion: @escaping @Sendable (Bool, String?) -> Void) { completion(false, "not supported") }
    func postTestWheel(completion: @escaping @Sendable (Bool, String?) -> Void) { completion(false, "not supported") }
    func holdTestKey(seconds: Double, completion: @escaping @Sendable (Bool, String?) -> Void) { completion(false, "not supported") }
    func padTrial(identity: String?, pattern: PadTrialPattern, completion: @escaping @Sendable (Bool, String?) -> Void) { completion(false, "not supported") }
    func keyMuteProbe(device: String, controls: [String], completion: @escaping @Sendable (Bool, String?) -> Void) { completion(false, "not supported") }
}

extension EngineControllerRemote: DevEngineOps {}

enum DevEngineRunner {
    /// The status of an engine op the engine refused or did not answer (the controller's own statuses are 0 and the negatives).
    static let refused = 1
    /// The longest an op may take before it counts as unanswered: the keys test takes about 7 s after its 5 s, and the link's own deadline is 30 s.
    static let deadline: TimeInterval = 40

    /// Does one engine op and says what came back. `engine` nil: this copy has no link to the engine.
    static func perform(_ spec: DevControllerOpSpec, engine: DevEngineOps?, tMs: Int, deadline: TimeInterval = deadline) async -> DevControllerOpRecord {
        guard spec.isEngineOp else { return DevControllerOpsRecords.invalid(spec, why: "not an engine op") }
        guard let engine else {
            return DevControllerOpRecord(op: spec.op, status: refused, tMs: tMs, note: "this copy of GDHub has no link to the background engine")
        }
        let (ok, detail) = await withCheckedContinuation { (cont: CheckedContinuation<(Bool, String?), Never>) in
            let once = Locked(false)
            let finish: @Sendable (Bool, String?) -> Void = { ok, detail in
                let first = once.update { was -> Bool in defer { was = true }; return !was }
                if first { cont.resume(returning: (ok, detail)) }
            }
            switch spec.op {
            case "testSet": engine.setTestProfiles(on: true, app: spec.app, completion: finish)
            case "testSetEnd": engine.setTestProfiles(on: false, app: nil, completion: finish)
            case "postTestInput": engine.postTestInput(completion: finish)
            case "postTestKeys": engine.postTestKeys(completion: finish)
            case "postTestWheel": engine.postTestWheel(completion: finish)
            case "padTrial":
                engine.padTrial(identity: spec.pad, pattern: spec.pattern.flatMap(PadTrialPattern.init(rawValue:)) ?? .off, completion: finish)
            case "padTrialEnd": engine.padTrial(identity: nil, pattern: .off, completion: finish)
            case "keyMute": engine.keyMuteProbe(device: spec.device ?? "", controls: spec.controls ?? [], completion: finish)
            case "keyMuteEnd": engine.keyMuteProbe(device: spec.device ?? "", controls: [], completion: finish)
            default: finish(false, "unknown engine op \(spec.op)")
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + deadline) { finish(false, "the engine did not answer in \(Int(deadline)) s") }
        }
        return DevControllerOpRecord(op: spec.op, status: ok ? ControllerOpStatus.ok : refused, tMs: tMs, note: detail)
    }
}

enum DevControllerOpsRecords {
    static func invalid(_ spec: DevControllerOpSpec, why: String) -> DevControllerOpRecord { DevControllerOps.invalidRecord(spec, why: why) }
}
