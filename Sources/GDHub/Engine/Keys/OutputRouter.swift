import Foundation

/// The pad side of keys and mouse (docs/plans/app-profiles-plan.md, "K"): looks at every controller frame for the controls whose output is a
/// key, a mouse button, a wheel step, or (a stick) the pointer or keys, and tells the `OutputPoster` what changed. The pad itself gets such a
/// control at rest (`PassthroughPadMapper`).
///
/// Confined to the frame queue (`vhidQueue`), like the mapper. It precomputes a plan when the mapping changes; with no such output mapped
/// `isActive` is false and `step` is never called, so the frame path pays one bool test and allocates nothing. With some mapped, a frame costs
/// the `isActive` of those controls only; the poster hears of changes (an edge of a control, a key of a stick), never of every frame.
///
/// A control that is already held when the mapping changes (or the controller comes back) sends nothing until it has been let go: the new
/// mapping must not press a key the owner never pressed for it.
final class OutputRouter {
    private struct Entry {
        let id: String
        let output: PostedOutput
        let isTrigger: Bool
        /// The layers (bit n = layer n, 0 = Base) in which this control sends this output (O7e): a control with no layer picks has bit 0 only.
        let layers: UInt16
        /// The control's place in the layer tracker, when a layer can change what it sends.
        let tracked: Int?
    }

    /// What a stick does in one layer: the pointer, or four keys with their source names.
    private struct StickChoice {
        let pointer: PointerSpeed?
        /// Only for a stick that presses keys: the four keys and their source names.
        let keys: StickKeySet?
        let up: (name: String, output: PostedOutput)?
        let left: (name: String, output: PostedOutput)?
        let down: (name: String, output: PostedOutput)?
        let right: (name: String, output: PostedOutput)?
    }

    private struct StickEntry {
        let id: String
        let slot: Int
        /// What the stick does in each layer that gives it a pointer or keys (a layer not in it leaves the stick to the pad).
        let perLayer: [Int: StickChoice]
    }

    private let poster: OutputPosting
    private var mapping = ControlMapping()
    /// `mapping` without its layers: what every control's `isActive` and position are read through (a layer changes what a control sends, never which
    /// control it is).
    private var base = ControlMapping()
    private var hasMapping = false
    /// The keys a control sends by itself (a G-key's digit, a learned control's key): where the layer that is on leaves a control that has a pick
    /// in some layer "as the controller sends it", the engine types that key itself (its own is switched off: `KeyMute`).
    private var ownKeys: [String: KeyChord] = [:]
    /// Which layer each control is in (O7e); the pad's mapper reads the mapping it makes (`layered`).
    private let tracker: LayerTracker
    private var entries: [Entry] = []
    private var sticks: [StickEntry] = []
    // State, one slot per entry / stick (reallocated only when the plan changes).
    private var isDown: [Bool] = []
    private var needsRelease: [Bool] = []
    private var stickDirections: [StickKeysMath.Directions] = []
    private var stickNeedsRelease: [Bool] = []
    private var pointerWasActive: [Bool] = []
    /// The layer each stick was in at the last frame (its choice there is what was left held).
    private var stickLayer: [Int] = []

    /// True when the mapping has any key, mouse, wheel or stick output, or a layer that can be on: the frame path calls `step` only then.
    private(set) var isActive = false
    /// The mapping's touchpad is a trackpad (`TouchSettings.Mode.trackpad`, O7d): it posts mouse output of its own, outside the frame path, so the
    /// poster is needed (its permission watched) though no control sends a key.
    private(set) var trackpadNeeded = false

    init(poster: OutputPosting, clock: @escaping () -> UInt64 = LatencyMeter.nowNs) {
        self.poster = poster
        tracker = LayerTracker(clock: clock)
    }

    /// Called with the text of each `shift:` log line of the layer tracker, besides the log (tests).
    var onShiftNotice: ((String) -> Void)? {
        get { tracker.onNotice }
        set { tracker.onNotice = newValue }
    }

