import Foundation
import SystemConfiguration
import os

/// Fast user switching (controller-in-engine-plan, C3a, item 8). Every logged-in user has an engine of their own (the agent is
/// loaded per Aqua session), and the receiver is one device: only the engine whose user is at the console may send to it. The
/// console user is read from SystemConfiguration's `State:/Users/ConsoleUser` (a dynamic-store key, no AppKit, no `NSWorkspace`, no
/// CGSession), and watched for changes.
protocol ConsoleUserSource: AnyObject {
    /// The uid of the user at the console (0 at the login window); nil when the key cannot be read.
    func consoleUID() -> UInt32?
    /// `onChange` is called (on any thread) whenever the key changed. Call once.
    func start(onChange: @escaping () -> Void)
    func stop()
}

/// The real source: a dynamic-store session that notifies on its own serial queue.
final class SCConsoleUserSource: ConsoleUserSource, @unchecked Sendable {
    static let key = "State:/Users/ConsoleUser"
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "engine")
    private let queue = DispatchQueue(label: "com.interlinked.gdhub.consoleuser", qos: .utility)
    private var store: SCDynamicStore?
    private var onChange: (() -> Void)?

    func consoleUID() -> UInt32? {
        let reader = store ?? SCDynamicStoreCreate(nil, "com.interlinked.gdhub.engine" as CFString, nil, nil)
        guard let reader, let value = SCDynamicStoreCopyValue(reader, Self.key as CFString) as? [String: Any] else { return nil }
        return Self.uid(from: value)
    }

    /// Pure: the uid in the key's value (`UID`, a number). The login window shows as uid 0: nobody of ours is at the console then,
    /// so no engine sends. nil when the value has no uid.
    static func uid(from value: [String: Any]) -> UInt32? {
        (value["UID"] as? NSNumber)?.uint32Value
    }

    func start(onChange: @escaping () -> Void) {
        self.onChange = onChange
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil,
                                            copyDescription: nil)
        guard let s = SCDynamicStoreCreate(nil, "com.interlinked.gdhub.engine" as CFString, { _, _, info in
            guard let info else { return }
            Unmanaged<SCConsoleUserSource>.fromOpaque(info).takeUnretainedValue().onChange?()
        }, &context) else {
            Self.log.error("console user: cannot create a dynamic store session; assuming this user is at the console")
            return
        }
        SCDynamicStoreSetNotificationKeys(s, [Self.key] as CFArray, nil)
        guard SCDynamicStoreSetDispatchQueue(s, queue) else {
            Self.log.error("console user: cannot watch \(Self.key, privacy: .public)")
            return
        }
        store = s
    }

    func stop() {
        if let s = store { SCDynamicStoreSetDispatchQueue(s, nil) }
        store = nil
        onChange = nil
    }
}

/// Decides whether this engine may send to the controller now, from who is at the console:
/// - this user is at the console when the engine starts: allowed at once (a normal login; the launch restore must not wait);
/// - another user takes the console (switched out): not allowed from that moment; what the control has in flight is left to
///   finish or time out, nothing new is started, and nothing is restored on the way out (the other engine is the one that talks to
///   the controller now; this one gives back anything still owed when it is allowed again, by the takeover's own rule for an active
///   controller);
/// - this user is back (switched in): allowed only after `settle` seconds, so the engine that had the console can finish what it
///   had in flight before this one sends its first request.
/// `onChange(allowed)` is called once per change of `allowed`, on the gate's queue.
final class ConsoleUserGate: @unchecked Sendable {
    static let settleSeconds: TimeInterval = 5
    private static let log = Logger(subsystem: GDHubID.subsystem, category: "engine")

    private enum State { case switchedOut, settling, allowed }

    private let source: ConsoleUserSource
    private let myUID: UInt32
    private let clock: IPCClock
    private let settle: TimeInterval
    private let queue = DispatchQueue(label: "com.interlinked.gdhub.consolegate", qos: .utility)
    private let state = Locked(State.allowed)
    private var cancelSettle: (() -> Void)?                // `queue`
    var onChange: ((Bool) -> Void)?

    init(source: ConsoleUserSource, myUID: UInt32 = getuid(), clock: IPCClock = SystemIPCClock(),
         settle: TimeInterval = ConsoleUserGate.settleSeconds) {
        self.source = source
        self.myUID = myUID
        self.clock = clock
        self.settle = settle
    }

    /// True while this engine may send.
    var allowed: Bool { state.get() == .allowed }

    /// Reads who is at the console and starts watching. A console that cannot be read counts as this user's (the engine must keep
    /// working on a Mac where the key is missing).
    func start() {
        queue.sync { [self] in
            let mine = isMine()
            state.update { $0 = mine ? .allowed : .switchedOut }
            if !mine { Self.log.notice("console user: another user is at the console; the controller is left alone") }
        }
        source.start { [weak self] in self?.queue.async { self?.recheck() } }
    }

    func stop() {
        source.stop()
        queue.sync { cancelSettle?(); cancelSettle = nil }
    }

    /// Returns once the gate's queue has run what was queued before this call (the tests use it to see a change through).
    func waitIdle() { queue.sync {} }

    private func isMine() -> Bool {
        guard let uid = source.consoleUID() else { return true }
        return uid == myUID
    }

    /// On `queue`.
    private func recheck() {
        let mine = isMine()
        let before = state.get()
        switch (mine, before) {
        case (false, .switchedOut), (true, .settling), (true, .allowed):
            return
        case (false, .settling):
            cancelSettle?(); cancelSettle = nil
            state.update { $0 = .switchedOut }
            Self.log.notice("console user: switched out again before the wait was over")
        case (false, .allowed):
            state.update { $0 = .switchedOut }
            Self.log.notice("console user: switched out; no more requests to the controller from this engine")
            onChange?(false)
        case (true, .switchedOut):
            state.update { $0 = .settling }
            Self.log.notice("console user: switched in; the first request waits \(self.settle, privacy: .public) s")
            cancelSettle = clock.schedule(after: settle) { [weak self] in
                self?.queue.async {
                    guard let self, self.state.get() == .settling, self.isMine() else { return }
                    self.cancelSettle = nil
                    self.state.update { $0 = .allowed }
                    Self.log.notice("console user: sending to the controller again")
                    self.onChange?(true)
                }
            }
        }
    }
}
