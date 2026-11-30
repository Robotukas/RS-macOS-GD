import AppKit

/// Cmd-Q while the controller is changed (plan rule 6): the app waits for the restore, at most `deadline` seconds, then quits.
/// If the deadline passes the in-flight file stays and the next launch gives the controller back its settings.
///
/// The decision runs on `ControlActor`, next to the takeover it asks, and uses the control's `ControlScheduler` for the deadline,
/// so the tests drive the reply and the deadline miss with a fake clock and no application. The delegate below hands in the
/// reply closure and moves the answer back to the main thread.
@ControlActor
final class ControllerTerminationGate {
    enum Decision: Equatable { case now, later }

    private let takeover: ControllerTakeover
    private let scheduler: ControlScheduler
    nonisolated let deadline: TimeInterval
    private var cancelDeadline: (() -> Void)?
    private var replied = false

    nonisolated init(takeover: ControllerTakeover, scheduler: ControlScheduler = .real, deadline: TimeInterval = 3) {
        self.takeover = takeover
        self.scheduler = scheduler
        self.deadline = deadline
    }

    /// `.now` when nothing needs giving back (or the controller cannot be reached: waiting would not help). Otherwise `.later`
    /// and `reply(true)` is called once, as soon as the restore finished or the deadline passed, whichever comes first.
    func requestTermination(reply: @escaping @ControlActor (Bool) -> Void) -> Decision {
        guard takeover.needsRestoreBeforeQuit else { return .now }
        replied = false
        let finish: @ControlActor () -> Void = { [weak self] in
            guard let self, !self.replied else { return }
            self.replied = true
            self.cancelDeadline?()
            self.cancelDeadline = nil
            reply(true)
        }
        cancelDeadline = scheduler.after(deadline) { finish() }
        Task {
            await takeover.restore(reason: .quit)
            finish()
        }
        return .later
    }
}

/// The application delegate of the SwiftUI app: its one job is `applicationShouldTerminate`. The willTerminate observers of the
/// app (Developer run, the pad, the mute switch-off) still run after the reply.
@MainActor
final class GDHubAppDelegate: NSObject, NSApplicationDelegate {
    /// Set by `AppModel` once the takeover exists; nil in engine mode and before the model is built.
    static var terminationGate: ControllerTerminationGate?

    /// How long after the gate's own deadline the delegate answers by itself, in case the control's actor never gets to the
    /// request (a send that blocks): the app must always be able to quit.
    nonisolated static let fallbackSeconds: TimeInterval = 5

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let gate = Self.terminationGate else { return .terminateNow }
        // The decision needs the takeover's state, which lives on the control's actor, so it is asked there and the answer comes
        // later (`.terminateLater` always; an app with nothing to give back is answered at once from the actor).
        let answered = OnceFlag()
        let answer: @Sendable () -> Void = {
            DispatchQueue.main.async {
                guard answered.setOnce() else { return }
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        ControlActor.post {
            switch gate.requestTermination(reply: { _ in answer() }) {
            case .now: answer()
            case .later: break
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + gate.deadline + Self.fallbackSeconds) { answer() }
        return .terminateLater
    }
}

/// Set once from any thread: tells the delegate's three possible answers (the gate's reply, an immediate one, the fallback) apart.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    /// True the first time only.
    func setOnce() -> Bool { lock.withLock { if on { return false }; on = true; return true } }
}
