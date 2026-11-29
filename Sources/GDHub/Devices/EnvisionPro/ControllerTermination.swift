import AppKit

/// Cmd-Q while the controller is changed (plan rule 6): the app waits for the restore, at most `deadline` seconds, then quits.
/// If the deadline passes the in-flight file stays and the next launch gives the controller back its settings.
///
/// Pure logic behind a seam: the delegate below hands in the reply closure, the clock is a `ControlScheduler`, so the tests
/// drive both the reply and the deadline miss without an application.
@MainActor
final class ControllerTerminationGate {
    enum Decision: Equatable { case now, later }

    private let takeover: ControllerTakeover
    private let scheduler: ControlScheduler
    let deadline: TimeInterval
    private var cancelDeadline: (() -> Void)?
    private var replied = false

    init(takeover: ControllerTakeover, scheduler: ControlScheduler = .real, deadline: TimeInterval = 3) {
        self.takeover = takeover
        self.scheduler = scheduler
        self.deadline = deadline
    }

    /// `.now` when nothing needs giving back (or the controller cannot be reached: waiting would not help). Otherwise `.later`
    /// and `reply(true)` is called once, as soon as the restore finished or the deadline passed, whichever comes first.
    func requestTermination(reply: @escaping @MainActor (Bool) -> Void) -> Decision {
        guard takeover.needsRestoreBeforeQuit else { return .now }
        replied = false
        let finish: @MainActor () -> Void = { [weak self] in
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

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let gate = Self.terminationGate else { return .terminateNow }
        switch gate.requestTermination(reply: { sender.reply(toApplicationShouldTerminate: $0) }) {
        case .now: return .terminateNow
        case .later: return .terminateLater
        }
    }
}
