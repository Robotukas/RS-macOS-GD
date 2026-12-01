import Foundation
import os

/// The app's side of the controller commands in engine mode (controller-in-engine-plan, C3a, item 4): the sleep preset, the
/// Controller menu's give-back and "read the slot soon" become commands on the link. The engine runs them on its `ControlActor`
/// in the order they arrive here (the link is one ordered connection) and answers within the deadlines of `EngineCommand`; the
/// installed app is the only peer it accepts them from (`EnginePeerPolicy`), and a refusal comes back as a reply or an event that
/// this logs and passes to `onFailure`.
final class EngineControllerRemote: ControllerRemote, @unchecked Sendable {
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "engine")
    private let link: EngineLink
    private let makeOpID: @Sendable () -> String
    /// Called (on any thread) with a sentence when a command did not go through.
    var onFailure: (@Sendable (String) -> Void)?

    init(link: EngineLink, makeOpID: @escaping @Sendable () -> String = { UUID().uuidString }) {
        self.link = link
        self.makeOpID = makeOpID
    }

    func apply(_ setting: SleepSetting) {
        operation(.applySleep(opID: makeOpID(), setting: setting), what: "sleep setting")
    }

    func giveBack() {
        operation(.giveBack(opID: makeOpID()), what: "give back")
    }

    func setHold(_ on: Bool) {
        operation(.holdSetting(opID: makeOpID(), on: on), what: "setting")
    }

    /// The "editing" level (docs/plans/app-profiles-plan.md, P5): what this copy last asked for, so a change goes over the link once and a new
    /// connection can say it again.
    private let editing = Locked(false)

    /// Mapping mode, a learn, Edit layout or a Developer run is open (or no longer): the engine switches no profile while it is on. Sent only when
    /// it changed; the engine's copy ends with the connection, so `editingAgain` repeats it after a reconnect.
    func setEditing(_ on: Bool) {
        guard editing.update({ let changed = $0 != on; $0 = on; return changed }) else { return }
        sendEditing(on)
    }

    /// The link is up again (a reconnect, or a new engine): the level the engine held for the old connection is gone, so it is asked for again.
    func editingAgain() {
        if editing.get() { sendEditing(true) }
    }

    private func sendEditing(_ on: Bool) {
        link.send(.setEditing(on: on)) { reply in
            if !reply.ok { Self.log.notice("link: editing level not taken: \(reply.error ?? "?", privacy: .public)") }
        }
    }

    func refreshProfileSoon() {
        link.send(.refreshProfile) { reply in
            if !reply.ok { Self.log.notice("link: profile refresh refused: \(reply.error ?? "?", privacy: .public)") }
        }
    }

    /// An operation is answered "accepted" at once; its result is an event (`noteOperationFinished`).
    private func operation(_ command: EngineCommand, what: String) {
        link.send(command) { [weak self] reply in
            guard !reply.ok else { return }
            let why = reply.error ?? "no answer"
            Self.log.notice("link: \(what, privacy: .public) not accepted: \(why, privacy: .public)")
            self?.onFailure?("The engine did not take the \(what): \(why)")
        }
    }

    /// The result event of an operation: a failure is logged and shown; success needs nothing (the engine's status already says).
    func noteOperationFinished(opID: String, ok: Bool, detail: String?) {
        guard !ok else { return }
        Self.log.notice("link: operation \(opID, privacy: .public) failed: \(detail ?? "?", privacy: .public)")
        onFailure?(detail.map { "The controller change did not finish: \($0)" } ?? "The controller change did not finish")
    }
}
