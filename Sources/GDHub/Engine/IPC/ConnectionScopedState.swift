import Foundation

/// What one connection holds in the engine, and what happens to it when the connection ends (controller-in-engine-plan, C2:
/// "bound to the connection"). A Developer lease and the "editing" flag of app profiles are the two users: each registers a
/// `release` under a key when it is made, and drops the key when its owner gives it back in the normal way. When the app quits
/// or crashes, the connection is invalidated and `invalidate()` runs whatever is still held (the lease ends with a restore, the
/// flag clears). Nothing here knows what is held: the later phases register into it.
///
/// Thread-safe: a handler may hold or drop from any queue while the router invalidates from its own.
final class ConnectionScopedState: @unchecked Sendable {
    private let lock = NSLock()
    private var held: [(key: String, release: () -> Void)] = []
    private var invalidated = false

    /// Registers what must be undone if the connection ends first. A second hold under the same key replaces the first
    /// without running it (the owner has taken over). After the connection ended the release runs at once: a late
    /// registration (a command that was in flight while the app quit) must not leave anything held for nobody.
    func hold(_ key: String, release: @escaping () -> Void) {
        lock.lock()
        if invalidated {
            lock.unlock()
            release()
            return
        }
        held.removeAll { $0.key == key }
        held.append((key, release))
        lock.unlock()
    }

    /// The owner gave it back in the normal way: forget the key without running its release.
    func drop(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        held.removeAll { $0.key == key }
    }

    /// The owner gives it back by hand: forget the key *and* run its release (the one release a connection's end would have run), once.
    func release(_ key: String) {
        lock.lock()
        let item = held.first { $0.key == key }
        held.removeAll { $0.key == key }
        lock.unlock()
        item?.release()
    }

    func holds(_ key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return held.contains { $0.key == key }
    }

    var isInvalidated: Bool {
        lock.lock(); defer { lock.unlock() }
        return invalidated
    }

    /// Runs the releases of everything still held, the latest first, once. Returns the keys it released.
    @discardableResult
    func invalidate() -> [String] {
        lock.lock()
        guard !invalidated else { lock.unlock(); return [] }
        invalidated = true
        let pending = held.reversed()
        held.removeAll()
        lock.unlock()
        for item in pending { item.release() }               // outside the lock: a release may call back (`drop`)
        return pending.map(\.key)
    }
}
