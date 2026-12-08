import Foundation

/// Is the controller there, for a device whose game pad arrives as an Xbox-protocol stream (docs/plans/omega-plan.md §3, V3.3).
///
/// **Provisional until P3** (Omega 4, "off, on, sleep and wake" in the PC position). The owner deferred it (2026-12-07) and then said to
/// skip it (2026-12-08: "make controller functional"), so O3a is installed without it; **P3 will set the real rule later** (`reportsStop`,
/// `liveBytes` or another of §3). Until then the rule is the simplest that cannot leave a button held:
///
/// - **active** while accepted packets arrive; **asleep** when none has arrived for 250 ms (the interface is open but silent);
///   **disconnected** when the interface goes away. A refused packet (another type or length) never counts.
/// - **The frozen-stream guard.** A receiver may keep repeating its last packet after the controller switches off or sleeps (the
///   PlayStation receiver did: protocol doc, Omega 7), which would leave a held button held for ever. While ANY input is held (a button,
///   the hat, a G-key, a trigger above its rest, a stick outside a small dead zone: `heldNow`) and the accepted packets stay
///   byte-for-byte identical for `frozenAfterNs` (5 s), the controller is treated as off: presence leaves active (the arbiter then
///   lets go: neutral, router reset, release of every key), once, with one log line. The first packet that differs brings it back.
///   A live controller's stick bytes jitter even at rest (the 2026-12-06 runs), so five identical seconds with input held is very
///   unlikely to be a real hold.
///
/// Confined to `queue` (the engine's `vhidQueue`). The clock is injectable (nanoseconds). The tick timer runs only while the controller
/// is active, so a receiver that is quiet costs nothing.
final class XInputPresence: @unchecked Sendable {
    /// No accepted packet for this long: asleep (the receiver streams at about 490 a second, so this is a long silence).
    static let asleepAfterNs: UInt64 = 250_000_000
    /// Identical packets for this long with input held: treated as off (P3 will replace this).
    static let frozenAfterNs: UInt64 = 5_000_000_000
    static let tickNs: UInt64 = 100_000_000

    /// What counts as input held (canonical units: triggers 0...1023, sticks int16).
    static let triggerRest = 0
    static let stickDeadZone = 3000

    private let queue: DispatchQueue?
    private let clock: () -> UInt64
    private var timer: DispatchSourceTimer?
    private var interfaceOpen = false
    private var lastFingerprint: UInt64?
    private var identicalSince: UInt64?
    private var heldSince: UInt64?
    /// The stream is frozen with input held: presence stays off while the packets stay identical.
    private(set) var frozen = false
    private(set) var status: ControllerStatus = .disconnected
    private(set) var lastPacketAt: UInt64?

    /// Called on `queue` whenever `status` changes.
    var onChange: ((ControllerStatus) -> Void)?
    /// Whether any input is held in the merged state now (asked at each tick; set by the owner of the state).
    var heldNow: () -> Bool = { false }
    /// Called on `queue` once per freeze, when the guard fires (before `onChange(.asleep)`): the owner logs it.
    var onFrozen: (() -> Void)?

    init(queue: DispatchQueue? = nil, clock: @escaping () -> UInt64 = LatencyMeter.nowNs) {
        self.queue = queue
        self.clock = clock
    }

    private func set(_ new: ControllerStatus) {
        guard new != status else { return }
        status = new
        if new == .active { startTimer() } else { stopTimer() }
        onChange?(new)
    }

    /// The reader has the interface open and is reading it.
    func interfaceUp() {
        interfaceOpen = true
        if status == .disconnected || status == .receiverIdle { set(.asleep) }
    }

    /// The interface is gone (unplugged, the switch moved, a refused open, a lease): disconnected.
    func interfaceDown() {
        interfaceOpen = false
        lastPacketAt = nil
        forgetStream()
        set(.disconnected)
    }

    private func forgetStream() {
        lastFingerprint = nil
        identicalSince = nil
        heldSince = nil
        frozen = false
    }

    /// An accepted packet arrived at `ns` with this fingerprint (the hot path: a few stores and, on the first one after a silence, a
    /// status change).
    @inline(__always)
    func packet(atNs ns: UInt64, fingerprint: UInt64) {
        lastPacketAt = ns
        if fingerprint != lastFingerprint {
            lastFingerprint = fingerprint
            identicalSince = ns
            frozen = false
        } else if frozen {
            return                              // the same packet again: the controller is still treated as off
        }
        if status != .active { set(.active) }
    }

    /// Asleep after 250 ms without an accepted packet; treated as off after 5 s of identical packets with input held. Called by the timer
    /// (and by tests).
    func tick() {
        guard status == .active, let last = lastPacketAt else { return }
        let now = clock()
        if now > last, now - last >= Self.asleepAfterNs { set(.asleep); return }
        // The five seconds count from the later of "the packets began to repeat" and "something began to be held" (a G-key held alone changes
        // no packet).
        guard heldNow() else { heldSince = nil; return }
        if heldSince == nil { heldSince = now }
        if let since = identicalSince, let held = heldSince, now > max(since, held), now - max(since, held) >= Self.frozenAfterNs {
            heldSince = nil
            frozen = true
            onFrozen?()
            set(.asleep)
        }
    }

    /// The Mac woke up: the pad stays neutral until real packets arrive.
    func didWake() {
        lastPacketAt = nil
        forgetStream()
        if status == .active { set(.asleep) }
    }

    private func startTimer() {
        guard let queue, timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + .nanoseconds(Int(Self.tickNs)), repeating: .nanoseconds(Int(Self.tickNs)), leeway: .milliseconds(20))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    /// Ends the timer (the engine is stopping). On `queue`.
    func shutdown() { stopTimer() }
}
