import Foundation

/// Is the controller there, for a device whose game pad arrives as an Xbox-protocol stream (docs/plans/omega-plan.md §3, V3.3).
///
/// The rule is the one measured in the engine log (2026-12-08/09): **off = the interface goes away.** Every real switch-off of the Omega
/// ended with the interface's read failing and the receiver re-enumerating as its idle identity within milliseconds; the PC-position
/// receiver never repeats a last packet after the controller is off.
///
/// - **active** while accepted packets arrive; **asleep** when none has arrived for 250 ms (the interface is open but silent);
///   **disconnected** when the interface goes away. A refused packet (another type or length) never counts.
/// - There is deliberately no "the packets stopped changing" rule. The PC-position receiver sends all zeros at rest with no jitter, and
///   holding a side button, a paddle or a learned key (the keyboard interface) changes no Xbox packet at all, so identical packets say
///   nothing about the controller being off (a frozen-stream guard that read them so let a held shifter go after 5 s: removed in O7g).
///
/// Confined to `queue` (the engine's `vhidQueue`). The clock is injectable (nanoseconds). The tick timer runs only while the controller
/// is active, so a receiver that is quiet costs nothing.
final class XInputPresence: @unchecked Sendable {
    /// No accepted packet for this long: asleep (the receiver streams at about 490 a second, so this is a long silence).
    static let asleepAfterNs: UInt64 = 250_000_000
    static let tickNs: UInt64 = 100_000_000

    private let queue: DispatchQueue?
    private let clock: () -> UInt64
    private var timer: DispatchSourceTimer?
    private var interfaceOpen = false
    private(set) var status: ControllerStatus = .disconnected
    private(set) var lastPacketAt: UInt64?

    /// Called on `queue` whenever `status` changes.
    var onChange: ((ControllerStatus) -> Void)?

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
        set(.disconnected)
    }

    /// An accepted packet arrived at `ns` (the hot path: a store and, on the first one after a silence, a status change).
    @inline(__always)
    func packet(atNs ns: UInt64) {
        lastPacketAt = ns
        if status != .active { set(.active) }
    }

    /// Asleep after 250 ms without an accepted packet. Called by the timer (and by tests).
    func tick() {
        guard status == .active, let last = lastPacketAt else { return }
        let now = clock()
        if now > last, now - last >= Self.asleepAfterNs { set(.asleep) }
    }

    /// The Mac woke up: the pad stays neutral until real packets arrive.
    func didWake() {
        lastPacketAt = nil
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
