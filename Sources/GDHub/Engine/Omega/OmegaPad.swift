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
/// - **Learned controls** (docs/plans/omega-plan.md, O7b): a keyboard-page usage that a controller's learned keys name (`setLearned`) is the frame
///   button of its control, exactly as a G-key's digit is a G-key's: it joins the same key word (bits after the G-keys, `LearnedKeyPlan`), so
///   the gate, the arbiter, the mapping, `RemapLighting` and the mirror treat it as a G-key. A usage no learned key names and no G-key owns
///   (a key Learn is waiting for, a modifier) goes to the mirror only (`mirrorUsageSink`), never to the pad.
/// - The G-key bits are cleared when presence leaves active, when the keyboard interface goes away, when this device stops driving, and
///   on wake; only a fresh key-list report sets them again.
/// - A frame reaches the pad (`deliver`) only while the arbiter says this device drives; a controller that does not drive fires no key,
///   no mouse button and no pad frame. Its activity (a button, hat or G-key change, a trigger change over 80, a stick change over 4000) is
///   what makes it the driver.
/// - Presence is provisional (`XInputPresence`, P3 will set the real rule).
/// - **The input mirror** (`InputMirror`, V3-Q5): `mirrorSink` is set only while a client is subscribed. Every packet, key report and presence
///   change that moves the merged state calls it; with nobody subscribed that is one nil check on the hot path and nothing else. The mirror
///   sees the G-keys the key list says are down whoever drives the pad (`observedBits`, before the arbiter's gate): it shows the controller,
///   not what reaches the pad.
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
    /// Called on the queue when the key silence may be armed or not (`armed`): both readers open and receiving (V3.3, `KeyMute`).
    var onArmedChange: ((Bool) -> Void)?
    /// Called on the queue when a G-key usage goes down (true) or none is down any more (false), whoever drives the pad: what `KeyMute`'s
    /// "never mid-press" waits on. Seen in the key-list report itself, before the arbiter's gate.
    var onGKeysHeldChange: ((Bool) -> Void)?

    /// What one watched report says is down: the G-key mask (bit 0 = G1) and every keyboard-page usage.
    private struct KeyReport: Equatable {
        var bits: UInt8
        var usages: [Int]
    }

    // The merged state (queue-confined).
    private var packetFrame = GamepadFrame()
    /// What each watched report says is down (a key list, and the report with the factory Consumer usages), by report id, once the gate let it in.
    private var reportKeys: [Int: KeyReport] = [:]
    /// The key word the frame carries: bit 0 = G1 ... bit 4 = G5, and a learned control's button `b` at bit `b - GKeySources.firstButton`.
    private var keyWord: UInt32 = 0
    /// The frame button of each learned usage (`LearnedKeyPlan.buttonsByUsage`), and the keyboard-page usages the G-keys own.
    private var learnedButtons: [Int: Int] = [:]
    private var gUsages: Set<Int> = []
    private var detector = ControllerActivityDetector()
    private var xinputOpen = false
    private var keyboardOpen = false
    private var keyboardLayoutKnown = true
    private var xinputLayoutKnown = true
    /// What every watched report says is down, before the gate (the driver's or not): the key silence never writes while any is.
    private var observedKeys: [Int: KeyReport] = [:]
    private(set) var heldObserved = false
    /// The key word every watched report says is down (G-keys and learned controls), for the mirror.
    private var observedWord: UInt32 = 0
    /// The usages the mirror was last told are down and that no learned key or G-key owns, and where to tell it (set only while subscribed).
    private var unlearnedDown: Set<Int> = []
    var mirrorUsageSink: ((Int, Bool, UInt64) -> Void)?
    private(set) var armed = false
    /// The input mirror's hook: nil unless a client is subscribed (set and cleared on the queue by `InputMirror.onActiveChanged`).
    var mirrorSink: ((GamepadFrame, UInt64) -> Void)?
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
        f.buttons |= keyWord << UInt32(GKeySources.firstButton - 1)
        return f
    }

    /// Whether anything is held in `f`: a button, the hat, a trigger above its rest, a stick outside a small dead zone.
    static func isHeld(_ f: GamepadFrame) -> Bool {
        f.buttons != 0 || f.hat != 8 || Int(f.lt) > XInputPresence.triggerRest || Int(f.rt) > XInputPresence.triggerRest
            || abs(Int(f.x)) > XInputPresence.stickDeadZone || abs(Int(f.y)) > XInputPresence.stickDeadZone
            || abs(Int(f.z)) > XInputPresence.stickDeadZone || abs(Int(f.rz)) > XInputPresence.stickDeadZone
    }

    /// Wires `mirror` to this pad: it reads the pad's frame (`mirrorFrame`) for a first subscriber's snapshot, and the pad's hook is set only
    /// while the mirror has a subscriber. Called once, on the queue, when the pad is built.
    func attach(_ mirror: InputMirror) {
        mirror.currentFrame = { [unowned self] in self.mirrorFrame }
        mirror.onActiveChanged = { [unowned self, unowned mirror] on in
            self.mirrorSink = on ? { [unowned mirror] frame, t in mirror.step(frame, atNs: t) } : nil
            self.mirrorUsageSink = on ? { [unowned mirror] usage, down, t in mirror.usage(usage, down: down, atNs: t) } : nil
            if !on { self.unlearnedDown = [] }
        }
    }

    /// What the mirror reports: the last packet with the G-keys the key list says are down (whoever drives the pad).
    var mirrorFrame: GamepadFrame {
        var f = packetFrame
        f.buttons |= observedWord << UInt32(GKeySources.firstButton - 1)
        return f
    }

    /// The G-keys held in the pad's state, as a mask (bit 0 = G1).
    var heldGKeys: UInt8 { UInt8(truncatingIfNeeded: keyWord & 0x1F) }
    /// The learned controls' frame buttons held in the pad's state, one bit for each group in the order of the description's list (0 when none).
    var heldLearned: UInt32 { keyWord >> UInt32(LearnedKeyPlan.firstButton - GKeySources.firstButton) }
    var isDriving: Bool { gate.drives }

    // MARK: The Xbox-protocol reader

    /// The interface is open and being read (true), or gone (false): presence follows.
    func xinputOpenChanged(_ open: Bool) {
        xinputOpen = open
        if open { presence.interfaceUp() } else { presence.interfaceDown() }
        updateArmed()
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
        if let mirrorSink { mirrorSink(mirrorFrame, t) }
    }

    // MARK: The keyboard reader

    func keyboardOpenChanged(_ open: Bool) {
        keyboardOpen = open
        if !open { clearKeys(deliverIfChanged: true); observe(clear: true) }
        updateArmed()
        onStatusChange?()
    }

    func keyboardLayoutKnown(_ known: Bool) {
        guard keyboardLayoutKnown != known else { return }
        keyboardLayoutKnown = known
        onStatusChange?()
    }

    /// Which keyboard-page usages the G-keys own (their digits): they are told by the G-key mask, never as a usage of their own.
    func setGKeyUsages(_ usages: Set<Int>) { gUsages = usages }

    /// The learned keys changed (`LearnedKeyPlan.buttonsByUsage`): what is held now is read with the new meaning at once, so a key that was an
    /// unlearned usage a moment ago is its control's button now (and the mirror is told both).
    func setLearned(buttonsByUsage: [Int: Int]) {
        guard buttonsByUsage != learnedButtons else { return }
        learnedButtons = buttonsByUsage
        let observed = merged(observedKeys)
        if observed != observedWord {
            observedWord = observed
            if let mirrorSink { mirrorSink(mirrorFrame, clock()) }
        }
        updateUnlearned()
        let word = merged(reportKeys)
        guard word != keyWord else { return }
        keyWord = word
        if gate.drives { framesDelivered &+= 1; deliver(mergedFrame, clock()) }
    }

    /// One decoded key-list (or factory Consumer) report: the G-keys it says are down, and every keyboard-page usage that is down (a learned
    /// control's key among them).
    func keys(reportID: Int, bits: UInt8, usages: [Int] = []) {
        keyChanges &+= 1
        let report = KeyReport(bits: bits, usages: usages)
        observe(reportID: reportID, report: report)
        guard xinputOpen, keyboardOpen, presence.status == .active else { droppedKeyChanges &+= 1; return }
        var candidate = reportKeys
        candidate[reportID] = report
        let word = merged(candidate)
        if word != keyWord { arbiter.activity(id) }                // a key change is activity: the last pressed drives
        guard gate.drives else { droppedKeyChanges &+= 1; return }
        reportKeys = candidate
        guard word != keyWord else { return }
        keyWord = word
        framesDelivered &+= 1
        deliver(mergedFrame, clock())
    }

    /// The key word of one report: its G-key mask, and the button of each usage in it that a learned key names.
    private func word(of report: KeyReport) -> UInt32 {
        var w = UInt32(report.bits)
        if !learnedButtons.isEmpty {
            for u in report.usages { if let b = learnedButtons[u] { w |= 1 << UInt32(b - GKeySources.firstButton) } }
        }
        return w
    }

    private func merged(_ reports: [Int: KeyReport]) -> UInt32 { reports.values.reduce(0) { $0 | word(of: $1) } }

    // MARK: Presence, wake, drive

    private func presenceChanged(_ status: ControllerStatus) {
        if status != .active {
            packetFrame = GamepadFrame()
            clearKeys(deliverIfChanged: false)
            detector.reset()
            if let mirrorSink { mirrorSink(mirrorFrame, clock()) }
        }
        Self.log.notice("\(self.displayName, privacy: .public): \(status.rawValue, privacy: .public)")
        arbiter.presence(id, status)
        updateArmed()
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

    /// The key silence is armed while both readers are open and the Xbox stream is live (V3.3). Tells `onArmedChange` when that changes.
    private func updateArmed() {
        let now = xinputOpen && keyboardOpen && presence.status == .active
        guard now != armed else { return }
        armed = now
        onArmedChange?(now)
    }

    /// What the key-list report says is down, whoever drives: `onGKeysHeldChange` on a change of "any".
    private func observe(reportID: Int, report: KeyReport) {
        observedKeys[reportID] = report
        observe(clear: false)
    }

    private func observe(clear: Bool) {
        if clear { observedKeys = [:] }
        let word = merged(observedKeys)
        if word != observedWord {
            observedWord = word
            if let mirrorSink { mirrorSink(mirrorFrame, clock()) }
        }
        updateUnlearned()
        // Any key of the receiver's keyboard down counts as held (a G-key, a learned control's key, or a key Learn is waiting for): the key
        // silence never changes its set mid-press, and a key learned a moment ago is still down when the set changes.
        let held = word != 0 || observedKeys.values.contains { !$0.usages.isEmpty }
        guard held != heldObserved else { return }
        heldObserved = held
        onGKeysHeldChange?(held)
    }

    /// Tells the mirror (only) of the keyboard-page usages that go down or up and that neither a G-key nor a learned key owns.
    private func updateUnlearned() {
        guard mirrorUsageSink != nil else { unlearnedDown = []; return }
        var now = Set<Int>()
        for report in observedKeys.values { for u in report.usages where !gUsages.contains(u) && learnedButtons[u] == nil { now.insert(u) } }
        guard now != unlearnedDown else { return }
        let t = clock()
        let went = unlearnedDown.subtracting(now), came = now.subtracting(unlearnedDown)
        unlearnedDown = now
        for u in came.sorted() { mirrorUsageSink?(u, true, t) }
        for u in went.sorted() { mirrorUsageSink?(u, false, t) }
    }

    private func clearKeys(deliverIfChanged: Bool) {
        let had = keyWord != 0
        reportKeys = [:]
        keyWord = 0
        if had, deliverIfChanged, gate.drives { deliver(mergedFrame, clock()) }
    }

    /// What the status file says of this device.
    var layoutKnown: Bool { xinputLayoutKnown && keyboardLayoutKnown }

    func shutdown() { presence.shutdown() }
}
