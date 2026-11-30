import Foundation

/// Small helpers of the engine link that both ends use. Foundation only (engine-safe).

/// Time for the link's deadlines and back-offs. The real one uses a dispatch timer; the tests drive a fake, so the rules
/// (3 s for a read, the run's own deadline for an operation, 1 s then 2 s ... between reconnects) are tested without waiting.
protocol IPCClock: AnyObject {
    /// Runs `work` once after `seconds`, on any thread. The returned closure cancels it (callable from any thread).
    func schedule(after seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) -> () -> Void
}

final class SystemIPCClock: IPCClock {
    private let queue = DispatchQueue(label: "com.interlinked.gdhub.ipc-clock", qos: .userInitiated)

    func schedule(after seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) -> () -> Void {
        let item = DispatchWorkItem { work() }
        queue.asyncAfter(deadline: .now() + max(0, seconds), execute: item)
        return { item.cancel() }
    }
}

/// A claim that succeeds once: the first of "the handler answered" and "the deadline passed" gets to reply.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    /// True for the first caller only.
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

/// A value behind a lock, for the few flags and counters that two queues touch.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func get() -> Value { lock.lock(); defer { lock.unlock() }; return value }

    @discardableResult
    func update<R>(_ body: (inout Value) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&value) }
}