    /// The mapping the pad runs for the frame `step` saw last, with a number of it, when a layer is in play (the mapper's own `isActive` then reads
    /// the controls that are down in the layers they are latched to); nil when there are no layers, and the engine's own mapping runs.
    var layered: LayerTracker.Resolved? { tracker.isActive ? tracker.layerMapping : nil }

    /// The layer that is on: the Button Shifter pressed last of those held (0: Base). For tests and the status.
    var activeLayer: Int { tracker.activeLayer }

    /// The Button Shifters held now, by number, in the order they were pressed.
    var heldShifterNumbers: [Int] { tracker.heldShifters }

    /// What each control sends by itself (a G-key's digit, a learned control's key) changed: the engine types it where a layer says "as sent".
    func setOwnKeys(_ keys: [String: KeyChord]) {
        guard keys != ownKeys else { return }
        ownKeys = keys
        if hasMapping { rebuild() }
    }

    /// The mapping the engine drives changed (or is set for the first time). Equal mappings change nothing. Releases everything held when the
    /// plan changes. On the frame queue.
    func setMapping(_ m: ControlMapping) {
        guard !hasMapping || m != mapping else { return }
        hasMapping = true
        mapping = m
        rebuild()
    }

    private func rebuild() {
        let m = mapping
        let hadPlan = isActive || tracker.isActive
        entries = []
        sticks = []
        tracker.setMapping(m)
        base = tracker.baseMapping
        // Base, then each layer that can be on, as a mapping of its own.
        let layerNumbers = [0] + tracker.layerMappings.keys.sorted()
        func mapped(_ layer: Int) -> ControlMapping { layer == 0 ? tracker.baseMapping : (tracker.layerMappings[layer] ?? tracker.baseMapping) }
        // The controller's own extra controls too (the Omega's touchpad halves, O7c): empty for the Envision.
        for id in ControlMapping.remappableIDs + m.extraControlIDs {
            var groups: [(output: PostedOutput, layers: UInt16)] = []
            for layer in layerNumbers {
                let lm = mapped(layer)
                var posted = PostedOutput(lm.effectiveOutput(id))
                // A control bound in some layer has its own function switched off: where this layer leaves it "as the controller sends it", the
                // engine types the key itself, so G1 still types 1 in Base while it is something else in Shift 1.
                if posted == nil, lm.outputs[id] == nil, let key = ownKeys[id], m.isBound(id) { posted = .key(key) }
                guard let posted else { continue }
                if let k = groups.firstIndex(where: { $0.output == posted }) { groups[k].layers |= 1 << UInt16(layer) }
                else { groups.append((posted, 1 << UInt16(layer))) }
            }
            for g in groups {
                entries.append(Entry(id: id, output: g.output, isTrigger: id == "lt" || id == "rt", layers: g.layers, tracked: tracker.trackedIndex(of: id)))
            }
        }
        for (slot, id) in ControlMapping.stickIDs.enumerated() {
            var perLayer: [Int: StickChoice] = [:]
            for layer in layerNumbers {
                switch mapped(layer).stickOutput(id) {
                case .pointer(let speed)?:
                    perLayer[layer] = StickChoice(pointer: speed, keys: nil, up: nil, left: nil, down: nil, right: nil)
                case .stickKeys(let set)?:
                    func key(_ usage: UInt16, _ suffix: String) -> (name: String, output: PostedOutput)? {
                        KeyChord.key(usage).map { (id + "." + suffix, .key($0)) }
                    }
                    let u = set.usages
                    perLayer[layer] = StickChoice(pointer: nil, keys: set, up: key(u.up, "up"), left: key(u.left, "left"),
                                                  down: key(u.down, "down"), right: key(u.right, "right"))
                default:
                    break
                }
            }
            if !perLayer.isEmpty { sticks.append(StickEntry(id: id, slot: slot, perLayer: perLayer)) }
        }
        let posts = !entries.isEmpty || !sticks.isEmpty
        isActive = posts || tracker.isActive
        trackpadNeeded = m.touch?.mode == .trackpad
        // O7f: the zones of a TrackPad Shifter send keys and clicks through the poster too (the runner holds them, the poster's permission is watched).
        let zonesNeedPoster = m.trackpadShifterZones.values.contains { $0.zones.contains { $0.pick.isKeyboardOrMouse } }
        resetState()
        poster.pointerInput.clear()
        if hadPlan || isActive || trackpadNeeded || zonesNeedPoster { poster.releaseAll(.mappingChanged, wait: false) }
        poster.setNeeded(posts || trackpadNeeded || zonesNeedPoster)
    }

