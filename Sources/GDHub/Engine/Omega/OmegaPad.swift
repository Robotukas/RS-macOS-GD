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
/// - **The touchpad** (docs/plans/omega-plan.md, O7c): `touch` takes what the receiver's touch report says (`KeyListReader.onTouch`). The pad's own
///   click is two frame buttons, one for each half (`setTouch`): the half is decided by finger 1's X at the click's down edge and the release
///   lets go of that half (`TouchClickTracker`). They join the key word's bit positions, so the gate, the arbiter, the mapping, the lights and the
///   mirror treat them as any button. The fingers ride the frame (`GamepadFrame.touch`) to the pad's touch fields. Both follow the key rules: a
///   click change is activity, nothing reaches the pad unless both readers are open, the Xbox stream is live and this device drives, and every
///   way the G-keys are let go of lets go of the fingers and the click. A finger alone is never activity (a thumb resting on the pad takes nothing
///   over). The mirror sees both whoever drives.
/// - **The touchpad as a trackpad** (docs/plans/omega-plan.md, O7d): what the touch does is the active profile's (`TouchPlan`, pushed by the engine
///   whenever the composed mapping changes). In Trackpad mode (the default) the fingers move the Mac's pointer, a press clicks, two fingers scroll
///   (`TrackpadDriver`, through the poster, only while this device drives and both readers are open and the Xbox stream is live): the game pad gets
///   no finger, and a half that has no pick of its own gets no click either (the click is the trackpad's); a half with a pick sends that pick
///   as before. In PlayStation touchpad mode it is O7c exactly (fingers and the click to the pad). In Off the fingers do nothing and the click is
///   what it was. The mirror and the arbiter's activity (a click change) see the pad as the receiver reports it, in every mode.
/// - **TrackPad Shifters** (docs/plans/omega-plan.md, O7f): `zones` (a `TrackpadZoneRunner`) is fed every frame the pad delivers and every touch sample
///   it reads. While a TrackPad Shifter is held (the last pressed decides) the fingers press that shifter's zones instead of the trackpad or the PlayStation
///   touchpad: the pointer does not move, nothing taps or scrolls, the pad gets no finger; the halves' click keeps its pick. A zone's pad output is a bit in
///   the frame (`GamepadFrame.zonePad`), its key, mouse button or wheel step goes to the poster. Orthogonal to the Button Shifter layers (the router's).
/// - **Key debounce** (docs/plans/omega-plan.md, O7l): the receiver's key list sends presses of a few ms and release/press pairs 2 ms apart that never
///   happened on the button. What reaches the pad's key state is `OmegaKeyDebounce`'s effective state of each element (a G-key bit, a keyboard-page usage):
///   down once the raw press held 10 ms, up once the raw release held 30 ms. The mirror, Learn and `onGKeysHeldChange` keep the raw reports. A pad
///   built without a key scheduler (a test's) passes the reports through as they come.
/// - **The keyboard interface held exclusively** (docs/plans/omega-plan.md, O7m): when `keyboardOpenChanged` says the interface is held exclusively, the key silence
///   (`KeyMute`) is not armed (`armed` is false: nothing else receives the receiver's keys, so there is nothing to silence), `onExclusiveChange` tells the engine
///   (the router then types the own key of every control left "as sent"), and a keyboard-page usage that no learned control and no G-key owns is sent as itself
///   (`unowned`, an `UnownedKeyForwarder`) from the debounced key state, so it follows the same gates and is let go with the keys. `keysExclusive` is what the
///   engine's status says.
/// - The G-key bits are cleared when presence leaves active, when the keyboard interface goes away, when this device stops driving, and
///   on wake; only a fresh key-list report sets them again.
/// - A frame reaches the pad (`deliver`) only while the arbiter says this device drives; a controller that does not drive fires no key,
///   no mouse button and no pad frame. Its activity (a button, hat or G-key change, a trigger change over 80, a stick change over 4000) is
///   what makes it the driver.
/// - Presence (`XInputPresence`): active while packets arrive, asleep after 250 ms without one, disconnected when the interface goes. Off is the
///   interface going away (measured 2026-12-08/09); identical packets, however long, never mean off (a held side button changes none).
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
    /// Called on the queue when the key silence may be armed or not (`armed`): both readers open and receiving (V3.3, `KeyMute`), and the keyboard
    /// interface not held exclusively (O7m: with the interface held there is nothing left to silence).
    var onArmedChange: ((Bool) -> Void)?
    /// Called on the queue with true when the keyboard interface is open and held exclusively, false when it is shared or gone (O7m).
    var onExclusiveChange: ((Bool) -> Void)?
    /// Sends the keyboard-page usages no control owns as themselves while the interface is held exclusively (O7m); nil: none (a pad built without one).
    var unowned: UnownedKeyForwarder?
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
    /// Each G-key's keyboard-page usage (its digit) and the G-keys that also have a factory Consumer source (G2 and G4 on the Omega), for
    /// `isHeldViaConsumer` (O7m).
    private var gDigit: [Int: Int] = [:]
    private var gConsumer: Set<Int> = []
    // The touchpad (O7c).
    private var touchLayout: TouchLayout?
    /// The frame button of each half of the pad, in the layout's order.
    private var touchButtons: [Int] = []
    /// What the receiver says, whoever drives (the mirror's): the click's half, its frame bits, the fingers.
    private var tracker = TouchClickTracker()
    private var observedClickWord: UInt32 = 0
    private var observedTouch = PadTouch.none
    /// What is in the pad's state (the driver's): the click's frame bits and the fingers.
    private var clickWord: UInt32 = 0
    private var heldTouch = PadTouch.none
    /// What the active profile makes of the touch (O7d). Until the engine says, the O7c behaviour (fingers and click to the pad).
    private var touchPlan = TouchPlan.playstation
    /// The trackpad's output (nil: none, the O7c behaviour whatever the plan says), and a way to hold it back (a Developer pad trial).
    var trackpad: TrackpadDriver?
    var trackpadSuspended: () -> Bool = { false }
    /// The TrackPad Shifters' zones (O7f): nil until the engine sets one (a pad without them behaves as before).
    var zones: TrackpadZoneRunner? {
        didSet { zones?.onEvent = { [weak self] event in self?.zoneEvent(event) } }
    }
    /// The zone bits last delivered to the pad.
    private var sentZonePad: UInt32 = 0
    /// The touch sample last read (a pad that becomes the driver picks the fingers up from it).
    private var lastSample = TouchSample.idle
    private var detector = ControllerActivityDetector()
    private var xinputOpen = false
    private var keyboardOpen = false
    /// The open keyboard interface is held exclusively (O7m); only meaningful while `keyboardOpen`.
    private var keyboardExclusive = false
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
    /// Where the mirror is told of the TrackPad Shifter that decides and the zones pressed (set while any client is subscribed, a strip-only one too).
    var mirrorZoneSink: ((TrackpadZoneEvent, UInt64) -> Void)?
    /// The label of a control as the controller's drawing names it ("Side button left"), for what the strip shows of a TrackPad Shifter. The engine sets it
    /// from the description's bundled drawing; until then a control's id.
    var controlLabel: (String) -> String = { $0 }
    /// The key silence is armed (see `onArmedChange`).
    private(set) var armed = false
    /// The input mirror's hook: nil unless a client is subscribed (set and cleared on the queue by `InputMirror.onActiveChanged`).
    var mirrorSink: ((GamepadFrame, UInt64) -> Void)?
    private let clock: () -> UInt64
    /// The key-list debounce (O7l); nil: reports go to the pad's key state as they come.
    private let debounce: OmegaKeyDebounce?

    // Counts (queue-confined; the engine's meter line).
    private(set) var packets: UInt64 = 0
    private(set) var keyChanges: UInt64 = 0
    private(set) var droppedKeyChanges: UInt64 = 0
    private(set) var framesDelivered: UInt64 = 0
    private(set) var touchChanges: UInt64 = 0
    private(set) var droppedTouchChanges: UInt64 = 0

    init(id: String, displayName: String, queue: DispatchQueue?, arbiter: PadArbiter,
         clock: @escaping () -> UInt64 = LatencyMeter.nowNs, keyScheduler: SinkScheduler? = nil) {
        self.id = id
        self.displayName = displayName
        self.queue = queue
        self.arbiter = arbiter
        gate = arbiter.gate(for: id)
        self.clock = clock
        presence = XInputPresence(queue: queue, clock: clock)
        debounce = keyScheduler.map { OmegaKeyDebounce(scheduler: $0, clock: clock) }
        presence.onChange = { [unowned self] status in self.presenceChanged(status) }
        debounce?.onEffective = { [unowned self] reportID, bits, usages in self.effectiveKeys(reportID: reportID, report: KeyReport(bits: bits, usages: usages)) }
        debounce?.notice = { [unowned self] text in Self.log.notice("\(self.displayName, privacy: .public): \(text, privacy: .public)") }
    }

    // MARK: The merged frame

    /// The packet's frame with the G-key bits in buttons 12-16.
    var mergedFrame: GamepadFrame {
        var f = packetFrame
        f.buttons |= (keyWord | clickWord) << UInt32(GKeySources.firstButton - 1)
        f.touch = heldTouch
        f.zonePad = zones?.padBits ?? 0
        return f
    }

    /// Wires `mirror` to this pad: it reads the pad's frame (`mirrorFrame`) for a first subscriber's snapshot, and the pad's hook is set only
    /// while the mirror has a subscriber. Called once, on the queue, when the pad is built.
    func attach(_ mirror: InputMirror) {
        mirror.currentFrame = { [unowned self] in self.mirrorFrame }
        mirror.currentZones = { [unowned self] in self.zones?.snapshot ?? (nil, []) }
        // What the strip shows of a shifter: its zones in the profile in force and its control's label (read when it starts to decide, never per frame).
        mirror.zoneDetail = { [unowned self] id in
            guard let set = self.zones?.zoneSet(of: id) else { return nil }
            return (set, self.controlLabel(id))
        }
        // The frame and key hooks follow the full subscribers only (O7h): a client that draws the strip alone never turns them on.
        mirror.onActiveChanged = { [unowned self, unowned mirror] on in
            self.mirrorSink = on ? { [unowned mirror] frame, t in mirror.step(frame, atNs: t) } : nil
            self.mirrorUsageSink = on ? { [unowned mirror] usage, down, t in mirror.usage(usage, down: down, atNs: t) } : nil
            if !on { self.unlearnedDown = [] }
        }
        // The zone hook follows every subscriber, of either kind.
        mirror.onZonesActiveChanged = { [unowned self, unowned mirror] on in
            self.mirrorZoneSink = on ? { [unowned mirror] event, t in mirror.zone(event, atNs: t) } : nil
        }
    }

    /// What the mirror reports: the last packet with the G-keys the key list says are down (whoever drives the pad).
    var mirrorFrame: GamepadFrame {
        var f = packetFrame
        f.buttons |= (observedWord | observedClickWord) << UInt32(GKeySources.firstButton - 1)
        f.touch = observedTouch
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
    func xinput(frame: GamepadFrame, atNs t: UInt64) {
        packets &+= 1
        presence.packet(atNs: t)                                    // may make this device active, and the driver
        packetFrame = frame
        let merged = mergedFrame
        if arbiter.hasRivals, detector.step(merged) { arbiter.activity(id) }
        if gate.drives { framesDelivered &+= 1; push(t) }
        if let mirrorSink { mirrorSink(mirrorFrame, t) }
    }

    // MARK: The keyboard reader

    /// The keyboard interface is open (true) or gone (false); `exclusive`: it is held exclusively (O7m), so the key silence is not armed and the engine
    /// sends the controller's own keys itself.
    func keyboardOpenChanged(_ open: Bool, exclusive: Bool = false) {
        let wasExclusive = keyboardOpen && keyboardExclusive
        keyboardOpen = open
        keyboardExclusive = open && exclusive
        if !open { clearKeys(deliverIfChanged: true); observe(clear: true); clearObservedTouch() }
        updateArmed()
        if (keyboardOpen && keyboardExclusive) != wasExclusive {
            if !keyboardExclusive { unowned?.reset() }
            onExclusiveChange?(keyboardOpen && keyboardExclusive)
        }
        onStatusChange?()
    }

    /// Whether the keyboard interface is held exclusively right now; nil while it is not open (the engine's status).
    var keysExclusive: Bool? { keyboardOpen ? keyboardExclusive : nil }

    func keyboardLayoutKnown(_ known: Bool) {
        guard keyboardLayoutKnown != known else { return }
        keyboardLayoutKnown = known
        onStatusChange?()
    }

    /// Which keyboard-page usages the G-keys own (their digits): they are told by the G-key mask, never as a usage of their own.
    func setGKeyUsages(_ usages: Set<Int>) {
        guard usages != gUsages else { return }
        gUsages = usages
        updateUnlearned()                                           // O7n: a usage that is (no longer) a G-key's is (no longer) an unowned one
        syncUnowned()
    }

    /// Where each G-key comes from (the description's sources): its digit, and whether it also has a factory Consumer usage.
    func setGKeySources(_ sources: [GKeySource]) {
        gDigit = [:]
        gConsumer = []
        for s in sources {
            if s.page == KeyListDecoder.keyboardPage { gDigit[s.gKey] = s.usage } else { gConsumer.insert(s.gKey) }
        }
    }

    /// True when control `id` is a G-key that is held in the pad's key state by its factory Consumer usage (G2's volume down, G4's volume up) and not
    /// by its digit: the engine then sends that media key as its own (O7m), and the digit otherwise.
    func isHeldViaConsumer(control id: String) -> Bool {
        guard let g = GKeySources.gKey(ofControl: id), gConsumer.contains(g) else { return false }
        for report in reportKeys.values where report.bits & (1 << UInt8(g - 1)) != 0 {
            if let digit = gDigit[g], report.usages.contains(digit) { continue }
            return true
        }
        return false
    }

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
        syncUnowned()                                               // a usage that is a learned control's now is no longer sent as itself
        let word = merged(reportKeys)
        guard word != keyWord else { return }
        keyWord = word
        if gate.drives { framesDelivered &+= 1; push(clock()) }
    }

    // MARK: The touchpad

    /// The touchpad this pad reads (the description's layout) and the frame button of each of its halves, in the layout's order. Once, at build.
    func setTouch(layout: TouchLayout?, buttons: [Int]) {
        touchLayout = layout
        touchButtons = buttons
        tracker.reset()
        observedClickWord = 0
        observedTouch = .none
        clickWord = 0
        heldTouch = .none
    }

    /// What the touch report says now (called when a byte that matters changed). Never delivers anything to a pad this device does not drive.
    func touch(_ s: TouchSample) {
        guard let layout = touchLayout, touchButtons.count == layout.click.halves.count else { return }
        touchChanges &+= 1
        lastSample = s
        let before = observedClickWord
        _ = tracker.step(s, layout: layout)
        let newClick = clickBits(of: tracker.half)
        let newTouch = layout.padTouch(s)
        // The mirror sees the pad whoever drives.
        let seen = newClick != observedClickWord || newTouch != observedTouch
        observedClickWord = newClick
        observedTouch = newTouch
        if let mirrorSink, seen { mirrorSink(mirrorFrame, clock()) }
        guard xinputOpen, keyboardOpen, presence.status == .active else {
            droppedTouchChanges &+= 1; trackpad?.reset(); zones?.fingersGone(); return
        }
        let (click, fingers) = delivered()
        // A click change is activity: the last pressed drives. The pad's own press counts in every mode (a trackpad click is a press too).
        if (newClick != 0 && before == 0) || click != clickWord { arbiter.activity(id) }
        guard gate.drives else { droppedTouchChanges &+= 1; trackpad?.reset(); zones?.fingersGone(); return }
        // O7f: while a TrackPad Shifter is held the fingers press its zones, and the trackpad has none of them.
        if let zones {
            zones.touch(s, maxX: layout.maxX, maxY: layout.maxY)
            if zones.isEngaged { trackpad?.reset() }
        }
        if zones?.isEngaged == true {
            // nothing moves, taps or scrolls
        } else if touchPlan.settings.mode == .trackpad, let trackpad, !trackpadSuspended() {
            let mine = tracker.half.map { !touchPlan.picked($0) } ?? true
            trackpad.feed(s, atNs: clock(), clickIsTrackpad: mine)
        } else {
            trackpad?.reset()
        }
        guard click != clickWord || fingers != heldTouch || (zones?.padBits ?? 0) != sentZonePad else { return }
        clickWord = click
        heldTouch = fingers
        framesDelivered &+= 1
        push(clock())
    }

    /// What the pad is given of the touch now, under the plan: the click's frame bits (a half the trackpad clicks for is not one), and the fingers
    /// (only in PlayStation touchpad mode, and none while a TrackPad Shifter is held: the fingers are its zones').
    private func delivered() -> (click: UInt32, fingers: PadTouch) {
        var click = observedClickWord
        if touchPlan.settings.mode == .trackpad, let half = tracker.half, !touchPlan.picked(half) { click = 0 }
        let engaged = zones?.isEngaged == true
        return (click, touchPlan.settings.mode == .playstation && !engaged ? observedTouch : .none)
    }

    // MARK: TrackPad Shifters (O7f)

    /// Delivers the pad's frame: the TrackPad Shifters held in it are read first (a zone's pad output is in the frame that carries the press that made it).
    private func push(_ t: UInt64) {
        if let zones, zones.hasShifters || zones.isEngaged {
            let was = zones.isEngaged
            zones.step(frame: mergedFrame)
            if zones.isEngaged != was { engagementChanged() }
        }
        sentZonePad = zones?.padBits ?? 0
        deliver(mergedFrame, t)
    }

    /// A TrackPad Shifter went down or the last one let go: the trackpad lets go of what it held (and starts afresh when the fingers are the pad's again),
    /// and the PlayStation touchpad's fingers go, or come back.
    private func engagementChanged() {
        trackpad?.reset()
        heldTouch = delivered().fingers
    }

    /// What the runner tells the mirror (only while a client is subscribed).
    private func zoneEvent(_ event: TrackpadZoneEvent) {
        mirrorZoneSink?(event, clock())
    }

    /// The TrackPad Shifters' zones changed (the mapping did): the runner reads the frame and the fingers again, and a pad output that changed goes
    /// to the pad.
    func setZoneMapping(_ m: ControlMapping) {
        guard let zones else { return }
        let was = zones.isEngaged
        zones.setMapping(m)
        if zones.isEngaged != was { engagementChanged() }
        guard touchLayout != nil, xinputOpen, keyboardOpen, presence.status == .active, gate.drives else { return }
        if zones.padBits != sentZonePad || zones.isEngaged != was {
            framesDelivered &+= 1
            push(clock())
        }
    }

    /// The profile says what the touch does now (the engine, on the queue, whenever the composed mapping changes). What the trackpad held is let go,
    /// and what the pad is given follows the plan at once.
    func setTouchPlan(_ plan: TouchPlan) {
        guard plan != touchPlan else { return }
        touchPlan = plan
        trackpad?.configure(plan.settings)
        trackpad?.reset()
        guard touchLayout != nil, xinputOpen, keyboardOpen, presence.status == .active, gate.drives else { return }
        let (click, fingers) = delivered()
        guard click != clickWord || fingers != heldTouch else { return }
        clickWord = click
        heldTouch = fingers
        framesDelivered &+= 1
        push(clock())
    }

    /// The frame bit (relative to G1's button) of the half that is down, 0 when none is.
    private func clickBits(of half: Int?) -> UInt32 {
        guard let half, half < touchButtons.count else { return 0 }
        return 1 << UInt32(touchButtons[half] - GKeySources.firstButton)
    }

    /// This device became the driver: what is on its pad now (a finger resting on it) is the pad's from now on, not only what moves next.
    private func adoptTouch() {
        guard touchLayout != nil, xinputOpen, keyboardOpen, presence.status == .active, gate.drives else { return }
        if let zones, let layout = touchLayout { zones.touch(lastSample, maxX: layout.maxX, maxY: layout.maxY) }       // the fingers on the pad now are its zones'
        let fingers = delivered().fingers
        guard fingers != heldTouch || (zones?.padBits ?? 0) != sentZonePad else { return }
        heldTouch = fingers
        framesDelivered &+= 1
        push(clock())
    }

    /// The receiver's touch is gone (its interface closed): nothing is touched and nothing is clicked.
    private func clearObservedTouch() {
        tracker.reset()
        let was = observedClickWord != 0 || !observedTouch.isEmpty
        observedClickWord = 0
        observedTouch = .none
        if let mirrorSink, was { mirrorSink(mirrorFrame, clock()) }
    }

    /// One decoded key-list (or factory Consumer) report: the G-keys it says are down, and every keyboard-page usage that is down (a learned
    /// control's key among them).
    func keys(reportID: Int, bits: UInt8, usages: [Int] = []) {
        keyChanges &+= 1
        let report = KeyReport(bits: bits, usages: usages)
        observe(reportID: reportID, report: report)
        guard xinputOpen, keyboardOpen, presence.status == .active else { droppedKeyChanges &+= 1; return }
        if let debounce { debounce.report(id: reportID, bits: bits, usages: usages) } else { deliverKeys(reportID: reportID, report: report) }
    }

    /// What the debounce says is down now in one report (O7l): today's path from here, the gate included (it may have closed since the raw report).
    private func effectiveKeys(reportID: Int, report: KeyReport) {
        guard xinputOpen, keyboardOpen, presence.status == .active else { droppedKeyChanges &+= 1; return }
        deliverKeys(reportID: reportID, report: report)
    }

    /// The report into the pad's key state: activity, the arbiter's gate, the key word, the frame.
    private func deliverKeys(reportID: Int, report: KeyReport) {
        var candidate = reportKeys
        candidate[reportID] = report
        let word = merged(candidate)
        if word != keyWord { arbiter.activity(id) }                // a key change is activity: the last pressed drives
        guard gate.drives else { droppedKeyChanges &+= 1; return }
        reportKeys = candidate
        syncUnowned()
        guard word != keyWord else { return }
        keyWord = word
        framesDelivered &+= 1
        push(clock())
    }

    /// O7m: the keyboard-page usages down in the pad's key state that no learned control and no G-key owns, sent as themselves while the interface is
    /// held exclusively (and let go otherwise). Called wherever `reportKeys` or the owners change.
    private func syncUnowned() {
        guard let unowned else { return }
        guard keyboardOpen, keyboardExclusive else { unowned.reset(); return }
        var now = Set<Int>()
        for report in reportKeys.values { for u in report.usages where !gUsages.contains(u) && learnedButtons[u] == nil { now.insert(u) } }
        unowned.set(now)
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
        if to == id, from != id { adoptTouch() }
        onStatusChange?()
    }

    /// The key silence is armed while both readers are open and the Xbox stream is live (V3.3), and the keyboard interface is shared (O7m: held
    /// exclusively, nothing else gets its keys and nothing is silenced). Tells `onArmedChange` when that changes.
    private func updateArmed() {
        let now = xinputOpen && keyboardOpen && !keyboardExclusive && presence.status == .active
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
        let had = keyWord != 0 || clickWord != 0 || !heldTouch.isEmpty || (zones?.padBits ?? 0) != 0
        zones?.reset()                                              // a TrackPad Shifter's zones let go with the keys
        sentZonePad = 0
        reportKeys = [:]
        unowned?.reset()                                            // a key sent as itself (O7m) is let go with the keys
        debounce?.reset()                                           // nothing pending fires later
        keyWord = 0
        clickWord = 0                                               // the pad's click and fingers let go with the keys
        heldTouch = .none
        trackpad?.reset()                                           // and the trackpad's click and scroll
        if had, deliverIfChanged, gate.drives { push(clock()) }
    }

    /// What the status file says of this device.
    var layoutKnown: Bool { xinputLayoutKnown && keyboardLayoutKnown }

    func shutdown() { presence.shutdown(); debounce?.shutdown() }
}
