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
    }

    private struct StickEntry {
        let id: String
        let slot: Int
        let pointer: PointerSpeed?
        /// Only for a stick that presses keys: the four keys and their source names.
        let keys: StickKeySet?
        let up: (name: String, output: PostedOutput)?
        let left: (name: String, output: PostedOutput)?
        let down: (name: String, output: PostedOutput)?
        let right: (name: String, output: PostedOutput)?
    }

    private let poster: OutputPosting
    private var mapping = ControlMapping()
    private var hasMapping = false
    private var entries: [Entry] = []
    private var sticks: [StickEntry] = []
    // State, one slot per entry / stick (reallocated only when the plan changes).
    private var isDown: [Bool] = []
    private var needsRelease: [Bool] = []
    private var stickDirections: [StickKeysMath.Directions] = []
    private var stickNeedsRelease: [Bool] = []
    private var pointerWasActive: [Bool] = []

    /// True when the mapping has any key, mouse, wheel or stick output: the frame path calls `step` only then.
    private(set) var isActive = false
    /// The mapping's touchpad is a trackpad (`TouchSettings.Mode.trackpad`, O7d): it posts mouse output of its own, outside the frame path, so the
    /// poster is needed (its permission watched) though no control sends a key.
    private(set) var trackpadNeeded = false

    init(poster: OutputPosting) { self.poster = poster }

    /// The mapping the engine drives changed (or is set for the first time). Equal mappings change nothing. Releases everything held when the
    /// plan changes. On the frame queue.
    func setMapping(_ m: ControlMapping) {
        guard !hasMapping || m != mapping else { return }
        hasMapping = true
        let hadPlan = isActive
        mapping = m
        entries = []
        sticks = []
        // The controller's own extra controls too (the Omega's touchpad halves, O7c): empty for the Envision.
        for id in ControlMapping.remappableIDs + m.extraControlIDs {
            guard let posted = PostedOutput(m.effectiveOutput(id)) else { continue }
            entries.append(Entry(id: id, output: posted, isTrigger: id == "lt" || id == "rt"))
        }
        for (slot, id) in ControlMapping.stickIDs.enumerated() {
            switch m.stickOutput(id) {
            case .pointer(let speed)?:
                sticks.append(StickEntry(id: id, slot: slot, pointer: speed, keys: nil, up: nil, left: nil, down: nil, right: nil))
            case .stickKeys(let set)?:
                func key(_ usage: UInt16, _ suffix: String) -> (name: String, output: PostedOutput)? {
                    KeyChord.key(usage).map { (id + "." + suffix, .key($0)) }
                }
                let u = set.usages
                sticks.append(StickEntry(id: id, slot: slot, pointer: nil, keys: set, up: key(u.up, "up"), left: key(u.left, "left"),
                                         down: key(u.down, "down"), right: key(u.right, "right")))
            default:
                break
            }
        }
        isActive = !entries.isEmpty || !sticks.isEmpty
        trackpadNeeded = m.touch?.mode == .trackpad
        resetState()
        poster.pointerInput.clear()
        if hadPlan || isActive || trackpadNeeded { poster.releaseAll(.mappingChanged, wait: false) }
        poster.setNeeded(isActive || trackpadNeeded)
    }

    /// The controller went away, or the hold ended, or the Mac slept: what the router thinks is down is not, and the controls held now must
    /// be let go before they send again. On the frame queue.
    func reset() {
        resetState()
        poster.pointerInput.clear()
    }

    private func resetState() {
        isDown = Array(repeating: false, count: entries.count)
        needsRelease = Array(repeating: true, count: entries.count)
        stickDirections = Array(repeating: StickKeysMath.Directions(), count: sticks.count)
        stickNeedsRelease = Array(repeating: true, count: sticks.count)
        pointerWasActive = Array(repeating: false, count: sticks.count)
    }

    /// One controller frame (the one the pad is given: without the G keys while Profile is held). On the frame queue; call only while `isActive`.
    func step(_ frame: GamepadFrame) {
        for i in entries.indices {
            let e = entries[i]
            var active: Bool
            if e.isTrigger, let v = mapping.triggerValue(e.id, frame) {
                active = TriggerGate.isDown(v, was: isDown[i])
            } else {
                active = mapping.isActive(e.id, frame)
            }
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
        let p = mapping.stickPosition(s.id, frame) ?? .zero
        let x = Double(p.x), y = Double(p.y)
        if let speed = s.pointer {
            poster.pointerInput.set(slot: s.slot, x: x, y: y, speed: speed)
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
