import Foundation

/// Which layer each control is in, frame by frame (docs/plans/omega-plan.md, O7e; mockup F v2, `docs/mockups/omega-shifters.html`). Foundation only,
/// confined to the frame queue, like `OutputRouter` (which owns one) and the pad mapper it feeds.
///
/// The rules:
/// - **The layer that is on** is the layer of the Button Shifter that was pressed **last** of the ones held now (several held: the last pressed
///   decides; letting go of the last one falls back to the one pressed before it; none held is Base, layer 0). A Button Shifter is a control that
///   holds `.shifter(n)` in the mapping's `outputs`; it is held when `ControlMapping.isActive` says so, and it sends nothing by itself.
/// - **A control's output** is its pick in the layer that is on, else its Base pick, else what the controller sends (`ControlMapping.resolved(layer:)`).
/// - **Latch per control:** a control that goes down (or a stick that leaves its dead zone) while a layer is on keeps that layer's output until it is
///   let go, even if the shifter is let go first or another one is pressed: nothing sticks down, and nothing fires twice. A control that is up has no
///   layer of its own (it is "in Base" until it goes down), so only the controls that are down make a different mapping for the pad.
/// - Only the controls that have a pick in some layer that has a shifter ("tracked") can differ from layer to layer; every other control sends what
///   it sends in Base in every layer.
///
/// The pad runs `layerMapping`, the mapping of the frame just stepped: Base with the picks of the layers the controls that are down are latched to
/// (made once for each combination and kept). The router asks `layer(of:)` for each control it posts.
final class LayerTracker {
    /// One of the mappings the pad runs, and a number for it that never repeats for another one (it goes into the sink's revision, so a frame equal to
    /// the last is dropped only while the mapping is the same too).
    struct Resolved {
        var mapping: ControlMapping
        var id: Int
    }

    /// True while the mapping has a layer with a pick that can be on (a Button Shifter and at least one control with a pick in a layer).
    private(set) var isActive = false

    private var base = ControlMapping()
    /// The Button Shifters in the order of their number: (n, control id).
    private var shifters: [(n: Int, id: String)] = []
    /// The controls with a pick in some layer that can be on, and each one's place in `latched` and `signature`.
    private var tracked: [String] = []
    private var index: [String: Int] = [:]
    private var isStick: [Bool] = []
    /// The shifters held now, in the order they were pressed (their numbers).
    private var held: [Int] = []
    /// The layer each tracked control is latched to while it is down (nil: up).
    private var latched: [Int?] = []
    /// The layer of each tracked control for the frame stepped last (0 for one that is up).
    private var signature: [UInt8] = []
    private var cache: [[UInt8]: Resolved] = [:]
    private var baseResolved = Resolved(mapping: ControlMapping(), id: 0)
    private var nextID = 1
    private var currentResolved = Resolved(mapping: ControlMapping(), id: 0)

    /// The layer that is on now (0: Base).
    var activeLayer: Int { held.last ?? 0 }

    /// The shifters held now, in the order they were pressed.
    var heldShifters: [Int] { held }

    /// The mapping the engine drives changed (or is set for the first time). Everything held is forgotten: the router lets go of what the old
    /// mapping held, and a control that is down sends nothing until it has been let go (the router's own rule).
    func setMapping(_ m: ControlMapping) {
        base = m
        base.layers = [:]
        shifters = m.shifterControls.sorted { $0.key < $1.key }.map { (n: $0.key, id: $0.value) }
        let layerNumbers = Set(shifters.map(\.n))
        var ids = Set<String>()
        for n in layerNumbers { for id in m.layerPicks(n).keys where m.shifterNumber(of: id) == nil { ids.insert(id) } }
        tracked = ids.sorted()
        index = Dictionary(uniqueKeysWithValues: tracked.enumerated().map { ($1, $0) })
        isStick = tracked.map { ControlMapping.stickIDs.contains($0) }
        isActive = !tracked.isEmpty
        cache = [:]
        baseResolved = Resolved(mapping: base, id: 0)
        currentResolved = baseResolved
        nextID = 1
        reset()
        if isActive {
            // The mapping of each layer with its picks over Base, for the router and for the sink (the combinations are made from these).
            layerMappings = Dictionary(uniqueKeysWithValues: layerNumbers.map { ($0, m.resolved(layer: $0)) })
        } else {
            layerMappings = [:]
        }
    }

    /// What each layer that can be on says, as a mapping (Base is `baseMapping`).
    private(set) var layerMappings: [Int: ControlMapping] = [:]
    var baseMapping: ControlMapping { base }

    /// The controller went away or the mapping changed: nothing is held, nothing is latched.
    func reset() {
        held = []
        latched = Array(repeating: nil, count: tracked.count)
        signature = Array(repeating: 0, count: tracked.count)
        currentResolved = baseResolved
    }

    /// The frame the pad was given: which shifters are held (in the order they were pressed), and which layer each tracked control is in.
    func step(_ frame: GamepadFrame) {
        guard isActive else { return }
        // The shifters: a newly held one goes last (it decides), one let go leaves the list.
        var now: [Int] = []
        for s in shifters where base.isActive(s.id, frame) { now.append(s.n) }
        if now != held {
            held = held.filter { now.contains($0) } + now.filter { !held.contains($0) }
        }
        let on = held.last ?? 0
        var changed = false
        for i in tracked.indices {
            let id = tracked[i]
            let down: Bool
            if isStick[i] {
                if let p = base.stickPosition(id, frame) { down = hypot(Double(p.x), Double(p.y)) > PointerMath.innerDeadZone } else { down = false }
            } else {
                down = base.isActive(id, frame)
            }
            let layer: Int
            if down {
                if latched[i] == nil { latched[i] = on }              // goes down in the layer that is on, and keeps it until it is let go
                layer = latched[i]!
            } else {
                latched[i] = nil
                layer = 0
            }
            if signature[i] != UInt8(layer) { signature[i] = UInt8(layer); changed = true }
        }
        if changed { currentResolved = resolve() }
    }

    /// The layer control `id` is in for the frame stepped last: its latch while it is down, else Base (0). 0 for a control that is not tracked.
    func layer(of id: String) -> Int {
        guard let i = index[id] else { return 0 }
        return Int(signature[i])
    }

    /// The layer of tracked control number `i` (`trackedIndex(of:)`), for a caller that looks it up once.
    func layer(atTracked i: Int) -> Int { Int(signature[i]) }
    func trackedIndex(of id: String) -> Int? { index[id] }

    /// The mapping the pad runs for the frame stepped last.
    var layerMapping: Resolved { currentResolved }

    private func resolve() -> Resolved {
        if signature.allSatisfy({ $0 == 0 }) { return baseResolved }
        if let hit = cache[signature] { return hit }
        var m = base
        for i in tracked.indices where signature[i] != 0 {
            if let pick = layerMappings[Int(signature[i])]?.outputs[tracked[i]] { m.outputs[tracked[i]] = pick }
        }
        let r = Resolved(mapping: m, id: nextID)
        nextID += 1
        if cache.count >= 256 { cache = [:] }                       // a handful of combinations in practice; the ids never repeat
        cache[signature] = r
        return r
    }
}
