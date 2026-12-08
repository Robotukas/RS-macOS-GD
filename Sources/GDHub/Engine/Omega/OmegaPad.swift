import Foundation
import os

/// A controller whose game pad the engine reads itself and puts into GDHub's one pad through `PadArbiter` (docs/plans/omega-plan.md V3.3):
/// the Xbox-protocol packet of its receiver (`XInputInterfaceReader`) merged with the G-keys of the receiver's keyboard interface
/// (`KeyListReader`) into one canonical frame. The merged state (the last accepted packet and the G-key bits) is confined to the engine's
/// `vhidQueue`, where both readers deliver, so a key change makes a new frame at once with the last packet's sticks and buttons.
///
/// Rules (all of them V3.3 and V3.8):
/// - **A key-list frame is made only while the Xbox reader is open, live and this device drives the pad.** Otherwise the key change is
///   dropped and counted, and the G-key bits stay clear.
/// - The G-key bits are cleared when presence leaves active, when the keyboard interface goes away, when this device stops driving, and
///   on wake; only a fresh key-list report sets them again.
/// - A frame reaches the pad (`deliver`) only while the arbiter says this device drives; a controller that does not drive fires no key,
///   no mouse button and no pad frame. Its activity (a button, hat or G-key change, a trigger change over 80, a stick change over 4000) is
///   what makes it the driver.
/// - Presence is provisional (`XInputPresence`, P3 will set the real rule).
final class OmegaPad: @unchecked Sendable {
    private static let log = Logger(subsystem: "com.interlinked.gdhub", category: "engine")

    let id: String
    let displayName: String
    let presence: XInputPresence
    private let queue: DispatchQueue?
    private let arbiter: PadArbiter
    private let gate: PadDriveGate

    /// The frame to the pad (the router, then the sink), for the driving device only. On the queue.
    var deliver: (GamepadFrame, UInt64) -> Void = { _, _ in }
    /// Called on the queue when the status the screens show (status, driving, layout) may have changed.
    var onStatusChange: (() -> Void)?

    // The merged state (queue-confined).
    private var packetFrame = GamepadFrame()
    /// The G-keys each watched report says are down (a key list, and the report with the factory Consumer usages), by report id.
    private var reportBits: [Int: UInt8] = [:]
    private var gBits: UInt8 = 0
    private var detector = ControllerActivityDetector()
    private var xinputOpen = false
    private var keyboardOpen = false
    private var keyboardLayoutKnown = true
    private var xinputLayoutKnown = true
    private let clock: () -> UInt64

    // Counts (queue-confined; the engine's meter line).
    private(set) var packets: UInt64 = 0
    private(set) var keyChanges: UInt64 = 0
    private(set) var droppedKeyChanges: UInt64 = 0
    private(set) var framesDelivered: UInt64 = 0

    init(id: String, displayName: String, queue: DispatchQueue?, arbiter: PadArbiter,
         clock: @escaping () -> UInt64 = LatencyMeter.nowNs) {
        self.id = id
        self.displayName = displayName
        self.queue = queue
        self.arbiter = arbiter
        gate = arbiter.gate(for: id)
        self.clock = clock
        presence = XInputPresence(queue: queue, clock: clock)
        presence.heldNow = { [unowned self] in Self.isHeld(self.mergedFrame) }
        presence.onFrozen = { [displayName] in
            Self.log.notice("\(displayName, privacy: .public): reports frozen for \(XInputPresence.frozenAfterNs / 1_000_000_000) s with input held; treated as off")
        }
        presence.onChange = { [unowned self] status in self.presenceChanged(status) }
    }

    // MARK: The merged frame

    /// The packet's frame with the G-key bits in buttons 12-16.
    var mergedFrame: GamepadFrame {
        var f = packetFrame
        f.buttons |= UInt32(gBits) << UInt32(GKeySources.firstButton - 1)
        return f
    }

