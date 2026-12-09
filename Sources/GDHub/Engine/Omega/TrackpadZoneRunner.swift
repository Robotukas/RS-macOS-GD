import Foundation

// TrackPad Shifters in the engine (docs/plans/omega-plan.md, O7f; mockup E v2 sections 4-5). Foundation only, engine-safe, confined to the pad's queue
// like `OmegaPad`, which owns one and feeds it every frame it delivers and every touch sample it reads.

/// What the runner tells the mirror of (the app lights its drawing and its on-screen strip from it).
enum TrackpadZoneEvent: Equatable, Sendable {
    /// The TrackPad Shifter that decides now (`shifter`), or none (nil): the pad is its zones. Sent again, for the same shifter, when its zones change while it
    /// is held (the mirror then carries the new set).
    case engaged(String?)
    /// Zone `zone` (0-based) of TrackPad Shifter `shifter` went down or up.
    case zone(shifter: String, zone: Int, down: Bool)
}

/// While a TrackPad Shifter is held, the touchpad's fingers press the zones of that shifter instead of moving the pointer.
///
/// - **Which shifter:** the TrackPad Shifters held now, in the order they were pressed; the last one pressed decides (letting it go falls back to
///   the one before it). A TrackPad Shifter is a control that holds `.trackpadShifter` in the mapping's `outputs`; it is held when
///   `ControlMapping.isActive` says so (a trigger by the router's own hysteresis), and it sends nothing by itself.
/// - **Which zones:** each finger (up to two) presses the zone it is in (`TrackpadZoneSet.zone(atX:y:)`, the finger's position over the pad's range). A
///   finger that lifts or slides out of a zone lets it go, and one that slides into another presses that one (the first lets go first). Two fingers in
///   one zone are one press. A finger already on the pad when the shifter goes down presses the zone it is in at once.
/// - **What a zone sends:** its pick, through the same paths as a button's: a key (a media key too), a mouse button or a wheel step goes to the poster
///   as the source `zone:<control>.<n>` (so the poster's own gates and key-up rules apply); a pad output is a bit in `padBits`, which the pad adds to the
///   frame it delivers (`GamepadFrame.zonePad`); Nothing sends nothing.
/// - **Letting go:** the shifter let go, or another shifter taking over, or a new mapping, or the controller going away, lets go of every zone.
final class TrackpadZoneRunner {
    private struct Shifter {
        let control: String
        var set: TrackpadZoneSet
    }

    private enum Sent: Equatable {
        case none
        case pad(UInt32)
        case posted(PostedOutput)
    }

    private let poster: OutputPosting
    private var mapping = ControlMapping()
    private var shifters: [Shifter] = []
    /// The TrackPad Shifters held now, in the order they were pressed (control ids).
    private var held: [String] = []
    private var lastFrame = GamepadFrame()
    /// The fingers on the pad now, each as a normalised position (0...1), by slot; nil: no finger.
    private var fingers: [(x: Double, y: Double)?] = [nil, nil]
    /// The zones pressed now, by index into the deciding shifter's zones.
    private var pressed: Set<Int> = []
    /// What each pressed zone sent (so its release lets go of that, even if the mapping changed meanwhile).
    private var sent: [Int: (control: String, source: String, what: Sent)] = [:]
    private var deciding: String?

    /// Where the mirror hears of it (set only while a client is subscribed; the pad sets it).
    var onEvent: ((TrackpadZoneEvent) -> Void)?
    /// The pad outputs the pressed zones hold, as `GamepadFrame.zonePad` bits.
    private(set) var padBits: UInt32 = 0

    init(poster: OutputPosting) { self.poster = poster }

    /// A TrackPad Shifter is held and decides: the pad is its zones (the pointer does not move, nothing taps or scrolls).
    var isEngaged: Bool { deciding != nil }

    /// The control that decides now.
    var decidingShifter: String? { deciding }

    /// The zones pressed now (0-based), for the deciding shifter.
    var pressedZones: Set<Int> { pressed }

    /// True when the mapping has a TrackPad Shifter (the pad's hot path asks nothing of the runner otherwise).
    var hasShifters: Bool { !shifters.isEmpty }

    /// The zones of TrackPad Shifter `id` in the mapping in force, nil when it is none.
    func zoneSet(of id: String) -> TrackpadZoneSet? { shifters.first { $0.control == id }?.set }

    /// What a client that subscribes now is told: the deciding shifter and the zones pressed.
    var snapshot: (shifter: String?, pressed: [Int]) { (deciding, pressed.sorted()) }

    // MARK: Mapping

