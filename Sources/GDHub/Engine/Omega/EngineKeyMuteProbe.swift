import Foundation

/// The Developer check's probe of the key silence (docs/plans/omega-plan.md V3.5, P2) as the engine runs it: the keys of the G-keys the check names
/// are switched off on that controller's receiver whatever the readers do (a listening row takes the Xbox interface from the reader, which disarms
/// the silence), through the same `KeyMute` that does it for the owner's bindings, so the same rules hold: only those keys, never mid-press. The
/// probe belongs to the connection that asked: its end clears it, and so does a request with no controls.
final class EngineKeyMuteProbe: KeyMuteProbing, @unchecked Sendable {
    struct Target {
        var keyMute: KeyMute
        /// The G-key sources in force now (a key learned for a G-key changes them, O7n).
        var sources: () -> [GKeySource]

        init(keyMute: KeyMute, sources: @escaping () -> [GKeySource]) { self.keyMute = keyMute; self.sources = sources }
        init(keyMute: KeyMute, sources: [GKeySource]) { self.init(keyMute: keyMute, sources: { sources }) }
    }

    private let targets: [String: Target]
    /// True while a G-key is held (any thread): what the answer says about a change that has to wait.
    private let held: () -> Bool

    init(targets: [String: Target], held: @escaping () -> Bool) {
        self.targets = targets
        self.held = held
    }

    static func scopeKey(_ device: String) -> String { "keyMuteProbe.\(device)" }

    func keyMuteProbe(device: String, controls: [String], context: EngineCallContext) -> EngineReply {
        guard let target = targets[device] else { return .failure("this engine does not read \(device)") }
        let wanted = Set(controls)
        let usages = Set(target.sources().filter { wanted.contains("g\($0.gKey)") }.map(KeyMute.usage(of:)))
        guard usages.isEmpty == wanted.isEmpty else { return .failure("no G-key named \(controls.joined(separator: ", ")) is read from \(device)") }
        let key = Self.scopeKey(device)
        let waits = held()
        if usages.isEmpty {
            context.scope.drop(key)
            target.keyMute.setProbe([])
            return EngineReply(ok: true, note: waits ? "cleared once the held G-key is let go" : "cleared")
        }
        context.scope.hold(key) { [keyMute = target.keyMute] in keyMute.setProbe([]) }          // the connection ending puts it back
        target.keyMute.setProbe(usages)
        return EngineReply(ok: true, note: waits ? "set once the held G-key is let go" : "set")
    }
}