    /// Whether anything is held in `f`: a button, the hat, a trigger above its rest, a stick outside a small dead zone.
    static func isHeld(_ f: GamepadFrame) -> Bool {
        f.buttons != 0 || f.hat != 8 || Int(f.lt) > XInputPresence.triggerRest || Int(f.rt) > XInputPresence.triggerRest
            || abs(Int(f.x)) > XInputPresence.stickDeadZone || abs(Int(f.y)) > XInputPresence.stickDeadZone
            || abs(Int(f.z)) > XInputPresence.stickDeadZone || abs(Int(f.rz)) > XInputPresence.stickDeadZone
    }

    var heldGKeys: UInt8 { gBits }
    var isDriving: Bool { gate.drives }

    // MARK: The Xbox-protocol reader

    /// The interface is open and being read (true), or gone (false): presence follows.
    func xinputOpenChanged(_ open: Bool) {
        xinputOpen = open
        if open { presence.interfaceUp() } else { presence.interfaceDown() }
        onStatusChange?()
    }

    /// The layout guard of the Xbox interface said no (or yes again).
    func xinputLayoutKnown(_ known: Bool) {
        guard xinputLayoutKnown != known else { return }
        xinputLayoutKnown = known
        onStatusChange?()
    }

    /// One accepted packet (the hot path): presence, activity, then the pad when this device drives. A refused packet never gets here.
    func xinput(frame: GamepadFrame, atNs t: UInt64, fingerprint: UInt64) {
        packets &+= 1
        presence.packet(atNs: t, fingerprint: fingerprint)          // may make this device active, and the driver
        packetFrame = frame
        let merged = mergedFrame
        if arbiter.hasRivals, detector.step(merged) { arbiter.activity(id) }
        if gate.drives { framesDelivered &+= 1; deliver(merged, t) }
    }

    // MARK: The keyboard reader

    func keyboardOpenChanged(_ open: Bool) {
        keyboardOpen = open
        if !open { clearKeys(deliverIfChanged: true) }
        onStatusChange?()
    }

    func keyboardLayoutKnown(_ known: Bool) {
        guard keyboardLayoutKnown != known else { return }
        keyboardLayoutKnown = known
        onStatusChange?()
    }

    /// One decoded key-list (or factory Consumer) report: the G-keys it says are down.
    func keys(reportID: Int, bits: UInt8) {
        keyChanges &+= 1
        guard xinputOpen, keyboardOpen, presence.status == .active else { droppedKeyChanges &+= 1; return }
        var candidate = reportBits
        candidate[reportID] = bits
        let merged = candidate.values.reduce(0, |)
        if merged != gBits { arbiter.activity(id) }                // a G-key change is activity: the last pressed drives
        guard gate.drives else { droppedKeyChanges &+= 1; return }
        reportBits = candidate
        guard merged != gBits else { return }
        gBits = merged
        framesDelivered &+= 1
        deliver(mergedFrame, clock())
    }

    // MARK: Presence, wake, drive

    private func presenceChanged(_ status: ControllerStatus) {
        if status != .active {
            packetFrame = GamepadFrame()
            clearKeys(deliverIfChanged: false)
            detector.reset()
        }
        Self.log.notice("\(self.displayName, privacy: .public): \(status.rawValue, privacy: .public)")
        arbiter.presence(id, status)
        onStatusChange?()
    }

    /// The Mac woke: presence starts asleep until real packets arrive, and no G-key stays down.
    func didWake() {
        presence.didWake()
        clearKeys(deliverIfChanged: false)
    }

    /// The arbiter changed the driver (called by the engine's effects): this device lost the pad, so no G-key stays held in its state.
    func driverChanged(from: String?, to: String?) {
        if from == id, to != id { clearKeys(deliverIfChanged: false) }
        onStatusChange?()
    }

    private func clearKeys(deliverIfChanged: Bool) {
        let had = gBits != 0
        reportBits = [:]
        gBits = 0
        if had, deliverIfChanged, gate.drives { deliver(mergedFrame, clock()) }
    }

    /// What the status file says of this device.
    var layoutKnown: Bool { xinputLayoutKnown && keyboardLayoutKnown }

    func shutdown() { presence.shutdown() }
}