    /// The mapping the pad runs changed (or is set the first time): the zones of the TrackPad Shifters in it. Every zone is let go, then what is held (the
    /// frame last seen, the fingers) is read again under the new zones.
    func setMapping(_ m: ControlMapping) {
        let next = m.trackpadShifters.map { Shifter(control: $0, set: m.zones[$0] ?? TrackpadZoneSet()) }
        guard m != mapping else { return }
        mapping = m
        let was = deciding
        let wasSet = was.flatMap { id in shifters.first { $0.control == id }?.set }
        shifters = next
        releaseAll()
        held = held.filter { id in shifters.contains { $0.control == id } }
        decide(was: was)
        // The same shifter still decides but its zones are another set now (a profile switch, an edit): the strip is told afresh (O7h).
        if let id = deciding, id == was, let now = zoneSet(of: id), now != wasSet { onEvent?(.engaged(id)) }
        evaluate()
    }

    // MARK: A frame

    /// The frame the pad is about to deliver: which TrackPad Shifters are held. Presses and lets go of zones as the one that decides changes.
    func step(frame: GamepadFrame) {
        lastFrame = frame
        guard !shifters.isEmpty || !held.isEmpty else { return }
        var now: [String] = []
        for s in shifters where isDown(s.control, frame) { now.append(s.control) }
        if now != held { held = held.filter { now.contains($0) } + now.filter { !held.contains($0) } }
        let was = deciding
        guard held.last != was else { return }
        releaseAll()
        decide(was: was)
        evaluate()
    }

    private func isDown(_ id: String, _ frame: GamepadFrame) -> Bool {
        if let v = mapping.triggerValue(id, frame) { return TriggerGate.isDown(v, was: held.contains(id)) }
        return mapping.isActive(id, frame)
    }

    /// The shifter that was last pressed of those held now decides: tell the mirror when that changed.
    private func decide(was: String?) {
        deciding = held.last
        if deciding != was { onEvent?(.engaged(deciding)) }
    }

    // MARK: The fingers

    /// One sample of the touch report: where the fingers are over the pad's range (`maxX`, `maxY`). Does nothing while no shifter decides (the pad's
    /// trackpad has the fingers then), but remembers them, so a shifter pressed with a finger down presses its zone.
    func touch(_ s: TouchSample, maxX: Int, maxY: Int) {
        func point(_ f: TouchFinger) -> (x: Double, y: Double)? {
            guard f.down, maxX > 0, maxY > 0 else { return nil }
            return (max(0, min(1, Double(f.x) / Double(maxX))), max(0, min(1, Double(f.y) / Double(maxY))))
        }
        fingers = [point(s.first), point(s.second)]
        evaluate()
    }

    /// No finger is on the pad (the receiver's touch went away): every zone is let go.
    func fingersGone() {
        fingers = [nil, nil]
        evaluate()
    }

    // MARK: Pressing

    /// The zones the fingers are in, against the zones pressed: let go of the ones left, press the ones entered (in that order).
    private func evaluate() {
        guard let id = deciding, let shifter = shifters.first(where: { $0.control == id }) else {
            if !pressed.isEmpty { releaseAll() }
            return
        }
        var want = Set<Int>()
        for case let p? in fingers { if let k = shifter.set.zone(atX: p.x, y: p.y) { want.insert(k) } }
        for k in pressed.subtracting(want).sorted() { release(k) }
        for k in want.subtracting(pressed).sorted() { press(k, of: shifter) }
    }

    private func press(_ k: Int, of shifter: Shifter) {
        guard shifter.set.zones.indices.contains(k) else { return }
        pressed.insert(k)
        let source = "zone:\(shifter.control).\(k + 1)"
        var what = Sent.none
        switch shifter.set.zones[k].pick {
        case .pad(let p):
            what = .pad(p.zoneBit)
            padBits |= p.zoneBit
        case .key, .mouse, .wheel:
            if let posted = PostedOutput(shifter.set.zones[k].pick) {
                what = .posted(posted)
                poster.press(source: source, output: posted, down: true)
            }
        default:
            break
        }
        sent[k] = (shifter.control, source, what)
        onEvent?(.zone(shifter: shifter.control, zone: k, down: true))
    }

    private func release(_ k: Int) {
        pressed.remove(k)
        guard let s = sent.removeValue(forKey: k) else { return }
        switch s.what {
        case .pad: recomputePadBits()
        case .posted(let output): poster.press(source: s.source, output: output, down: false)
        case .none: break
        }
        onEvent?(.zone(shifter: s.control, zone: k, down: false))
    }

    private func recomputePadBits() {
        var bits: UInt32 = 0
        for s in sent.values { if case .pad(let b) = s.what { bits |= b } }
        padBits = bits
    }

    /// Lets go of every zone pressed.
    private func releaseAll() {
        for k in sent.keys.sorted() { release(k) }
        pressed = []
        padBits = 0
    }

    /// The controller went away, the pad stopped driving, the Mac slept: nothing is held, no finger is on the pad. Tells the mirror the pad is not zones
    /// any more.
    func reset() {
        let was = deciding
        releaseAll()
        held = []
        fingers = [nil, nil]
        lastFrame = GamepadFrame()
        deciding = nil
        if was != nil { onEvent?(.engaged(nil)) }
    }
}