    /// The controller went away, or the hold ended, or the Mac slept: what the router thinks is down is not, and the controls held now must
    /// be let go before they send again. On the frame queue.
    func reset() {
        resetState()
        poster.pointerInput.clear()
    }

    private func resetState() {
        tracker.reset()
        isDown = Array(repeating: false, count: entries.count)
        needsRelease = Array(repeating: true, count: entries.count)
        stickDirections = Array(repeating: StickKeysMath.Directions(), count: sticks.count)
        stickNeedsRelease = Array(repeating: true, count: sticks.count)
        pointerWasActive = Array(repeating: false, count: sticks.count)
        stickLayer = Array(repeating: 0, count: sticks.count)
    }

    /// One controller frame (the one the pad is given: without the G keys while Profile is held). On the frame queue; call only while `isActive`.
    func step(_ frame: GamepadFrame) {
        tracker.step(frame)
        for i in entries.indices {
            let e = entries[i]
            var active: Bool
            if e.isTrigger, let v = base.triggerValue(e.id, frame) {
                active = TriggerGate.isDown(v, was: isDown[i])
            } else {
                active = base.isActive(e.id, frame)
            }
            // The control sends this output only in the layers it is for: the one it is latched to while it is down (O7e).
            if active, let t = e.tracked, e.layers & (1 << UInt16(tracker.layer(atTracked: t))) == 0 { active = false }
            if needsRelease[i] {
                if active { continue }
                needsRelease[i] = false
            }
            if active != isDown[i] {
                isDown[i] = active
                poster.press(source: e.id, output: e.output, down: active)
            }
        }
        for i in sticks.indices { step(stick: i, frame) }
    }

    private func step(stick i: Int, _ frame: GamepadFrame) {
        let s = sticks[i]
        let p = base.stickPosition(s.id, frame) ?? .zero
        let x = Double(p.x), y = Double(p.y)
        // A stick seen at rest is no longer "held from before", in whatever layer it is (a layer without a choice for it never looks).
        if stickNeedsRelease[i], !StickKeysMath.directions(x: x, y: y, was: .init()).any { stickNeedsRelease[i] = false }
        let layer = tracker.layer(of: s.id)
        // The stick changed layer (it was let go and moved again): what it did in the layer it was in is let go first.
        if layer != stickLayer[i] {
            if let was = s.perLayer[stickLayer[i]] { apply(was, of: s, i, x: 0, y: 0) }
            stickLayer[i] = layer
        }
        if let choice = s.perLayer[layer] { apply(choice, of: s, i, x: x, y: y) }
    }

    private func apply(_ s: StickChoice, of stick: StickEntry, _ i: Int, x: Double, y: Double) {
        if let speed = s.pointer {
            poster.pointerInput.set(slot: stick.slot, x: x, y: y, speed: speed)
            let active = hypot(x, y) > PointerMath.innerDeadZone
            if active && !pointerWasActive[i] { poster.pointerWake() }
            pointerWasActive[i] = active
            return
        }
        let was = stickDirections[i]
        let now = StickKeysMath.directions(x: x, y: y, was: was)
        if stickNeedsRelease[i] {
            if now.any { return }
            stickNeedsRelease[i] = false
        }
        if now == was { return }
        stickDirections[i] = now
        func edge(_ key: (name: String, output: PostedOutput)?, _ before: Bool, _ after: Bool) {
            if before != after, let key { poster.press(source: key.name, output: key.output, down: after) }
        }
        edge(s.up, was.up, now.up); edge(s.left, was.left, now.left); edge(s.down, was.down, now.down); edge(s.right, was.right, now.right)
    }
}
